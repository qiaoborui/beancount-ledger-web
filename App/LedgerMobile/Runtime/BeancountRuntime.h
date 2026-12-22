#ifndef BEANCOUNT_RUNTIME_H
#define BEANCOUNT_RUNTIME_H

/// Returns NULL on success, or an owned UTF-8 error string.
char *BRInitialize(const char *bundle_path);
/// Returns owned UTF-8 JSON containing errors and the canonical read model.
char *BRValidate(const char *workspace_path, const char *entry_file);
/// Runs the same full validation, returning owned errors-only JSON (no read model).
char *BRValidateOnly(const char *workspace_path, const char *entry_file);
/// Validates then writes an exclusive bounded record stream outside source.
/// Returns owned diagnostics/descriptor JSON, never the full canonical model.
char *BRExportCanonical(const char *workspace_path, const char *entry_file, const char *stream_path);
/// Like BRExportCanonical, but leaves plugins outside the allowlist out instead
/// of refusing the ledger, and names them in "unsupportedPlugins". They are
/// never run. The export is for reading only.
char *BRExportReadable(const char *workspace_path, const char *entry_file, const char *stream_path);
/// Names the declared plugins outside the allowlist without loading the ledger.
char *BRUnsupportedPlugins(const char *workspace_path, const char *entry_file);
void BRFree(char *value);

#endif
