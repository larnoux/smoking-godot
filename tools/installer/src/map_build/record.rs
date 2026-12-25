use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::path::Path;

use serde_json::{Map, Value, json};

use crate::canonical::sha256_bytes;
use crate::map_input::bundle_key::{SourceHash, bake_sources_digest, pack_table_digest};
use crate::pck::Pack;
use crate::python_json::{self, Style};
use crate::stage;

use super::{Failure, MANIFEST, NAVIGATION_LANE, STORE_PREFIX, valid_id};

pub const SCHEMA: &str = "sg.maps.bake_record/2";
pub const SCHEMA_V1: &str = "sg.maps.bake_record/1";
const MAX_INT: u64 = (1 << 53) - 1;
const PROFILES: [&str; 2] = stage::PROFILES;
const ROOT_FIELDS: &[&str] = &[
    "schema",
    "bundle_schema",
    "godot",
    "physics",
    "tool_commit",
    "pipeline_sha256",
    "bake_sources",
    "bake_sources_sha256",
    "movement_cfg_sha256",
    "kit_identity",
    "lightgrid",
    "navgraph",
    "sharing",
    "store",
    "pack",
    "manifest",
    "code_dependencies",
    "maps",
];
const MAP_FIELDS: &[&str] = &[
    "id",
    "bsp_sha256",
    "tex_sha256",
    "profiles",
    "bundles",
    "spawns",
    "files",
];
const BUNDLE_FIELDS: &[&str] = &[
    "payload_bytes",
    "payload_sha256",
    "shared_textures",
    "embedded_textures",
    "layered_uniforms_preserved",
];
const FILE_FIELDS: &[&str] = &["path", "size", "sha256"];

#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
#[error("{reason} at {path}")]
pub struct Problem {
    pub reason: &'static str,
    pub path: String,
}

#[must_use]
pub fn required_paths(id: &str, schema: &str) -> Vec<String> {
    let bundle = stage::BUNDLE_LANE;
    let mut paths: Vec<_> = PROFILES
        .iter()
        .flat_map(|profile| {
            ["mapbundle", "scene.res"]
                .map(|suffix| format!("res://{bundle}/{id}.{profile}.{suffix}"))
        })
        .collect();
    paths.push(format!("res://{bundle}/{id}.lightgrid"));
    if schema != SCHEMA_V1 {
        paths.push(format!("res://{bundle}/{id}.mapvis"));
    }
    paths.push(format!("res://{NAVIGATION_LANE}/{id}.navgraph"));
    paths.sort_unstable();
    paths
}

fn problem(reason: &'static str, path: &str) -> Problem {
    Problem {
        reason,
        path: path.into(),
    }
}

fn pointer(parent: &str, key: impl std::fmt::Display) -> String {
    format!(
        "{parent}/{}",
        format!("{key}").replace('~', "~0").replace('/', "~1")
    )
}

fn object<'a>(
    value: &'a Value,
    fields: &[&str],
    path: &str,
) -> Result<&'a Map<String, Value>, Problem> {
    let rows = value
        .as_object()
        .ok_or_else(|| problem("wrong_type", path))?;
    for field in fields {
        if !rows.contains_key(*field) {
            return Err(problem("missing_field", &pointer(path, field)));
        }
    }
    if let Some(key) = rows
        .keys()
        .filter(|key| !fields.contains(&key.as_str()))
        .min()
    {
        return Err(problem("unknown_field", &pointer(path, key)));
    }
    Ok(rows)
}

fn array<'a>(value: &'a Value, path: &str, nonempty: bool) -> Result<&'a [Value], Problem> {
    let rows = value
        .as_array()
        .ok_or_else(|| problem("wrong_type", path))?;
    if nonempty && rows.is_empty() {
        return Err(problem("out_of_range", path));
    }
    Ok(rows)
}

fn integer(value: &Value, path: &str, min: u64) -> Result<(), Problem> {
    let Value::Number(number) = value else {
        return Err(problem("wrong_type", path));
    };
    if let Some(n) = number.as_u64() {
        return if (min..=MAX_INT).contains(&n) {
            Ok(())
        } else {
            Err(problem("out_of_range", path))
        };
    }
    let text = number.to_string();
    if text.contains(['.', 'e', 'E']) {
        return Err(problem("wrong_type", path));
    }
    if min != 0 || text != "-0" {
        return Err(problem("out_of_range", path));
    }
    Ok(())
}

fn string<'a>(value: &'a Value, path: &str) -> Result<&'a str, Problem> {
    value.as_str().ok_or_else(|| problem("wrong_type", path))
}

