use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;

use serde_json::{Value, json};

use crate::canonical::sha256_file;
use crate::pck::Pack;
use crate::stage::{self, BakeRun, PackRun, StagedRoot};

use super::record::{self, VerifiedFile};
use super::{Failure, MANIFEST, STORE_PREFIX, string_map};

pub(super) fn files_below(root: &Path, relative: &str) -> io::Result<Vec<String>> {
    let mut result = Vec::new();
    let mut pending = vec![relative.trim_end_matches('/').to_owned()];
    while let Some(path) = pending.pop() {
        let entries = match fs::read_dir(root.join(&path)) {
            Ok(entries) => entries,
            Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
            Err(error) => return Err(error),
        };
        for entry in entries {
            let entry = entry?;
            let kind = entry.file_type()?;
            if crate::directories::reparse(&entry.metadata()?) {
                return Err(io::Error::other("staged path is a link"));
            }
            let name = entry.file_name();
            let name = name.to_str().ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidData, "non-UTF-8 staged path")
            })?;
            let name = if path.is_empty() {
                name.to_owned()
            } else {
                format!("{path}/{name}")
            };
            if kind.is_file() {
                result.push(name);
            } else if kind.is_dir() {
                pending.push(name);
            }
        }
    }
    result.sort_unstable();
    Ok(result)
}

pub(super) struct VerifiedPack {
    pub table: Pack,
    pub files: BTreeMap<String, VerifiedFile>,
    pub code: Vec<String>,
}

fn expected_files(root: &Path, ids: &[String]) -> Result<BTreeMap<String, VerifiedFile>, Failure> {
    let mut expected: BTreeSet<_> = ids
        .iter()
        .flat_map(|id| record::required_paths(id, record::SCHEMA))
        .collect();
    expected.insert(format!("res://{MANIFEST}"));
    for path in files_below(root, STORE_PREFIX)? {
        expected.insert(format!("res://{path}"));
    }
    let mut files = BTreeMap::new();
    let mut failures = Vec::new();
    for path in expected {
        let relative = path.trim_start_matches("res://");
        match sha256_file(&root.join(relative)) {
            Ok((size, sha256)) => {
                files.insert(path, VerifiedFile { size, sha256 });
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                failures.push(format!("expected_missing:{path}"));
            }
            Err(error) => return Err(Failure::one(format!("{path}:{error}"))),
        }
    }
    if !failures.is_empty() {
        return Err(Failure {
            reasons: failures,
            runs: 0,
        });
    }
    Ok(files)
}

fn verify_listing(
    staged: &StagedRoot,
    listing: &Value,
    files: &BTreeMap<String, VerifiedFile>,
    failures: &mut Vec<String>,
) -> Result<Vec<String>, Failure> {
    let mut listed = BTreeMap::new();
    let rows = listing["files"]
        .as_array()
        .ok_or_else(|| Failure::one("listing_files_invalid"))?;
    for row in rows {
        let path = row["path"]
            .as_str()
            .ok_or_else(|| Failure::one("listing_path_invalid"))?;
        let size = row["size"]
            .as_u64()
            .ok_or_else(|| Failure::one(format!("listing_size_invalid:{path}")))?;
        let sha = row["sha256"]
            .as_str()
            .ok_or_else(|| Failure::one(format!("listing_sha256_invalid:{path}")))?;
        if listed.insert(path, (size, sha)).is_some() {
            failures.push(format!("listing_duplicate:{path}"));
        }
    }
    let paths: BTreeSet<_> = files
        .keys()
        .map(String::as_str)
        .chain(listed.keys().copied())
        .collect();
    for path in paths {
        let row = files.get(path).map(|row| (row.size, row.sha256.as_str()));
        if row != listed.get(path).copied() {
            failures.push(format!("listing_differs:{path}"));
        }
    }
    let kit_paths: BTreeSet<_> = staged.kit_manifest["files"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|row| row["path"].as_str())
        .collect();
    let code = string_map(&listing["external_dependencies"]);
    if listing["external_dependencies"]
        .as_array()
        .is_none_or(|rows| rows.len() != code.len())
    {
        failures.push("listing_code_dependencies_invalid".into());
    }
    for path in &code {
        if path
            .strip_prefix("res://")
            .is_none_or(|relative| !kit_paths.contains(relative))
        {
            failures.push(format!("code_dependency_not_in_kit:{path}"));
        }
    }
    Ok(code)
}

