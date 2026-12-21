use std::fs::{self, File, OpenOptions};
use std::io::{Cursor, ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use zip::ZipArchive;

/// Hard cap on input file bytes (matches Sail's 50 MiB workspace/artifact streaming limit).
pub const MAX_INPUT_BYTES: u64 = 50 * 1024 * 1024;
/// Hard cap on any single decompressed ZIP entry (32 MiB).
pub const MAX_ZIP_ENTRY_BYTES: u64 = 32 * 1024 * 1024;
/// Hard cap on cumulative decompressed bytes read from one archive (128 MiB).
pub const MAX_ZIP_TOTAL_BYTES: u64 = 128 * 1024 * 1024;
/// Hard cap on total entries in a ZIP archive.
pub const MAX_ZIP_ENTRIES: usize = 4_096;
/// Maximum allowed decompression ratio for entries larger than 64 KiB.
const MAX_COMPRESSION_RATIO: u64 = 100;
const RATIO_MIN_BYTES: u64 = 64 * 1024;

/// Excel worksheet limits (rows 1..=1,048,576, columns A..=XFD = 16,384).
pub const MAX_EXCEL_ROWS: u32 = 1_048_576;
pub const MAX_EXCEL_COLS: u32 = 16_384;

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileFormat {
    Xlsx,
    Xls,
    Ods,
    Csv,
    Docx,
    Pptx,
    Pdf,
}

impl FileFormat {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Xlsx => "xlsx",
            Self::Xls => "xls",
            Self::Ods => "ods",
            Self::Csv => "csv",
            Self::Docx => "docx",
            Self::Pptx => "pptx",
            Self::Pdf => "pdf",
        }
    }
}

/// Reads a file from disk with a strict 50 MiB ceiling (rejects NUL bytes and oversized files).
pub fn read_bounded_file(path: &Path) -> Result<Vec<u8>, String> {
    validate_path(path)?;
    let meta = fs::metadata(path).map_err(|e| format!("cannot stat '{}': {e}", path.display()))?;
    if !meta.is_file() {
        return Err(format!("'{}' is not a regular file", path.display()));
    }
    if meta.len() > MAX_INPUT_BYTES {
        return Err(format!(
            "'{}' exceeds maximum supported size of {} bytes (got {} bytes)",
            path.display(),
            MAX_INPUT_BYTES,
            meta.len()
        ));
    }
    let file = File::open(path).map_err(|e| format!("cannot open '{}': {e}", path.display()))?;
    let mut buf = Vec::with_capacity(meta.len().min(MAX_INPUT_BYTES) as usize);
    file.take(MAX_INPUT_BYTES + 1)
        .read_to_end(&mut buf)
        .map_err(|e| format!("cannot read '{}': {e}", path.display()))?;
    if (buf.len() as u64) > MAX_INPUT_BYTES {
        return Err(format!(
            "'{}' grew past maximum supported size of {} bytes during read",
            path.display(),
            MAX_INPUT_BYTES
        ));
    }
    Ok(buf)
}

/// Reads UTF-8 JSON/Markdown spec from a file path or `-` (stdin), bounded to `MAX_INPUT_BYTES`.
pub fn read_spec_input(spec: &str) -> Result<String, String> {
    if spec == "-" {
        let mut buf = Vec::new();
        std::io::stdin()
            .take(MAX_INPUT_BYTES + 1)
            .read_to_end(&mut buf)
            .map_err(|e| format!("cannot read stdin: {e}"))?;
        if (buf.len() as u64) > MAX_INPUT_BYTES {
            return Err(format!(
                "stdin input exceeds maximum supported size of {MAX_INPUT_BYTES} bytes"
            ));
        }
        return String::from_utf8(buf).map_err(|e| format!("stdin is not valid UTF-8: {e}"));
    }
    let bytes = read_bounded_file(Path::new(spec))?;
    String::from_utf8(bytes).map_err(|e| format!("'{spec}' is not valid UTF-8: {e}"))
}

