use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fmt::Write as _;

use serde::Serialize;
use serde_json::{Value, json};
use thiserror::Error;

use crate::source::{SourceError, SourceSnapshot};

use super::is_sha256;

pub const EXPECTED_V1_MAP_COUNT: usize = 39;
pub const DEPENDENCY_PREFIXES: [&str; 3] = ["textures/", "scripts/", "models/"];
pub const IMAGE_EXTENSIONS: [&str; 4] = [".tga", ".png", ".jpg", ".jpeg"];
pub const UPSTREAM_RES: &str = "res://assets/_restricted_upstream/map_tester";
pub const LOADER_RES: &str = "res://assets/_restricted_derivatives/reference_maps/loaders";

#[derive(Debug, Error)]
#[error("{message}")]
pub struct MapInputError {
    pub reason: &'static str,
    pub message: String,
    pub map_id: String,
    pub member: String,
    pub archive: String,
}

impl MapInputError {
    fn at(message: impl Into<String>, map_id: &str, member: &str, archive: &str) -> Self {
        let mut message = message.into();
        for (label, value) in [("map", map_id), ("member", member), ("archive", archive)] {
            if !value.is_empty() {
                let _ = write!(message, "; {label} {value}");
            }
        }
        Self {
            reason: "maps_inputs_invalid",
            message,
            map_id: map_id.to_owned(),
            member: member.to_owned(),
            archive: archive.to_owned(),
        }
    }

    fn general(message: impl Into<String>) -> Self {
        Self::at(message, "", "", "")
    }
}

#[derive(Clone, Copy, Debug)]
pub struct ArchiveSpec<'a> {
    pub name: &'a str,
    pub root: &'a str,
    pub also: &'a [&'a str],
}

pub const DEFAULT_SPECS: [ArchiveSpec<'static>; 2] = [
    ArchiveSpec {
        name: "sg_pak0.pk3",
        root: "sg_pak0",
        also: &[],
    },
    ArchiveSpec {
        name: "included_fanpak0.pk3",
        root: "included_fanpak0",
        also: &["sg_pak0.pk3"],
    },
];

#[derive(Clone, Debug)]
pub struct ArchiveListing<'a> {
    pub archive: &'a str,
    pub members: Vec<&'a str>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct MapInput {
    pub map_id: String,
    pub archive: String,
    pub bsp_member: String,
    pub tex_member: String,
    pub dependency_members: Vec<(String, String)>,
    pub material_roots: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MapHashes {
    pub bsp_sha256: String,
    pub tex_sha256: String,
}

pub fn entry_name(raw: &str) -> Result<String, MapInputError> {
    let normalized = raw.replace('\\', "/");
    let normalized = normalized.trim_start_matches('/');
    if normalized.is_empty() || normalized.contains("../") || normalized.contains(':') {
        return Err(MapInputError::at("unsafe archive entry name", "", raw, ""));
    }
    Ok(normalized.to_owned())
}

pub fn select_snapshot(
    snapshot: &SourceSnapshot,
    expected_count: Option<usize>,
) -> Result<Vec<MapInput>, MapInputError> {
    let mut archives = Vec::new();
    for archive in snapshot.profile.archives() {
        if archive_lane(&archive.path).is_none() {
            continue;
        }
        let members = snapshot
            .members(Some(&archive.path))
            .map_err(|error| {
                let mut mapped = MapInputError::at(error.message, "", "", &archive.path);
                mapped.reason = error.reason;
                mapped
            })?
            .map(|entry| entry.original_name.as_str())
            .collect();
        archives.push(ArchiveListing {
            archive: &archive.path,
            members,
        });
    }
    select_maps(&archives, &DEFAULT_SPECS, expected_count)
}