pub(super) fn verify_pack(
    staged: &StagedRoot,
    packed: &PackRun,
    ids: &[String],
) -> Result<VerifiedPack, Failure> {
    let files = expected_files(&staged.root, ids)?;
    let mut failures = Vec::new();
    let mut pack_file = File::open(&packed.pack_path)?;
    let table = Pack::read(&mut pack_file).map_err(|error| Failure::one(error.to_string()))?;
    let code = verify_listing(staged, &packed.listing, &files, &mut failures)?;
    let sizes = files
        .iter()
        .map(|(path, row)| (path.clone(), row.size))
        .collect();
    let digests = files
        .iter()
        .map(|(path, row)| (path.clone(), row.sha256.clone()))
        .collect();
    let table_failures = table.check_table(&sizes);
    if table_failures.is_empty() {
        failures.extend(table.verify_contents(&mut pack_file, &digests)?);
    } else {
        failures.extend(table_failures);
    }
    if !failures.is_empty() {
        return Err(Failure {
            reasons: failures,
            runs: 0,
        });
    }
    Ok(VerifiedPack { table, files, code })
}

pub(super) fn lightgrid_headers(root: &Path, ids: &[String]) -> Result<Value, Failure> {
    let mut previous = None;
    for id in ids {
        let name = format!("{id}.lightgrid");
        let path = root.join(stage::BUNDLE_LANE).join(&name);
        let mut head = [0_u8; 8];
        File::open(path)?.read_exact(&mut head).map_err(|error| {
            if error.kind() == io::ErrorKind::UnexpectedEof {
                Failure::one(format!("lightgrid_truncated:{name}"))
            } else {
                error.into()
            }
        })?;
        if previous.is_some_and(|previous| previous != head) {
            return Err(Failure::one("lightgrid_headers_differ"));
        }
        previous = Some(head);
    }
    let [m0, m1, m2, m3, v0, v1, v2, v3] =
        previous.ok_or_else(|| Failure::one("no_lightgrid_headers"))?;
    let magic = String::from_utf8_lossy(&[m0, m1, m2, m3]).into_owned();
    Ok(json!({"magic": magic, "version": u32::from_le_bytes([v0, v1, v2, v3])}))
}

fn missing_rows(
    seen: &BTreeSet<(String, String)>,
    ids: &[String],
    profiles: &[&str],
    failures: &mut Vec<String>,
) {
    for id in ids {
        for &profile in profiles {
            if !seen.contains(&(id.clone(), profile.to_owned())) {
                failures.push(format!("{id}.{profile}:load_missing"));
            }
        }
    }
}

fn identity<'a>(
    row: &'a BTreeMap<String, String>,
    ids: &[String],
    profiles: &[&str],
    seen: &mut BTreeSet<(String, String)>,
    failures: &mut Vec<String>,
) -> Option<(&'a str, &'a str)> {
    let id = field(row, "map");
    let profile = field(row, "profile");
    if ids
        .binary_search_by(|target| target.as_str().cmp(id))
        .is_err()
        || !profiles.contains(&profile)
    {
        failures.push(format!("{id}.{profile}:unexpected_load"));
        return None;
    }
    if !seen.insert((id.to_owned(), profile.to_owned())) {
        failures.push(format!("{id}.{profile}:duplicate_load"));
        return None;
    }
    Some((id, profile))
}

fn field<'a>(row: &'a BTreeMap<String, String>, key: &str) -> &'a str {
    row.get(key).map_or("None", String::as_str)
}

