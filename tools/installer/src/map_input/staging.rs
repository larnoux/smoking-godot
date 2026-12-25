use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use serde::Serialize;
use serde_json::{Map, Value, json};
use thiserror::Error;

use crate::canonical::sha256_bytes;

use super::compact_ascii;
use super::derive_reader::{self, DerivationError, DerivedFiles};
use super::inputs::{IMAGE_EXTENSIONS, MapInput, archive_lane, dependency_path, is_image};

pub const MAP_TESTER: &str = "assets/_restricted_upstream/map_tester";
pub const REFERENCE_MAPS: &str = "assets/_restricted_derivatives/reference_maps";
pub const MANIFEST_FILE: &str = "assets/_restricted_derivatives/reference_maps/manifest.json";
pub const PAK_LANE: &str = "assets/_restricted_upstream/sg_pak0";
pub const CATALOG_PATH: &str = "res://assets/_restricted_derivatives/map_tester/catalog.json";
pub const GENERATED_BY: &str = "tools/content_importer/modules/maps/staging.py";
pub const TEXTURE_FLOOR: f64 = 0.8;
const VENDOR_READER: &str = "upstream/addons/tech3bsp/tech3bsp_reader.gd";
const VENDOR_SCENE: &str = "upstream/addons/tech3bsp/BSPScene.gd";

#[derive(Debug, Error)]
pub enum StagingInputError {
    #[error("bsp_unreadable: {0}")]
    Bsp(&'static str),
    #[error("unknown_archive: {0}")]
    UnknownArchive(String),
    #[error("invalid_vendor_manifest: {0}")]
    VendorManifest(String),
    #[error(transparent)]
    Derivation(#[from] DerivationError),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Io(#[from] std::io::Error),
}

pub fn bsp_shader_names(bsp: &[u8]) -> Result<Vec<String>, StagingInputError> {
    if bsp.len() < 144 || !bsp.starts_with(b"IBSP") {
        return Err(StagingInputError::Bsp("not an IBSP file"));
    }
    let offset = i32::from_le_bytes([bsp[16], bsp[17], bsp[18], bsp[19]]);
    let length = i32::from_le_bytes([bsp[20], bsp[21], bsp[22], bsp[23]]);
    let invalid = |_| StagingInputError::Bsp("shader lump out of range");
    let offset = usize::try_from(offset).map_err(invalid)?;
    let length = usize::try_from(length).map_err(invalid)?;
    let lump = offset
        .checked_add(length)
        .and_then(|end| bsp.get(offset..end))
        .filter(|_| length.is_multiple_of(72))
        .ok_or(StagingInputError::Bsp("shader lump out of range"))?;
    Ok(lump
        .as_chunks::<72>()
        .0
        .iter()
        .map(|row| {
            row[..64]
                .iter()
                .copied()
                .take_while(|&byte| byte != 0)
                .map(char::from)
                .collect::<String>()
                .to_lowercase()
        })
        .collect())
}

#[must_use]
pub fn shader_script_names(text: &str) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    let mut depth = 0usize;
    for line in shader_lines(text) {
        let opens = line.bytes().filter(|&byte| byte == b'{').count();
        let closes = line.bytes().filter(|&byte| byte == b'}').count();
        if depth == 0 && opens == 0 && closes == 0 {
            names.insert(fold(line));
        }
        depth = (depth + opens).saturating_sub(closes);
    }
    names
}

#[must_use]
pub fn stage_image_names(text: &str) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    for line in shader_lines(text) {
        let mut words = line.split(python_space).filter(|word| !word.is_empty());
        let Some(keyword) = words.next() else {
            continue;
        };
        let Some(first) = words.next() else {
            continue;
        };
        match keyword.to_ascii_lowercase().as_str() {
            "map" | "clampmap" => {
                names.insert(fold(first));
            }
            "animmap" => {
                names.extend(words.map(fold));
            }
            _ => {}
        }
    }
    names.retain(|name| !name.starts_with('$'));
    names
}

#[must_use]
pub fn code_image_names(mut text: &str) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    while let Some((_, start)) = text.split_once('"') {
        let Some((literal, tail)) = start.split_once('"') else {
            break;
        };
        if code_image(literal) {
            names.insert(literal.to_ascii_lowercase());
            text = tail;
        } else {
            text = start;
        }
    }
    names
}

