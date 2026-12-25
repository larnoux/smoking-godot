use std::collections::{BTreeSet, HashMap, HashSet};

use serde_json::{Value, json};

use crate::python_json::{Style, dumps};

use super::invocation::{
    Invocation, args, parse_file, run, staged_maps, texture_floors, write_atomically,
};
use super::results::survey_keys_path;
use super::toolchain::is_sha;
use super::{BakeRun, RunOptions, SHARED_KEYS, SURVEY_FILE, StageError, StagedRoot};

const SURVEY_KEYS_FORMAT: &str = "sg.maps.survey_keys/1";

#[derive(Debug)]
pub struct MapSurveyRun {
    pub run: BakeRun,
    pub document: Value,
}

impl MapSurveyRun {
    #[must_use]
    pub fn move_failed(&self) -> bool {
        self.run.tool_lines.iter().any(|line| {
            line.tag == "BAKEALL_FAILURE"
                && line.text.contains("cannot move")
                && line.text.contains("into place")
        })
    }
}

#[derive(Debug)]
pub struct SurveyUnion {
    pub keys: Vec<String>,
    pub shared_keys: Vec<u8>,
    pub document: Value,
    pub survey_bytes: Vec<u8>,
}

pub fn run_map_survey(
    staged: &StagedRoot,
    map: &str,
    options: RunOptions<'_>,
) -> Result<MapSurveyRun, StageError> {
    let ids = [map.to_owned()];
    staged_maps(staged, &ids)?;
    let mut invocation = Invocation::new("bake", "survey", &ids, "play");
    invocation.isolated = true;
    invocation.arguments = args(&["surveyall", map, "play"]);
    invocation.texture_floors = Some(texture_floors(staged, &ids));
    invocation.expected = vec![survey_keys_path(map)];
    let mut result = MapSurveyRun {
        run: run(staged, &invocation, options)?,
        document: json!({}),
    };
    if !result.run.ok {
        return Ok(result);
    }
    let Some(document) = parse_file(&staged.root.join(survey_keys_path(map))) else {
        result.run.fail("survey_keys_unreadable");
        return Ok(result);
    };
    if let Some(problem) = key_list_problem(&document, map) {
        result.run.fail(format!("survey_keys_invalid:{problem}"));
    } else {
        result.document = document;
    }
    Ok(result)
}

#[must_use]
pub fn key_list_problem(document: &Value, map: &str) -> Option<String> {
    parse(document, map).err()
}

pub fn survey_union(staged: &StagedRoot, maps: &[String]) -> Result<SurveyUnion, StageError> {
    let union = survey_union_from(&staged.manifest, maps, |map| {
        parse_file(&staged.root.join(survey_keys_path(map)))
    })?;
    write_atomically(&staged.root.join(SURVEY_FILE), &union.survey_bytes)?;
    write_atomically(&staged.root.join(SHARED_KEYS), &union.shared_keys)?;
    Ok(union)
}

pub fn survey_union_from(
    manifest: &Value,
    maps: &[String],
    mut read: impl FnMut(&str) -> Option<Value>,
) -> Result<SurveyUnion, StageError> {
    let wanted: BTreeSet<_> = maps.iter().map(String::as_str).collect();
    let order: Vec<_> = manifest["maps"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|row| row["status"].as_str() == Some("available"))
        .filter_map(|row| row["id"].as_str().filter(|id| wanted.contains(id)))
        .collect();
    let present: BTreeSet<_> = order.iter().copied().collect();
    let missing: Vec<_> = wanted.difference(&present).copied().collect();
    if !missing.is_empty() {
        return Err(StageError::new(
            "survey_union_map_missing",
            missing.join(", "),
        ));
    }
    let contents = combined(order, &mut read)?;
    let summary = summary(&contents)?;
    let document = json!({
        "profile": "play",
        "maps": contents.rows,
        "distinct_images": contents.images.len(),
        "duplicated_images": summary.shared.len(),
        "unique_image_bytes": summary.unique,
        "carried_image_bytes": summary.carried,
        "duplicated_unique_bytes": summary.duplicated_unique,
        "duplicated_carried_bytes": summary.duplicated_carried,
        "bundle_bytes": contents.bundle_bytes,
        "sharing": false,
    });
    let shared_keys = dumps(
        &json!({"keys": summary.shared}),
        Style {
            sorted: false,
            ascii: true,
            indent: None,
            compact: true,
        },
    )
    .map_err(|error| survey_encoding(&error))?
    .into_bytes();
    let survey_bytes = dumps(
        &document,
        Style {
            sorted: true,
            ascii: true,
            indent: Some(2),
            compact: false,
        },
    )
    .map_err(|error| survey_encoding(&error))?
    .into_bytes();
    let mut keys: Vec<_> = summary.shared.into_iter().map(str::to_owned).collect();
    keys.sort_unstable();
    Ok(SurveyUnion {
        keys,
        shared_keys,
        document,
        survey_bytes,
    })
}

