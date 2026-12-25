use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::hash::Hash;

use serde_json::Value;

use crate::source::{ProfileArchive, lanes};

use super::{RecordError, compute_generation_id, compute_source_digest, noncanonical, pointer};

pub(super) fn validate(name: &str, document: &Value) -> Result<(), RecordError> {
    match name {
        "source_profile" => unique(
            array(&document["archives"]),
            |entry| text(&entry["path"]),
            "/archives",
        ),
        "source_snapshot" => snapshot(document),
        "artifact" => artifact(document),
        "registration" => registration(document),
        _ => Ok(()),
    }
}

fn snapshot(document: &Value) -> Result<(), RecordError> {
    let rows = array(&document["archives"]);
    unique(rows, |archive| text(&archive["path"]), "/archives")?;
    let archives: Vec<_> = rows
        .iter()
        .map(|archive| ProfileArchive {
            path: text(&archive["path"]).to_owned(),
            size: archive["size"].as_u64().unwrap_or_default(),
            sha256: text(&archive["sha256"]).to_owned(),
        })
        .collect();
    let expected = compute_source_digest(
        text(&document["profile_id"]),
        document["profile_version"].as_u64().unwrap_or_default(),
        &archives,
    )
    .map_err(noncanonical)?;
    if document["source_digest"] != expected {
        return Err(RecordError::new("source_digest_mismatch", "/source_digest"));
    }
    Ok(())
}

fn artifact(document: &Value) -> Result<(), RecordError> {
    let outputs = array(&document["outputs"]);
    let assets = array(&document["assets"]);
    sorted(outputs, |output| text(&output["path"]), "/outputs")?;
    sorted(assets, |asset| text(&asset["id"]), "/assets")?;
    sorted(array(&document["reads"]), text, "/reads")?;
    sorted(
        array(&document["dependencies"]),
        |dependency| text(&dependency["node"]),
        "/dependencies",
    )?;
    let output_paths = outputs.iter().map(|entry| text(&entry["path"])).collect();
    check_assets(assets, &output_paths, false)?;
    contained_assets(assets, outputs)
}

fn registration(document: &Value) -> Result<(), RecordError> {
    let files = array(&document["files"]);
    let assets = array(&document["assets"]);
    let unavailable = array(&document["unavailable"]);
    sorted(array(&document["capabilities"]), text, "/capabilities")?;
    sorted(
        array(&document["builds"]),
        |build| (text(&build["module_id"]), text(&build["node_id"])),
        "/builds",
    )?;
    sorted(files, |file| text(&file["path"]), "/files")?;
    sorted(assets, |asset| text(&asset["id"]), "/assets")?;
    sorted(unavailable, |asset| text(&asset["id"]), "/unavailable")?;
    let asset_ids: HashSet<_> = assets.iter().map(|asset| text(&asset["id"])).collect();
    for (index, entry) in unavailable.iter().enumerate() {
        if asset_ids.contains(text(&entry["id"])) {
            return Err(RecordError::new(
                "duplicate_entry",
                &pointer("/unavailable", index),
            ));
        }
    }
    let output_paths = files.iter().map(|entry| text(&entry["path"])).collect();
    check_assets(assets, &output_paths, true)?;
    if document["generation_id"] != compute_generation_id(document)? {
        return Err(RecordError::new("generation_id_mismatch", "/generation_id"));
    }
    Ok(())
}

fn sorted<'a, K: Ord>(
    items: &'a [Value],
    key: impl Fn(&'a Value) -> K,
    path: &str,
) -> Result<(), RecordError> {
    for (index, pair) in items.windows(2).enumerate() {
        let reason = match key(&pair[1]).cmp(&key(&pair[0])) {
            Ordering::Less => "not_sorted",
            Ordering::Equal => "duplicate_entry",
            Ordering::Greater => continue,
        };
        return Err(RecordError::new(reason, &pointer(path, index + 1)));
    }
    Ok(())
}

fn unique<'a, K: Eq + Hash>(
    items: &'a [Value],
    key: impl Fn(&'a Value) -> K,
    path: &str,
) -> Result<(), RecordError> {
    let mut seen = HashSet::new();
    for (index, item) in items.iter().enumerate() {
        if !seen.insert(key(item)) {
            return Err(RecordError::new("duplicate_entry", &pointer(path, index)));
        }
    }
    Ok(())
}

