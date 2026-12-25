use std::fmt;
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

use serde_json::{Number, Value};
use sha2::{Digest, Sha256};

mod wire;
pub use wire::{parse, parse_document};

pub const DOMAINS: [&str; 5] = [
    "sg.content.source_snapshot/1",
    "sg.content.module/1",
    "sg.content.recipe/1",
    "sg.content.build_key/1",
    "sg.content.generation/1",
];

const MAX_INTEGER: i64 = (1 << 53) - 1;
const MAX_DEPTH: usize = 200;
const FILE_CHUNK_BYTES: usize = 64 * 1024;
const LOWER_HEX: &[u8; 16] = b"0123456789abcdef";

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CanonicalError {
    pub reason: &'static str,
    pub path: String,
}

impl CanonicalError {
    fn at(reason: &'static str, segments: &[PointerSegment<'_>]) -> Self {
        let mut path = String::new();
        for segment in segments {
            path.push('/');
            match segment {
                PointerSegment::Index(index) => path.push_str(&index.to_string()),
                PointerSegment::Key(key) => {
                    path.push_str(&key.replace('~', "~0").replace('/', "~1"));
                }
            }
        }
        Self { reason, path }
    }
}

impl fmt::Display for CanonicalError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let location = if self.path.is_empty() {
            "(root)"
        } else {
            &self.path
        };
        write!(formatter, "{} at {location}", self.reason)
    }
}

impl std::error::Error for CanonicalError {}

enum PointerSegment<'value> {
    Index(usize),
    Key(&'value str),
}

pub fn canonical_bytes(value: &Value) -> Result<Vec<u8>, CanonicalError> {
    validate(value, &mut Vec::new())?;
    let mut output = Vec::new();
    write_value(value, &mut output);
    Ok(output)
}

pub fn check_domain(domain: &str) -> Result<(), CanonicalError> {
    if DOMAINS.contains(&domain) {
        Ok(())
    } else {
        Err(CanonicalError::at("unknown_domain", &[]))
    }
}

pub fn digest(domain: &str, value: &Value) -> Result<String, CanonicalError> {
    check_domain(domain)?;
    let mut digest = Sha256::new();
    digest.update(domain.as_bytes());
    digest.update([0]);
    digest.update(canonical_bytes(value)?);
    Ok(hex::encode(digest.finalize()))
}

#[must_use]
pub fn sha256_bytes(data: &[u8]) -> String {
    hex::encode(Sha256::digest(data))
}

pub fn sha256_file(path: &Path) -> io::Result<(u64, String)> {
    let mut file = File::open(path)?;
    let mut chunk = vec![0; FILE_CHUNK_BYTES];
    let mut digest = Sha256::new();
    let mut size = 0;
    loop {
        let count = match file.read(&mut chunk) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            result => result?,
        };
        if count == 0 {
            break;
        }
        digest.update(&chunk[..count]);
        size += count as u64;
    }
    Ok((size, hex::encode(digest.finalize())))
}

fn validate<'value>(
    value: &'value Value,
    path: &mut Vec<PointerSegment<'value>>,
) -> Result<(), CanonicalError> {
    if (value.is_object() || value.is_array()) && path.len() >= MAX_DEPTH {
        return Err(CanonicalError::at("too_deep", path));
    }
    match value {
        Value::Number(number) => validate_number(number, path)?,
        Value::Array(items) => {
            for (index, item) in items.iter().enumerate() {
                path.push(PointerSegment::Index(index));
                validate(item, path)?;
                path.pop();
            }
        }
        Value::Object(entries) => {
            for (key, item) in entries {
                path.push(PointerSegment::Key(key));
                if !valid_key(key) {
                    return Err(CanonicalError::at("bad_key", path));
                }
                validate(item, path)?;
                path.pop();
            }
        }
        Value::Null | Value::Bool(_) | Value::String(_) => {}
    }
    Ok(())
}

fn validate_number(number: &Number, path: &[PointerSegment<'_>]) -> Result<(), CanonicalError> {
    if number
        .as_i64()
        .is_some_and(|value| (-MAX_INTEGER..=MAX_INTEGER).contains(&value))
    {
        return Ok(());
    }
    let reason = if number.as_str().contains(['.', 'e', 'E']) {
        "float_not_allowed"
    } else {
        "integer_out_of_range"
    };
    Err(CanonicalError::at(reason, path))
}

fn valid_key(key: &str) -> bool {
    let mut bytes = key.bytes();
    bytes.next().is_some_and(|first| first.is_ascii_lowercase())
        && bytes.all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}

fn write_value(value: &Value, output: &mut Vec<u8>) {
    match value {
        Value::Null => output.extend_from_slice(b"null"),
        Value::Bool(true) => output.extend_from_slice(b"true"),
        Value::Bool(false) => output.extend_from_slice(b"false"),
        Value::Number(number) => {
            let text = number.as_str();
            output.extend_from_slice(if text == "-0" { b"0" } else { text.as_bytes() });
        }
        Value::String(text) => write_string(text, output),
        Value::Array(items) => {
            output.push(b'[');
            for (index, item) in items.iter().enumerate() {
                if index != 0 {
                    output.push(b',');
                }
                write_value(item, output);
            }
            output.push(b']');
        }
        Value::Object(entries) => {
            let mut entries: Vec<_> = entries.iter().collect();
            entries.sort_unstable_by_key(|(key, _)| *key);
            output.push(b'{');
            for (index, (key, item)) in entries.into_iter().enumerate() {
                if index != 0 {
                    output.push(b',');
                }
                output.push(b'"');
                output.extend_from_slice(key.as_bytes());
                output.extend_from_slice(b"\":");
                write_value(item, output);
            }
            output.push(b'}');
        }
    }
}

fn write_string(text: &str, output: &mut Vec<u8>) {
    output.push(b'"');
    let mut start = 0;
    let bytes = text.as_bytes();
    for (offset, &byte) in bytes.iter().enumerate() {
        let unicode_escape;
        let escaped: &[u8] = match byte {
            b'"' => b"\\\"",
            b'\\' => b"\\\\",
            8 => b"\\b",
            12 => b"\\f",
            b'\n' => b"\\n",
            b'\r' => b"\\r",
            b'\t' => b"\\t",
            0..=31 => {
                unicode_escape = [
                    b'\\',
                    b'u',
                    b'0',
                    b'0',
                    LOWER_HEX[usize::from(byte >> 4)],
                    LOWER_HEX[usize::from(byte & 15)],
                ];
                &unicode_escape
            }
            _ => continue,
        };
        output.extend_from_slice(&bytes[start..offset]);
        output.extend_from_slice(escaped);
        start = offset + 1;
    }
    output.extend_from_slice(&bytes[start..]);
    output.push(b'"');
}
