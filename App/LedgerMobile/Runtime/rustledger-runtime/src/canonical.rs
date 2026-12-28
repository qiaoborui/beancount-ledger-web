use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::time::Instant;

use rustledger_core::{
    Amount, Directive, IncompleteAmount, MetaValue, Posting, PriceKind, Spanned, Transaction,
    is_source_file_id,
};
use rustledger_loader::{
    DiskFileSystem, FileSystem, Ledger, LoadError, LoadOptions, Loader, Options, SourceMap,
    SourceText, parse_errors_to_ledger_errors, process,
};
use serde_json::{Map, Value, json};

use crate::Diagnostic;
use crate::fast_plugins::FastPlugins;

pub struct Loaded {
    /// The processed ledger. Its directives are moved into `directives`.
    pub ledger: Ledger,
    /// Booked directives with synthesized pad transactions in Python beancount's order.
    pub directives: Vec<Spanned<Directive>>,
    /// Where each of `directives` comes from, index for index.
    pub places: Vec<Place>,
    /// Display filenames (relative to the workspace) that `Place::file` indexes.
    pub files: Vec<String>,
    pub errors: Vec<Diagnostic>,
    /// Declared plugins that were left out; see `UNSUPPORTED_PLUGINS_OPTION`.
    pub unsupported_plugins: Vec<String>,
    pub timings: Timings,
}

/// The exported option that names the plugins a read-only load left out, one
/// per line. Beancount has no option of this name, so a ledger cannot set it,
/// and it is absent when every plugin ran. Go refuses writes to a model that
/// carries it.
pub const UNSUPPORTED_PLUGINS_OPTION: &str = "unsupported_plugins";

/// A directive's source location, worked out once per directive: sorting and
/// every export read it, and resolving it means a line lookup and a path.
#[derive(Clone, Copy)]
pub struct Place {
    /// Index into `Loaded::files`.
    pub file: usize,
    /// 1-based line, as beancount's `lineno`.
    pub line: usize,
    /// Beancount parse rank: 0 for plugin locations, then source files in
    /// breadth-first parse order.
    pub rank: usize,
}

#[derive(Default, Clone, Copy)]
pub struct Timings {
    pub parse_ms: f64,
    pub booking_ms: f64,
    pub plugins_ms: f64,
    pub validate_ms: f64,
}

/// The disk, except that a path preflight already walked (every component
/// exists and none is a symlink, below a root that is a real path) is its own
/// real path. `DiskFileSystem::normalize` would `realpath` it again, which on
/// iOS opens the file and was most of a load's time.
#[derive(Debug)]
struct VerifiedDisk {
    verified: std::collections::HashSet<PathBuf>,
}

impl FileSystem for VerifiedDisk {
    fn read(&self, path: &Path) -> Result<SourceText, LoadError> {
        DiskFileSystem.read(path)
    }

    fn exists(&self, path: &Path) -> bool {
        DiskFileSystem.exists(path)
    }

    fn dir_exists(&self, path: &Path) -> bool {
        DiskFileSystem.dir_exists(path)
    }

    fn is_encrypted(&self, path: &Path) -> bool {
        DiskFileSystem.is_encrypted(path)
    }

    fn normalize(&self, path: &Path) -> PathBuf {
        let lexical = crate::preflight::absolute(path);
        if self.verified.contains(&lexical) {
            return lexical;
        }
        DiskFileSystem.normalize(path)
    }

    fn normalize_lexical(&self, path: &Path) -> PathBuf {
        DiskFileSystem.normalize_lexical(path)
    }

    fn supports_parallel_read(&self) -> bool {
        DiskFileSystem.supports_parallel_read()
    }

    fn glob(&self, pattern: &str) -> Result<Vec<PathBuf>, String> {
        DiskFileSystem.glob(pattern)
    }

    fn decrypt(&self, path: &Path) -> Result<SourceText, LoadError> {
        DiskFileSystem.decrypt(path)
    }
}

pub fn load_ledger(
    root: &Path,
    entry: &Path,
    verified: std::collections::HashSet<PathBuf>,
    unsupported_plugins: Vec<String>,
    allow_missing_documents: bool,
) -> Result<Loaded, Diagnostic> {
    let load = |fast| {
        load_with(
            root,
            entry,
            verified.clone(),
            unsupported_plugins.clone(),
            allow_missing_documents,
            fast,
        )
    };
    if let Some(loaded) = load(true)? {
        return Ok(loaded);
    }
    load(false)?.ok_or_else(|| Diagnostic::message("Ledger could not be loaded"))
}

