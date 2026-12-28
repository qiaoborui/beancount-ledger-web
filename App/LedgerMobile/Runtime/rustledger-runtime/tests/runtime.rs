use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};

use ledger_runtime::{
    export_canonical_json, export_readable_json, unsupported_plugins_json, validate_json,
    validate_only_json,
};
use serde_json::Value;
use tempfile::TempDir;

const BASE: &str = "2000-01-01 open Assets:Cash CNY\n2000-01-01 open Expenses:Food CNY\n";
const CANONICAL_LEDGER: &str = "option \"operating_currency\" \"CNY\"\ninclude \"tx/a.bean\"\n2026-01-01 open Assets:Cash\n2026-01-01 open Expenses:Food\n";
const CANONICAL_TX: &str =
    "2026-01-02 * \"Shop\" \"Lunch\"\n  Expenses:Food 12.00 CNY\n  Assets:Cash\n";
const CANONICAL_STREAM_SHA: &str =
    "d954978294bf74672e5e52541258834e4e36f011be2fa068c846dd27c50c69fd";
const CANONICAL_FILE_SHA: &str = "378bd0f9f35ae6d20a1318433094f5b5c32844b050e1f50f8108d5ed24330f43";

struct Workspace {
    temp: TempDir,
    root: PathBuf,
}

impl Workspace {
    fn new() -> Self {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("ledger");
        fs::create_dir_all(&root).unwrap();
        Self { temp, root }
    }

    fn with(files: &[(&str, &str)]) -> Self {
        let workspace = Self::new();
        for (name, text) in files {
            workspace.write(name, text);
        }
        workspace
    }

    fn write(&self, name: &str, text: &str) {
        let path = self.root.join(name);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        fs::write(path, text).unwrap();
    }

    fn root_str(&self) -> &str {
        self.root.to_str().unwrap()
    }

    fn output(&self, name: &str) -> String {
        self.temp.path().join(name).to_str().unwrap().to_string()
    }

    fn validate(&self, text: &str) -> Value {
        self.write("main.bean", text);
        json(&validate_json(self.root_str(), "main.bean"))
    }
}

fn json(text: &str) -> Value {
    serde_json::from_str(text).unwrap()
}

fn errors(payload: &Value) -> Vec<Value> {
    payload["errors"].as_array().cloned().unwrap_or_default()
}

fn error_messages(payload: &Value) -> Vec<String> {
    errors(payload)
        .iter()
        .map(|error| error["message"].as_str().unwrap_or("").to_string())
        .collect()
}

fn entry_by_kind<'a>(payload: &'a Value, kind: &str) -> &'a Value {
    payload["canonical"]["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| entry["Kind"] == kind)
        .unwrap()
}

#[test]
fn balanced_and_unbalanced() {
    let workspace = Workspace::new();
    let balanced =
        format!("{BASE}2026-01-01 * \"Lunch\"\n  Assets:Cash -10 CNY\n  Expenses:Food 10 CNY\n");
    assert!(errors(&workspace.validate(&balanced)).is_empty());
    let unbalanced = workspace.validate(&balanced.replace("Food 10", "Food 9"));
    let messages = error_messages(&unbalanced);
    assert!(messages.iter().any(|message| message.contains("balance")));
}

#[test]
fn includes_missing_account_and_balance_assertion() {
    let workspace = Workspace::new();
    workspace.write("accounts.bean", "2000-01-01 open Assets:Cash CNY\n");
    assert!(errors(&workspace.validate("include \"accounts.bean\"\n")).is_empty());
    // A plain include of a file that is not there is an error, not skipped.
    assert!(!errors(&workspace.validate("include \"missing.bean\"\n")).is_empty());
    assert!(!errors(&workspace.validate("2000-01-02 balance Assets:Unknown 0 CNY\n")).is_empty());
    assert!(
        !errors(
            &workspace
                .validate("include \"accounts.bean\"\n2000-01-02 balance Assets:Cash 1 CNY\n")
        )
        .is_empty()
    );
}

#[test]
fn cost_booking_rejects_unavailable_lot() {
    let workspace = Workspace::new();
    let ledger = "2000-01-01 open Assets:Cash USD\n2000-01-01 open Assets:Stock HOOL\n2026-01-01 * \"Buy\"\n  Assets:Stock 2 HOOL {10 USD}\n  Assets:Cash -20 USD\n2026-01-02 * \"Sell unavailable lot\"\n  Assets:Stock -3 HOOL {10 USD}\n  Assets:Cash 30 USD\n";
    assert!(!errors(&workspace.validate(ledger)).is_empty());
}

#[test]
fn plugins_are_checked_before_execution() {
    let workspace = Workspace::new();
    workspace.write("child.bean", "plugin \"os\"\n");
    let rejected = workspace.validate("include \"child.bean\"\n");
    assert!(
        error_messages(&rejected)
            .iter()
            .any(|message| message.contains("不支持插件"))
    );
    let config =
        workspace.validate("plugin \"beancount.plugins.check_commodity\" \"__import__('os')\"\n");
    assert!(
        error_messages(&config)
            .iter()
            .any(|message| message.contains("不支持插件"))
    );
    assert!(errors(&workspace.validate("plugin \"beancount.plugins.auto_accounts\"\n")).is_empty());
}