pub fn select_maps(
    archives: &[ArchiveListing<'_>],
    specs: &[ArchiveSpec<'_>],
    expected_count: Option<usize>,
) -> Result<Vec<MapInput>, MapInputError> {
    let bound = bind(archives, specs)?;
    let listings: BTreeMap<_, _> = bound
        .iter()
        .map(|(spec, archive)| listing(archive).map(|members| (spec.name, members)))
        .collect::<Result<_, _>>()?;
    let by_name: HashMap<_, _> = bound
        .iter()
        .map(|&(spec, archive)| (spec.name, (spec, archive.archive)))
        .collect();
    let mut maps = BTreeMap::new();
    for (spec, archive) in &bound {
        let members = &listings[spec.name];
        let mut seen = HashSet::new();
        for (folded, original) in members {
            if !folded.starts_with("maps/") {
                continue;
            }
            let Some(stem) = folded.strip_suffix(".bsp") else {
                continue;
            };
            let map_id = last_part(stem);
            if !valid_map_id(map_id) {
                return Err(MapInputError::at(
                    "unsafe map identifier",
                    map_id,
                    original,
                    archive.archive,
                ));
            }
            if !seen.insert(map_id) {
                return Err(MapInputError::at(
                    "two BSPs have the same map id",
                    map_id,
                    original,
                    archive.archive,
                ));
            }
            let tex = members.get(&format!("{stem}.tex")).ok_or_else(|| {
                let expected = format!("{}.tex", &original[..original.len() - 4]);
                MapInputError::at(
                    "the .tex sidecar is missing",
                    map_id,
                    &expected,
                    archive.archive,
                )
            })?;
            maps.entry(map_id)
                .or_insert((*spec, archive.archive, original, tex));
        }
    }
    let subtrees: BTreeMap<_, _> = listings
        .iter()
        .map(|(&name, members)| {
            let (_, archive) = by_name[name];
            let dependencies: Vec<_> = members
                .iter()
                .filter(|(folded, _)| dependency_path(folded))
                .map(|(_, original)| (archive.to_owned(), original.clone()))
                .collect();
            (name, dependencies)
        })
        .collect();
    let maps = maps
        .into_iter()
        .map(|(map_id, (spec, archive, bsp, tex))| {
            let mut roots = vec![spec];
            for name in spec.also {
                let (other, _) = by_name.get(name).ok_or_else(|| {
                    MapInputError::at("a required material archive is missing", map_id, "", name)
                })?;
                roots.push(*other);
            }
            let dependency_members = roots
                .iter()
                .flat_map(|root| subtrees[root.name].iter().cloned())
                .collect();
            Ok(MapInput {
                map_id: map_id.to_owned(),
                archive: archive.to_owned(),
                bsp_member: bsp.clone(),
                tex_member: tex.clone(),
                dependency_members,
                material_roots: roots.iter().map(|root| root.root.to_owned()).collect(),
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
    if let Some(expected) = expected_count.filter(|&expected| expected != maps.len()) {
        return Err(MapInputError::general(format!(
            "expected {expected} maps, found {}",
            maps.len()
        )));
    }
    Ok(maps)
}

fn bind<'a, 'b>(
    archives: &'a [ArchiveListing<'a>],
    specs: &[ArchiveSpec<'b>],
) -> Result<Vec<(ArchiveSpec<'b>, &'a ArchiveListing<'a>)>, MapInputError> {
    let specs_by_name: HashMap<_, _> = specs
        .iter()
        .map(|spec| (spec.name.to_lowercase(), *spec))
        .collect();
    let mut seen = HashSet::new();
    let mut bound = Vec::new();
    for archive in archives {
        let filename = last_part(archive.archive).to_lowercase();
        if let Some(&spec) = specs_by_name.get(&filename) {
            if !seen.insert(filename) {
                return Err(MapInputError::at(
                    "two archives have the same file name",
                    "",
                    "",
                    archive.archive,
                ));
            }
            bound.push((spec, archive));
        }
    }
    for spec in specs {
        if !seen.contains(&spec.name.to_lowercase()) {
            return Err(MapInputError::at(
                "a required archive is missing",
                "",
                "",
                spec.name,
            ));
        }
    }
    Ok(bound)
}

fn listing(archive: &ArchiveListing<'_>) -> Result<BTreeMap<String, String>, MapInputError> {
    let mut members = BTreeMap::new();
    for &raw in &archive.members {
        if raw.ends_with('/') {
            continue;
        }
        let name = entry_name(raw)?;
        if members.insert(name.to_lowercase(), name.clone()).is_some() {
            return Err(MapInputError::at(
                "two members fold to the same name",
                "",
                &name,
                archive.archive,
            ));
        }
    }
    Ok(members)
}

pub(super) fn dependency_path(path: &str) -> bool {
    DEPENDENCY_PREFIXES
        .iter()
        .any(|prefix| path.starts_with(prefix))
        || (path.starts_with("maps/") && is_image(path))
}

pub(super) fn is_image(path: &str) -> bool {
    IMAGE_EXTENSIONS.iter().any(|suffix| path.ends_with(suffix))
}

#[must_use]
pub fn archive_lane(archive: &str) -> Option<&'static str> {
    let name = last_part(archive);
    DEFAULT_SPECS
        .iter()
        .find_map(|spec| spec.name.eq_ignore_ascii_case(name).then_some(spec.root))
}

#[must_use]
pub fn all_dependency_members(maps: &[MapInput]) -> Vec<(&str, &str)> {
    let distinct: BTreeSet<_> = maps
        .iter()
        .flat_map(|map| map.dependency_members.iter())
        .map(|(archive, name)| (archive.as_str(), name.as_str()))
        .collect();
    let mut rows: Vec<_> = distinct.into_iter().collect();
    rows.sort_by_cached_key(|&(archive, name)| (archive, name.to_lowercase(), name));
    rows
}

pub fn read_member(
    snapshot: &SourceSnapshot,
    archive: &str,
    member: &str,
) -> Result<Vec<u8>, SourceError> {
    let occurrence = snapshot.occurrence(archive, member)?;
    snapshot.read(occurrence, None)
}

pub fn read_map_files(
    snapshot: &SourceSnapshot,
    map: &MapInput,
) -> Result<(Vec<u8>, Vec<u8>), SourceError> {
    read_map_files_with(map, |archive, member| {
        read_member(snapshot, archive, member)
    })
}

pub fn read_map_files_with<E>(
    map: &MapInput,
    mut read: impl FnMut(&str, &str) -> Result<Vec<u8>, E>,
) -> Result<(Vec<u8>, Vec<u8>), E> {
    Ok((
        read(&map.archive, &map.bsp_member)?,
        read(&map.archive, &map.tex_member)?,
    ))
}

pub fn manifest_map_rows(
    maps: &[MapInput],
    hashes: &BTreeMap<String, MapHashes>,
    upstream_res: &str,
    loader_res: &str,
) -> Result<Vec<Value>, MapInputError> {
    validate_res_path(upstream_res, "upstream_res")?;
    validate_res_path(loader_res, "loader_res")?;
    let mut sorted: Vec<_> = maps.iter().collect();
    sorted.sort_by_key(|entry| &entry.map_id);
    sorted.into_iter().map(|map| {
        let id = &map.map_id;
        if !valid_map_id(id) {
            return Err(MapInputError::general(format!("unsafe map identifier: {id:?}")));
        }
        let sha = hashes.get(id).ok_or_else(|| MapInputError::general(format!("no hashes for map {id}")))?;
        if !is_sha256(&sha.bsp_sha256) || !is_sha256(&sha.tex_sha256) {
            return Err(MapInputError::general(format!("map {id}: bsp and tex hashes must be 64 lower-case hex digits")));
        }
        let archive = last_part(&map.archive);
        if archive.is_empty() || archive.contains(':') {
            return Err(MapInputError::at("archive name is not a file name", id, "", &map.archive));
        }
        let bsp = validate_res_path(&format!("{upstream_res}/{id}.bsp"), "bsp_path")?;
        let tex = validate_res_path(&format!("{upstream_res}/{id}.tex"), "tex_path")?;
        let material = map.material_roots.iter().map(|root| {
            validate_res_path(&format!("{upstream_res}/{root}"), "material root")
        }).collect::<Result<Vec<_>, _>>()?;
        let loader = validate_res_path(&format!("{loader_res}/{id}.gd"), "loader_resource")?;
        Ok(json!({
            "id": id, "status": "available", "errors": [], "archive": archive,
            "bsp_path": bsp, "bsp_sha256": sha.bsp_sha256, "tex_path": tex, "tex_sha256": sha.tex_sha256,
            "material_roots": material, "loader_resource": loader,
        }))
    }).collect()
}

fn validate_res_path(path: &str, what: &str) -> Result<String, MapInputError> {
    let relative = path
        .strip_prefix("res://")
        .ok_or_else(|| MapInputError::general(format!("{what} is not a res:// path: {path:?}")))?;
    if relative.contains(['\\', ':'])
        || relative
            .split('/')
            .any(|part| matches!(part, "" | "." | ".."))
    {
        return Err(MapInputError::general(format!(
            "{what} carries an absolute or traversing path: {path:?}"
        )));
    }
    Ok(path.to_owned())
}

fn last_part(path: &str) -> &str {
    path.rsplit_once(['/', '\\']).map_or(path, |(_, name)| name)
}

fn valid_map_id(map_id: &str) -> bool {
    !map_id.is_empty()
        && map_id
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}