#[must_use]
pub fn outside_images<'a>(
    script_texts: impl IntoIterator<Item = &'a str>,
    listing: &BTreeMap<String, String>,
    code_texts: impl IntoIterator<Item = &'a str>,
) -> Vec<String> {
    let mut names = BTreeSet::new();
    for text in script_texts {
        names.extend(stage_image_names(text));
    }
    for text in code_texts {
        names.extend(code_image_names(text));
    }
    let mut found = BTreeSet::new();
    for name in names {
        let stem = if is_image(&name) {
            name.rsplit_once('.')
                .map_or(name.as_str(), |(stem, _)| stem)
        } else {
            &name
        };
        let candidate = [format!("textures/{stem}"), stem.to_owned()]
            .into_iter()
            .find_map(|prefix| {
                IMAGE_EXTENSIONS
                    .into_iter()
                    .find_map(|suffix| listing.get_key_value(&format!("{prefix}{suffix}")))
            });
        if let Some((folded, original)) = candidate
            && !dependency_path(folded)
        {
            found.insert(original.clone());
        }
    }
    found.into_iter().collect()
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct TextureInventory {
    pub names: usize,
    pub images: usize,
    pub scripts: usize,
    pub unresolved: Vec<String>,
}

#[must_use]
pub fn texture_inventory(
    shader_names: &[String],
    image_stems: &BTreeSet<String>,
    script_names: &BTreeSet<String>,
) -> TextureInventory {
    let names: BTreeSet<_> = shader_names.iter().collect();
    let mut result = TextureInventory {
        names: names.len(),
        images: 0,
        scripts: 0,
        unresolved: Vec::new(),
    };
    for name in names {
        if image_stems.contains(name) {
            result.images += 1;
        } else if script_names.contains(name) {
            result.scripts += 1;
        } else {
            result.unresolved.push(name.clone());
        }
    }
    result
}

pub fn build_manifest(
    files: &DerivedFiles,
    map_rows: Vec<Value>,
    vendor: &Path,
) -> Result<Value, StagingInputError> {
    let document = serde_json::from_slice(&std::fs::read(vendor.join("manifest.json"))?)?;
    build_manifest_from(files, map_rows, &document)
}

pub fn build_manifest_from(
    files: &DerivedFiles,
    map_rows: Vec<Value>,
    vendor: &Value,
) -> Result<Value, StagingInputError> {
    let commit = vendor["commit"]
        .as_str()
        .ok_or_else(|| StagingInputError::VendorManifest("commit".to_owned()))?;
    let vendor_rows = vendor["files"]
        .as_array()
        .ok_or_else(|| StagingInputError::VendorManifest("files".to_owned()))?;
    let mut hashes = BTreeMap::new();
    for row in vendor_rows {
        let path = row["path"]
            .as_str()
            .ok_or_else(|| StagingInputError::VendorManifest("files[].path".to_owned()))?;
        let sha = row["sha256"]
            .as_str()
            .ok_or_else(|| StagingInputError::VendorManifest(format!("{path}: sha256")))?;
        hashes.insert(path, sha);
    }
    let tool_hash = |path: &str| {
        hashes
            .get(path)
            .ok_or_else(|| StagingInputError::VendorManifest(path.to_owned()))
    };
    let mut manifest = Map::from_iter([
        ("schema_version".to_owned(), json!(1)),
        ("generated_by".to_owned(), json!(GENERATED_BY)),
        ("catalog_path".to_owned(), json!(CATALOG_PATH)),
        ("tool_commit".to_owned(), json!(commit)),
        (
            "source_tool_reader_sha256".to_owned(),
            json!(tool_hash(VENDOR_READER)?),
        ),
        (
            "source_tool_scene_sha256".to_owned(),
            json!(tool_hash(VENDOR_SCENE)?),
        ),
    ]);
    manifest.extend(derive_reader::manifest_resource_rows(files)?);
    manifest.insert("maps".to_owned(), Value::Array(map_rows));
    Ok(Value::Object(manifest))
}

pub fn manifest_bytes(manifest: &Value) -> Result<Vec<u8>, StagingInputError> {
    let mut bytes = Vec::new();
    let formatter = serde_json::ser::PrettyFormatter::with_indent(b"    ");
    manifest.serialize(&mut serde_json::Serializer::with_formatter(
        &mut bytes, formatter,
    ))?;
    bytes.push(b'\n');
    Ok(bytes)
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct InputDigests {
    pub maps: BTreeMap<String, String>,
    pub set: String,
}

pub fn map_input_digests(
    manifest: &Value,
    map_ids: &[String],
    maps: &[MapInput],
    tree_files: &[String],
    mut digest: impl FnMut(&str) -> Result<Option<String>, StagingInputError>,
) -> Result<InputDigests, StagingInputError> {
    let mut head = manifest.as_object().cloned().unwrap_or_default();
    head.remove("maps");
    let mut hashes = FileHashes::new(&mut digest);
    let common = sorted_json_digest(json!({
        "reader": hashes.tree(tree_files, REFERENCE_MAPS, Some(MANIFEST_FILE))?,
        "pak": hashes.tree(tree_files, PAK_LANE, None)?,
        "manifest": head,
    }))?;
    let rows: BTreeMap<_, _> = manifest["maps"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|row| row["id"].as_str().map(|id| (id, row)))
        .collect();
    let by_id: BTreeMap<_, _> = maps.iter().map(|map| (map.map_id.as_str(), map)).collect();
    let mut by_map = BTreeMap::new();
    for id in map_ids {
        let members = dependencies(by_id.get(id.as_str()).copied())?;
        let member_hashes = hashes.rows(members.iter().map(String::as_str))?;
        let map = sorted_json_digest(json!({
            "common": common,
            "row": rows.get(id.as_str()),
            "bsp": hashes.get(&format!("{MAP_TESTER}/{id}.bsp"))?,
            "tex": hashes.get(&format!("{MAP_TESTER}/{id}.tex"))?,
            "members": member_hashes,
        }))?;
        by_map.insert(id.clone(), map);
    }
    let set = sorted_json_digest(json!(by_map))?;
    Ok(InputDigests { maps: by_map, set })
}

pub(super) fn sorted_json_digest(mut value: Value) -> Result<String, serde_json::Error> {
    value.sort_all_objects();
    Ok(sha256_bytes(compact_ascii(&value)?.as_bytes()))
}

struct FileHashes<F> {
    digest: F,
    hashes: BTreeMap<String, String>,
}

impl<F: FnMut(&str) -> Result<Option<String>, StagingInputError>> FileHashes<F> {
    fn new(digest: F) -> Self {
        Self {
            digest,
            hashes: BTreeMap::new(),
        }
    }

    fn get(&mut self, path: &str) -> Result<String, StagingInputError> {
        if let Some(hash) = self.hashes.get(path) {
            return Ok(hash.clone());
        }
        let hash = (self.digest)(path)?.unwrap_or_else(|| "absent".to_owned());
        self.hashes.insert(path.to_owned(), hash.clone());
        Ok(hash)
    }

    fn rows<'a>(
        &mut self,
        paths: impl IntoIterator<Item = &'a str>,
    ) -> Result<Vec<[String; 2]>, StagingInputError> {
        paths
            .into_iter()
            .map(|path| Ok([path.to_owned(), self.get(path)?]))
            .collect()
    }

    fn tree(
        &mut self,
        files: &[String],
        prefix: &str,
        skip: Option<&str>,
    ) -> Result<Vec<[String; 2]>, StagingInputError> {
        let prefix = format!("{prefix}/");
        let paths: BTreeSet<_> = files
            .iter()
            .map(String::as_str)
            .filter(|path| path.starts_with(&prefix) && skip != Some(*path))
            .collect();
        self.rows(paths)
    }
}

fn dependencies(map: Option<&MapInput>) -> Result<Vec<String>, StagingInputError> {
    let mut members: Vec<_> = map
        .into_iter()
        .flat_map(|map| &map.dependency_members)
        .map(|(archive, member)| {
            let lane = archive_lane(archive)
                .ok_or_else(|| StagingInputError::UnknownArchive(archive.clone()))?;
            Ok::<_, StagingInputError>(format!("{MAP_TESTER}/{lane}/{member}"))
        })
        .collect::<Result<_, _>>()?;
    members.sort_unstable();
    Ok(members)
}

fn code_image(literal: &str) -> bool {
    let Some((directory, name)) = literal.rsplit_once('/') else {
        return false;
    };
    !directory.is_empty()
        && !name.is_empty()
        && directory
            .bytes()
            .all(|byte| byte == b'/' || image_character(byte))
        && name.bytes().all(image_character)
}

fn image_character(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'.' | b'-')
}

fn shader_lines(text: &str) -> impl Iterator<Item = &str> {
    text.split([
        '\n', '\r', '\u{b}', '\u{c}', '\u{1c}', '\u{1d}', '\u{1e}', '\u{85}', '\u{2028}',
        '\u{2029}',
    ])
    .map(|line| {
        line.split_once("//")
            .map_or(line, |(code, _)| code)
            .trim_matches(python_space)
    })
    .filter(|line| !line.is_empty())
}

fn python_space(character: char) -> bool {
    character.is_whitespace() || matches!(character, '\u{1c}'..='\u{1f}')
}

fn fold(path: &str) -> String {
    path.to_lowercase().replace('\\', "/")
}
