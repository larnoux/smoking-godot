use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::{basename, directory, path_stem};

pub(super) fn category(path: &str) -> &'static str {
    if path.contains("/wq3_players/") || path.contains("/players/") {
        "character"
    } else if path.contains("/weapons") || path.contains("/weaphits/") {
        "weapon"
    } else if ["/mapobjects/", "/furniture/", "/misc/", "/powerups/"]
        .iter()
        .any(|part| path.contains(part))
    {
        "prop"
    } else {
        "other"
    }
}

pub(super) fn latin1(data: &[u8]) -> String {
    data.iter().copied().map(char::from).collect()
}

pub(super) fn source_lines(text: &str) -> impl Iterator<Item = &str> {
    text.split([
        '\n', '\r', '\u{0b}', '\u{0c}', '\u{1c}', '\u{1d}', '\u{1e}', '\u{85}',
    ])
}

pub(super) fn whitespace(character: char) -> bool {
    character.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&character)
}

pub(super) fn clips(
    bytes: &[u8],
    config_path: &str,
    basename: &str,
    frame_count: usize,
    warnings: &mut Vec<String>,
) -> Option<Vec<Value>> {
    let text = latin1(bytes);
    let prefixes: &[&str] = match basename {
        "lower" => &["BOTH_", "LEGS_"],
        "upper" => &["BOTH_", "TORSO_"],
        _ => &[],
    };
    let limit = i64::try_from(frame_count).unwrap_or(i64::MAX);
    let mut accepted = Vec::new();
    let mut malformed = 0;
    let mut wrong_group = 0;
    let mut ranges = Vec::new();
    for line in source_lines(&text) {
        let (fields, comment) = line.split_once("//").unwrap_or((line, ""));
        let fields: Vec<_> = fields
            .split(whitespace)
            .filter(|field| !field.is_empty())
            .collect();
        let [first, count, loop_frames, fps] = fields.as_slice() else {
            continue;
        };
        let [Some(first), Some(count), Some(loop_frames), Some(fps)] =
            [first, count, loop_frames, fps].map(|field| integer(field))
        else {
            malformed += 1;
            continue;
        };
        let name = comment.trim_matches(whitespace);
        let name = if name.is_empty() {
            format!("raw_{first}_{count}")
        } else {
            name.to_owned()
        };
        let count64 = count.unsigned_abs();
        let end = i128::from(first) + i128::from(count64);
        if !prefixes.iter().any(|prefix| name.starts_with(prefix)) {
            wrong_group += 1;
        } else if first < 0 || end > i128::from(limit) {
            ranges.push(format!(
                "Dropped clip {name}: frame range {first}..{} exceeds {limit} frames",
                end - 1
            ));
        } else {
            accepted.push(json!({"name": name, "first_frame": first, "num_frames": count64, "loop_frames": loop_frames, "fps": fps, "metadata_source": config_path, "reverse": count < 0}));
        }
    }
    if malformed > 0 {
        warnings.push(format!("Dropped {malformed} animation.cfg row(s) with invalid numeric metadata in {config_path}"));
    }
    if wrong_group > 0 {
        warnings.push(format!(
            "Dropped {wrong_group} animation clip(s): group does not apply to {basename}"
        ));
    }
    for warning in ranges {
        if !warnings.contains(&warning) {
            warnings.push(warning);
        }
    }
    if accepted.is_empty() {
        warnings.push("No validated named animation.cfg rows apply to this individual part; use raw-frame inspection.".to_owned());
        None
    } else {
        Some(accepted)
    }
}

fn integer(field: &str) -> Option<i64> {
    if field.contains('_') {
        let digits = field.strip_prefix(['-', '+']).unwrap_or(field);
        if !digits
            .split('_')
            .all(|item| !item.is_empty() && item.bytes().all(|byte| byte.is_ascii_digit()))
        {
            return None;
        }
        field.replace('_', "").parse().ok()
    } else {
        field.parse().ok()
    }
}

pub(super) fn assemblies(entries: &[Value]) -> Vec<Value> {
    let mut groups = BTreeMap::<_, [Option<&Value>; 3]>::new();
    for entry in entries {
        if entry["format"] != "md3" {
            continue;
        }
        let (Some(package), Some(path)) =
            (entry["package"].as_str(), entry["source_path"].as_str())
        else {
            continue;
        };
        let lower = path.to_lowercase();
        let part = match path_stem(&lower) {
            "lower" => 0,
            "upper" => 1,
            "head" => 2,
            _ => continue,
        };
        groups
            .entry((package, directory(&lower).to_owned()))
            .or_default()[part] = Some(entry);
    }
    groups.into_iter().filter_map(|((package, directory), parts)| {
        let [Some(lower), Some(upper), Some(head)] = parts else {
            return None;
        };
        if !has_tag(lower, "tag_torso") || !has_tag(upper, "tag_head") {
            return None;
        }
        let variants = skin_variants([("lower", lower), ("upper", upper), ("head", head)]);
        Some(json!({
            "id": format!("assembly:{package}::{directory}"),
            "label": format!("{} multipart character", basename(&directory)),
            "parts": [
                {"entry_id": lower["id"], "parent_part_id": null, "parent_tag": null},
                {"entry_id": upper["id"], "parent_part_id": lower["id"], "parent_tag": "tag_torso"},
                {"entry_id": head["id"], "parent_part_id": upper["id"], "parent_tag": "tag_head"},
            ],
            "skin_variants": variants,
        }))
    }).collect()
}

fn has_tag(entry: &Value, tag: &str) -> bool {
    entry["tag_names"]
        .as_array()
        .is_some_and(|names| names.iter().any(|name| name == tag))
}

fn skin_variants(parts: [(&str, &Value); 3]) -> Vec<Value> {
    let mut variants = BTreeMap::<String, BTreeMap<&str, Vec<&str>>>::new();
    for (part, entry) in parts {
        let prefix = format!("{part}_");
        for skin in entry["skins"].as_array().into_iter().flatten() {
            if let Some(path) = skin["source_path"].as_str() {
                let stem = path_stem(path);
                if stem.to_lowercase().starts_with(&prefix) {
                    variants
                        .entry(stem[prefix.len()..].to_owned())
                        .or_default()
                        .entry(part)
                        .or_default()
                        .push(path);
                }
            }
        }
    }
    variants
        .into_iter()
        .map(|(name, parts)| json!({"name": name, "parts": parts}))
        .collect()
}
