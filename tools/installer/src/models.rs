mod catalogue;
mod glb;
mod inputs;
mod md3;
mod metadata;
mod textures;
mod validation;

use std::collections::BTreeMap;

use serde_json::Value;
use thiserror::Error;

use crate::python_json::{self, Style};

pub use inputs::{Converted, from_snapshot};
pub use validation::{kind, validate};

const MODEL_DIR: &str = "asset_catalogue/models/";
const GLB_DIR: &str = "asset_catalogue/glb/";
const TEXTURE_DIR: &str = "asset_catalogue/textures/";
const MODEL_ALIAS: &str = "res://assets/_restricted_derivatives/asset_catalogue/models/";
const GLB_ALIAS: &str = "res://assets/_restricted_derivatives/asset_catalogue/glb/";
const TEXTURE_ALIAS: &str = "res://assets/_restricted_upstream/asset_catalogue/textures/";

#[derive(Debug, Error)]
pub enum Error {
    #[error("the run was cancelled")]
    Cancelled,
    #[error(transparent)]
    Source(#[from] crate::source::SourceError),
    #[error("{0}")]
    Format(String),
    #[error("model size exceeds the format or address space")]
    Size,
    #[error("model JSON is invalid: {0}")]
    Json(#[from] serde_json::Error),
    #[error("could not encode model JSON: {0}")]
    PythonJson(#[from] python_json::Error),
}

#[derive(Clone, Copy)]
pub struct Archive<'a> {
    pub path: &'a str,
    pub sha256: &'a str,
    pub members: &'a [Member<'a>],
}

#[derive(Clone, Copy)]
pub struct Member<'a> {
    pub path: &'a str,
    pub bytes: &'a [u8],
}

#[derive(Clone, Copy)]
pub struct Options<'a> {
    pub fps: f64,
    pub whole_payloads: &'a [&'a str],
}

pub struct Catalogue {
    pub files: BTreeMap<String, Vec<u8>>,
}

#[derive(Clone, Copy)]
pub struct SelectedTexture<'a> {
    pub surface: &'a str,
    pub filename: &'a str,
    pub bytes: &'a [u8],
}

#[derive(Clone, Copy)]
pub struct GeometryInput<'a> {
    pub md3: &'a [u8],
    pub installed_payload: &'a str,
    pub keep_whole: bool,
    pub fps: f64,
    pub textures: &'a [SelectedTexture<'a>],
}

pub struct Geometry {
    pub payload: Vec<u8>,
    pub glb: Vec<u8>,
    pub frames: usize,
    pub tags: usize,
    pub materials_embedded: usize,
}

pub fn build(
    archives: &[Archive<'_>],
    options: Options<'_>,
    embed_tga: impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
) -> Result<Catalogue, Error> {
    catalogue::build(archives, options, embed_tga, |_, _| Ok(()))
}

pub fn convert_geometry(
    input: GeometryInput<'_>,
    mut embed_tga: impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
) -> Result<Geometry, Error> {
    let model = md3::parse(input.md3)?;
    let payload = model.payload(input.keep_whole)?;
    let (glb, materials_embedded) = glb::export(
        &model,
        input.installed_payload,
        input.fps,
        input.textures,
        &mut embed_tga,
    )?;
    Ok(Geometry {
        payload,
        glb,
        frames: model.frames.len(),
        tags: model.tag_count,
        materials_embedded,
    })
}

fn compact(value: &Value) -> Result<Vec<u8>, Error> {
    Ok(python_json::dumps(
        value,
        Style {
            sorted: false,
            ascii: true,
            indent: None,
            compact: true,
        },
    )?
    .into_bytes())
}

fn pretty(value: &Value) -> Result<Vec<u8>, Error> {
    let mut result = python_json::dumps(
        value,
        Style {
            sorted: true,
            ascii: true,
            indent: Some(2),
            compact: false,
        },
    )?
    .into_bytes();
    result.push(b'\n');
    Ok(result)
}

fn basename(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or_default()
}

fn directory(path: &str) -> &str {
    path.rsplit_once('/').map_or("", |(directory, _)| directory)
}

fn suffix(path: &str) -> &str {
    let name = basename(path);
    let Some((stem, extension)) = name.rsplit_once('.') else {
        return "";
    };
    if stem.is_empty() || extension.is_empty() {
        return "";
    }
    &name[stem.len()..]
}

fn path_stem(path: &str) -> &str {
    let name = basename(path);
    &name[..name.len() - suffix(name).len()]
}