fn pattern(value: &Value, path: &str, allows: impl FnOnce(&str) -> bool) -> Result<(), Problem> {
    if !allows(string(value, path)?) {
        return Err(problem("pattern_mismatch", path));
    }
    Ok(())
}

pub(super) fn is_hex(text: &str, length: usize) -> bool {
    text.len() == length
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn sha(value: &Value, path: &str) -> Result<(), Problem> {
    pattern(value, path, |text| is_hex(text, 64))
}

fn res(value: &Value, path: &str) -> Result<(), Problem> {
    pattern(value, path, |text| text.starts_with("res://"))
}

fn check_map(entry: &Value, path: &str) -> Result<(), Problem> {
    object(entry, MAP_FIELDS, path)?;
    pattern(&entry["id"], &pointer(path, "id"), valid_id)?;
    for key in ["bsp_sha256", "tex_sha256"] {
        sha(&entry[key], &pointer(path, key))?;
    }
    let at = pointer(path, "profiles");
    for (index, value) in array(&entry["profiles"], &at, false)?.iter().enumerate() {
        string(value, &pointer(&at, index))?;
    }
    if entry["profiles"] != json!(PROFILES) {
        return Err(problem("out_of_range", &at));
    }
    let at = pointer(path, "bundles");
    let bundles = object(&entry["bundles"], &PROFILES, &at)?;
    for profile in PROFILES {
        let at = pointer(&at, profile);
        let bundle = &bundles[profile];
        object(bundle, BUNDLE_FIELDS, &at)?;
        integer(&bundle["payload_bytes"], &pointer(&at, "payload_bytes"), 1)?;
        sha(&bundle["payload_sha256"], &pointer(&at, "payload_sha256"))?;
        for key in &BUNDLE_FIELDS[2..] {
            integer(&bundle[*key], &pointer(&at, key), 0)?;
        }
    }
    integer(&entry["spawns"], &pointer(path, "spawns"), 0)?;
    let rows_at = pointer(path, "files");
    for (index, row) in array(&entry["files"], &rows_at, false)?.iter().enumerate() {
        check_file(row, &pointer(&rows_at, index), None)?;
    }
    Ok(())
}

fn check_file(row: &Value, path: &str, exact_path: Option<&str>) -> Result<(), Problem> {
    object(row, FILE_FIELDS, path)?;
    let at = pointer(path, "path");
    if let Some(exact_path) = exact_path {
        if string(&row["path"], &at)? != exact_path {
            return Err(problem("out_of_range", &at));
        }
    } else {
        res(&row["path"], &at)?;
    }
    integer(&row["size"], &pointer(path, "size"), 1)?;
    sha(&row["sha256"], &pointer(path, "sha256"))
}

fn structure(record: &Value) -> Result<(), Problem> {
    object(record, ROOT_FIELDS, "")?;
    integer(&record["bundle_schema"], "/bundle_schema", 1)?;
    for key in ["godot", "physics"] {
        pattern(&record[key], &pointer("", key), |value| !value.is_empty())?;
    }
    pattern(&record["tool_commit"], "/tool_commit", |value| {
        is_hex(value, 40)
    })?;
    sha(&record["pipeline_sha256"], "/pipeline_sha256")?;
    for (index, row) in array(&record["bake_sources"], "/bake_sources", true)?
        .iter()
        .enumerate()
    {
        let at = pointer("/bake_sources", index);
        object(row, &["path", "sha256"], &at)?;
        res(&row["path"], &pointer(&at, "path"))?;
        sha(&row["sha256"], &pointer(&at, "sha256"))?;
    }
    for key in ["bake_sources_sha256", "movement_cfg_sha256", "kit_identity"] {
        sha(&record[key], &pointer("", key))?;
    }
    let grid = &record["lightgrid"];
    object(grid, &["magic", "version"], "/lightgrid")?;
    pattern(&grid["magic"], "/lightgrid/magic", |value| {
        value.len() == 4 && value.bytes().all(|b| b.is_ascii_uppercase())
    })?;
    integer(&grid["version"], "/lightgrid/version", 1)?;
    let nav = &record["navgraph"];
    object(
        nav,
        &["schema", "builder_version", "builder_digest"],
        "/navgraph",
    )?;
    integer(&nav["schema"], "/navgraph/schema", 1)?;
    integer(&nav["builder_version"], "/navgraph/builder_version", 1)?;
    sha(&nav["builder_digest"], "/navgraph/builder_digest")?;
    let sharing = &record["sharing"];
    object(sharing, &["enabled", "keys"], "/sharing")?;
    if !sharing["enabled"].is_boolean() {
        return Err(problem("wrong_type", "/sharing/enabled"));
    }
    integer(&sharing["keys"], "/sharing/keys", 0)?;
    let store = &record["store"];
    object(store, &["files", "bytes"], "/store")?;
    integer(&store["files"], "/store/files", 0)?;
    integer(&store["bytes"], "/store/bytes", 0)?;
    let pack = &record["pack"];
    object(pack, &["entries", "table_sha256"], "/pack")?;
    integer(&pack["entries"], "/pack/entries", 1)?;
    sha(&pack["table_sha256"], "/pack/table_sha256")?;
    check_file(
        &record["manifest"],
        "/manifest",
        Some(&format!("res://{MANIFEST}")),
    )?;
    for (index, item) in array(&record["code_dependencies"], "/code_dependencies", false)?
        .iter()
        .enumerate()
    {
        string(item, &pointer("/code_dependencies", index))?;
    }
    for (index, entry) in array(&record["maps"], "/maps", true)?.iter().enumerate() {
        check_map(entry, &pointer("/maps", index))?;
    }
    Ok(())
}

fn ascending<'a>(rows: impl IntoIterator<Item = &'a str>, path: &str) -> Result<(), Problem> {
    let mut prev = None;
    for (index, text) in rows.into_iter().enumerate() {
        if let Some(before) = prev
            && text <= before
        {
            let reason = if text == before {
                "duplicate_entry"
            } else {
                "not_sorted"
            };
            return Err(problem(reason, &pointer(path, index)));
        }
        prev = Some(text);
    }
    Ok(())
}

