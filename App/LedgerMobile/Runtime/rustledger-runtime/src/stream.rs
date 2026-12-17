use std::fs::{self, OpenOptions};
use std::io::{BufWriter, Write};
use std::path::Path;

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::Diagnostic;
use crate::canonical::{self, Loaded};

pub const STREAM_RECORD_LIMIT: usize = 1 << 20;
pub const STREAM_TOTAL_LIMIT: usize = 256 << 20;
/// Directives encoded in parallel at a time: enough to keep every core busy,
/// few enough that the encoded lines held at once stay small.
const ENCODE_CHUNK: usize = 2048;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default)]
pub struct Timings {
    pub parse: f64,
    pub booking: f64,
    pub plugins: f64,
    pub validate: f64,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Descriptor {
    pub version: u32,
    pub entries: usize,
    pub bytes: u64,
    pub sha256: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timings: Option<Timings>,
}

pub fn timings_enabled() -> bool {
    match std::env::var("LEDGER_VALIDATION_TIMINGS") {
        Ok(value) => {
            let value = value.trim().to_ascii_lowercase();
            matches!(value.as_str(), "1" | "true" | "yes" | "on")
        }
        Err(_) => false,
    }
}

struct Writer<W: Write> {
    out: W,
    digest: Sha256,
    total: usize,
    count: usize,
    /// Reused for every record so a line costs no allocation of its own.
    line: Vec<u8>,
}

impl<W: Write> Writer<W> {
    fn emit_line(&mut self, line: &[u8], hashed: bool) -> Result<(), Diagnostic> {
        if line.len() > STREAM_RECORD_LIMIT {
            return Err(Diagnostic::message(
                "Canonical export record exceeds byte budget",
            ));
        }
        if self.total + line.len() > STREAM_TOTAL_LIMIT {
            return Err(Diagnostic::message(
                "Canonical export exceeds total byte budget",
            ));
        }
        self.out
            .write_all(line)
            .map_err(|e| Diagnostic::message(e.to_string()))?;
        self.total += line.len();
        if hashed {
            self.digest.update(line);
        }
        Ok(())
    }

    fn emit(&mut self, value: &serde_json::Value, hashed: bool) -> Result<(), Diagnostic> {
        let mut line = std::mem::take(&mut self.line);
        line.clear();
        let written = serde_json::to_writer(&mut line, value)
            .map_err(|e| Diagnostic::message(e.to_string()))
            .and_then(|()| {
                line.push(b'\n');
                self.emit_line(&line, hashed)
            });
        self.line = line;
        written
    }
}

pub fn write_stream(
    root: &Path,
    entry: &Path,
    loaded: &Loaded,
    include_option: Option<&str>,
    output: &str,
) -> Result<Descriptor, Diagnostic> {
    // Refuse writing into the source tree, following the parent's real path.
    let requested = std::env::current_dir().unwrap_or_default().join(output);
    let parent = requested
        .parent()
        .ok_or_else(|| Diagnostic::message("Canonical export must be outside source workspace"))?;
    let parent = fs::canonicalize(parent).map_err(|e| Diagnostic::message(e.to_string()))?;
    if parent == root || parent.starts_with(root) {
        return Err(Diagnostic::message(
            "Canonical export must be outside source workspace",
        ));
    }
    let name = requested
        .file_name()
        .ok_or_else(|| Diagnostic::message("Canonical export must be outside source workspace"))?;
    let path = parent.join(name);

    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|e| Diagnostic::message(e.to_string()))?;
    let mut writer = Writer {
        out: BufWriter::new(file),
        digest: Sha256::new(),
        total: 0,
        count: 0,
        line: Vec::with_capacity(4096),
    };
    match write_records(&mut writer, root, entry, loaded, include_option) {
        Ok(()) => {
            let checksum = hex(&writer.digest.clone().finalize());
            let footer = serde_json::json!({
                "type": "footer",
                "entries": writer.count,
                "sha256": checksum,
            });
            let mut line =
                serde_json::to_vec(&footer).map_err(|e| Diagnostic::message(e.to_string()))?;
            line.push(b'\n');
            if writer.total + line.len() > STREAM_TOTAL_LIMIT {
                cleanup(&path);
                return Err(Diagnostic::message(
                    "Canonical export exceeds total byte budget",
                ));
            }
            if let Err(e) = writer
                .out
                .write_all(&line)
                .and_then(|_| writer.out.flush())
                .and_then(|_| writer.out.get_ref().sync_all())
            {
                cleanup(&path);
                return Err(Diagnostic::message(e.to_string()));
            }
            Ok(Descriptor {
                version: 1,
                entries: writer.count,
                bytes: (writer.total + line.len()) as u64,
                sha256: checksum,
                timings: None,
            })
        }
        Err(error) => {
            let _ = writer.out.flush();
            drop(writer);
            cleanup(&path);
            Err(error)
        }
    }
}