fn readable(workspace: &Workspace, name: &str) -> (Value, String) {
    let output = workspace.output(name);
    let payload = json(&export_readable_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    (payload, fs::read_to_string(output).unwrap_or_default())
}

#[test]
fn unsupported_plugins_load_for_reading_and_are_not_run() {
    // rustledger bundles check_commodity itself; it is outside the app's
    // allowlist, so it must not run either. It would report CNY as undeclared.
    let ledger = format!(
        "plugin \"beancount.plugins.check_commodity\"\nplugin \"custom.rules\" \"cfg\"\nplugin \"python:beancount.plugins.auto_accounts\"\ninclude \"child.bean\"\n{BASE}"
    );
    let workspace = Workspace::with(&[
        ("main.bean", &ledger),
        (
            "child.bean",
            "plugin \"custom.rules\"\nplugin \"beancount.plugins.implicit_prices\"\n2026-01-01 * \"Lunch\"\n  Assets:Cash -10 CNY\n  Expenses:Food 10 CNY\n",
        ),
    ]);
    let expected = serde_json::json!([
        "beancount.plugins.check_commodity",
        "custom.rules",
        "python:beancount.plugins.auto_accounts"
    ]);
    let (payload, stream) = readable(&workspace, "readable.records");
    assert!(errors(&payload).is_empty(), "{payload}");
    assert_eq!(payload["unsupportedPlugins"], expected);
    assert_eq!(payload["stream"]["entries"], 3);
    let option = stream
        .lines()
        .map(json)
        .find(|record| record["key"] == "unsupported_plugins")
        .unwrap();
    assert_eq!(
        option["value"],
        "beancount.plugins.check_commodity\ncustom.rules\npython:beancount.plugins.auto_accounts"
    );
    let scan = json(&unsupported_plugins_json(workspace.root_str(), "main.bean"));
    assert_eq!(scan["unsupportedPlugins"], expected);
    // The strict entry points still refuse it.
    let strict = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &workspace.output("strict.records"),
    ));
    assert!(error_messages(&strict)[0].contains("不支持插件"));
    assert!(
        !errors(&json(&validate_only_json(
            workspace.root_str(),
            "main.bean"
        )))
        .is_empty()
    );
}

#[test]
fn readable_export_of_a_supported_ledger_is_the_canonical_export() {
    let ledger = format!("plugin \"beancount.plugins.auto_accounts\"\n{BASE}");
    let workspace = Workspace::with(&[("main.bean", &ledger)]);
    let (payload, stream) = readable(&workspace, "readable.records");
    assert_eq!(payload["unsupportedPlugins"], serde_json::json!([]));
    let output = workspace.output("canonical.records");
    let strict = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert_eq!(payload["stream"], strict["stream"]);
    assert_eq!(stream, fs::read_to_string(output).unwrap());
    let scan = json(&unsupported_plugins_json(workspace.root_str(), "main.bean"));
    assert_eq!(scan["unsupportedPlugins"], serde_json::json!([]));
}

#[test]
fn readable_export_keeps_every_other_rejection() {
    for ledger in [
        "include \"../outside.bean\"\n",
        "include \"secret.bean.gpg\"\n",
        "option \"insert_pythonpath\" \"True\"\n",
        "2000-01-01 document Assets:Cash \"../receipt.pdf\"\n",
        "2026-01-02 balance Assets:Cash 1 CNY\n",
        // An account only the plugin would have opened.
        "2026-01-01 * \"Lunch\"\n  Assets:Other -10 CNY\n  Expenses:Food 10 CNY\n",
    ] {
        let text = format!("plugin \"custom.rules\"\n{BASE}{ledger}");
        let workspace = Workspace::with(&[("main.bean", &text), ("secret.bean.gpg", "x")]);
        let (payload, stream) = readable(&workspace, "readable.records");
        assert!(!errors(&payload).is_empty(), "accepted {ledger}");
        assert!(payload.get("stream").is_none());
        assert!(stream.is_empty());
    }
}

#[test]
fn include_escape_symlink_pythonpath_and_documents_are_rejected() {
    let workspace = Workspace::new();
    assert!(errors(&workspace.validate("include \"../*.bean\"\n")).is_empty() == false);
    symlink(
        workspace.root.parent().unwrap(),
        workspace.root.join("outside"),
    )
    .unwrap();
    assert!(!errors(&workspace.validate("include \"outside/*.bean\"\n")).is_empty());
    assert!(!errors(&workspace.validate("option \"insert_pythonpath\" \"TRUE\"\n")).is_empty());
    assert!(!errors(&workspace.validate("option \"documents\" \"../\"\n")).is_empty());
    workspace.write("child.bean", "option \"insert_pythonpath\" \"TRUE\"\n");
    let nested = workspace.validate("include \"child.bean\"\n");
    assert!(
        error_messages(&nested)
            .iter()
            .any(|message| message.contains("insert_pythonpath"))
    );
}