fn semantic(record: &Value, schema: &str) -> Result<(), Problem> {
    let rows = |key: &str| record[key].as_array().into_iter().flatten();
    let sources = || rows("bake_sources").filter_map(|row| row["path"].as_str());
    ascending(sources(), "/bake_sources")?;
    ascending(
        rows("code_dependencies").filter_map(Value::as_str),
        "/code_dependencies",
    )?;
    ascending(rows("maps").filter_map(|row| row["id"].as_str()), "/maps")?;
    for (index, entry) in rows("maps").enumerate() {
        let path = pointer("/maps", index);
        let at = pointer(&path, "files");
        let files: BTreeMap<_, _> = entry["files"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|row| Some((row["path"].as_str()?, row)))
            .collect();
        ascending(
            entry["files"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|row| row["path"].as_str()),
            &at,
        )?;
        let id = entry["id"].as_str().unwrap_or_default();
        if !files
            .keys()
            .copied()
            .eq(required_paths(id, schema).iter().map(String::as_str))
        {
            return Err(problem("map_file_set_invalid", &at));
        }
        for profile in PROFILES {
            let bundle = &entry["bundles"][profile];
            let scene =
                files[format!("res://{}/{id}.{profile}.scene.res", stage::BUNDLE_LANE).as_str()];
            let bundle_at = pointer(&pointer(&path, "bundles"), profile);
            if bundle["payload_bytes"] != scene["size"] {
                return Err(problem(
                    "count_mismatch",
                    &pointer(&bundle_at, "payload_bytes"),
                ));
            }
            if bundle["payload_sha256"] != scene["sha256"] {
                return Err(problem(
                    "digest_mismatch",
                    &pointer(&bundle_at, "payload_sha256"),
                ));
            }
        }
    }
    let mut sources: Vec<_> = rows("bake_sources")
        .filter_map(|row| {
            Some(format!(
                "{}:{}",
                row["path"].as_str()?,
                row["sha256"].as_str()?
            ))
        })
        .collect();
    sources.sort_unstable();
    if record["bake_sources_sha256"] != sha256_bytes(sources.join("\n").as_bytes()) {
        return Err(problem("digest_mismatch", "/bake_sources_sha256"));
    }
    let per_map = if schema == SCHEMA_V1 { 6 } else { 7 };
    let files = (rows("maps").count() as u64)
        .saturating_mul(per_map)
        .saturating_add(record["store"]["files"].as_u64().unwrap_or_default())
        .saturating_add(1);
    if record["pack"]["entries"].as_u64() != Some(files) {
        return Err(problem("count_mismatch", "/pack/entries"));
    }
    Ok(())
}

