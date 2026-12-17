use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::time::Instant;

use rustledger_core::{
    Amount, Directive, IncompleteAmount, MetaValue, Posting, PriceKind, Spanned, Transaction,
    is_source_file_id,
};
use rustledger_loader::{
    Ledger, LoadOptions, Loader, Options, SourceMap, parse_errors_to_ledger_errors, process,
};
use serde_json::{Map, Value, json};

use crate::Diagnostic;

pub struct Loaded {
    pub ledger: Ledger,
    /// Booked directives with synthesized pad transactions in Python beancount's order.
    pub directives: Vec<Spanned<Directive>>,
    pub ranks: Vec<usize>,
    pub errors: Vec<Diagnostic>,
    pub timings: Timings,
}

#[derive(Default, Clone, Copy)]
pub struct Timings {
    pub parse_ms: f64,
    pub booking_ms: f64,
    pub plugins_ms: f64,
    pub validate_ms: f64,
}

pub fn load_ledger(root: &Path, entry: &Path) -> Result<Loaded, Diagnostic> {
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
        .with_path_security(true)
        .with_root_dir(root.to_path_buf());
    let mut raw = loader
        .load(entry)
        .map_err(|e| Diagnostic::message(e.to_string()))?;
    let parse_elapsed = started.elapsed().as_secs_f64() * 1000.0;

    let parse_failures = raw.take_parse_errors();
    let parse_errors: Vec<_> = parse_failures
        .iter()
        .flat_map(|failure| parse_errors_to_ledger_errors(failure, &raw.source_map))
        .collect();

    let process_started = Instant::now();
    let ledger = process(raw, &options).map_err(|e| Diagnostic::message(e.to_string()))?;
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

    let ranks = ledger.source_map.parse_ranks();
    let mut directives = order_directives(root, &ledger, &ranks);
    let timings = Timings {
        parse_ms: parse_elapsed,
        booking_ms: process_elapsed,
        plugins_ms: 0.0,
        validate_ms: 0.0,
    };
    directives.shrink_to_fit();
    Ok(Loaded {
        ledger,
        directives,
        ranks,
        errors,
        timings,
    })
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

/// (display filename, 1-based line, beancount parse rank; 0 for plugin locations)
fn location(
    source_map: &SourceMap,
    ranks: &[usize],
    spanned: &Spanned<Directive>,
) -> (String, usize, usize) {
    let file_id = spanned.file_id;
    if is_source_file_id(file_id) {
        if let Some(file) = source_map.get(file_id as usize) {
            let line = file.line_col(spanned.span.start()).0;
            let rank = ranks
                .get(file_id as usize)
                .copied()
                .unwrap_or(file_id as usize)
                + 1;
            return (file.path.to_string_lossy().into_owned(), line, rank);
        }
    }
    if let Some((path, line)) = source_map.placeholder(file_id) {
        return (path.to_string_lossy().into_owned(), line as usize, 0);
    }
    (String::new(), 0, 0)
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
fn order_directives(root: &Path, ledger: &Ledger, ranks: &[usize]) -> Vec<Spanned<Directive>> {
    let _ = root;
    // Parse encounter order: plugin locations (rank 0) first, then source
    // files in breadth-first parse order, then each file's source order.
    let mut ordered: Vec<Spanned<Directive>> = ledger.directives.clone();
    ordered.sort_by_key(|spanned| {
        let (_, line, rank) = location(&ledger.source_map, ranks, spanned);
        (rank, line, spanned.file_id, spanned.span.start())
    });
    // Beancount's entry_sortkey: stable sort by (date, sort order, line).
    ordered.sort_by_key(|spanned| {
        let (_, line, _) = location(&ledger.source_map, ranks, spanned);
        (
            spanned.value.date(),
            python_sort_order(&spanned.value),
            line,
        )
    });
    // Apply padding exactly as beancount's pad plugin does: after the sorted
    // entries, each pad's synthesized transaction sits directly after it.
    let padding = ledger.options.padding();
    if padding.is_inserted() {
        let plain: Vec<Directive> = ordered.iter().map(|s| s.value.clone()).collect();
        let positions: Vec<rustledger_booking::SourcePosition> = ordered
            .iter()
            .enumerate()
            .map(|(index, spanned)| {
                let (_, line, rank) = location(&ledger.source_map, ranks, spanned);
                if rank == 0 && line == 0 {
                    rustledger_booking::SourcePosition::at_index(index)
                } else {
                    rustledger_booking::SourcePosition::new(line, rank)
                }
            })
            .collect();
        let result = rustledger_booking::process_pads_at(&plain, &positions, padding);
        let mut synth_by_pad: std::collections::HashMap<usize, Vec<Transaction>> =
            std::collections::HashMap::new();
        for (mut txn, origin) in result
            .padding_transactions
            .into_iter()
            .zip(result.padding_origins.into_iter())
        {
            if let Some(spanned_pad) = ordered.get(origin.pad)
                && let Directive::Pad(pad) = &spanned_pad.value
            {
                txn.meta = pad.meta.clone();
            }
            synth_by_pad.entry(origin.pad).or_default().push(txn);
        }
        let mut merged = Vec::with_capacity(ordered.len() + 8);
        for (index, spanned) in ordered.into_iter().enumerate() {
            let is_pad = matches!(spanned.value, Directive::Pad(_));
            let span = spanned.span;
            let file_id = spanned.file_id;
            merged.push(spanned);
            if is_pad && let Some(synths) = synth_by_pad.remove(&index) {
                for synth in synths {
                    merged.push(Spanned {
                        value: Directive::Transaction(synth),
                        span,
                        file_id,
                    });
                }
            }
        }
        ordered = merged;
    }
    ordered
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
    source_map: &SourceMap,
    ranks: &[usize],
    spanned: &Spanned<Directive>,
    include_postings: bool,
) -> Value {
    let (absolute_filename, line, _) = location(source_map, ranks, spanned);
    let filename = relative_source(root, &absolute_filename);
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
    result.insert("File".into(), Value::String(filename));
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
                let base = Path::new(&absolute_filename)
                    .parent()
                    .unwrap_or_else(|| Path::new(""));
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
    options: &Options,
    include_option: Option<&str>,
) -> Vec<(String, String)> {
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
        .map(|spanned| {
            canonical_entry(
                root,
                &loaded.ledger.source_map,
                &loaded.ranks,
                spanned,
                true,
            )
        })
        .collect();
    model.insert("entries".into(), Value::Array(entries));
    model.insert(
        "commodities".into(),
        strings_json(commodities(&loaded.ledger.options)),
    );
    let mut options = Map::new();
    for (key, value) in exported_options(root, entry, &loaded.ledger.options, include_option) {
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