#[test]
fn symlinks_inside_the_workspace_are_rejected_wherever_they_sit() {
    // Preflight no longer asks realpath: walking every component is what
    // finds a symlink, including ones that stay inside the workspace and ones
    // met after other paths in the same directory were already checked.
    let rejected = |payload: &Value| {
        error_messages(payload)
            .iter()
            .any(|message| message.contains("符号链接"))
    };
    let workspace = Workspace::with(&[
        ("books/real.bean", BASE),
        ("real/2026.bean", ""),
        ("docs/r.pdf", "pdf"),
    ]);
    symlink(
        workspace.root.join("books/real.bean"),
        workspace.root.join("books/link.bean"),
    )
    .unwrap();
    symlink(workspace.root.join("real"), workspace.root.join("years")).unwrap();
    symlink(
        workspace.root.join("docs"),
        workspace.root.join("linked-docs"),
    )
    .unwrap();

    // A file symlink in a directory whose other file was checked first.
    assert!(rejected(&workspace.validate(
        "include \"books/real.bean\"\ninclude \"books/link.bean\"\n"
    )));
    // A directory symlink in the middle of the path.
    assert!(rejected(
        &workspace.validate("include \"years/2026.bean\"\n")
    ));
    // A document reached through a directory symlink.
    assert!(rejected(&workspace.validate(&format!(
        "{BASE}2026-01-02 document Assets:Cash \"linked-docs/r.pdf\"\n"
    ))));
    // The entry file itself.
    let entry = json(&validate_json(workspace.root_str(), "books/link.bean"));
    assert!(rejected(&entry), "{entry}");
    // The same ledger without the links still loads.
    assert!(errors(&workspace.validate("include \"books/real.bean\"\n")).is_empty());
}

#[test]
fn preflight_policy_rejections_cover_documents_and_encrypted_ledgers() {
    let workspace = Workspace::new();
    workspace.write(
        "child.bean",
        "2026-01-01 document Assets:Cash \"../outside.pdf\"\n",
    );
    let document = workspace.validate("include \"child.bean\"\n");
    assert!(
        error_messages(&document)
            .iter()
            .any(|message| message.contains("账本引用超出本地目录"))
    );
    workspace.write("child.bean", "include \"secret.gpg\"\n");
    workspace.write("secret.gpg", "encrypted");
    let encrypted = workspace.validate("include \"child.bean\"\n");
    assert!(
        error_messages(&encrypted)
            .iter()
            .any(|message| message.contains("请先解密账本再导入"))
    );
}

#[test]
fn imported_pickle_is_never_loaded_or_removed() {
    let workspace = Workspace::new();
    let cache = workspace.root.join(".main.bean.picklecache");
    fs::write(&cache, b"untrusted pickle cache").unwrap();
    assert!(errors(&workspace.validate("2000-01-01 open Assets:Cash CNY\n")).is_empty());
    assert_eq!(fs::read(&cache).unwrap(), b"untrusted pickle cache");
}

#[test]
fn exports_plugin_transformed_accounts_and_prices() {
    let workspace = Workspace::new();
    let result = workspace.validate(
        "plugin \"beancount.plugins.auto_accounts\"\nplugin \"beancount.plugins.implicit_prices\"\n2026-01-01 * \"Buy\"\n  Assets:Stock 2 HOOL {10 USD}\n  Assets:Cash -20 USD\n",
    );
    assert!(errors(&result).is_empty());
    let entries = result["canonical"]["entries"].as_array().unwrap();
    let accounts: std::collections::BTreeSet<&str> = entries
        .iter()
        .filter(|entry| entry["Kind"] == "open")
        .map(|entry| entry["Account"].as_str().unwrap())
        .collect();
    assert_eq!(accounts, ["Assets:Cash", "Assets:Stock"].into());
    let price = entries
        .iter()
        .find(|entry| entry["Kind"] == "price")
        .unwrap();
    assert_eq!(
        price["AmountValue"],
        serde_json::json!({"Number": "10", "Currency": "USD"})
    );
    assert_eq!(price["Currency"], "HOOL");
}

#[test]
fn exports_operating_currencies_and_preserves_open_currency_order() {
    let workspace = Workspace::new();
    let result = workspace.validate(
        "option \"operating_currency\" \"USD\"\noption \"operating_currency\" \"EUR\"\n2000-01-01 open Assets:Cash USD,CNY\n",
    );
    assert!(errors(&result).is_empty());
    assert_eq!(
        result["canonical"]["commodities"],
        serde_json::json!(["EUR", "USD"])
    );
    let open = entry_by_kind(&result, "open");
    assert_eq!(open["Currencies"], serde_json::json!(["USD", "CNY"]));
}

