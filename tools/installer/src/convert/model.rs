use std::collections::{BTreeMap, BTreeSet};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Instant;

use serde_json::{Value, json};

use crate::canonical::{sha256_bytes, sha256_file};
use crate::cli::{Context, ConvertArgs, Error};
use crate::models::{self, Archive, Catalogue, Member, Options};
use crate::source::worker::{self, Member as ArchiveMember};
use crate::texture::tga_to_png;

use super::{basename, emit_asset, io_error, push, seconds, stem, subdirectory, write_output};

const MODEL_HELPER: &str = "Rust MD3 catalogue conversion";
const EXPORT_HELPER: &str = "Rust GLB export with native texture decoding";
const MODEL_LIMIT: u64 = 96 * 1024 * 1024;
const IMAGE_LIMIT: u64 = 48 * 1024 * 1024;
const METADATA_LIMIT: u64 = 1024 * 1024;
const TOTAL_LIMIT: u64 = 256 * 1024 * 1024;
const MODEL_SUFFIXES: [&str; 12] = [
    ".md3", ".obj", ".md2", ".mdc", ".md4", ".md5mesh", ".ase", ".3ds", ".lwo", ".iqm", ".fbx",
    ".dae",
];
const IMAGE_SUFFIXES: [&str; 4] = [".tga", ".jpg", ".jpeg", ".png"];
const MANIFEST: &str = "asset_catalogue/manifest.json";
const INDEX: &str = "asset_catalogue/glb/glb-index.json";
const PNG_SIGNATURE: &[u8] = b"\x89PNG\r\n\x1a\n";

struct Candidate {
    entry: ArchiveMember,
    folded: String,
    bytes: Option<Vec<u8>>,
}

impl Candidate {
    fn is_image(&self) -> bool {
        has_suffix(&self.folded, &IMAGE_SUFFIXES)
    }
}

fn has_suffix(path: &str, suffixes: &[&str]) -> bool {
    suffixes.iter().any(|suffix| path.ends_with(suffix))
}

fn metadata_wanted(path: &str, model: &str) -> bool {
    let (folder, name) = model.rsplit_once('/').unwrap_or(("", model));
    let (parent, leaf) = path.rsplit_once('/').unwrap_or(("", path));
    if !path.starts_with(&format!("{folder}/")) {
        return false;
    }
    if parent == folder && leaf == "animation.cfg" {
        return true;
    }
    path.strip_suffix(".skin").is_some() && {
        let name = stem(name);
        let skin = stem(leaf);
        skin == name
            || skin
                .strip_prefix(name)
                .is_some_and(|tail| tail.starts_with('_'))
    }
}

fn inventory(
    source: &Path,
    selected: &ArchiveMember,
    ctx: &Context<'_>,
) -> Result<Vec<Candidate>, Error> {
    let rows = worker::list_members(source)?;
    let packages: BTreeSet<_> = rows
        .iter()
        .filter(|row| {
            let path = row.name.to_lowercase();
            has_suffix(&path, &MODEL_SUFFIXES)
        })
        .map(|row| row.archive.clone())
        .collect();
    let mut markers = BTreeSet::from([selected.archive.clone()]);
    let mut inputs = Vec::new();
    let mut selected_found = false;
    let mut remaining = TOTAL_LIMIT;
    let target = selected.name.to_lowercase();
    for row in rows {
        ctx.checkpoint()?;
        if !packages.contains(&row.archive) {
            continue;
        }
        let folded = row.name.to_lowercase();
        let selected_row = !selected_found && row == *selected;
        let bytes = if selected_row {
            selected_found = true;
            Some(worker::read_member(
                source,
                selected,
                remaining.min(MODEL_LIMIT),
            )?)
        } else if row.archive == selected.archive && metadata_wanted(&folded, &target) {
            Some(worker::read_member(
                source,
                &row,
                remaining.min(METADATA_LIMIT),
            )?)
        } else {
            if !has_suffix(&folded, &IMAGE_SUFFIXES)
                && (!has_suffix(&folded, &MODEL_SUFFIXES) || !markers.insert(row.archive.clone()))
            {
                continue;
            }
            None
        };
        remaining -= bytes.as_ref().map_or(0, |data| data.len() as u64);
        inputs.push(Candidate {
            entry: row,
            folded,
            bytes,
        });
    }
    if !selected_found {
        return Err(Error::new(
            4,
            "catalogue_entry_failed",
            format!("catalogue did not convert {}", selected.asset_id()),
        ));
    }
    enforce_total(&inputs)?;
    Ok(inputs)
}

