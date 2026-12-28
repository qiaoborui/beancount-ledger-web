use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;

pub mod canonical;
mod fast_plugins;
pub mod preflight;
pub mod stream;

use preflight::PluginPolicy;

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct Diagnostic {
    pub message: String,
    /// Loader diagnostics always carry a location (possibly empty filename and
    /// line 0); request-level failures carry only `message`, as Python's
    /// exception payload does.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub filename: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub lineno: Option<u64>,
}

impl Diagnostic {
    pub fn message(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            filename: None,
            lineno: None,
        }
    }

    pub fn at(message: impl Into<String>, filename: String, lineno: u64) -> Self {
        Self {
            message: message.into(),
            filename: Some(filename),
            lineno: Some(lineno),
        }
    }
}

enum Export {
    ValidateOnly,
    Canonical,
    Stream(String),
}

pub fn validate_json(workspace: &str, entry_file: &str) -> String {
    run(workspace, entry_file, Export::Canonical)
}

pub fn validate_only_json(workspace: &str, entry_file: &str) -> String {
    run(workspace, entry_file, Export::ValidateOnly)
}

pub fn export_canonical_json(workspace: &str, entry_file: &str, output: &str) -> String {
    run(workspace, entry_file, Export::Stream(output.to_owned()))
}

/// Like `export_canonical_json`, but a plugin outside the allowlist is left
/// out and named in `unsupportedPlugins` instead of refusing the ledger, and a
/// `document` whose file is missing keeps its entry: a lost attachment must
/// not lock the books. Every other check is the same. The result is for reading only.
pub fn export_readable_json(workspace: &str, entry_file: &str, output: &str) -> String {
    let mut unsupported = Vec::new();
    let result = validate_impl(
        workspace,
        entry_file,
        Export::Stream(output.to_owned()),
        PluginPolicy::ReadOnly,
        &mut unsupported,
    );
    // Named on failure too: a plugin that did not run is often why a ledger
    // that Beancount accepts does not validate here.
    let mut payload = match result {
        Ok(payload) => payload,
        Err(diagnostic) => serde_json::json!({ "errors": [diagnostic] }),
    };
    payload["unsupportedPlugins"] = serde_json::json!(unsupported);
    payload.to_string()
}

/// Names the declared plugins outside the allowlist without loading the
/// ledger. `errors` is set when the files cannot be scanned.
pub fn unsupported_plugins_json(workspace: &str, entry_file: &str) -> String {
    let scan = || -> Result<Vec<String>, Diagnostic> {
        let (root, entry) = resolve(workspace, entry_file)?;
        Ok(preflight::preflight(&root, &entry, PluginPolicy::ReadOnly)?.unsupported_plugins)
    };
    match scan() {
        Ok(names) => serde_json::json!({ "errors": [], "unsupportedPlugins": names }).to_string(),
        Err(diagnostic) => {
            serde_json::json!({ "errors": [diagnostic], "unsupportedPlugins": [] }).to_string()
        }
    }
}

fn run(workspace: &str, entry_file: &str, export: Export) -> String {
    let mut unsupported = Vec::new();
    match validate_impl(
        workspace,
        entry_file,
        export,
        PluginPolicy::Strict,
        &mut unsupported,
    ) {
        Ok(payload) => payload.to_string(),
        Err(diagnostic) => serde_json::json!({ "errors": [diagnostic] }).to_string(),
    }
}

fn resolve(workspace: &str, entry_file: &str) -> Result<(PathBuf, PathBuf), Diagnostic> {
    let root = preflight::resolve_root(workspace)?;
    if entry_file.starts_with('/') {
        return Err(Diagnostic::message("账本入口路径无效"));
    }
    let entry = preflight::confined(&root, &root.join(entry_file))?;
    Ok((root, entry))
}