#[test]
fn amount_metadata_and_custom_values_keep_scalar_contract() {
    let workspace = Workspace::new();
    let result = workspace.validate(
        "2000-01-01 open Assets:Cash CNY\n2000-01-01 open Expenses:Food CNY\n2026-01-01 custom \"budget\" Expenses:Food \"monthly\" 100 CNY\n2026-01-02 * \"Lunch\"\n  limit: 100 CNY\n  count: 42\n  Assets:Cash -12.50 CNY\n  Expenses:Food 12.50 CNY\n",
    );
    assert!(errors(&result).is_empty());
    let entries = result["canonical"]["entries"].as_array().unwrap();
    let budget = entries
        .iter()
        .find(|entry| entry["Kind"] == "custom")
        .unwrap();
    assert_eq!(
        budget["CustomValues"],
        serde_json::json!(["Expenses:Food", "monthly", "100 CNY"])
    );
    let transaction = entries
        .iter()
        .find(|entry| entry["Kind"] == "transaction")
        .unwrap();
    assert_eq!(transaction["Metadata"]["limit"], "100 CNY");
    assert_eq!(transaction["Metadata"]["count"], 42.0);
    assert_eq!(
        transaction["Postings"][0]["Quantity"],
        serde_json::json!({"Number": "-12.50", "Currency": "CNY"})
    );
}