fn enforce_total(inputs: &[Candidate]) -> Result<u64, Error> {
    let total = inputs
        .iter()
        .filter_map(|item| item.bytes.as_ref())
        .fold(0_u64, |size, bytes| size.saturating_add(bytes.len() as u64));
    if total > TOTAL_LIMIT {
        return Err(Error::new(
            3,
            "member_too_large",
            "proof model and companions exceed the input byte budget",
        ));
    }
    Ok(total)
}

fn collect_catalogue(inputs: &[Candidate], discover: bool) -> Result<Catalogue, models::Error> {
    let mut packages = BTreeMap::<&str, Vec<Member<'_>>>::new();
    for item in inputs {
        if !discover && item.is_image() && item.bytes.is_none() {
            continue;
        }
        packages
            .entry(&item.entry.archive)
            .or_default()
            .push(Member {
                path: &item.entry.name,
                bytes: item.bytes.as_deref().unwrap_or_default(),
            });
    }
    let archives: Vec<_> = packages
        .iter()
        .map(|(&path, members)| Archive {
            path,
            sha256: "",
            members,
        })
        .collect();
    models::build(
        &archives,
        Options {
            fps: 20.0,
            whole_payloads: &[],
        },
        |bytes| {
            if discover {
                Ok(Vec::new())
            } else {
                tga_to_png(bytes).map_err(|error| error.to_string())
            }
        },
    )
}

fn find_row(catalogue: &Catalogue, path: &str, key: &str, id: &str) -> Option<Value> {
    let manifest: Value = serde_json::from_slice(catalogue.files.get(path)?).ok()?;
    manifest["entries"]
        .as_array()?
        .iter()
        .find(|row| row[key] == id)
        .cloned()
}

fn select_textures(
    inputs: &mut [Candidate],
    entry: &Value,
    source: &Path,
    ctx: &Context<'_>,
) -> Result<(), Error> {
    let images: BTreeSet<_> = entry["texture_provenance"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|row| Some((row["package"].as_str()?, row["source_path"].as_str()?)))
        .collect();
    let mut bytes = enforce_total(inputs)?;
    let mut found = BTreeSet::new();
    for item in inputs.iter_mut().rev() {
        let key = (item.entry.archive.as_str(), item.folded.as_str());
        if item.is_image()
            && images.contains(&key)
            && found.insert((key.0.to_owned(), key.1.to_owned()))
        {
            ctx.checkpoint()?;
            let remain = TOTAL_LIMIT.saturating_sub(bytes).min(IMAGE_LIMIT);
            let data = worker::read_member(source, &item.entry, remain)?;
            bytes = bytes.saturating_add(data.len() as u64);
            item.bytes = Some(data);
        }
    }
    Ok(())
}

fn catalogue_pass(
    args: &ConvertArgs,
    ctx: &Context<'_>,
    report: &mut Value,
    selected: &ArchiveMember,
) -> Result<(Vec<Candidate>, Value), Error> {
    let start = Instant::now();
    let asset = selected.asset_id();
    emit_asset(ctx, "model", &asset, "catalogue_convert", Some(0))?;
    let mut inputs = inventory(&args.source, selected, ctx)?;
    let catalogue = collect_catalogue(&inputs, true);
    let exit_code = u8::from(catalogue.is_err());
    push(
        report,
        "steps",
        json!({"name": "catalogue-convert", "seconds": seconds(start),
        "exit_code": exit_code, "helper": MODEL_HELPER}),
    );
    let catalogue =
        catalogue.map_err(|error| Error::new(4, "catalogue_failed", error.to_string()))?;
    let entry = find_row(&catalogue, MANIFEST, "id", &asset)
        .filter(|row| {
            matches!(row["status"].as_str(), Some("imported" | "partial"))
                && row["runtime"]["path"].is_string()
        })
        .ok_or_else(|| {
            Error::new(
                4,
                "catalogue_entry_failed",
                format!("catalogue did not convert {asset}"),
            )
        })?;
    drop(catalogue);
    select_textures(&mut inputs, &entry, &args.source, ctx)?;
    Ok((inputs, entry))
}