/// `None` when `fast` was asked for and may not give what an ordinary load
/// would; see `fast_plugins`.
fn load_with(
    root: &Path,
    entry: &Path,
    verified: std::collections::HashSet<PathBuf>,
    unsupported_plugins: Vec<String>,
    allow_missing_documents: bool,
    fast: bool,
) -> Result<Option<Loaded>, Diagnostic> {
    let mut options = LoadOptions::default();
    options.native_plugins_only = true;
    options.path_security = true;
    options.validate = true;
    options.run_plugins = true;

    let started = Instant::now();
    // Bound includes by the workspace, as preflight does. Without a root the
    // loader falls back to the entry file's directory, which rejects a
    // `books/main.bean` entry including `../common/accounts.bean`.
    let mut loader = Loader::new()
        .with_filesystem(Box::new(VerifiedDisk { verified }))
        .with_path_security(true)
        .with_root_dir(root.to_path_buf());
    let mut raw = loader
        .load(entry)
        .map_err(|e| Diagnostic::message(e.to_string()))?;
    let parse_elapsed = started.elapsed().as_secs_f64() * 1000.0;

    // Whatever the loader would do with them, only allowlisted plugins reach
    // it. A `python:` prefix is stripped from the name and asks for an
    // external interpreter, so it is never the bundled plugin.
    raw.plugins.retain(|plugin| {
        !plugin.force_python && crate::preflight::ALLOWED_PLUGINS.contains(&plugin.name.as_str())
    });

    let fast_plugins = if fast {
        FastPlugins::take(&mut raw, &options)
    } else {
        None
    };
    let took_plugins = fast_plugins.is_some();

    let parse_failures = raw.take_parse_errors();
    let parse_errors: Vec<_> = parse_failures
        .iter()
        .flat_map(|failure| parse_errors_to_ledger_errors(failure, &raw.source_map))
        .collect();

    let process_started = Instant::now();
    let mut ledger = process(raw, &options).map_err(|e| Diagnostic::message(e.to_string()))?;
    if let Some(plugins) = fast_plugins
        && !plugins.finish(&mut ledger, &options)
    {
        return Ok(None);
    }
    let process_elapsed = process_started.elapsed().as_secs_f64() * 1000.0;

    let mut errors = Vec::new();
    for error in parse_errors.iter().chain(ledger.errors.iter()) {
        // Warnings are not part of the canonical error contract, and the
        // `budget` custom-directive schema is a rustledger report extension
        // that beancount itself never validates.
        if matches!(error.severity, rustledger_loader::ErrorSeverity::Warning)
            || error.code == "E11001"
        {
            continue;
        }
        if allow_missing_documents && is_missing_document(error) {
            continue;
        }
        errors.push(diagnostic_from_error(error, root));
    }
    for warning in &ledger.options.warnings {
        if !warning.is_error() {
            continue;
        }
        let (filename, lineno) = warning
            .site
            .as_ref()
            .map(|site| {
                (
                    relative_error_path(root, Path::new(&site.file)),
                    site.line as u64,
                )
            })
            .unwrap_or_default();
        errors.push(Diagnostic::at(warning.message.clone(), filename, lineno));
    }

    // Loaded again, so that the errors are the ordinary load's, in its order.
    if took_plugins && !errors.is_empty() {
        return Ok(None);
    }

    let directives = std::mem::take(&mut ledger.directives);
    let (directives, places, files) = {
        let mut resolver = Places::new(root, &ledger.source_map);
        let (directives, places) = order_directives(&ledger, directives, &mut resolver);
        (directives, places, resolver.files)
    };
    let timings = Timings {
        parse_ms: parse_elapsed,
        booking_ms: process_elapsed,
        plugins_ms: 0.0,
        validate_ms: 0.0,
    };
    Ok(Some(Loaded {
        ledger,
        directives,
        places,
        files,
        errors,
        unsupported_plugins,
        timings,
    }))
}

