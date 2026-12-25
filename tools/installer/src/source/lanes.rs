use thiserror::Error;

use super::is_normalized_rel_path;

pub const PKG: &str = "pkg:";
pub const DERIVED: &str = "derived:";
pub const MAP: &str = "map:";
pub const MEMBER_SEPARATOR: &str = "::";
pub const UPSTREAM: &str = "res://assets/_restricted_upstream/";
pub const DERIVATIVES: &str = "res://assets/_restricted_derivatives/";
pub const CATALOGUE_LANE: &str = "asset_catalogue";
pub const CATALOGUE_TEXTURES: &str = "asset_catalogue/textures/";
pub const MAPS_LANE: &str = "maps";
pub const DERIVED_LANES: [&str; 2] = [CATALOGUE_LANE, MAPS_LANE];
pub const ARCHIVE_LANES: [(&str, &str); 2] = [
    ("smokinguns/sg_pak0.pk3", "sg_pak0"),
    ("smokinguns/included_fanpak0.pk3", "included_fanpak0"),
];
pub const ALIASES: [(&str, &str); 4] = [
    (
        "res://assets/_restricted_upstream/asset_catalogue/textures/",
        "derived:asset_catalogue/textures/",
    ),
    (
        "res://assets/_restricted_upstream/included_fanpak0/",
        "pkg:smokinguns/included_fanpak0.pk3::",
    ),
    (
        "res://assets/_restricted_upstream/sg_pak0/",
        "pkg:smokinguns/sg_pak0.pk3::",
    ),
    (
        "res://assets/_restricted_derivatives/asset_catalogue/",
        "derived:asset_catalogue/",
    ),
];

#[derive(Clone, Debug, Error, PartialEq, Eq)]
#[error("{reason}: {text:?}")]
pub struct LaneError {
    pub reason: &'static str,
    pub text: String,
}

impl LaneError {
    fn for_text(reason: &'static str, text: &str) -> Self {
        Self {
            reason,
            text: text.to_owned(),
        }
    }
}

#[must_use]
pub fn archive_lane(archive: &str) -> Option<&'static str> {
    ARCHIVE_LANES
        .iter()
        .find_map(|&(path, lane)| (path == archive).then_some(lane))
}

pub fn member_asset_id(archive: &str, member: &str) -> Result<String, LaneError> {
    if archive_lane(archive).is_none() {
        return Err(LaneError::for_text("no_lane", archive));
    }
    let member = normalized(member, "invalid_asset_id", member)?;
    Ok(format!("{PKG}{archive}{MEMBER_SEPARATOR}{member}"))
}

pub fn derived_asset_id(path: &str) -> Result<String, LaneError> {
    if !in_derived_lane(path) {
        return Err(LaneError::for_text("no_lane", path));
    }
    Ok(format!(
        "{DERIVED}{}",
        normalized(path, "invalid_asset_id", path)?
    ))
}

pub fn map_asset_id(map_id: &str) -> Result<String, LaneError> {
    let asset = format!("{MAP}{map_id}");
    map_id_of(&asset)?;
    Ok(asset)
}

pub fn map_id_of(asset_id: &str) -> Result<&str, LaneError> {
    asset_id
        .strip_prefix(MAP)
        .filter(|id| {
            !id.is_empty()
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
        })
        .ok_or_else(|| LaneError::for_text("invalid_asset_id", asset_id))
}

pub fn output_path(asset_id: &str) -> Result<String, LaneError> {
    if let Some(path) = asset_id.strip_prefix(DERIVED) {
        if !in_derived_lane(path) {
            return Err(LaneError::for_text("no_lane", asset_id));
        }
        return Ok(normalized(path, "invalid_asset_id", asset_id)?.to_owned());
    }
    if let Some((archive, member)) = asset_id
        .strip_prefix(PKG)
        .and_then(|path| path.split_once(MEMBER_SEPARATOR))
    {
        let lane = archive_lane(archive).ok_or_else(|| LaneError::for_text("no_lane", asset_id))?;
        return Ok(format!(
            "{lane}/{}",
            normalized(member, "invalid_asset_id", asset_id)?
        ));
    }
    Err(LaneError::for_text("invalid_asset_id", asset_id))
}

pub fn legacy_path(asset_id: &str) -> Result<String, LaneError> {
    let path = output_path(asset_id)?;
    if asset_id.starts_with(DERIVED) && path.starts_with("maps/") {
        return Err(LaneError::for_text("no_lane", asset_id));
    }
    let root = if asset_id.starts_with(PKG) || path.starts_with(CATALOGUE_TEXTURES) {
        UPSTREAM
    } else {
        DERIVATIVES
    };
    Ok(format!("{root}{path}"))
}

pub fn asset_id_for_legacy_path(path: &str) -> Result<String, LaneError> {
    for (legacy, prefix) in ALIASES {
        if let Some(rest) = path.strip_prefix(legacy) {
            let rest = rest.to_ascii_lowercase();
            return Ok(format!(
                "{prefix}{}",
                normalized(&rest, "invalid_alias", path)?
            ));
        }
    }
    Err(LaneError::for_text("no_lane", path))
}

fn in_derived_lane(path: &str) -> bool {
    path.split_once('/')
        .is_some_and(|(lane, _)| DERIVED_LANES.contains(&lane))
}

fn normalized<'a>(path: &'a str, reason: &'static str, whole: &str) -> Result<&'a str, LaneError> {
    if is_normalized_rel_path(path) {
        Ok(path)
    } else {
        Err(LaneError::for_text(reason, whole))
    }
}