/// Writes bytes atomically to `path` via an exclusively created sibling temp file (`O_CREAT|O_EXCL`)
/// and rename, preventing symlink clobbering in shared directories.
pub fn atomic_write(path: &Path, bytes: &[u8]) -> Result<(), String> {
    validate_path(path)?;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    if !parent.exists() {
        fs::create_dir_all(parent)
            .map_err(|e| format!("cannot create parent directory '{}': {e}", parent.display()))?;
    }
    let file_name = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| format!("invalid output file path '{}'", path.display()))?;

    let (tmp_path, mut file) = create_unique_temp(parent, file_name)?;
    let write_res = (|| -> Result<(), String> {
        file.write_all(bytes)
            .map_err(|e| format!("cannot write '{}': {e}", tmp_path.display()))?;
        file.sync_all()
            .map_err(|e| format!("cannot sync '{}': {e}", tmp_path.display()))?;
        Ok(())
    })();
    drop(file);
    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(err);
    }
    if let Err(e) = fs::rename(&tmp_path, path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(format!(
            "cannot move '{}' into place at '{}': {e}",
            tmp_path.display(),
            path.display()
        ));
    }
    Ok(())
}

fn create_unique_temp(parent: &Path, file_name: &str) -> Result<(PathBuf, File), String> {
    let pid = std::process::id();
    for _ in 0..128 {
        let seq = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let candidate = parent.join(format!(".{file_name}.sail-office.{pid}.{seq}.tmp"));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(f) => return Ok((candidate, f)),
            Err(e) if e.kind() == ErrorKind::AlreadyExists => continue,
            Err(e) => {
                return Err(format!(
                    "cannot create temp file '{}': {e}",
                    candidate.display()
                ));
            }
        }
    }
    Err("could not allocate unique temp file after 128 attempts".to_string())
}

pub fn validate_path(path: &Path) -> Result<(), String> {
    let raw = path.as_os_str().to_string_lossy();
    if raw.is_empty() || raw.contains('\0') {
        return Err("path must be non-empty and contain no NUL bytes".to_string());
    }
    Ok(())
}

/// ZIP-bomb-defended wrapper around `ZipArchive<Cursor<&[u8]>>`.
pub struct SafeZip<'a> {
    archive: ZipArchive<Cursor<&'a [u8]>>,
    total_read: u64,
}

impl<'a> SafeZip<'a> {
    pub fn open(bytes: &'a [u8]) -> Result<Self, String> {
        let archive = ZipArchive::new(Cursor::new(bytes))
            .map_err(|e| format!("invalid ZIP/OOXML container: {e}"))?;
        if archive.len() > MAX_ZIP_ENTRIES {
            return Err(format!(
                "archive contains {} entries (limit {MAX_ZIP_ENTRIES})",
                archive.len()
            ));
        }
        Ok(Self {
            archive,
            total_read: 0,
        })
    }

    /// Fully verifies every entry by bounded streaming decompression into `std::io::sink()`,
    /// defeating spoofed ZIP headers (`size = 1` / `compressed_size = 0`) before third-party
    /// readers (`calamine`, `ironcalc`) open the archive.
    pub fn validate_zip_bounds(bytes: &[u8]) -> Result<(), String> {
        let mut archive = ZipArchive::new(Cursor::new(bytes))
            .map_err(|e| format!("invalid ZIP/OOXML container: {e}"))?;
        if archive.len() > MAX_ZIP_ENTRIES {
            return Err(format!(
                "archive contains {} entries (limit {MAX_ZIP_ENTRIES})",
                archive.len()
            ));
        }
        let mut total_actual: u64 = 0;
        for i in 0..archive.len() {
            let entry = archive
                .by_index(i)
                .map_err(|e| format!("cannot inspect ZIP entry {i}: {e}"))?;
            let declared = entry.size();
            let comp = entry.compressed_size();
            let ename = entry
                .name()
                .map(|c| c.into_owned())
                .unwrap_or_else(|_| format!("#{i}"));
            if declared > MAX_ZIP_ENTRY_BYTES {
                return Err(format!(
                    "ZIP entry '{ename}' declared uncompressed size {declared} exceeds limit {MAX_ZIP_ENTRY_BYTES}"
                ));
            }
            if declared >= RATIO_MIN_BYTES && declared / comp.max(1) > MAX_COMPRESSION_RATIO {
                return Err(format!(
                    "ZIP entry '{ename}' suspicious compression ratio ({comp} -> {declared})"
                ));
            }
            let remaining = MAX_ZIP_TOTAL_BYTES.saturating_sub(total_actual);
            let entry_cap = MAX_ZIP_ENTRY_BYTES.min(remaining);
            let actual = std::io::copy(
                &mut entry.take(entry_cap.saturating_add(1)),
                &mut std::io::sink(),
            )
            .map_err(|e| format!("cannot decompress ZIP entry '{ename}': {e}"))?;
            if actual > entry_cap {
                return Err(format!(
                    "ZIP entry '{ename}' exceeded decompression limit ({entry_cap} bytes)"
                ));
            }
            if actual >= RATIO_MIN_BYTES && actual / comp.max(1) > MAX_COMPRESSION_RATIO {
                return Err(format!(
                    "ZIP entry '{ename}' actual compression ratio exceeded limit ({comp} -> {actual})"
                ));
            }
            total_actual = total_actual.saturating_add(actual);
        }
        Ok(())
    }