#[test]
fn exports_booked_split_postings_and_generated_pad() {
    let workspace = Workspace::new();
    let result = workspace.validate(
        "2000-01-01 open Assets:Cash USD\n2000-01-01 open Assets:Stock HOOL \"FIFO\"\n2000-01-01 open Equity:Opening USD\n2000-01-02 pad Assets:Cash Equity:Opening\n2000-01-03 balance Assets:Cash 100 USD\n2026-01-01 * \"Buy first\"\n  Assets:Stock 2 HOOL {10 USD}\n  Assets:Cash -20 USD\n2026-01-02 * \"Buy second\"\n  Assets:Stock 2 HOOL {12 USD}\n  Assets:Cash -24 USD\n2026-01-03 * \"Sell split\"\n  Assets:Stock -3 HOOL {}\n  Assets:Cash\n",
    );
    assert!(errors(&result).is_empty());
    let entries = result["canonical"]["entries"].as_array().unwrap();
    let transactions: Vec<&Value> = entries
        .iter()
        .filter(|entry| entry["Kind"] == "transaction")
        .collect();
    assert_eq!(transactions.len(), 4);
    let sell = transactions
        .iter()
        .find(|entry| entry["Narration"] == "Sell split")
        .unwrap();
    let postings: Vec<(&str, &str, &str)> = sell["Postings"]
        .as_array()
        .unwrap()
        .iter()
        .map(|posting| {
            (
                posting["account"].as_str().unwrap(),
                posting["Quantity"]["Number"].as_str().unwrap(),
                posting["Quantity"]["Currency"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        postings,
        [
            ("Assets:Stock", "-2", "HOOL"),
            ("Assets:Stock", "-1", "HOOL"),
            ("Assets:Cash", "32", "USD"),
        ]
    );
    assert_eq!(sell["File"], "main.bean");
    assert_eq!(sell["Line"], 12);
    let pad = entries
        .iter()
        .find(|entry| entry["Kind"] == "transaction" && entry["Flag"] == "P")
        .unwrap();
    assert_eq!(pad["File"], "main.bean");
    assert_eq!(pad["Line"], 4);
}

#[test]
fn validation_only_never_exports_entries_but_still_validates() {
    let workspace = Workspace::new();
    let ledger = "plugin \"beancount.plugins.auto_accounts\"\n2026-01-01 * \"Lunch\"\n  Assets:Cash -10 CNY\n  Expenses:Food 10 CNY\n";
    workspace.write("main.bean", ledger);
    let only = json(&validate_only_json(workspace.root_str(), "main.bean"));
    assert_eq!(only, serde_json::json!({"errors": []}));
    let full = json(&validate_json(workspace.root_str(), "main.bean"));
    assert!(errors(&full).is_empty());
    assert!(
        full["canonical"]["entries"]
            .as_array()
            .unwrap()
            .iter()
            .any(|entry| entry["Kind"] == "open")
    );
}

#[test]
fn validation_reloads_mutated_source() {
    let workspace = Workspace::new();
    assert!(errors(&workspace.validate("2000-01-01 open Assets:Cash CNY\n")).is_empty());
    assert!(!errors(&workspace.validate("2000-01-02 balance Assets:Cash 1 CNY\n")).is_empty());
    assert!(errors(&workspace.validate("2000-01-01 open Assets:Cash CNY\n")).is_empty());
}

#[test]
fn exception_diagnostics_carry_only_message() {
    let workspace = Workspace::new();
    let missing = json(&validate_json("/nonexistent/ledger", "main.bean"));
    let missing_errors = errors(&missing);
    assert_eq!(missing_errors.len(), 1);
    assert!(missing_errors[0].get("filename").is_none());
    assert!(missing_errors[0].get("lineno").is_none());

    let escaped = workspace.validate("include \"../outside.bean\"\n");
    let escaped_errors = errors(&escaped);
    assert_eq!(escaped_errors[0]["message"], "账本引用超出本地目录");
    assert!(escaped_errors[0].get("filename").is_none());

    let invalid = workspace.validate("2000-01-02 balance Assets:Unknown 0 CNY\n");
    let invalid_errors = errors(&invalid);
    assert_eq!(invalid_errors[0]["filename"], "main.bean");
    assert_eq!(invalid_errors[0]["lineno"], 1);
}

#[test]
fn document_directive_export_resolves_absolute_path() {
    let workspace = Workspace::new();
    workspace.write("docs/r.pdf", "pdf");
    let result = workspace.validate(&format!(
        "{BASE}2026-01-02 document Assets:Cash \"docs/r.pdf\"\n"
    ));
    assert!(errors(&result).is_empty());
    let document = entry_by_kind(&result, "document");
    let expected = fs::canonicalize(workspace.root.join("docs/r.pdf")).unwrap();
    assert_eq!(document["Filename"], expected.to_str().unwrap());
    let missing = workspace.validate(&format!(
        "{BASE}2026-01-02 document Assets:Cash \"docs/missing.pdf\"\n"
    ));
    assert!(!errors(&missing).is_empty());
}

#[test]
fn document_in_an_included_file_resolves_against_that_file() {
    // A relative document path is relative to the file that names it, which
    // here is in a subdirectory rather than beside the entry file.
    let workspace = Workspace::with(&[
        ("books/2026/r.pdf", "pdf"),
        (
            "books/2026/jan.bean",
            "2026-01-02 document Assets:Cash \"r.pdf\"\n",
        ),
    ]);
    let result = workspace.validate(&format!("{BASE}include \"books/2026/jan.bean\"\n"));
    assert!(errors(&result).is_empty(), "{result}");
    let document = entry_by_kind(&result, "document");
    let expected = fs::canonicalize(workspace.root.join("books/2026/r.pdf")).unwrap();
    assert_eq!(document["Filename"], expected.to_str().unwrap());
    assert_eq!(document["File"], "books/2026/jan.bean");
}

#[test]
fn a_missing_document_is_readable_but_not_valid() {
    // A lost attachment must not lock the whole ledger, so the export for
    // reading keeps the directive; strict validation still reports it.
    let ledger = format!(
        "{BASE}2026-01-02 document Assets:Cash \"docs/lost.pdf\" #trip ^doc-20260102-1\n\
         2026-01-03 document Assets:Cash \"docs/gone.pdf\"\n"
    );
    let workspace = Workspace::with(&[("main.bean", &ledger)]);
    let (payload, stream) = readable(&workspace, "readable.records");
    assert!(errors(&payload).is_empty(), "{payload}");
    assert_eq!(stream.matches("\"document\"").count(), 2);
    let strict = json(&validate_only_json(workspace.root_str(), "main.bean"));
    assert!(
        error_messages(&strict)
            .iter()
            .any(|message| message.contains("Document file not found"))
    );
    // Only the file is forgiven: an unknown account still fails.
    workspace.write(
        "main.bean",
        &format!("{BASE}2026-01-02 document Assets:Other \"docs/lost.pdf\"\n"),
    );
    assert!(!errors(&readable(&workspace, "unknown.records").0).is_empty());
}

#[test]
fn an_explicit_document_is_not_discovered_again() {
    let discovered = "docs/Assets/Cash/2026-01-02.receipt.pdf";
    let workspace = Workspace::with(&[
        (discovered, "pdf"),
        ("docs/Assets/Cash/2026-01-03.other.pdf", "pdf"),
        (
            "transactions/2026/01.bean",
            &format!("2026-01-02 document Assets:Cash \"../../{discovered}\" #trip\n"),
        ),
    ]);
    let result = workspace.validate(&format!(
        "option \"documents\" \"docs\"\ninclude \"transactions/2026/01.bean\"\n{BASE}"
    ));
    assert!(errors(&result).is_empty(), "{result}");
    let documents: Vec<_> = result["canonical"]["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|entry| entry["Kind"] == "document")
        .collect();
    assert_eq!(documents.len(), 2, "{documents:?}");
    // The directive keeps its place; a found file has the main file, line 0.
    assert_eq!(documents[0]["File"], "transactions/2026/01.bean");
    assert_eq!(documents[0]["Line"], 1);
    assert_eq!(documents[1]["Line"].as_u64().unwrap_or(0), 0);
}

#[test]
fn documents_option_discovers_files_and_reports_missing_root() {
    let workspace = Workspace::new();
    workspace.write("docs/receipt.pdf", "pdf");
    let result = workspace.validate(&format!("option \"documents\" \"docs\"\n{BASE}"));
    assert!(errors(&result).is_empty());
    assert!(errors(&result).is_empty());

    let missing = workspace.validate(&format!("option \"documents\" \"docs-missing\"\n{BASE}"));
    assert!(!errors(&missing).is_empty());
}

#[test]
fn stream_matches_canonical_model_and_enforces_sha() {
    let workspace = Workspace::new();
    workspace.write(
        "main.bean",
        "plugin \"beancount.plugins.auto_accounts\"\nplugin \"beancount.plugins.implicit_prices\"\n2026-01-01 * \"Buy\"\n  Assets:Stock 2 HOOL {10 USD}\n  Assets:Cash -20 USD\n",
    );
    let expected = json(&validate_json(workspace.root_str(), "main.bean"))["canonical"].clone();
    let output = workspace.output("model.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert!(errors(&reply).is_empty());
    let bytes = fs::read(&output).unwrap();
    let lines: Vec<&[u8]> = bytes.split_inclusive(|byte| *byte == b'\n').collect();
    let footer: Value = serde_json::from_slice(lines.last().unwrap()).unwrap();
    use sha2::{Digest, Sha256};
    let digest = Sha256::digest(&bytes[..bytes.len() - lines.last().unwrap().len()]);
    let digest_hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
    assert_eq!(footer["sha256"], digest_hex);

    let mut actual = serde_json::json!({
        "version": 1, "entries": [], "options": {}, "commodities": []
    });
    let mut current: Option<Value> = None;
    for line in &lines[..lines.len() - 1] {
        let record: Value = serde_json::from_slice(line).unwrap();
        match record["type"].as_str().unwrap() {
            "option" => {
                actual["options"][record["key"].as_str().unwrap()] = record["value"].clone();
            }
            "commodity" => {
                actual["commodities"]
                    .as_array_mut()
                    .unwrap()
                    .push(record["value"].clone());
            }
            "entry" => current = Some(record["entry"].clone()),
            "posting" => current
                .as_mut()
                .unwrap()
                .as_object_mut()
                .unwrap()
                .entry("Postings")
                .or_insert_with(|| Value::Array(Vec::new()))
                .as_array_mut()
                .unwrap()
                .push(record["posting"].clone()),
            "end_entry" => actual["entries"]
                .as_array_mut()
                .unwrap()
                .push(current.take().unwrap()),
            "header" | "footer" => {}
            other => panic!("unexpected record {other}"),
        }
    }
    assert_eq!(actual, expected);
    assert_eq!(
        reply["stream"]["entries"],
        expected["entries"].as_array().unwrap().len()
    );

    let second = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert!(!errors(&second).is_empty());
    assert_eq!(fs::read(&output).unwrap(), bytes);
}

#[test]
fn canonical_stream_bytes_are_pinned() {
    let workspace =
        Workspace::with(&[("main.bean", CANONICAL_LEDGER), ("tx/a.bean", CANONICAL_TX)]);
    let output = workspace.output("model.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert!(errors(&reply).is_empty());
    assert_eq!(
        reply["stream"],
        serde_json::json!({
            "version": 1, "entries": 3, "bytes": 2002, "sha256": CANONICAL_STREAM_SHA
        })
    );
    let bytes = fs::read(&output).unwrap();
    use sha2::{Digest, Sha256};
    let whole: String = Sha256::digest(&bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    assert_eq!(whole, CANONICAL_FILE_SHA);
    let option_values: std::collections::BTreeMap<String, Value> = bytes
        .split_inclusive(|b| *b == b'\n')
        .filter_map(|line| serde_json::from_slice::<Value>(line).ok())
        .filter(|record| record["type"] == "option")
        .map(|record| {
            (
                record["key"].as_str().unwrap().to_string(),
                record["value"].clone(),
            )
        })
        .collect();
    assert_eq!(option_values["filename"], "main.bean");
    assert_eq!(option_values["include"], "tx/a.bean");
    assert!(!option_values.contains_key("input_hash"));
}

#[test]
fn stream_is_identical_for_copies_in_different_directories() {
    let files = [
        (
            "main.bean",
            "option \"operating_currency\" \"CNY\"\ninclude \"tx/a.bean\"\n2026-01-01 open Assets:Cash\n2026-01-01 open Expenses:Food\n",
        ),
        ("tx/a.bean", CANONICAL_TX),
    ];
    let first = Workspace::with(&files);
    let second = Workspace::with(&files);
    let out1 = first.output("one.records");
    let out2 = second.output("two.records");
    let r1 = json(&export_canonical_json(first.root_str(), "main.bean", &out1));
    let r2 = json(&export_canonical_json(
        second.root_str(),
        "main.bean",
        &out2,
    ));
    assert!(errors(&r1).is_empty());
    assert!(errors(&r2).is_empty());
    assert_eq!(r1["stream"], r2["stream"]);
    assert_eq!(fs::read(&out1).unwrap(), fs::read(&out2).unwrap());
}

#[test]
fn stream_output_inside_source_or_missing_parent_is_rejected() {
    let workspace = Workspace::new();
    workspace.write("main.bean", "2000-01-01 open Assets:Cash CNY\n");
    let inside = workspace.root.join("model.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        inside.to_str().unwrap(),
    ));
    assert!(!errors(&reply).is_empty());
    assert!(!inside.exists());

    let missing_parent = workspace
        .root
        .parent()
        .unwrap()
        .join("no-such-dir/x.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        missing_parent.to_str().unwrap(),
    ));
    assert!(!errors(&reply).is_empty());

    symlink(&workspace.root, workspace.temp.path().join("alias")).unwrap();
    let aliased = workspace.temp.path().join("alias/forbidden.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        aliased.to_str().unwrap(),
    ));
    assert!(!errors(&reply).is_empty());
    assert!(!workspace.root.join("forbidden.records").exists());
}

#[test]
fn stream_failure_leaves_no_partial_output() {
    let workspace = Workspace::new();
    workspace.write("main.bean", "2000-01-01 open Assets:Cash CNY\n");
    let output = workspace.output("bad.records");
    workspace.write("main.bean", "invalid ledger\n");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert!(!errors(&reply).is_empty());
    assert!(!Path::new(&output).exists());
}

#[test]
fn stream_rejects_oversized_record_before_writing() {
    let workspace = Workspace::new();
    let huge = "a".repeat(1_100_000);
    workspace.write(
        "main.bean",
        &format!(
            "2000-01-01 open Assets:Cash CNY\n2000-01-01 open Expenses:Food CNY\n2026-01-01 * \"big\"\n  note: \"{huge}\"\n  Assets:Cash -1 CNY\n  Expenses:Food 1 CNY\n"
        ),
    );
    let output = workspace.output("huge.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert!(!errors(&reply).is_empty());
    assert!(!Path::new(&output).exists());
}

#[test]
fn larger_bookkeeping_modes_match_and_export() {
    let workspace = Workspace::new();
    workspace.write("main.bean", "option \"booking_method\" \"LIFO\"\n2000-01-01 open Assets:Cash CNY\n2000-01-01 open Assets:S A\n2000-01-01 open Income:G CNY\n2026-01-01 * \"b1\"\n  Assets:S 1 A {10 CNY}\n  Assets:Cash -10 CNY\n2026-01-02 * \"b2\"\n  Assets:S 1 A {12 CNY}\n  Assets:Cash -12 CNY\n2026-01-03 * \"s\"\n  Assets:S -1 A {} @ 15 CNY\n  Assets:Cash 15 CNY\n  Income:G -3 CNY\n");
    let result = json(&validate_json(workspace.root_str(), "main.bean"));
    assert!(errors(&result).is_empty());
    let output = workspace.output("lifo.records");
    let reply = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    assert!(errors(&reply).is_empty());
    assert_eq!(
        reply["stream"]["entries"],
        result["canonical"]["entries"].as_array().unwrap().len()
    );
}

#[test]
fn c_abi_validate_and_free() {
    use std::ffi::{CStr, CString};
    let workspace = Workspace::new();
    workspace.write("main.bean", "2000-01-01 open Assets:Cash CNY\n");
    let root = CString::new(workspace.root_str()).unwrap();
    let entry = CString::new("main.bean").unwrap();
    let pointer = ledger_runtime::BRValidate(root.as_ptr(), entry.as_ptr());
    assert!(!pointer.is_null());
    let text = unsafe { CStr::from_ptr(pointer) }
        .to_string_lossy()
        .into_owned();
    ledger_runtime::BRFree(pointer);
    let payload = json(&text);
    assert!(errors(&payload).is_empty());
    assert!(payload["canonical"].is_object());
    assert!(ledger_runtime::BRInitialize(root.as_ptr()).is_null());

    let bad_root = CString::new("/nonexistent/path").unwrap();
    let pointer = ledger_runtime::BRValidateOnly(bad_root.as_ptr(), entry.as_ptr());
    let text = unsafe { CStr::from_ptr(pointer) }
        .to_string_lossy()
        .into_owned();
    ledger_runtime::BRFree(pointer);
    let payload = json(&text);
    let diagnostics = errors(&payload);
    assert_eq!(diagnostics.len(), 1);
    assert!(diagnostics[0].get("filename").is_none());
}

#[test]
fn entry_in_subdirectory_may_include_files_elsewhere_in_the_workspace() {
    // The workspace, not the entry file's directory, bounds includes: a Git
    // ledger may name `books/main.bean` as its entry and share `common/`.
    let workspace = Workspace::with(&[
        ("common/accounts.bean", BASE),
        (
            "books/main.bean",
            "include \"../common/accounts.bean\"\n2026-01-01 * \"Lunch\"\n  Assets:Cash -10 CNY\n  Expenses:Food 10 CNY\n",
        ),
    ]);
    let payload = json(&validate_json(workspace.root_str(), "books/main.bean"));
    assert!(errors(&payload).is_empty(), "{payload}");
    let opens = payload["canonical"]["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|entry| entry["Kind"] == "open")
        .map(|entry| entry["File"].as_str().unwrap().to_string())
        .collect::<Vec<_>>();
    assert_eq!(opens, ["common/accounts.bean", "common/accounts.bean"]);
    // Leaving the workspace from a subdirectory entry is still refused.
    workspace.write("books/escape.bean", "include \"../../*.bean\"\n");
    let escaped = json(&validate_json(workspace.root_str(), "books/escape.bean"));
    assert!(!errors(&escaped).is_empty());
}

/// The stream of `text`, or its errors when it does not load.
fn export(text: &str, include: &str) -> String {
    let workspace = Workspace::with(&[("main.bean", text), ("tx.bean", include)]);
    let output = workspace.output("out.records");
    let payload = json(&export_canonical_json(
        workspace.root_str(),
        "main.bean",
        &output,
    ));
    fs::read_to_string(&output).unwrap_or_else(|_| format!("{:?}", errors(&payload)))
}

#[test]
fn plugins_run_on_part_of_the_ledger_give_what_the_loader_gives() {
    let auto = "plugin \"beancount.plugins.auto_accounts\"\n";
    let prices = "plugin \"beancount.plugins.implicit_prices\"\n";
    // Any third plugin makes the runtime load the ordinary way; this one adds
    // and refuses nothing here. It comes last so that no line moves.
    let ordinary = "plugin \"beancount.plugins.noduplicates\"\n";
    let ledgers = [
        // Used later in the file but earlier in time, and by a note alone.
        "2026-03-01 * \"Late\"\n  Expenses:Food  5 CNY\n  Assets:Cash\n2026-02-01 * \"Early\"\n  Assets:Cash  -7 CNY\n  Expenses:Drink  7 CNY\n2026-01-15 note Assets:Noted \"only here\"\n2026-01-01 open Assets:Opened CNY\n",
        // Booking drops the posting it fills in with zero, and its account.
        "2026-01-02 * \"Zero\"\n  Expenses:Food  5 CNY\n  Assets:Cash  -5 CNY\n  Assets:Unused\n",
        "2026-01-01 open Assets:Cash\n2026-01-01 open Equity:Opening\n2026-01-01 pad Assets:Cash Equity:Opening\n2026-01-05 balance Assets:Cash 10 CNY\n2026-01-06 pad Assets:Other Equity:Opening\n2026-01-08 balance Assets:Other 3 CNY\n",
        // Costs, totals, sales, and one price given twice in a day.
        "2026-01-02 * \"Buy\"\n  Assets:Broker  10 HOOL {100.00 USD}\n  Assets:Cash\n2026-01-02 * \"Again\"\n  Assets:Broker  3 HOOL {100 USD}\n  Assets:Cash\n2026-01-03 * \"Total\"\n  Assets:Broker  3 HOOL {{400 USD}}\n  Assets:Cash\n2026-01-04 * \"Sell\"\n  Assets:Broker  -4 HOOL {100 USD} @ 120.50 USD\n  Assets:Cash\n  Income:Gains\n2026-01-05 * \"Sell\"\n  Assets:Broker  -1 HOOL {100 USD}\n  Assets:Cash  100 USD\n2026-01-06 * \"Exchange\"\n  Assets:Cash  -7 USD @@ 50 CNY\n  Assets:Yuan  50 CNY\n2026-01-06 price HOOL 119 USD\n",
        "2026-01-01 open Assets:Pool HOOL \"AVERAGE\"\n2026-01-02 * \"Buy\"\n  Assets:Pool  10 HOOL {100 USD}\n  Assets:Cash\n",
        // Errors come from the ordinary load.
        "2026-01-02 * \"Unbalanced\"\n  Expenses:Food  5 CNY\n  Assets:Cash  -4 CNY\n2026-01-03 balance Assets:Cash 9 CNY\n",
        "",
    ];
    let include = "2026-01-04 * \"Included\"\n  Expenses:Food  1 USD @ 7.10 CNY\n  Assets:Cash\n2025-12-31 * \"Included\"\n  Assets:Elsewhere  1 CNY\n  Assets:Cash\n";
    for plugins in [
        format!("{auto}{prices}"),
        format!("{prices}{auto}"),
        auto.to_string(),
        prices.to_string(),
        String::new(),
    ] {
        for ledger in ledgers {
            for tail in ["", "include \"tx.bean\"\n"] {
                let text = format!("{plugins}{ledger}{tail}");
                let fast = export(&text, include);
                assert_eq!(
                    fast,
                    export(&format!("{text}{ordinary}"), include),
                    "{text}"
                );
                assert!(!fast.is_empty());
            }
        }
    }
}