pub(super) fn convert(
    args: &ConvertArgs,
    ctx: &Context<'_>,
    report: &mut Value,
) -> Result<PathBuf, Error> {
    let member = worker::find_member(&args.source, args.model_member.as_deref(), ".md3")?;
    let asset = member.asset_id();
    emit_asset(ctx, "model", &asset, "selected", None)?;
    let (inputs, entry) = catalogue_pass(args, ctx, report, &member)?;
    let start = Instant::now();
    emit_asset(ctx, "model", &asset, "export_glb", Some(1))?;
    let conversion = export(&inputs, &asset);
    let exit_code = u8::from(conversion.is_err());
    push(
        report,
        "steps",
        json!({"name": "export-glb", "seconds": seconds(start), "exit_code": exit_code, "helper": EXPORT_HELPER}),
    );
    let (data, exporter, warnings) = conversion?;
    let glb =
        analyze_glb(&data).map_err(|error| Error::new(4, "glb_invalid", error.to_string()))?;
    let digest = entry["source_sha256"]
        .as_str()
        .and_then(|hash| hash.get(..8))
        .ok_or_else(|| {
            Error::new(
                4,
                "catalogue_entry_failed",
                "catalogue gave the model no input digest",
            )
        })?;
    let name = format!("{}_{digest}.glb", worker::model_slug(stem(&member.name)));
    let (folder, _held) = subdirectory(&args.staging, "model")?;
    let path = folder.join(&name);
    let (size, sha) = write_output(
        &path,
        |file| {
            file.write_all(&data)
                .map_err(|error| io_error("destination_unwritable", &path, error))?;
            Ok((data.len() as u64, sha256_bytes(&data)))
        },
        |temp, expected| {
            let actual = sha256_file(temp)
                .map_err(|error| io_error("destination_unreadable", temp, error))?;
            if &actual != expected {
                return Err(Error::new(
                    5,
                    "extract_hash_mismatch",
                    "staged GLB differs from the conversion buffer",
                ));
            }
            ctx.checkpoint()
        },
    )?;
    push(
        report,
        "inputs",
        json!({"role": "model", "archive": member.archive, "member": member.name,
        "member_size": member.size, "asset_id": asset, "source_sha256": entry["source_sha256"]}),
    );
    push(
        report,
        "outputs",
        json!({"role": "glb", "path": format!("model/{name}"), "size": size,
        "sha256": sha, "helper": EXPORT_HELPER, "also_used": MODEL_HELPER}),
    );
    report["glb"] = glb;
    report["exporter"] = exporter;
    report["catalogue_warnings"] = warnings;
    Ok(path)
}

fn export(inputs: &[Candidate], asset: &str) -> Result<(Vec<u8>, Value, Value), Error> {
    let mut catalogue = collect_catalogue(inputs, false)
        .map_err(|error| Error::new(4, "export_failed", error.to_string()))?;
    let row = find_row(&catalogue, INDEX, "source_id", asset).ok_or_else(|| {
        Error::new(
            4,
            "export_failed",
            format!("GLB export returned no entry for {asset}"),
        )
    })?;
    let path = row["path"]
        .as_str()
        .filter(|_| row["status"] == "exported")
        .ok_or_else(|| {
            Error::new(
                4,
                "export_failed",
                format!("GLB export failed for {asset}: {}", row["warnings"]),
            )
        })?;
    let data = catalogue
        .files
        .remove(&format!("asset_catalogue/glb/{}", basename(path)))
        .ok_or_else(|| {
            Error::new(
                4,
                "export_failed",
                format!("GLB export wrote no file for {asset}"),
            )
        })?;
    let fields: serde_json::Map<_, _> = ["frames", "morph_targets", "tags", "materials_embedded"]
        .into_iter()
        .map(|key| (key.to_owned(), row[key].clone()))
        .collect();
    Ok((data, Value::Object(fields), row["warnings"].clone()))
}