/// A `document` whose file is gone. The code alone does not say so: the loader
/// uses E8001 for a plugin it cannot find as well.
fn is_missing_document(error: &rustledger_loader::LedgerError) -> bool {
    error.code == "E8001" && error.message.starts_with("Document file not found")
}

fn diagnostic_from_error(error: &rustledger_loader::LedgerError, root: &Path) -> Diagnostic {
    let (filename, lineno) = if let Some(location) = &error.location {
        (
            relative_error_path(root, &location.file),
            location.line as u64,
        )
    } else {
        (String::new(), 0)
    };
    Diagnostic::at(error.message.clone(), filename, lineno)
}

fn relative_error_path(root: &Path, path: &Path) -> String {
    let text = path.to_string_lossy();
    if path.is_absolute() {
        if let Ok(relative) = path.strip_prefix(root) {
            return relative.to_string_lossy().replace('\\', "/");
        }
        return text.into_owned();
    }
    text.into_owned()
}

/// Resolves directives' places, converting each file's path to its display
/// name once rather than once per directive.
struct Places<'a> {
    root: &'a Path,
    source_map: &'a SourceMap,
    ranks: Vec<usize>,
    /// By file id: the index into `files`, and for a placeholder (a plugin
    /// location, which has one line per id) its line.
    resolved: std::collections::HashMap<u16, (usize, usize)>,
    files: Vec<String>,
}

impl<'a> Places<'a> {
    fn new(root: &'a Path, source_map: &'a SourceMap) -> Self {
        Self {
            root,
            source_map,
            ranks: source_map.parse_ranks(),
            resolved: std::collections::HashMap::new(),
            files: Vec::new(),
        }
    }

    fn file(&mut self, path: &Path) -> usize {
        self.files
            .push(relative_source(self.root, &path.to_string_lossy()));
        self.files.len() - 1
    }

    fn place(&mut self, spanned: &Spanned<Directive>) -> Place {
        let file_id = spanned.file_id;
        if is_source_file_id(file_id)
            && let Some(source) = self.source_map.get(file_id as usize)
        {
            let file = match self.resolved.get(&file_id) {
                Some(&(file, _)) => file,
                None => {
                    let file = self.file(&source.path);
                    self.resolved.insert(file_id, (file, 0));
                    file
                }
            };
            let rank = self
                .ranks
                .get(file_id as usize)
                .copied()
                .unwrap_or(file_id as usize)
                + 1;
            return Place {
                file,
                line: source.line_col(spanned.span.start()).0,
                rank,
            };
        }
        let (file, line) = match self.resolved.get(&file_id) {
            Some(&resolved) => resolved,
            None => {
                let resolved = match self.source_map.placeholder(file_id) {
                    Some((path, line)) => (self.file(&path), line as usize),
                    None => {
                        self.files.push(String::new());
                        (self.files.len() - 1, 0)
                    }
                };
                self.resolved.insert(file_id, resolved);
                resolved
            }
        };
        Place {
            file,
            line,
            rank: 0,
        }
    }
}

fn python_sort_order(directive: &Directive) -> i8 {
    match directive {
        Directive::Open(_) => -2,
        Directive::Balance(_) => -1,
        Directive::Document(_) => 1,
        Directive::Close(_) => 2,
        _ => 0,
    }
}