fn load_failure(
    row: &BTreeMap<String, String>,
    id: &str,
    profile: &str,
    invalid_grids: &BTreeSet<String>,
) -> Option<String> {
    let result = field(row, "result");
    let source = field(row, "load_source");
    if result != "ok" || source != "bundle" {
        return Some(format!("{id}.{profile}:{result}/{source}"));
    }
    let nav = field(row, "navgraph");
    if profile == "collision" && nav != "ok" {
        return Some(format!("{id}.{profile}:navgraph:{nav}"));
    }
    let grid = field(row, "light_grid");
    if profile == "play" && grid != "ok" && !invalid_grids.contains(id) {
        return Some(format!("{id}.{profile}:light_grid:{grid}"));
    }
    None
}

fn authored_count(reader: &mut (impl Read + Seek), offset: u64, size: u64) -> Option<u64> {
    const DICTIONARY: u32 = 27;
    const STRING: u32 = 4;
    const ARRAY: u32 = 28;
    const KEY: &[u8; 20] = b"raw_spawn_records\0\0\0";
    const PREFIX: u64 = 12;
    const BODY_PREFIX: u64 = 44;

    fn word(reader: &mut impl Read) -> Option<u32> {
        let mut bytes = [0; 4];
        reader.read_exact(&mut bytes).ok()?;
        Some(u32::from_le_bytes(bytes))
    }

    let available = size.checked_sub(PREFIX + 4 + BODY_PREFIX)?;
    reader.seek(SeekFrom::Start(offset)).ok()?;
    let mut magic = [0; 4];
    reader.read_exact(&mut magic).ok()?;
    if magic != *b"SGMB" || word(reader)? != 3 {
        return None;
    }
    let header = u64::from(word(reader)?);
    if header > available {
        return None;
    }
    reader
        .seek(SeekFrom::Start(offset.checked_add(PREFIX + header)?))
        .ok()?;
    let length = u64::from(word(reader)?);
    if length != size - PREFIX - header - 4
        || word(reader)? != DICTIONARY
        || word(reader)? != 15
        || word(reader)? != STRING
        || word(reader)? != 17
    {
        return None;
    }
    let mut key = [0; KEY.len()];
    reader.read_exact(&mut key).ok()?;
    if &key != KEY || word(reader)? != ARRAY {
        return None;
    }
    let count = u64::from(word(reader)?);
    (count <= (length - BODY_PREFIX) / 4).then_some(count)
}

pub(super) fn packed_spawns(
    path: &Path,
    table: &Pack,
    ids: &[String],
) -> Option<BTreeMap<String, u64>> {
    let mut reader = io::BufReader::new(File::open(path).ok()?);
    ids.iter()
        .map(|id| {
            let name = format!("res://{}/{id}.collision.mapbundle", stage::BUNDLE_LANE);
            let entry = table.entries.iter().find(|entry| entry.path == name)?;
            let count = authored_count(&mut reader, entry.offset.try_into().ok()?, entry.size)?;
            Some((id.clone(), count))
        })
        .collect()
}

pub(super) fn spawn_rows(
    run: &BakeRun,
    ids: &[String],
    facts: &mut BTreeMap<String, Value>,
) -> Result<BTreeMap<String, u64>, Failure> {
    Failure::run(run)?;
    let mut failures = Vec::new();
    let mut seen = BTreeSet::new();
    let mut spawns = BTreeMap::new();
    let profiles = ["collision"];
    for row in stage::load_rows(run) {
        let Some((id, profile)) = identity(&row, ids, &profiles, &mut seen, &mut failures) else {
            continue;
        };
        if let Some(failure) = load_failure(&row, id, profile, &BTreeSet::new()) {
            failures.push(failure);
        } else {
            let value = field(&row, "spawns");
            match value.parse() {
                Ok(count) => {
                    spawns.insert(id.to_owned(), count);
                }
                Err(_) => failures.push(format!("spawns_not_a_number:{id}:{value}")),
            }
        }
        facts.entry(id.into()).or_insert_with(|| json!({}))["spawn_survey"] = json!(row);
    }
    missing_rows(&seen, ids, &profiles, &mut failures);
    if failures.is_empty() {
        Ok(spawns)
    } else {
        Err(Failure {
            reasons: failures,
            runs: 1,
        })
    }
}

