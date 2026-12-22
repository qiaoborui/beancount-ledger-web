use std::collections::{BTreeSet, HashSet};
use std::fs;
use std::path::{Component, Path, PathBuf};

use crate::Diagnostic;

pub const ALLOWED_PLUGINS: &[&str] = &[
    "beancount.plugins.auto_accounts",
    "beancount.plugins.check_closing",
    "beancount.plugins.check_drained",
    "beancount.plugins.close_tree",
    "beancount.plugins.coherent_cost",
    "beancount.plugins.implicit_prices",
    "beancount.plugins.leafonly",
    "beancount.plugins.noduplicates",
    "beancount.plugins.nounused",
    "beancount.plugins.onecommodity",
    "beancount.plugins.sellgains",
    "beancount.plugins.unique_prices",
];

const POLICY_KEYWORDS: &[&[u8]] = &[
    b"include",
    b"plugin",
    b"option",
    b"document",
    b"insert_pythonpath",
];

/// What to do with a plugin outside `ALLOWED_PLUGINS`. Neither choice runs it.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum PluginPolicy {
    /// Refuse the ledger. Every write is validated this way.
    Strict,
    /// Report the plugin and leave it out, so the ledger can be read.
    ReadOnly,
}

pub struct PreflightResult {
    pub files: HashSet<PathBuf>,
    /// Plugins outside the allowlist, by declared name, sorted and without
    /// repeats. Always empty under `PluginPolicy::Strict`.
    pub unsupported_plugins: Vec<String>,
    /// Every path (directories and files) under the root that was seen to
    /// exist and not be a symlink, so its real path is the path itself.
    pub verified: HashSet<PathBuf>,
}

pub fn resolve_root(workspace: &str) -> Result<PathBuf, Diagnostic> {
    let root = fs::canonicalize(workspace).map_err(|e| Diagnostic::message(e.to_string()))?;
    if !root.is_dir() {
        return Err(Diagnostic::message("账本入口路径无效"));
    }
    Ok(root)
}

/// Lexically absolute and normalized, like Python's `os.path.abspath`.
pub(crate) fn absolute(path: &Path) -> PathBuf {
    let joined = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(path)
    };
    let mut out = PathBuf::new();
    for component in joined.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

/// Confines paths to the workspace, remembering what it has already checked.
///
/// A path is refused when it leaves the root lexically or when any component
/// below the root is a symlink. The root is already a real path, so a path
/// whose every component exists and is no symlink is its own real path:
/// `realpath` could only tell what the component walk already did, and on iOS
/// it is the costly call (it opens the file), so it is not made. Components
/// are checked once per run rather than once per path.
pub struct Confiner {
    root: PathBuf,
    verified: HashSet<PathBuf>,
}

impl Confiner {
    pub fn new(root: &Path) -> Self {
        Self {
            root: root.to_path_buf(),
            verified: HashSet::from([root.to_path_buf()]),
        }
    }

    pub fn confine(&mut self, path: &Path) -> Result<PathBuf, Diagnostic> {
        let candidate = absolute(path);
        let relative = candidate
            .strip_prefix(&self.root)
            .map_err(|_| Diagnostic::message("账本引用超出本地目录"))?;
        let mut current = self.root.clone();
        for part in relative.components() {
            current.push(part.as_os_str());
            if self.verified.contains(&current) {
                continue;
            }
            match fs::symlink_metadata(&current) {
                Ok(meta) if meta.file_type().is_symlink() => {
                    return Err(Diagnostic::message("账本引用包含符号链接"));
                }
                Ok(_) => {
                    self.verified.insert(current.clone());
                }
                // Nothing below a missing component exists either.
                Err(_) => break,
            }
        }
        Ok(candidate)
    }
}

pub fn confined(root: &Path, path: &Path) -> Result<PathBuf, Diagnostic> {
    Confiner::new(root).confine(path)
}

fn may_declare_policy(bytes: &[u8]) -> bool {
    POLICY_KEYWORDS.iter().any(|keyword| {
        bytes
            .windows(keyword.len())
            .any(|window| window == *keyword)
    })
}

fn is_true(value: &str) -> bool {
    matches!(value.to_ascii_lowercase().as_str(), "1" | "true" | "yes")
}

pub fn preflight(
    root: &Path,
    entry: &Path,
    policy: PluginPolicy,
) -> Result<PreflightResult, Diagnostic> {
    let mut confiner = Confiner::new(root);
    let mut pending = vec![entry.to_path_buf()];
    let mut seen: HashSet<PathBuf> = HashSet::new();
    let mut unsupported: BTreeSet<String> = BTreeSet::new();
    while let Some(next) = pending.pop() {
        let filename = confiner.confine(&next)?;
        if !seen.insert(filename.clone()) {
            continue;
        }
        if seen.len() > 10000 {
            return Err(Diagnostic::message("账本引用文件数量超过限制"));
        }
        let lower = filename
            .extension()
            .and_then(|e| e.to_str())
            .map(str::to_ascii_lowercase);
        if matches!(lower.as_deref(), Some("gpg") | Some("asc")) {
            return Err(Diagnostic::message("请先解密账本再导入"));
        }
        let bytes = fs::read(&filename).map_err(|e| Diagnostic::message(e.to_string()))?;
        if !may_declare_policy(&bytes) {
            continue;
        }
        let text = String::from_utf8(bytes).map_err(|e| Diagnostic::message(e.to_string()))?;
        let parsed = rustledger_parser::parse(&text);
        for (key, value, _) in &parsed.options {
            if key == "insert_pythonpath" && is_true(value) {
                return Err(Diagnostic::message(
                    "本地账本仅支持应用内置插件，需移除 insert_pythonpath",
                ));
            }
            if key == "documents" {
                confiner.confine(&filename.parent().unwrap_or(root).join(value))?;
            }
        }
        for (name, _config, _span) in &parsed.plugins {
            if ALLOWED_PLUGINS.contains(&name.as_str()) {
                continue;
            }
            if policy == PluginPolicy::Strict {
                return Err(Diagnostic::message(format!("本地账本暂不支持插件：{name}")));
            }
            unsupported.insert(name.clone());
        }
        for directive in &parsed.directives {
            if let rustledger_core::Directive::Document(document) = &directive.value {
                confiner.confine(&filename.parent().unwrap_or(root).join(&document.path))?;
            }
        }
        let parent = filename.parent().unwrap_or(root).to_path_buf();
        for (include, _span) in &parsed.includes {
            let pattern = confiner.confine(&parent.join(include))?;
            // A plain path names one file, as the loader reads it. Globbing
            // it anyway would stat every component from `/`, which on iOS
            // was most of preflight; confining it already found whether it
            // exists (a missing file is left for the loader to report).
            if !rustledger_loader::is_glob_pattern(include) {
                if confiner.verified.contains(&pattern) {
                    pending.push(pattern);
                }
                continue;
            }
            let pattern_text = pattern.to_string_lossy();
            let matches: Vec<PathBuf> = glob::glob(&pattern_text)
                .map(|paths| paths.filter_map(Result::ok).collect())
                .unwrap_or_default();
            for path in matches {
                pending.push(confiner.confine(&path)?);
            }
        }
    }
    Ok(PreflightResult {
        files: seen,
        unsupported_plugins: unsupported.into_iter().collect(),
        verified: confiner.verified,
    })
}