/// Beancount order: stable sort by (date, sort order, line), over the parse
/// encounter order (breadth-first files, source order within a file).
fn order_directives(
    ledger: &Ledger,
    directives: Vec<Spanned<Directive>>,
    places: &mut Places,
) -> (Vec<Spanned<Directive>>, Vec<Place>) {
    let mut keyed: Vec<(Spanned<Directive>, Place)> = directives
        .into_iter()
        .map(|spanned| {
            let place = places.place(&spanned);
            (spanned, place)
        })
        .collect();
    // Beancount's entry_sortkey (date, sort order, line), stable over parse
    // encounter order: plugin locations (rank 0) first, then source files in
    // breadth-first parse order, then each file's source order. One stable
    // sort on the combined key gives the same order as sorting by encounter
    // and then stably by entry_sortkey.
    keyed.sort_by_key(|(spanned, place)| {
        (
            spanned.value.date(),
            python_sort_order(&spanned.value),
            place.line,
            place.rank,
            spanned.file_id,
            spanned.span.start(),
        )
    });
    // Apply padding exactly as beancount's pad plugin does: after the sorted
    // entries, each pad's synthesized transaction sits directly after it.
    let padding = ledger.options.padding();
    let has_pads = keyed
        .iter()
        .any(|(spanned, _)| matches!(spanned.value, Directive::Pad(_)));
    if !padding.is_inserted() || !has_pads {
        return keyed.into_iter().unzip();
    }
    let plain: Vec<Directive> = keyed.iter().map(|(s, _)| s.value.clone()).collect();
    let positions: Vec<rustledger_booking::SourcePosition> = keyed
        .iter()
        .enumerate()
        .map(|(index, (_, place))| {
            if place.rank == 0 && place.line == 0 {
                rustledger_booking::SourcePosition::at_index(index)
            } else {
                rustledger_booking::SourcePosition::new(place.line, place.rank)
            }
        })
        .collect();
    let result = rustledger_booking::process_pads_at(&plain, &positions, padding);
    drop(plain);
    let mut synth_by_pad: std::collections::HashMap<usize, Vec<Transaction>> =
        std::collections::HashMap::new();
    for (mut txn, origin) in result
        .padding_transactions
        .into_iter()
        .zip(result.padding_origins)
    {
        if let Some((spanned_pad, _)) = keyed.get(origin.pad)
            && let Directive::Pad(pad) = &spanned_pad.value
        {
            txn.meta = pad.meta.clone();
        }
        synth_by_pad.entry(origin.pad).or_default().push(txn);
    }
    let total = keyed.len() + synth_by_pad.values().map(Vec::len).sum::<usize>();
    let mut merged = Vec::with_capacity(total);
    let mut merged_places = Vec::with_capacity(total);
    for (index, (spanned, place)) in keyed.into_iter().enumerate() {
        let is_pad = matches!(spanned.value, Directive::Pad(_));
        let span = spanned.span;
        let file_id = spanned.file_id;
        merged.push(spanned);
        merged_places.push(place);
        if is_pad && let Some(synths) = synth_by_pad.remove(&index) {
            for synth in synths {
                merged.push(Spanned {
                    value: Directive::Transaction(synth),
                    span,
                    file_id,
                });
                merged_places.push(place);
            }
        }
    }
    (merged, merged_places)
}

fn relative_source(root: &Path, filename: &str) -> String {
    if filename.is_empty() {
        return String::new();
    }
    let path = Path::new(filename);
    if path.is_absolute()
        && let Ok(relative) = path.strip_prefix(root)
    {
        return relative.to_string_lossy().replace('\\', "/");
    }
    filename.to_string()
}

fn amount_json(amount: &Amount) -> Value {
    let mut map = Map::new();
    map.insert("Number".into(), Value::String(amount.number.to_string()));
    map.insert(
        "Currency".into(),
        Value::String(amount.currency.to_string()),
    );
    Value::Object(map)
}

fn metadata_value(value: &MetaValue) -> Value {
    match value {
        MetaValue::String(text) => Value::String(text.clone()),
        MetaValue::Account(account) => Value::String(account.to_string()),
        MetaValue::Currency(currency) => Value::String(currency.to_string()),
        MetaValue::Tag(tag) => Value::String(tag.to_string()),
        MetaValue::Link(link) => Value::String(link.to_string()),
        MetaValue::Date(date) => Value::String(date.to_string()),
        MetaValue::Number(number) => number
            .to_string()
            .parse::<f64>()
            .ok()
            .and_then(serde_json::Number::from_f64)
            .map(Value::Number)
            .unwrap_or(Value::Null),
        MetaValue::Bool(value) => Value::Bool(*value),
        MetaValue::Amount(amount) => Value::String(amount.to_string()),
        MetaValue::None => Value::Null,
        MetaValue::Int(value) => {
            // beancount parses every number as Decimal, and the canonical
            // metadata API converts Decimal to a JSON float.
            serde_json::Number::from_f64(*value as f64)
                .map(Value::Number)
                .unwrap_or(Value::Null)
        }
    }
}

fn metadata_json(meta: &rustledger_core::MetaMap) -> Value {
    let mut map = Map::new();
    for (key, value) in meta.as_map().iter() {
        let key = key.as_str();
        if key == "filename" || key == "lineno" || key.starts_with("__") {
            continue;
        }
        map.insert(key.to_string(), metadata_value(value));
    }
    Value::Object(map)
}