#[derive(Debug, thiserror::Error)]
pub enum GlbError {
    #[error("not a GLB with a version 2 header and matching file length")]
    Header,
    #[error("first GLB chunk is not JSON")]
    JsonChunk,
    #[error("a GLB chunk exceeds the file length")]
    ChunkLength,
    #[error("GLB JSON is invalid: {0}")]
    Json(#[from] serde_json::Error),
    #[error("a GLB image references an invalid buffer view")]
    Image,
}

fn word(data: &[u8], offset: usize) -> Option<usize> {
    let end = offset.checked_add(4)?;
    let bytes: [u8; 4] = data.get(offset..end)?.try_into().ok()?;
    usize::try_from(u32::from_le_bytes(bytes)).ok()
}

fn chunk(data: &[u8], offset: usize) -> Result<(&[u8], usize), GlbError> {
    let length = word(data, offset).ok_or(GlbError::ChunkLength)?;
    let start = offset.checked_add(8).ok_or(GlbError::ChunkLength)?;
    let end = start.checked_add(length).ok_or(GlbError::ChunkLength)?;
    Ok((data.get(start..end).ok_or(GlbError::ChunkLength)?, end))
}

pub fn analyze_glb(data: &[u8]) -> Result<Value, GlbError> {
    if data.len() < 20
        || !data.starts_with(b"glTF")
        || word(data, 4) != Some(2)
        || word(data, 8) != Some(data.len())
    {
        return Err(GlbError::Header);
    }
    if &data[16..20] != b"JSON" {
        return Err(GlbError::JsonChunk);
    }
    let (encoded, next) = chunk(data, 12)?;
    let document: Value = serde_json::from_slice(encoded)?;
    let binary = if data.get(next.saturating_add(4)..next.saturating_add(8)) == Some(b"BIN\0") {
        chunk(data, next)?.0
    } else {
        &[]
    };
    let mut images = Vec::new();
    let mut png = 0;
    for image in document["images"].as_array().into_iter().flatten() {
        let bytes = image_bytes(image, &document, binary)?;
        let signature = bytes.starts_with(PNG_SIGNATURE);
        let mime = &image["mimeType"];
        png += usize::from(signature && mime == "image/png");
        images.push(json!({"mime_type": mime, "bytes": bytes.len(), "png_signature": signature}));
    }
    let count = |key: &str| document[key].as_array().map_or(0, Vec::len);
    Ok(
        json!({"bytes": data.len(), "meshes": count("meshes"), "nodes": count("nodes"),
        "materials": count("materials"), "images": images, "png_images": png}),
    )
}

fn image_bytes<'a>(
    image: &Value,
    document: &Value,
    binary: &'a [u8],
) -> Result<&'a [u8], GlbError> {
    let Some(index) = image.get("bufferView") else {
        return Ok(&[]);
    };
    let as_size = |value: &Value| value.as_u64().and_then(|n| usize::try_from(n).ok());
    let index = as_size(index).ok_or(GlbError::Image)?;
    let view = document["bufferViews"].get(index).ok_or(GlbError::Image)?;
    let offset = view
        .get("byteOffset")
        .map_or(Some(0), as_size)
        .ok_or(GlbError::Image)?;
    let length = as_size(&view["byteLength"]).ok_or(GlbError::Image)?;
    let end = offset.checked_add(length).ok_or(GlbError::Image)?;
    binary.get(offset..end).ok_or(GlbError::Image)
}