    pub fn contains(&mut self, name: &str) -> bool {
        self.archive.by_name(name).is_ok()
    }

    pub fn entry_names(&self) -> Vec<String> {
        self.archive
            .file_names()
            .flatten()
            .map(|s| s.into_owned())
            .collect()
    }

    pub fn read_bytes(&mut self, name: &str) -> Result<Option<Vec<u8>>, String> {
        let entry = match self.archive.by_name(name) {
            Ok(f) => f,
            Err(zip::result::ZipError::FileNotFound) => return Ok(None),
            Err(e) => return Err(format!("cannot open archive entry '{name}': {e}")),
        };
        let declared = entry.size();
        let compressed = entry.compressed_size();
        if declared > MAX_ZIP_ENTRY_BYTES {
            return Err(format!(
                "archive entry '{name}' size {declared} exceeds limit {MAX_ZIP_ENTRY_BYTES}"
            ));
        }
        if declared >= RATIO_MIN_BYTES && declared / compressed.max(1) > MAX_COMPRESSION_RATIO {
            return Err(format!(
                "archive entry '{name}' suspicious compression ratio ({compressed} -> {declared})"
            ));
        }
        let remaining_budget = MAX_ZIP_TOTAL_BYTES.saturating_sub(self.total_read);
        let entry_cap = MAX_ZIP_ENTRY_BYTES.min(remaining_budget);
        let mut out = Vec::with_capacity(declared.min(entry_cap).min(1024 * 1024) as usize);
        entry
            .take(entry_cap.saturating_add(1))
            .read_to_end(&mut out)
            .map_err(|e| format!("cannot decompress archive entry '{name}': {e}"))?;
        let actual = out.len() as u64;
        if actual > entry_cap {
            return Err(format!(
                "archive entry '{name}' exceeded decompression limit ({entry_cap} bytes)"
            ));
        }
        if actual >= RATIO_MIN_BYTES && actual / compressed.max(1) > MAX_COMPRESSION_RATIO {
            return Err(format!(
                "archive entry '{name}' actual compression ratio exceeded limit ({compressed} -> {actual})"
            ));
        }
        self.total_read = self.total_read.saturating_add(actual);
        Ok(Some(out))
    }

    pub fn read_string(&mut self, name: &str) -> Result<Option<String>, String> {
        match self.read_bytes(name)? {
            Some(bytes) => {
                let text = String::from_utf8(bytes)
                    .map_err(|e| format!("archive entry '{name}' is not valid UTF-8: {e}"))?;
                Ok(Some(text))
            }
            None => Ok(None),
        }
    }
}

/// Detects format from magic bytes (PDF / OLE2 / ZIP OOXML-or-ODS inner paths) with extension fallback.
pub fn detect_format(path: &Path, bytes: &[u8]) -> Result<FileFormat, String> {
    if bytes.starts_with(b"%PDF-") {
        return Ok(FileFormat::Pdf);
    }
    if bytes.starts_with(&[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
        return Ok(FileFormat::Xls);
    }
    if (bytes.starts_with(b"PK\x03\x04") || bytes.starts_with(b"PK\x05\x06"))
        && let Ok(mut zip) = SafeZip::open(bytes)
    {
        if zip.contains("xl/workbook.xml") {
            return Ok(FileFormat::Xlsx);
        }
        if zip.contains("word/document.xml") {
            return Ok(FileFormat::Docx);
        }
        if zip.contains("ppt/presentation.xml") {
            return Ok(FileFormat::Pptx);
        }
        if zip.contains("content.xml") && zip.contains("mimetype") {
            return Ok(FileFormat::Ods);
        }
    }
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "xlsx" | "xlsm" => Ok(FileFormat::Xlsx),
        "xls" => Ok(FileFormat::Xls),
        "ods" => Ok(FileFormat::Ods),
        "csv" | "tsv" => Ok(FileFormat::Csv),
        "docx" => Ok(FileFormat::Docx),
        "pptx" => Ok(FileFormat::Pptx),
        "pdf" => Ok(FileFormat::Pdf),
        _ => Err(format!(
            "unsupported or unrecognized file format for '{}'",
            path.display()
        )),
    }
}