fn strings_json(values: impl IntoIterator<Item = String>) -> Value {
    Value::Array(values.into_iter().map(Value::String).collect())
}

pub fn canonical_entry(
    root: &Path,
    filename: &str,
    line: usize,
    spanned: &Spanned<Directive>,
    include_postings: bool,
) -> Value {
    let mut result = Map::new();
    let directive = &spanned.value;
    let (kind, date, meta) = match directive {
        Directive::Open(open) => ("open", open.date, &open.meta),
        Directive::Close(close) => ("close", close.date, &close.meta),
        Directive::Commodity(commodity) => ("commodity", commodity.date, &commodity.meta),
        Directive::Pad(pad) => ("pad", pad.date, &pad.meta),
        Directive::Balance(balance) => ("balance", balance.date, &balance.meta),
        Directive::Transaction(txn) => ("transaction", txn.date, &txn.meta),
        Directive::Note(note) => ("note", note.date, &note.meta),
        Directive::Event(event) => ("event", event.date, &event.meta),
        Directive::Query(query) => ("query", query.date, &query.meta),
        Directive::Price(price) => ("price", price.date, &price.meta),
        Directive::Document(document) => ("document", document.date, &document.meta),
        Directive::Custom(custom) => ("custom", custom.date, &custom.meta),
    };
    result.insert("Kind".into(), Value::String(kind.into()));
    result.insert("Date".into(), Value::String(date.to_string()));
    result.insert("File".into(), Value::String(filename.to_owned()));
    result.insert("Line".into(), json!(line as u64));
    result.insert("Metadata".into(), metadata_json(meta));

    match directive {
        Directive::Open(open) => {
            result.insert("Account".into(), Value::String(open.account.to_string()));
            if !open.currencies.is_empty() {
                result.insert(
                    "Currencies".into(),
                    strings_json(open.currencies.iter().map(|c| c.to_string())),
                );
            }
        }
        Directive::Close(close) => {
            result.insert("Account".into(), Value::String(close.account.to_string()));
        }
        Directive::Commodity(commodity) => {
            result.insert(
                "Currency".into(),
                Value::String(commodity.currency.to_string()),
            );
        }
        Directive::Pad(pad) => {
            result.insert("Account".into(), Value::String(pad.account.to_string()));
            result.insert(
                "Account2".into(),
                Value::String(pad.source_account.to_string()),
            );
        }
        Directive::Balance(balance) => {
            result.insert("Account".into(), Value::String(balance.account.to_string()));
            result.insert("AmountValue".into(), amount_json(&balance.amount));
            result.insert(
                "Currency".into(),
                Value::String(balance.amount.currency.to_string()),
            );
            if let Some(tolerance) = balance.tolerance() {
                result.insert("Tolerance".into(), Value::String(tolerance.to_string()));
            }
        }
        Directive::Transaction(txn) => {
            result.insert("Flag".into(), Value::String(txn.flag.to_string()));
            if let Some(payee) = txn.payee.as_ref() {
                result.insert("Payee".into(), Value::String(payee.to_string()));
            }
            result.insert(
                "Narration".into(),
                Value::String(txn.narration.as_str().to_string()),
            );
            let mut tags: Vec<String> = txn
                .tags()
                .as_slice()
                .iter()
                .map(|t| t.to_string())
                .collect();
            tags.sort();
            let mut links: Vec<String> = txn
                .links()
                .as_slice()
                .iter()
                .map(|l| l.to_string())
                .collect();
            links.sort();
            result.insert("Tags".into(), strings_json(tags));
            result.insert("Links".into(), strings_json(links));
            if include_postings {
                let postings: Vec<Value> = txn
                    .postings
                    .iter()
                    .map(|posting| canonical_posting(&posting.value))
                    .collect();
                result.insert("Postings".into(), Value::Array(postings));
            }
        }
        Directive::Note(note) => {
            result.insert("Account".into(), Value::String(note.account.to_string()));
            result.insert("Narration".into(), Value::String(note.comment.clone()));
            let mut tags: Vec<String> =
                note.tags.as_slice().iter().map(|t| t.to_string()).collect();
            tags.sort();
            let mut links: Vec<String> = note
                .links
                .as_slice()
                .iter()
                .map(|l| l.to_string())
                .collect();
            links.sort();
            result.insert("Tags".into(), strings_json(tags));
            result.insert("Links".into(), strings_json(links));
        }
        Directive::Event(event) => {
            result.insert("Value".into(), Value::String(event.value.clone()));
            result.insert("Name".into(), Value::String(event.event_type.clone()));
        }
        Directive::Query(query) => {
            result.insert("Name".into(), Value::String(query.name.clone()));
            result.insert("Value".into(), Value::String(query.query.clone()));
        }
        Directive::Price(price) => {
            result.insert("Currency".into(), Value::String(price.currency.to_string()));
            result.insert("AmountValue".into(), amount_json(&price.amount));
            result.insert(
                "QuoteCurrency".into(),
                Value::String(price.amount.currency.to_string()),
            );
        }
        Directive::Document(document) => {
            result.insert(
                "Account".into(),
                Value::String(document.account.to_string()),
            );
            let document_path = if Path::new(&document.path).is_absolute() {
                document.path.clone()
            } else {
                // `filename` is relative to the workspace when the file is
                // inside it, as every loaded source file is.
                let source = if filename.is_empty() {
                    PathBuf::new()
                } else {
                    root.join(filename)
                };
                let base = source.parent().unwrap_or_else(|| Path::new(""));
                crate::preflight::absolute(&base.join(&document.path))
                    .to_string_lossy()
                    .into_owned()
            };
            result.insert("Filename".into(), Value::String(document_path));
            let mut tags: Vec<String> = document
                .tags
                .as_slice()
                .iter()
                .map(|t| t.to_string())
                .collect();
            tags.sort();
            let mut links: Vec<String> = document
                .links
                .as_slice()
                .iter()
                .map(|l| l.to_string())
                .collect();
            links.sort();
            result.insert("Tags".into(), strings_json(tags));
            result.insert("Links".into(), strings_json(links));
        }
        Directive::Custom(custom) => {
            result.insert(
                "CustomType".into(),
                Value::String(custom.custom_type.clone()),
            );
            result.insert(
                "CustomValues".into(),
                Value::Array(custom.values.iter().map(metadata_value).collect()),
            );
        }
    }
    Value::Object(result)
}

