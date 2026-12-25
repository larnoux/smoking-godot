use serde_json::Value;
use std::collections::BTreeSet;

use super::{Catalogue, Error, GLB_DIR, MODEL_DIR, TEXTURE_DIR, suffix};
use crate::source::{SourceProfile, lanes};

const MANIFEST: &str = "asset_catalogue/manifest.json";
const INDEX: &str = "asset_catalogue/glb/glb-index.json";

pub fn kind(path: &str) -> Result<&'static str, Error> {
    match path {
        MANIFEST => Ok("model_manifest"),
        INDEX => Ok("model_index"),
        path if path.starts_with(GLB_DIR) && suffix(path) == ".glb" => Ok("model_glb"),
        path if path.starts_with(MODEL_DIR) && suffix(path) == ".json" => Ok("model_payload"),
        path if path.starts_with(TEXTURE_DIR) => Ok("image"),
        _ => Err(Error::Format(format!("unknown model output {path}"))),
    }
}

fn machine_path(text: &str) -> bool {
    if text
        .strip_prefix(r"\\")
        .and_then(|path| path.as_bytes().first())
        .is_some_and(|b| b.is_ascii_alphanumeric() || b"_.$-".contains(b))
    {
        return true;
    }
    let bytes = text.as_bytes();
    bytes.windows(3).enumerate().any(|(i, w)| {
        w[0].is_ascii_alphabetic()
            && w[1] == b':'
            && matches!(w[2], b'/' | b'\\')
            && (i == 0 || !bytes[i - 1].is_ascii_alphabetic())
    })
}

fn target(alias: &str) -> Result<String, Error> {
    lanes::asset_id_for_legacy_path(alias)
        .and_then(|id| lanes::output_path(&id))
        .map_err(|_| Error::Format(format!("alias_unmapped {alias}")))
}

fn file<'a>(catalogue: &'a Catalogue, path: &str) -> Result<&'a [u8], Error> {
    catalogue
        .files
        .get(path)
        .map(Vec::as_slice)
        .ok_or_else(|| Error::Format(format!("missing model output {path}")))
}

fn check_paths(document: &Value, catalogue: &Catalogue) -> Result<(), Error> {
    match document {
        Value::Object(map) => map.values().try_for_each(|v| check_paths(v, catalogue)),
        Value::Array(rows) => rows.iter().try_for_each(|v| check_paths(v, catalogue)),
        Value::String(text) if machine_path(text) => Err(Error::Format("machine_path".into())),
        Value::String(text) if text.starts_with("res://") => {
            file(catalogue, &target(text)?).map(|_| ())
        }
        _ => Ok(()),
    }
}

fn glb_document(data: &[u8]) -> Result<Value, Error> {
    let invalid = || Error::Format("glb_header_invalid".into());
    let json_error = || Error::Format("glb_json_invalid".into());
    let word = |slice: &[u8]| -> Result<usize, Error> {
        let bytes = slice.first_chunk::<4>().ok_or_else(invalid)?;
        usize::try_from(u32::from_le_bytes(*bytes)).map_err(|_| Error::Size)
    };
    if data.len() < 20
        || &data[..4] != b"glTF"
        || word(&data[4..])? != 2
        || word(&data[8..])? != data.len()
    {
        return Err(invalid());
    }
    if &data[16..20] != b"JSON" {
        return Err(json_error());
    }
    let (body, tail) = data[20..]
        .split_at_checked(word(&data[12..])?)
        .ok_or_else(json_error)?;
    let document: Value = serde_json::from_slice(body).map_err(|_| json_error())?;
    if !document.is_object() {
        return Err(json_error());
    }
    if !tail.is_empty()
        && (tail.len() < 8 || &tail[4..8] != b"BIN\0" || word(tail)? != tail.len() - 8)
    {
        return Err(invalid());
    }
    Ok(document)
}

fn rows(value: &Value) -> Result<&[Value], Error> {
    value
        .as_array()
        .map(Vec::as_slice)
        .ok_or_else(|| Error::Format("expected an array".into()))
}

fn validate_index(catalogue: &Catalogue, index: &Value) -> Result<(), Error> {
    let mut named = BTreeSet::new();
    for row in rows(&index["entries"])?
        .iter()
        .filter(|row| row["status"] == "exported")
    {
        let path = target(row["path"].as_str().unwrap_or_default())?;
        let data = file(catalogue, &path)?;
        if row["bytes"] != data.len() {
            return Err(Error::Format(format!("index_bytes_mismatch {path}")));
        }
        let doc = glb_document(data)?;
        if rows(&doc["meshes"])?.is_empty() {
            return Err(Error::Format(format!("glb_no_mesh {path}")));
        }
        if let Some(payload) = doc["extras"]["source_payload"].as_str() {
            if !payload.starts_with(MODEL_DIR) {
                return Err(Error::Format(format!("glb_machine_path {path}")));
            }
            file(catalogue, payload)?;
        }
        check_paths(&doc, catalogue)?;
        if !named.insert(path) {
            return Err(Error::Format("duplicate model in index".into()));
        }
    }
    for path in catalogue.files.keys() {
        if kind(path)? == "model_glb" && !named.contains(path) {
            return Err(Error::Format(format!("glb_unlisted {path}")));
        }
    }
    Ok(())
}

pub fn validate(catalogue: &Catalogue, profile: &SourceProfile) -> Result<(), Error> {
    let manifest: Value = serde_json::from_slice(file(catalogue, MANIFEST)?)?;
    let index: Value = serde_json::from_slice(file(catalogue, INDEX)?)?;
    if manifest["reference_root"] != "" {
        return Err(Error::Format("manifest_reference_root".into()));
    }
    for package in rows(&manifest["packages"])? {
        if !profile
            .archives()
            .iter()
            .any(|archive| package["path"] == archive.path && package["sha256"] == archive.sha256)
        {
            return Err(Error::Format("manifest_package_hash".into()));
        }
    }
    check_paths(&manifest, catalogue)?;
    check_paths(&index, catalogue)?;
    validate_index(catalogue, &index)?;
    for row in rows(&manifest["entries"])? {
        if let Some(alias) = row["runtime"]["path"].as_str() {
            let path = target(alias)?;
            let payload: Value = serde_json::from_slice(file(catalogue, &path)?)?;
            if row["frame_count"] != rows(&payload["tags"])?.len() {
                return Err(Error::Format(format!("payload_tags_mismatch {path}")));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn glb_rejects_truncated_or_substituted_chunks() {
        let bytes = b"glTF\x02\0\0\0\x20\0\0\0\x04\0\0\0JSON{}  \0\0\0\0BIN\0";
        assert!(glb_document(bytes).is_ok());
        for end in 0..bytes.len() {
            assert!(glb_document(&bytes[..end]).is_err());
        }
        for i in [0, 4, 8, 12, 16, 20, 24, 28] {
            let mut corrupt = *bytes;
            corrupt[i] ^= 1;
            assert!(glb_document(&corrupt).is_err());
        }
    }
    #[test]
    fn portable_paths() {
        for text in [r"C:\a", "temp c:/files", r"\\server\data"] {
            assert!(machine_path(text));
        }
        for text in ["res://assets/file", "pkg:file", "asset_catalogue/a"] {
            assert!(!machine_path(text));
        }
    }
}