pub fn check(record: &Value, written: bool) -> Result<(), Problem> {
    let root = record
        .as_object()
        .ok_or_else(|| problem("wrong_type", ""))?;
    let schema = root
        .get("schema")
        .ok_or_else(|| problem("missing_field", "/schema"))?;
    let schema = string(schema, "/schema")?;
    if schema != SCHEMA && schema != SCHEMA_V1 {
        return Err(problem("unsupported_schema", "/schema"));
    }
    structure(record)?;
    semantic(record, schema)?;
    if written && schema != SCHEMA {
        return Err(problem("unsupported_schema", "/schema"));
    }
    Ok(())
}

pub fn record_bytes(record: &Value) -> Result<Vec<u8>, python_json::Error> {
    let mut text = python_json::dumps(
        record,
        Style {
            sorted: true,
            ascii: true,
            indent: Some(2),
            compact: false,
        },
    )?;
    text.push('\n');
    Ok(text.into_bytes())
}

#[derive(Clone, Debug)]
pub(super) struct VerifiedFile {
    pub size: u64,
    pub sha256: String,
}

impl VerifiedFile {
    fn row(&self, path: &str) -> Value {
        json!({"path": path, "size": self.size, "sha256": self.sha256})
    }
}

pub(super) struct Facts<'a> {
    pub headers: &'a BTreeMap<String, Value>,
    pub graphs: &'a BTreeMap<String, Value>,
    pub staged: &'a stage::StagedRoot,
    pub files: &'a BTreeMap<String, VerifiedFile>,
    pub spawns: &'a BTreeMap<String, u64>,
    pub code: &'a [String],
    pub sources: &'a [SourceHash],
    pub table: &'a Pack,
    pub kit_identity: &'a str,
    pub builder_digest: &'a str,
    pub movement_digest: &'a str,
    pub lightgrid: &'a Value,
    pub sharing_keys: usize,
}

fn common(rows: &BTreeMap<String, Value>, key: &str, label: &str) -> Result<Value, Failure> {
    let values: BTreeSet<_> = rows
        .values()
        .map(|header| header[key].to_string())
        .collect();
    if values.len() != 1 {
        return Err(Failure::one(format!(
            "{label}{key}_not_one_value:{}",
            values.len()
        )));
    }
    Ok(rows
        .values()
        .next()
        .map_or_else(Value::default, |value| value[key].clone()))
}