pub fn canonical_posting(posting: &Posting) -> Value {
    let mut row = Map::new();
    row.insert("account".into(), Value::String(posting.account.to_string()));
    let units = match posting.units.as_ref() {
        Some(IncompleteAmount::Complete(amount)) => amount.clone(),
        Some(IncompleteAmount::NumberOnly(number)) => Amount::new(*number, ""),
        Some(IncompleteAmount::CurrencyOnly(currency)) => {
            Amount::new(rustledger_core::Decimal::ZERO, currency.clone())
        }
        None => Amount::new(rustledger_core::Decimal::ZERO, ""),
    };
    row.insert("Quantity".into(), amount_json(&units));
    if let Some(flag) = posting.flag {
        row.insert("flag".into(), Value::String(flag.to_string()));
    }
    if let Some(cost) = posting.cost.as_deref() {
        let number = cost
            .number
            .as_ref()
            .and_then(rustledger_core::CostNumber::per_unit)
            .unwrap_or(rustledger_core::Decimal::ZERO);
        let currency = cost
            .currency
            .as_ref()
            .map(|c| c.to_string())
            .unwrap_or_default();
        let mut cost_json = Map::new();
        cost_json.insert("Number".into(), Value::String(number.to_string()));
        cost_json.insert("Currency".into(), Value::String(currency));
        row.insert("Cost".into(), Value::Object(cost_json));
        if let Some(date) = cost.date {
            row.insert("CostDate".into(), Value::String(date.to_string()));
        }
        if let Some(label) = &cost.label {
            row.insert("CostLabel".into(), Value::String(label.clone()));
        }
    }
    if let Some(price) = posting.price.as_deref() {
        let amount = match price.amount.as_ref() {
            Some(IncompleteAmount::Complete(amount)) => Some(amount),
            _ => None,
        };
        if let Some(amount) = amount {
            let price_amount = if price.kind == PriceKind::Total && !units.number.is_zero() {
                rustledger_core::per_unit_price(amount.number, units.number)
                    .map(|per_unit| Amount::new(per_unit, amount.currency.clone()))
                    .unwrap_or_else(|| amount.clone())
            } else {
                amount.clone()
            };
            row.insert("Price".into(), amount_json(&price_amount));
        }
    }
    Value::Object(row)
}

