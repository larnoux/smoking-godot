use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::Path;

use serde::Serialize;
use serde_json::Value;
use thiserror::Error;

use crate::canonical::{sha256_bytes, sha256_file};

pub const FORMAT_FILE: &str = "scripts/adapters/maps/map_bundle_format.gd";
pub const MANIFEST_FILE: &str = "assets/_restricted_derivatives/reference_maps/manifest.json";
pub const MANIFEST_PREFIXES: [&str; 5] = [
    "reader",
    "material",
    "tool_reader",
    "tool_scene",
    "tool_math",
];
const RES: &str = "res://";

pub type Overrides = BTreeMap<String, Vec<u8>>;

#[derive(Debug, Error)]
pub enum BundleKeyError {
    #[error("{path}: {error}")]
    Io {
        path: String,
        #[source]
        error: std::io::Error,
    },
    #[error("bad_manifest: {0}")]
    Manifest(#[from] serde_json::Error),
    #[error("missing GDScript constant {0}")]
    Constant(&'static str),
    #[error("invalid resource path {0:?}")]
    Path(String),
    #[error("bake_source_missing: {0}")]
    BakeSourceMissing(String),
    #[error("{path}: {error}")]
    Encoding {
        path: String,
        #[source]
        error: std::str::Utf8Error,
    },
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SourceHash {
    pub path: String,
    pub sha256: String,
}

#[must_use]
pub fn normalise_gdscript(text: &str) -> String {
    let source = text
        .strip_prefix('\u{feff}')
        .unwrap_or(text)
        .replace("\r\n", "\n");
    let mut output = String::with_capacity(source.len());
    let mut quote = None;
    for line in source.split('\n') {
        let started_open = quote.is_some();
        let (protect, cut) = scan_line(line.as_bytes(), &mut quote);
        if quote.is_some() {
            output.push_str(line);
            output.push('\n');
            continue;
        }
        let rest = line[protect..cut].trim_end_matches([' ', '\t']);
        if started_open || protect != 0 || !rest.is_empty() {
            output.push_str(&line[..protect]);
            output.push_str(rest);
            output.push('\n');
        }
    }
    output
}

fn scan_line(line: &[u8], quote: &mut Option<u8>) -> (usize, usize) {
    let mut cursor = 0;
    let mut protect = 0;
    while let Some(&byte) = line.get(cursor) {
        if let Some(open) = *quote {
            if byte == b'\\' {
                cursor += 2;
            } else if byte == open && triple(line, cursor, byte) {
                cursor += 3;
                *quote = None;
                protect = cursor;
            } else {
                cursor += 1;
            }
            continue;
        }
        if byte == b'#' {
            return (protect, cursor);
        }
        if matches!(byte, b'"' | b'\'') {
            if triple(line, cursor, byte) {
                cursor += 3;
                *quote = Some(byte);
            } else {
                cursor = quoted_end(line, cursor + 1, byte);
                protect = cursor;
            }
        } else {
            cursor += 1;
        }
    }
    (protect, line.len())
}

fn triple(line: &[u8], cursor: usize, quote: u8) -> bool {
    line.get(cursor + 1..cursor + 3) == Some(&[quote, quote])
}

fn quoted_end(line: &[u8], mut cursor: usize, quote: u8) -> usize {
    while let Some(&byte) = line.get(cursor) {
        cursor += if byte == b'\\' { 2 } else { 1 };
        if byte == quote {
            break;
        }
    }
    cursor.min(line.len())
}

/// `None`, for the raw bytes, where a dropped line could be inside a string, a `/*` comment or a macro.
#[must_use]
pub fn normalise_line_comments(text: &str, path: &str) -> Option<String> {
    let (_, suffix) = path.rsplit_once('.')?;
    let (marker, is_shader) = match suffix {
        "cfg" => (";", false),
        "gdshader" | "gdshaderinc" => ("//", true),
        _ => return None,
    };
    let source = text
        .strip_prefix('\u{feff}')
        .unwrap_or(text)
        .replace("\r\n", "\n");
    if is_shader && source.contains("/*") {
        return None;
    }
    let mut output = String::with_capacity(source.len());
    for full_line in source.split('\n') {
        let line = full_line.trim_end_matches([' ', '\t']);
        if is_shader && line.ends_with('\\') {
            return None;
        }
        if line.is_empty() || line.trim_start_matches([' ', '\t']).starts_with(marker) {
            continue;
        }
        if !is_shader && (line.contains('\\') || line.matches('"').count() % 2 == 1) {
            return None;
        }
        output.push_str(line);
        output.push('\n');
    }
    Some(output)
}

fn normalised_bytes<'a>(path: &str, data: &'a [u8]) -> Result<Cow<'a, [u8]>, BundleKeyError> {
    let text = std::str::from_utf8(data);
    if path.strip_suffix(".gd").is_some() {
        let text = text.map_err(|error| BundleKeyError::Encoding {
            path: path.to_owned(),
            error,
        })?;
        return Ok(Cow::Owned(normalise_gdscript(text).into_bytes()));
    }
    Ok(text
        .ok()
        .and_then(|text| normalise_line_comments(text, path))
        .map_or(Cow::Borrowed(data), |text| Cow::Owned(text.into_bytes())))
}

pub fn source_digest(path: &str, data: &[u8]) -> Result<String, BundleKeyError> {
    Ok(sha256_bytes(&normalised_bytes(path, data)?))
}

pub fn source_paths(root: &Path) -> Result<Vec<String>, BundleKeyError> {
    parse_paths(&format_source(root)?, "BAKE_SOURCES")
}

pub fn spawn_source_paths(root: &Path) -> Result<Vec<String>, BundleKeyError> {
    parse_paths(&format_source(root)?, "SPAWN_SOURCES")
}

pub fn structure_source_paths(root: &Path) -> Result<Vec<String>, BundleKeyError> {
    let format = format_source(root)?;
    let spawn: HashSet<_> = parse_paths(&format, "SPAWN_SOURCES")?.into_iter().collect();
    Ok(parse_paths(&format, "BAKE_SOURCES")?
        .into_iter()
        .filter(|path| !spawn.contains(path))
        .collect())
}

pub fn sources_key(
    root: &Path,
    paths: &[String],
    overrides: Option<&Overrides>,
) -> Result<String, BundleKeyError> {
    Ok(digest_lines(lines(root, paths, overrides)?))
}

pub fn structure_key(
    root: &Path,
    overrides: Option<&Overrides>,
    manifest: Option<&Value>,
) -> Result<String, BundleKeyError> {
    let loaded;
    let manifest = if let Some(value) = manifest {
        value
    } else {
        loaded = serde_json::from_slice(
            &std::fs::read(root.join(MANIFEST_FILE)).map_err(|error| io(MANIFEST_FILE, error))?,
        )?;
        &loaded
    };
    let mut key_lines: Vec<_> = MANIFEST_PREFIXES
        .into_iter()
        .map(|prefix| {
            format!(
                "{}:{}",
                field(manifest, &format!("{prefix}_resource")),
                field(manifest, &format!("{prefix}_sha256"))
            )
        })
        .collect();
    if let Some(rows) = manifest["dependencies"].as_array() {
        key_lines.extend(
            rows.iter()
                .filter(|row| row.is_object())
                .map(|row| format!("{}:{}", field(row, "resource"), field(row, "sha256"))),
        );
    }
    key_lines.extend(lines(root, &structure_source_paths(root)?, overrides)?);
    Ok(digest_lines(key_lines))
}

pub fn spawn_key(root: &Path, overrides: Option<&Overrides>) -> Result<String, BundleKeyError> {
    sources_key(root, &spawn_source_paths(root)?, overrides)
}

pub fn bake_sources_rows(root: &Path) -> Result<Vec<SourceHash>, BundleKeyError> {
    let source = format_source(root)?;
    let paths: BTreeSet<_> =
        parse_list(&source, "const BAKE_SOURCES: Array[String]", "BAKE_SOURCES")?
            .into_iter()
            .collect();
    paths
        .into_iter()
        .map(|path| {
            let file = root.join(resource_relative(&path)?);
            if !file.is_file() {
                return Err(BundleKeyError::BakeSourceMissing(path));
            }
            let (_, sha256) = sha256_file(&file).map_err(|error| io(&path, error))?;
            Ok(SourceHash { path, sha256 })
        })
        .collect()
}

#[must_use]
pub fn bake_sources_digest(rows: &[SourceHash]) -> String {
    digest_lines(
        rows.iter()
            .map(|row| format!("{}:{}", row.path, row.sha256))
            .collect(),
    )
}

pub fn pack_table_digest<'a>(rows: impl IntoIterator<Item = (&'a str, u64, &'a str)>) -> String {
    let mut lines: Vec<_> = rows
        .into_iter()
        .map(|(path, size, md5)| format!("{path}:{size}:{md5}\n"))
        .collect();
    lines.sort_unstable();
    sha256_bytes(lines.concat().as_bytes())
}

