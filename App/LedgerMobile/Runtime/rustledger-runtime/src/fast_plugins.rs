//! `auto_accounts` and `implicit_prices` without converting the whole ledger.
//!
//! The loader hands a plugin every directive in the plugin's own format, and
//! rebuilds the ledger from its answer. On a large ledger that is over half of
//! a load, for two plugins that only add a few entries and read few of the
//! others. Here the loader's own implementation runs on just the entries that
//! can change its answer, and what it adds is merged into the stream.
//!
//! Anything that could make the result differ from the ordinary load
//! (another plugin, a config, an error, an account booking removed) gives up,
//! and the caller loads the ordinary way.

use std::collections::HashMap;

use rustledger_core::{Directive, NaiveDate, Spanned};
use rustledger_loader::{
    Ledger, LoadOptions, LoadResult, Options, Plugin, PluginPass, SourceMap, canonical_sort_key,
    plugins_in_run_order, run_plugins,
};

const AUTO_ACCOUNTS: &str = "beancount.plugins.auto_accounts";
const IMPLICIT_PRICES: &str = "beancount.plugins.implicit_prices";

/// The plugins taken out of a load by `FastPlugins::take`.
pub struct FastPlugins {
    auto_accounts: Option<(Plugin, HashMap<String, Option<NaiveDate>>)>,
    implicit_prices: Option<Plugin>,
}

impl FastPlugins {
    /// Takes the ledger's plugins over, and opens the accounts
    /// `auto_accounts` would. `None` leaves `raw` as it was.
    pub fn take(raw: &mut LoadResult, options: &LoadOptions) -> Option<Self> {
        let declared: Vec<Plugin> = plugins_in_run_order(&raw.plugins, &raw.source_map)
            .into_iter()
            .cloned()
            .collect();
        // In the other order `implicit_prices` does not see the accounts
        // `auto_accounts` opens.
        let names: Vec<&str> = declared.iter().map(|plugin| plugin.name.as_str()).collect();
        if !matches!(
            names[..],
            [AUTO_ACCOUNTS] | [IMPLICIT_PRICES] | [AUTO_ACCOUNTS, IMPLICIT_PRICES]
        ) || declared.iter().any(|plugin| plugin.config.is_some())
        {
            return None;
        }
        let mut fast = Self {
            auto_accounts: None,
            implicit_prices: None,
        };
        for plugin in declared {
            if plugin.name == IMPLICIT_PRICES {
                fast.implicit_prices = Some(plugin);
                continue;
            }
            // Documents found on disk may name accounts too.
            if !raw.options.documents.is_empty() {
                return None;
            }
            let uses = account_uses(raw.directives.iter());
            let mut earliest: HashMap<&str, NaiveDate> = HashMap::new();
            let first_uses = raw.directives.iter().filter(|spanned| {
                let date = spanned.value.date();
                let mut needed = matches!(spanned.value, Directive::Open(_));
                each_account(&spanned.value, |account| {
                    let known = earliest.entry(account).or_insert(NaiveDate::MAX);
                    if date < *known {
                        *known = date;
                        needed = true;
                    }
                });
                needed
            });
            let opened = additions(first_uses, &plugin, &raw.options, options, &raw.source_map)?;
            let uses = uses
                .into_iter()
                .map(|(account, date)| (account.to_string(), date))
                .collect();
            raw.directives.extend(opened);
            fast.auto_accounts = Some((plugin, uses));
        }
        raw.plugins.clear();
        Some(fast)
    }

    /// Adds the implicit prices to the booked ledger. False when the ordinary
    /// load might have given something else.
    pub fn finish(self, ledger: &mut Ledger, options: &LoadOptions) -> bool {
        if let Some((_, uses)) = &self.auto_accounts {
            // Booking drops a posting it fills in with zero, and with it
            // perhaps an account's first use.
            let booked = account_uses(ledger.directives.iter().filter(|spanned| {
                !matches!(spanned.value, Directive::Open(_))
                    || rustledger_core::is_source_file_id(spanned.file_id)
            }));
            if booked.len() != uses.len()
                || booked
                    .iter()
                    .any(|(account, date)| uses.get(*account) != Some(date))
            {
                return false;
            }
        }
        let Some(plugin) = &self.implicit_prices else {
            return true;
        };
        let priced = ledger
            .directives
            .iter()
            .filter(|spanned| match &spanned.value {
                Directive::Open(_) => true,
                Directive::Transaction(txn) => txn
                    .postings
                    .iter()
                    .any(|posting| posting.cost.is_some() || posting.price.is_some()),
                _ => false,
            });
        let Some(prices) = additions(priced, plugin, &ledger.options, options, &ledger.source_map)
        else {
            return false;
        };
        if !prices.is_empty() {
            ledger.directives.extend(prices);
            ledger.directives.sort_by_key(canonical_sort_key);
        }
        true
    }
}

/// What `plugin` adds to a ledger holding only `directives`.
fn additions<'a>(
    directives: impl Iterator<Item = &'a Spanned<Directive>>,
    plugin: &Plugin,
    file_options: &Options,
    options: &LoadOptions,
    source_map: &SourceMap,
) -> Option<Vec<Spanned<Directive>>> {
    let mut stream: Vec<Spanned<Directive>> = directives.cloned().collect();
    let given = stream.len();
    let mut errors = Vec::new();
    run_plugins(
        &mut stream,
        std::slice::from_ref(plugin),
        file_options,
        options,
        source_map,
        &mut errors,
        PluginPass::PostBooking,
    )
    .ok()?;
    (errors.is_empty() && stream.len() >= given).then(|| stream.split_off(given))
}

/// Every account the directives name, with the first date it is used on other
/// than by its `open`.
fn account_uses<'a>(
    directives: impl Iterator<Item = &'a Spanned<Directive>>,
) -> HashMap<&'a str, Option<NaiveDate>> {
    let mut uses: HashMap<&str, Option<NaiveDate>> = HashMap::new();
    for spanned in directives {
        if let Directive::Open(open) = &spanned.value {
            uses.entry(open.account.as_str()).or_default();
            continue;
        }
        let date = spanned.value.date();
        each_account(&spanned.value, |account| {
            let first = uses.entry(account).or_default();
            if first.is_none_or(|first| date < first) {
                *first = Some(date);
            }
        });
    }
    uses
}

/// The accounts `auto_accounts` counts as used by a directive.
fn each_account<'a>(directive: &'a Directive, mut visit: impl FnMut(&'a str)) {
    match directive {
        Directive::Transaction(txn) => {
            for posting in &txn.postings {
                visit(posting.value.account.as_str());
            }
        }
        Directive::Balance(balance) => visit(balance.account.as_str()),
        Directive::Note(note) => visit(note.account.as_str()),
        Directive::Document(document) => visit(document.account.as_str()),
        Directive::Close(close) => visit(close.account.as_str()),
        Directive::Pad(pad) => {
            visit(pad.account.as_str());
            visit(pad.source_account.as_str());
        }
        _ => {}
    }
}