fn check_assets(
    assets: &[Value],
    outputs: &HashSet<&str>,
    local_dependencies: bool,
) -> Result<(), RecordError> {
    for (index, asset) in assets.iter().enumerate() {
        let path = pointer("/assets", index);
        sorted(
            array(&asset["capabilities"]),
            text,
            &pointer(&path, "capabilities"),
        )?;
        check_links(
            array(&asset["outputs"]),
            outputs,
            &pointer(&path, "outputs"),
        )?;
        if !local_dependencies {
            unique(
                array(&asset["depends_on"]),
                text,
                &pointer(&path, "depends_on"),
            )?;
        }
    }
    if local_dependencies {
        let ids = assets.iter().map(|asset| text(&asset["id"])).collect();
        for (index, asset) in assets.iter().enumerate() {
            check_links(
                array(&asset["depends_on"]),
                &ids,
                &pointer(&pointer("/assets", index), "depends_on"),
            )?;
        }
    }
    Ok(())
}

fn check_links(links: &[Value], targets: &HashSet<&str>, path: &str) -> Result<(), RecordError> {
    for (index, link) in links.iter().enumerate() {
        if !targets.contains(text(link)) {
            return Err(RecordError::new(
                "dangling_reference",
                &pointer(path, index),
            ));
        }
    }
    Ok(())
}

fn contained_assets(assets: &[Value], outputs: &[Value]) -> Result<(), RecordError> {
    let kinds: HashMap<_, _> = outputs
        .iter()
        .map(|output| (text(&output["path"]), text(&output["kind"])))
        .collect();
    let sharing = output_owners(assets);
    for (index, asset) in assets.iter().enumerate() {
        let contained = asset["kind"] == "map";
        let id = text(&asset["id"]);
        let invalid = || RecordError::new("contained_asset_invalid", &pointer("/assets", index));
        if id.starts_with(lanes::MAP) && !contained {
            return Err(invalid());
        }
        if contained {
            let [output] = array(&asset["outputs"]) else {
                return Err(invalid());
            };
            let output = text(output);
            if lanes::map_id_of(id).is_err()
                || kinds.get(output) != Some(&"map_pack")
                || !array(&asset["depends_on"]).is_empty()
            {
                return Err(invalid());
            }
            let Some(&slot) = sharing.by_path.get(output) else {
                return Err(invalid());
            };
            let owners = &sharing.entries[slot].owners;
            if owners.is_empty()
                || (owners.len() == 1 && assets[owners[0]]["capabilities"] != asset["capabilities"])
            {
                return Err(invalid());
            }
        }
    }
    for entry in sharing.entries {
        if let Some(&second) = entry.namers.get(1)
            && (kinds.get(entry.path) != Some(&"map_pack") || entry.owners.len() != 1)
        {
            return Err(RecordError::new(
                "shared_output_not_container",
                &pointer("/assets", second),
            ));
        }
    }
    Ok(())
}

struct Sharing<'a> {
    by_path: HashMap<&'a str, usize>,
    entries: Vec<OutputOwners<'a>>,
}

struct OutputOwners<'a> {
    path: &'a str,
    namers: Vec<usize>,
    owners: Vec<usize>,
}

fn output_owners(assets: &[Value]) -> Sharing<'_> {
    let mut sharing = Sharing {
        by_path: HashMap::new(),
        entries: Vec::new(),
    };
    for (index, asset) in assets.iter().enumerate() {
        let mut paths = HashSet::new();
        for output in array(&asset["outputs"]) {
            let path = text(output);
            if paths.insert(path) {
                let slot = *sharing.by_path.entry(path).or_insert_with(|| {
                    let slot = sharing.entries.len();
                    sharing.entries.push(OutputOwners {
                        path,
                        namers: Vec::new(),
                        owners: Vec::new(),
                    });
                    slot
                });
                let entry = &mut sharing.entries[slot];
                entry.namers.push(index);
                if asset["kind"] != "map" {
                    entry.owners.push(index);
                }
            }
        }
    }
    sharing
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

fn array(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}