fn cleanup(path: &Path) {
    let _ = fs::remove_file(path);
}

fn write_records<W: Write>(
    writer: &mut Writer<W>,
    root: &Path,
    entry: &Path,
    loaded: &Loaded,
    include_option: Option<&str>,
) -> Result<(), Diagnostic> {
    writer.emit(&serde_json::json!({"type": "header", "version": 1}), true)?;
    for (key, value) in
        canonical::exported_options(root, entry, &loaded.ledger.options, include_option)
    {
        writer.emit(
            &serde_json::json!({"type": "option", "key": key, "value": value}),
            true,
        )?;
    }
    for currency in canonical::commodities(&loaded.ledger.options) {
        writer.emit(
            &serde_json::json!({"type": "commodity", "value": currency}),
            true,
        )?;
    }
    // Encoding a directive's lines is most of the export and independent per
    // directive, so chunks are encoded in parallel; writing and hashing stay
    // in order, so the stream is the same bytes as a sequential export.
    for (directives, places) in loaded
        .directives
        .chunks(ENCODE_CHUNK)
        .zip(loaded.places.chunks(ENCODE_CHUNK))
    {
        let encoded: Vec<Result<Encoded, Diagnostic>> = directives
            .par_iter()
            .zip(places.par_iter())
            .map(|(spanned, place)| encode_directive(root, loaded, spanned, place))
            .collect();
        for directive in encoded {
            let directive = directive?;
            let mut start = 0;
            for &end in &directive.ends {
                writer.emit_line(&directive.bytes[start..end], true)?;
                start = end;
            }
            writer.count += 1;
        }
    }
    Ok(())
}

/// A directive's stream lines (its entry, postings and end_entry), each
/// ending in a newline, back to back; `ends` marks where each line stops.
struct Encoded {
    bytes: Vec<u8>,
    ends: Vec<usize>,
}

fn encode_directive(
    root: &Path,
    loaded: &Loaded,
    spanned: &rustledger_core::Spanned<rustledger_core::Directive>,
    place: &canonical::Place,
) -> Result<Encoded, Diagnostic> {
    let mut encoded = Encoded {
        bytes: Vec::with_capacity(512),
        ends: Vec::new(),
    };
    let mut push = |value: &serde_json::Value| -> Result<(), Diagnostic> {
        serde_json::to_writer(&mut encoded.bytes, value)
            .map_err(|e| Diagnostic::message(e.to_string()))?;
        encoded.bytes.push(b'\n');
        encoded.ends.push(encoded.bytes.len());
        Ok(())
    };
    let entry_json =
        canonical::canonical_entry(root, &loaded.files[place.file], place.line, spanned, false);
    push(&serde_json::json!({"type": "entry", "entry": entry_json}))?;
    if let rustledger_core::Directive::Transaction(txn) = &spanned.value {
        for posting in &txn.postings {
            let posting_json = canonical::canonical_posting(&posting.value);
            push(&serde_json::json!({"type": "posting", "posting": posting_json}))?;
        }
    }
    push(&serde_json::json!({"type": "end_entry"}))?;
    Ok(encoded)
}

use std::os::unix::fs::OpenOptionsExt;

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