pub fn exported_options(
    root: &Path,
    entry: &Path,
    loaded: &Loaded,
    include_option: Option<&str>,
) -> Vec<(String, String)> {
    let options = &loaded.ledger.options;
    let mut result = Vec::new();
    let mut push = |key: &str, value: String| result.push((key.to_string(), value));
    let relative_entry = entry
        .strip_prefix(root)
        .map(|p| p.to_string_lossy().replace('\\', "/"))
        .unwrap_or_else(|_| entry.to_string_lossy().into_owned());
    push("filename", relative_entry);
    if let Some(last) = include_option {
        push("include", last.to_string());
    }
    push(
        "title",
        options
            .title
            .clone()
            .unwrap_or_else(|| "Beancount".to_string()),
    );
    push("name_assets", options.name_assets.clone());
    push("name_liabilities", options.name_liabilities.clone());
    push("name_equity", options.name_equity.clone());
    push("name_income", options.name_income.clone());
    push("name_expenses", options.name_expenses.clone());
    push(
        "account_previous_balances",
        options.account_previous_balances.clone(),
    );
    push(
        "account_previous_earnings",
        options.account_previous_earnings.clone(),
    );
    push(
        "account_previous_conversions",
        options.account_previous_conversions.clone(),
    );
    push(
        "account_current_earnings",
        options.account_current_earnings.clone(),
    );
    push(
        "account_current_conversions",
        options
            .account_current_conversions
            .clone()
            .unwrap_or_else(|| "Conversions:Current".to_string()),
    );
    push(
        "account_unrealized_gains",
        options
            .account_unrealized_gains
            .clone()
            .unwrap_or_else(|| "Earnings:Unrealized".to_string()),
    );
    if let Some(rounding) = &options.account_rounding {
        push("account_rounding", rounding.clone());
    }
    push(
        "conversion_currency",
        options
            .conversion_currency
            .clone()
            .unwrap_or_else(|| "NOTHING".to_string()),
    );
    if let Some(last) = options.documents.last() {
        push("documents", last.clone());
    }
    if let Some(last) = options.operating_currency.last() {
        push("operating_currency", last.clone());
    }
    push(
        "plugin_processing_mode",
        options.plugin_processing_mode.clone(),
    );
    if !loaded.unsupported_plugins.is_empty() {
        push(
            UNSUPPORTED_PLUGINS_OPTION,
            loaded.unsupported_plugins.join("\n"),
        );
    }
    result
}

pub fn commodities(options: &Options) -> Vec<String> {
    let mut set: BTreeSet<String> = BTreeSet::new();
    for currency in &options.operating_currency {
        set.insert(currency.clone());
    }
    set.into_iter().collect()
}

pub fn canonical_model(
    root: &Path,
    entry: &Path,
    loaded: &Loaded,
    include_option: Option<&str>,
) -> Value {
    let mut model = Map::new();
    model.insert("version".into(), json!(1));
    let entries: Vec<Value> = loaded
        .directives
        .iter()
        .zip(&loaded.places)
        .map(|(spanned, place)| {
            canonical_entry(root, &loaded.files[place.file], place.line, spanned, true)
        })
        .collect();
    model.insert("entries".into(), Value::Array(entries));
    model.insert(
        "commodities".into(),
        strings_json(commodities(&loaded.ledger.options)),
    );
    let mut options = Map::new();
    for (key, value) in exported_options(root, entry, loaded, include_option) {
        options.insert(key, Value::String(value));
    }
    model.insert("options".into(), Value::Object(options));
    Value::Object(model)
}

/// Beancount's loader replaces `options_map["include"]` with every parsed file
/// path sorted, and the exported single string is the last of those.
pub fn include_option(root: &Path, files: &std::collections::HashSet<PathBuf>) -> Option<String> {
    let last = files
        .iter()
        .max_by(|a, b| a.to_string_lossy().cmp(&b.to_string_lossy()))?;
    Some(relative_source(root, &last.to_string_lossy()))
}