#[derive(Default)]
struct Combined {
    images: Vec<Image>,
    bundle_bytes: i128,
    rows: Vec<Value>,
}

struct Image {
    key: String,
    bytes: i128,
    count: i128,
}

fn combined(
    order: Vec<&str>,
    read: &mut impl FnMut(&str) -> Option<Value>,
) -> Result<Combined, StageError> {
    let mut result = Combined::default();
    let mut indices = HashMap::new();
    for map in order {
        let reason = |problem: &str| {
            StageError::new("survey_union_keys_invalid", format!("{map}:{problem}"))
        };
        let document = read(map).ok_or_else(|| reason("unreadable"))?;
        let parsed = parse(&document, map).map_err(|problem| reason(&problem))?;
        for (key, bytes) in parsed.images {
            let id = *indices.entry(key.to_owned()).or_insert_with(|| {
                let index = result.images.len();
                result.images.push(Image {
                    key: key.to_owned(),
                    bytes: 0,
                    count: 0,
                });
                index
            });
            let image = &mut result.images[id];
            image.bytes = bytes;
            image.count += 1;
        }
        result.rows.push(json!({"map_id": map, "bytes": parsed.bundle_bytes,
            "textures": parsed.textures, "texture_bytes": parsed.texture_bytes, "write_us": parsed.write_us}));
        result.bundle_bytes = add(result.bundle_bytes, parsed.bundle_bytes)?;
    }
    Ok(result)
}

#[derive(Default)]
struct Summary<'a> {
    shared: Vec<&'a str>,
    unique: i128,
    carried: i128,
    duplicated_unique: i128,
    duplicated_carried: i128,
}

fn summary(contents: &Combined) -> Result<Summary<'_>, StageError> {
    let mut report = Summary::default();
    for image in &contents.images {
        let carried = image.bytes.checked_mul(image.count).ok_or_else(overflow)?;
        report.unique = add(report.unique, image.bytes)?;
        report.carried = add(report.carried, carried)?;
        if image.count > 1 {
            report.shared.push(image.key.as_str());
            report.duplicated_unique = add(report.duplicated_unique, image.bytes)?;
            report.duplicated_carried = add(report.duplicated_carried, carried)?;
        }
    }
    Ok(report)
}

struct KeyList<'a> {
    images: Vec<(&'a str, i128)>,
    textures: i128,
    texture_bytes: i128,
    bundle_bytes: i128,
    write_us: i128,
}

fn parse<'a>(document: &'a Value, map: &str) -> Result<KeyList<'a>, String> {
    if document["format"].as_str() != Some(SURVEY_KEYS_FORMAT) {
        return Err("format".to_owned());
    }
    if document["map_id"].as_str() != Some(map) {
        return Err(format!("map:{}", description(&document["map_id"])));
    }
    if document["profile"].as_str() != Some("play") {
        return Err(format!("profile:{}", description(&document["profile"])));
    }
    let rows = document["images"]
        .as_array()
        .ok_or_else(|| "images".to_owned())?;
    let mut images = Vec::with_capacity(rows.len());
    let mut seen = HashSet::new();
    let mut total = Some(0i128);
    for row in rows {
        let key = row["key"]
            .as_str()
            .filter(|key| is_sha(key))
            .ok_or_else(|| "images".to_owned())?;
        let bytes = integer(&row["bytes"])
            .filter(|&bytes| bytes >= 0)
            .ok_or_else(|| "images".to_owned())?;
        seen.insert(key);
        images.push((key, bytes));
        total = total.and_then(|total| total.checked_add(bytes));
    }
    if seen.len() != images.len() {
        return Err("images_duplicated".to_owned());
    }
    let field = |name: &str| integer(&document[name]).ok_or_else(|| name.to_owned());
    let textures = field("textures")?;
    let texture_bytes = field("texture_bytes")?;
    let bundle_bytes = field("bundle_bytes")?;
    let write_us = field("write_us")?;
    if usize::try_from(textures).ok() != Some(images.len()) || total != Some(texture_bytes) {
        return Err("counts".to_owned());
    }
    Ok(KeyList {
        images,
        textures,
        texture_bytes,
        bundle_bytes,
        write_us,
    })
}

fn integer(value: &Value) -> Option<i128> {
    value.as_number()?.as_str().parse().ok()
}

fn description(value: &Value) -> String {
    if value.is_null() {
        "None".to_owned()
    } else {
        value
            .as_str()
            .map_or_else(|| value.to_string(), str::to_owned)
    }
}

fn add(first: i128, second: i128) -> Result<i128, StageError> {
    first.checked_add(second).ok_or_else(overflow)
}

fn overflow() -> StageError {
    StageError::new("survey_union_keys_invalid", "bytes out of range")
}

fn survey_encoding(error: &crate::python_json::Error) -> StageError {
    StageError::new("survey_union_keys_invalid", error.to_string())
}