/// Converts 0-based column index (0 -> A, 25 -> Z, 26 -> AA) to Excel letters.
pub fn col_to_letters(mut col: u32) -> String {
    let mut chars = Vec::new();
    loop {
        chars.push((b'A' + (col % 26) as u8) as char);
        if col < 26 {
            break;
        }
        col = col / 26 - 1;
    }
    chars.into_iter().rev().collect()
}

/// Parses an A1 cell coordinate (e.g. `B12`, `$A$1`) into 0-based `(row, col)`, enforcing
/// Excel's worksheet bounds (`1..=1,048,576` rows, `A..=XFD` = `16,384` columns).
pub fn parse_a1_cell(token: &str) -> Result<(u32, u32), String> {
    let clean: String = token.trim().chars().filter(|&c| c != '$').collect();
    if clean.is_empty() {
        return Err("empty cell coordinate".to_string());
    }
    let split = clean
        .find(|c: char| c.is_ascii_digit())
        .ok_or_else(|| format!("invalid cell reference '{token}'"))?;
    let (col_str, row_str) = clean.split_at(split);
    if col_str.is_empty()
        || col_str.len() > 3
        || !col_str.bytes().all(|b| b.is_ascii_alphabetic())
        || !row_str.bytes().all(|b| b.is_ascii_digit())
    {
        return Err(format!("invalid cell reference '{token}'"));
    }
    let mut col: u32 = 0;
    for b in col_str.bytes() {
        let v = (b.to_ascii_uppercase() - b'A') as u32 + 1;
        col = col
            .checked_mul(26)
            .and_then(|c| c.checked_add(v))
            .ok_or_else(|| format!("column overflow in '{token}'"))?;
    }
    if col == 0 || col > MAX_EXCEL_COLS {
        return Err(format!(
            "column '{col_str}' in '{token}' exceeds Excel limit XFD ({MAX_EXCEL_COLS})"
        ));
    }
    let row: u32 = row_str
        .parse()
        .map_err(|_| format!("row overflow in '{token}'"))?;
    if row == 0 || row > MAX_EXCEL_ROWS {
        return Err(format!(
            "row {row} in '{token}' out of Excel bounds (1..={MAX_EXCEL_ROWS})"
        ));
    }
    Ok((row - 1, col - 1))
}

/// Parses an A1 range (`A1:D10` or single cell `B2`) into inclusive 0-based `(r1, c1, r2, c2)`.
pub fn parse_a1_range(range: &str) -> Result<(u32, u32, u32, u32), String> {
    let trimmed = range.trim();
    if let Some((start, end)) = trimmed.split_once(':') {
        let (r1, c1) = parse_a1_cell(start)?;
        let (r2, c2) = parse_a1_cell(end)?;
        Ok((r1.min(r2), c1.min(c2), r1.max(r2), c1.max(c2)))
    } else {
        let (r, c) = parse_a1_cell(trimmed)?;
        Ok((r, c, r, c))
    }
}

/// Escapes a cell string for Markdown pipe tables.
pub fn escape_md_cell(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('|', "\\|")
        .replace('\r', "")
        .replace('\n', " ")
}

/// Truncates UTF-8 text cleanly on a char boundary.
pub fn truncate_chars(s: &str, max_chars: usize) -> (String, bool) {
    let mut iter = s.char_indices();
    if let Some((idx, _)) = iter.nth(max_chars) {
        (s[..idx].to_string(), true)
    } else {
        (s.to_string(), false)
    }
}

/// Escapes XML text content and attribute values.
pub fn escape_xml(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c if is_valid_xml_char(c) => out.push(c),
            _ => {}
        }
    }
    out
}

fn is_valid_xml_char(c: char) -> bool {
    matches!(
        c,
        '\t' | '\n' | '\r' | '\u{20}'..='\u{D7FF}' | '\u{E000}'..='\u{FFFD}' | '\u{10000}'..='\u{10FFFF}'
    )
}