fn validate_impl(
    workspace: &str,
    entry_file: &str,
    export: Export,
    policy: PluginPolicy,
    unsupported: &mut Vec<String>,
) -> Result<serde_json::Value, Diagnostic> {
    let (root, entry) = resolve(workspace, entry_file)?;
    let checked = preflight::preflight(&root, &entry, policy)?;
    unsupported.clone_from(&checked.unsupported_plugins);
    let include_option = canonical::include_option(&root, &checked.files);
    let loaded = canonical::load_ledger(
        &root,
        &entry,
        checked.verified,
        checked.unsupported_plugins,
        policy == PluginPolicy::ReadOnly,
    )?;
    if !loaded.errors.is_empty() {
        return Ok(serde_json::json!({ "errors": loaded.errors }));
    }
    let mut payload = serde_json::Map::new();
    payload.insert("errors".into(), serde_json::Value::Array(Vec::new()));
    match export {
        Export::ValidateOnly => {}
        Export::Canonical => {
            let model =
                canonical::canonical_model(&root, &entry, &loaded, include_option.as_deref());
            payload.insert("canonical".into(), model);
        }
        Export::Stream(output) => {
            let descriptor =
                stream::write_stream(&root, &entry, &loaded, include_option.as_deref(), &output)?;
            let mut value = serde_json::to_value(&descriptor)
                .map_err(|e| Diagnostic::message(e.to_string()))?;
            if stream::timings_enabled()
                && let Some(object) = value.as_object_mut()
            {
                let timings = stream::Timings {
                    parse: round3(loaded.timings.parse_ms),
                    booking: round3(loaded.timings.booking_ms),
                    plugins: round3(loaded.timings.plugins_ms),
                    validate: round3(loaded.timings.validate_ms),
                };
                object.insert("timings".into(), serde_json::json!(timings));
            }
            payload.insert("stream".into(), value);
        }
    }
    Ok(serde_json::Value::Object(payload))
}

fn round3(value: f64) -> f64 {
    (value * 1000.0).round() / 1000.0
}

#[unsafe(no_mangle)]
pub extern "C" fn BRInitialize(bundle_path: *const c_char) -> *mut c_char {
    let _ = unsafe { CStr::from_ptr(bundle_path) };
    std::ptr::null_mut()
}

fn guarded(body: impl FnOnce() -> String) -> *mut c_char {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(body)) {
        Ok(value) => owned(value),
        Err(_) => owned(
            serde_json::json!({"errors": [{"message": "embedded Beancount runtime panicked"}]})
                .to_string(),
        ),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn BRValidate(
    workspace_path: *const c_char,
    entry_file: *const c_char,
) -> *mut c_char {
    let workspace = unsafe { CStr::from_ptr(workspace_path) }.to_string_lossy();
    let entry = unsafe { CStr::from_ptr(entry_file) }.to_string_lossy();
    guarded(|| validate_json(&workspace, &entry))
}

#[unsafe(no_mangle)]
pub extern "C" fn BRValidateOnly(
    workspace_path: *const c_char,
    entry_file: *const c_char,
) -> *mut c_char {
    let workspace = unsafe { CStr::from_ptr(workspace_path) }.to_string_lossy();
    let entry = unsafe { CStr::from_ptr(entry_file) }.to_string_lossy();
    guarded(|| validate_only_json(&workspace, &entry))
}

#[unsafe(no_mangle)]
pub extern "C" fn BRExportCanonical(
    workspace_path: *const c_char,
    entry_file: *const c_char,
    stream_path: *const c_char,
) -> *mut c_char {
    let workspace = unsafe { CStr::from_ptr(workspace_path) }.to_string_lossy();
    let entry = unsafe { CStr::from_ptr(entry_file) }.to_string_lossy();
    let output = unsafe { CStr::from_ptr(stream_path) }.to_string_lossy();
    guarded(|| export_canonical_json(&workspace, &entry, &output))
}

#[unsafe(no_mangle)]
pub extern "C" fn BRExportReadable(
    workspace_path: *const c_char,
    entry_file: *const c_char,
    stream_path: *const c_char,
) -> *mut c_char {
    let workspace = unsafe { CStr::from_ptr(workspace_path) }.to_string_lossy();
    let entry = unsafe { CStr::from_ptr(entry_file) }.to_string_lossy();
    let output = unsafe { CStr::from_ptr(stream_path) }.to_string_lossy();
    guarded(|| export_readable_json(&workspace, &entry, &output))
}

#[unsafe(no_mangle)]
pub extern "C" fn BRUnsupportedPlugins(
    workspace_path: *const c_char,
    entry_file: *const c_char,
) -> *mut c_char {
    let workspace = unsafe { CStr::from_ptr(workspace_path) }.to_string_lossy();
    let entry = unsafe { CStr::from_ptr(entry_file) }.to_string_lossy();
    guarded(|| unsupported_plugins_json(&workspace, &entry))
}

#[unsafe(no_mangle)]
pub extern "C" fn BRFree(value: *mut c_char) {
    if !value.is_null() {
        unsafe { drop(CString::from_raw(value)) };
    }
}

fn owned(value: String) -> *mut c_char {
    match CString::new(value) {
        Ok(text) => text.into_raw(),
        Err(error) => {
            let escaped = error.to_string().replace('"', "\\\"");
            CString::new(format!("{{\"errors\":[{{\"message\":\"{escaped}\"}}]}}"))
                .unwrap_or_default()
                .into_raw()
        }
    }
}