pub(super) fn final_rows(
    run: &BakeRun,
    ids: &[String],
    spawns: &BTreeMap<String, u64>,
    invalid_grids: &BTreeSet<String>,
    facts: &mut BTreeMap<String, Value>,
) -> Result<Value, Failure> {
    Failure::run(run)?;
    let mut failures = Vec::new();
    let mut seen = BTreeSet::new();
    for row in stage::load_rows(run) {
        let Some((id, profile)) = identity(&row, ids, &stage::PROFILES, &mut seen, &mut failures)
        else {
            continue;
        };
        if let Some(failure) = load_failure(&row, id, profile, invalid_grids) {
            failures.push(failure);
        } else if profile == "collision" {
            let found = field(&row, "spawns");
            let Some(expected) = spawns.get(id) else {
                failures.push(format!("{id}.{profile}:missing_record_spawns"));
                continue;
            };
            if expected.to_string() != found {
                failures.push(format!(
                    "{id}.{profile}:spawns_differ_from_record:{found}/{expected}"
                ));
            }
        }
        facts.entry(id.into()).or_insert_with(|| json!({}))["load"][profile] = json!(row);
    }
    missing_rows(&seen, ids, &stage::PROFILES, &mut failures);
    if !failures.is_empty() {
        return Err(Failure {
            reasons: failures,
            runs: 1,
        });
    }
    let mount = run
        .tool_lines
        .iter()
        .find(|line| line.tag == "MAP_LOAD_MOUNT")
        .map(|line| &line.text);
    Ok(
        json!({"loads": seen.len(), "mount": mount, "wall_seconds": run.wall_seconds, "record_checks": stage::record_lines(run)}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn survey_only_trusts_the_known_prefix_inside_the_entry() {
        let mut bytes = b"packSGMB".to_vec();
        for word in [3_u32, 2] {
            bytes.extend(word.to_le_bytes());
        }
        bytes.extend(b"{}");
        for word in [52_u32, 27, 15, 4, 17] {
            bytes.extend(word.to_le_bytes());
        }
        bytes.extend(b"raw_spawn_records\0\0\0");
        for word in [28_u32, 2, 0, 0] {
            bytes.extend(word.to_le_bytes());
        }
        let size = bytes.len() as u64 - 4;
        let probe = |data: &[u8], len| authored_count(&mut Cursor::new(data), 4, len);
        assert_eq!(probe(&bytes, size), Some(2));
        for len in 0..size {
            assert_eq!(probe(&bytes, len), None);
        }
        for index in [4, 8, 12, 18, 22, 26, 30, 34, 38, 57, 58, 62] {
            let mut other = bytes.clone();
            other[index] = 255;
            assert_eq!(probe(&other, size), None);
        }
        assert_eq!(probe(&bytes[..65], size), None);
    }

    #[test]
    fn final_consumer_must_confirm_the_count() {
        let run = BakeRun {
            ok: true,
            tool_lines: stage::parse_tool_lines(
                "MAP_LOAD map=a profile=collision result=ok load_source=bundle navgraph=ok spawns=7\n\
                 MAP_LOAD map=a profile=play result=ok load_source=bundle light_grid=ok",
            ),
            ..BakeRun::default()
        };
        let check = |counts| {
            final_rows(
                &run,
                &["a".into()],
                &counts,
                &BTreeSet::new(),
                &mut BTreeMap::new(),
            )
        };
        assert!(check(BTreeMap::from([("a".into(), 7)])).is_ok());
        assert!(check(BTreeMap::from([("a".into(), 8)])).is_err());
        assert!(check(BTreeMap::new()).is_err());
    }
}