fn map_row(facts: &Facts<'_>, id: &str) -> Result<Value, Failure> {
    let manifest = facts.staged.manifest["maps"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|row| row["id"] == id)
        .ok_or_else(|| Failure::one(format!("map_missing:{id}")))?;
    let mut bundles = Map::new();
    for profile in PROFILES {
        let name = format!("{id}.{profile}");
        let header = facts
            .headers
            .get(&name)
            .ok_or_else(|| Failure::one(format!("header_missing:{name}")))?;
        if header["map_id"] != id || header["profile"] != profile {
            return Err(Failure::one(format!("header_identity:{name}")));
        }
        for key in ["bsp_sha256", "tex_sha256"] {
            if header[key] != manifest[key] {
                return Err(Failure::one(format!(
                    "header_{key}_differs_from_manifest:{name}"
                )));
            }
        }
        bundles.insert(
            profile.into(),
            Value::Object(
                BUNDLE_FIELDS
                    .iter()
                    .map(|key| ((*key).into(), header[*key].clone()))
                    .collect(),
            ),
        );
    }
    let graph = facts
        .graphs
        .get(id)
        .ok_or_else(|| Failure::one(format!("navgraph_header_missing:{id}")))?;
    if graph["map_id"] != id {
        return Err(Failure::one(format!("navgraph_identity:{id}")));
    }
    if graph["bsp_sha256"] != manifest["bsp_sha256"] {
        return Err(Failure::one(format!(
            "navgraph_bsp_sha256_differs_from_manifest:{id}"
        )));
    }
    let files = required_paths(id, SCHEMA)
        .iter()
        .map(|path| {
            facts
                .files
                .get(path)
                .map(|file| file.row(path))
                .ok_or_else(|| Failure::one(format!("file_missing:{path}")))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let spawns = facts
        .spawns
        .get(id)
        .ok_or_else(|| Failure::one(format!("spawns_missing:{id}")))?;
    Ok(json!({
        "id": id, "bsp_sha256": manifest["bsp_sha256"], "tex_sha256": manifest["tex_sha256"],
        "profiles": PROFILES, "bundles": bundles, "spawns": spawns, "files": files,
    }))
}

pub(super) fn make(facts: &Facts<'_>) -> Result<Value, Failure> {
    if facts.headers.is_empty() {
        return Err(Failure::one("no_headers"));
    }
    let maps = facts
        .staged
        .map_ids
        .iter()
        .map(|id| map_row(facts, id))
        .collect::<Result<Vec<_>, _>>()?;
    let mut files = 0_u64;
    let mut bytes = 0_u64;
    for (path, file) in facts.files {
        if path
            .strip_prefix("res://")
            .is_some_and(|path| path.starts_with(STORE_PREFIX))
        {
            files += 1;
            bytes = bytes
                .checked_add(file.size)
                .ok_or_else(|| Failure::one("store_size_overflow"))?;
        }
    }
    let manifest_path = format!("res://{MANIFEST}");
    let manifest = facts
        .files
        .get(&manifest_path)
        .ok_or_else(|| Failure::one(format!("file_missing:{manifest_path}")))?
        .row(&manifest_path);
    let mut code = facts.code.to_vec();
    code.sort_unstable();
    let record = json!({
        "schema": SCHEMA, "bundle_schema": common(facts.headers, "schema_version", "")?,
        "godot": common(facts.headers, "godot", "")?, "physics": common(facts.headers, "physics", "")?,
        "pipeline_sha256": common(facts.headers, "pipeline_sha256", "")?,
        "tool_commit": facts.staged.manifest["tool_commit"], "bake_sources": facts.sources,
        "bake_sources_sha256": bake_sources_digest(facts.sources),
        "movement_cfg_sha256": facts.movement_digest, "kit_identity": facts.kit_identity,
        "lightgrid": facts.lightgrid, "navgraph": {
            "schema": common(facts.graphs, "schema_version", "navgraph_")?,
            "builder_version": common(facts.graphs, "builder_version", "navgraph_")?,
            "builder_digest": facts.builder_digest,
        },
        "sharing": {"enabled": facts.sharing_keys > 0, "keys": facts.sharing_keys},
        "store": {"files": files, "bytes": bytes},
        "pack": {"entries": facts.table.entries.len(), "table_sha256": table_digest(facts.table)},
        "manifest": manifest, "code_dependencies": code, "maps": maps,
    });
    check(&record, true)
        .map_err(|error| Failure::one(format!("invalid:{}:{}", error.reason, error.path)))?;
    Ok(record)
}

#[must_use]
pub fn table_digest(table: &Pack) -> String {
    pack_table_digest(
        table
            .entries
            .iter()
            .map(|entry| (entry.path.as_str(), entry.size, entry.md5.as_str())),
    )
}

#[derive(Clone, Debug, Eq, PartialEq, serde::Serialize)]
pub struct Finding {
    pub code: &'static str,
    pub message: String,
}

#[must_use]
pub fn validate_outputs(pack: &Path, record: &Path, ids: &[String], kit: &str) -> Vec<Finding> {
    let mut findings = Vec::new();
    let mut found = |code, message| findings.push(Finding { code, message });
    let record: Value = match File::open(record)
        .map_err(|error| error.to_string())
        .and_then(|file| serde_json::from_reader(file).map_err(|error| error.to_string()))
    {
        Ok(record) => record,
        Err(error) => {
            found("record_unreadable", error);
            return findings;
        }
    };
    if let Err(error) = check(&record, true) {
        found("record_invalid", error.to_string());
        return findings;
    }
    let actual = record["maps"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|row| row["id"].as_str());
    if !actual.eq(ids.iter().map(String::as_str)) {
        found("record_maps_differ", format!("expected {ids:?}"));
    }
    if record["kit_identity"] != kit {
        found("record_kit_identity_differs", format!("expected {kit}"));
    }
    let table = match File::open(pack)
        .map_err(|error| error.to_string())
        .and_then(|mut file| Pack::read(&mut file).map_err(|error| error.to_string()))
    {
        Ok(table) => table,
        Err(error) => {
            found("pack_unreadable", error);
            return findings;
        }
    };
    if record["pack"]["entries"] != json!(table.entries.len()) {
        found(
            "pack_entries_differ",
            format!("pack has {} entries", table.entries.len()),
        );
    }
    let digest = table_digest(&table);
    if record["pack"]["table_sha256"] != digest {
        found(
            "pack_table_differs",
            format!("pack table has digest {digest}"),
        );
    }
    let present: BTreeSet<_> = table
        .entries
        .iter()
        .map(|entry| entry.path.as_str())
        .collect();
    let missing = ids
        .iter()
        .flat_map(|id| required_paths(id, SCHEMA))
        .filter(|path| !present.contains(path.as_str()));
    for path in missing.take(10) {
        found("pack_file_missing", path);
    }
    findings
}