fn format_source(root: &Path) -> Result<String, BundleKeyError> {
    std::fs::read_to_string(root.join(FORMAT_FILE)).map_err(|error| io(FORMAT_FILE, error))
}

fn parse_paths(text: &str, name: &'static str) -> Result<Vec<String>, BundleKeyError> {
    parse_list(text, &format!("const {name}: Array[String] = ["), name)
}

fn parse_list(text: &str, marker: &str, name: &'static str) -> Result<Vec<String>, BundleKeyError> {
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    let (_, tail) = text
        .split_once(marker)
        .ok_or(BundleKeyError::Constant(name))?;
    let (block, _) = tail
        .split_once("\n]")
        .ok_or(BundleKeyError::Constant(name))?;
    Ok(block
        .lines()
        .map(str::trim)
        .filter(|line| line.starts_with("\"res://"))
        .map(|line| line.trim_matches(',').trim_matches('"').to_owned())
        .collect())
}

fn lines(
    root: &Path,
    paths: &[String],
    overrides: Option<&Overrides>,
) -> Result<Vec<String>, BundleKeyError> {
    paths
        .iter()
        .map(|path| {
            let digest = if let Some(bytes) = overrides.and_then(|values| values.get(path)) {
                source_digest(path, bytes)?
            } else {
                let file = root.join(resource_relative(path)?);
                if file.is_file() {
                    let bytes = std::fs::read(file).map_err(|error| io(path, error))?;
                    source_digest(path, &bytes)?
                } else {
                    String::new()
                }
            };
            Ok(format!("{path}:{digest}"))
        })
        .collect()
}

fn resource_relative(path: &str) -> Result<&str, BundleKeyError> {
    path.strip_prefix(RES)
        .filter(|relative| {
            !relative.contains([':', '\\'])
                && relative
                    .split('/')
                    .all(|part| !matches!(part, "" | "." | ".."))
        })
        .ok_or_else(|| BundleKeyError::Path(path.to_owned()))
}

fn field(value: &Value, key: &str) -> String {
    match value.get(key) {
        None => String::new(),
        Some(Value::String(value)) => value.clone(),
        Some(Value::Null) => "None".to_owned(),
        Some(Value::Bool(true)) => "True".to_owned(),
        Some(Value::Bool(false)) => "False".to_owned(),
        Some(value) => value.to_string(),
    }
}

fn digest_lines(mut lines: Vec<String>) -> String {
    lines.sort_unstable();
    sha256_bytes(lines.join("\n").as_bytes())
}

fn io(path: &str, error: std::io::Error) -> BundleKeyError {
    BundleKeyError::Io {
        path: path.to_owned(),
        error,
    }
}
