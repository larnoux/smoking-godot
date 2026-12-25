use std::collections::{BTreeMap, BTreeSet, HashSet};

use serde_json::{Map, Value, json};

use crate::canonical::sha256_bytes;

use super::metadata::{assemblies, category, clips};
use super::textures::{Look, Package};
use super::{
    Archive, Catalogue, Error, GLB_ALIAS, GLB_DIR, MODEL_ALIAS, MODEL_DIR, Options, TEXTURE_DIR,
    directory, glb, md3, path_stem, pretty, suffix,
};

struct Source<'a> {
    package: usize,
    path: String,
    digest: String,
    bytes: &'a [u8],
}

#[derive(Default)]
struct Output<'a> {
    files: BTreeMap<String, Vec<u8>>,
    images: BTreeMap<String, &'a [u8]>,
    entries: Vec<Value>,
    index: Vec<Value>,
}

pub(super) fn build(
    archives: &[Archive<'_>],
    options: Options<'_>,
    mut embed_tga: impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
    mut checkpoint: impl FnMut(usize, usize) -> Result<(), Error>,
) -> Result<Catalogue, Error> {
    let mut packages: Vec<_> = archives
        .iter()
        .copied()
        .filter_map(Package::from_archive)
        .collect();
    packages.sort_by_cached_key(|archive| {
        archive
            .path
            .split('/')
            .map(str::to_lowercase)
            .collect::<Vec<_>>()
    });
    let sources: Vec<_> = packages
        .iter()
        .enumerate()
        .flat_map(|(package, archive)| {
            archive.models.iter().map(move |member| Source {
                package,
                path: member.path.replace('\\', "/"),
                digest: sha256_bytes(member.bytes),
                bytes: member.bytes,
            })
        })
        .collect();
    let whole_paths: HashSet<_> = options
        .whole_payloads
        .iter()
        .map(|path| path.to_lowercase())
        .collect();
    let whole_digests: HashSet<_> = sources
        .iter()
        .filter(|source| whole_paths.contains(&source.path.to_lowercase()))
        .map(|source| source.digest.as_str())
        .collect();
    let mut output = Output::default();
    checkpoint(0, sources.len())?;
    for (number, source) in sources.iter().enumerate() {
        output.convert(
            source,
            &packages,
            whole_digests.contains(source.digest.as_str()),
            options.fps,
            &mut embed_tga,
        )?;
        checkpoint(number + 1, sources.len())?;
    }
    output.finish(&packages)
}

impl<'a> Output<'a> {
    fn convert(
        &mut self,
        source: &Source<'a>,
        packages: &[Package<'a>],
        whole: bool,
        fps: f64,
        embed_tga: &mut impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
    ) -> Result<(), Error> {
        let package = &packages[source.package];
        let path = source.path.to_lowercase();
        let extension = suffix(&path).trim_start_matches('.');
        let id = format!("pkg:{}::{path}", package.path);
        let mut entry = json!({
            "id": id, "package": package.path, "source_path": source.path, "source_sha256": source.digest,
            "format": extension, "provenance_status": "restricted-local", "status": "discovered",
            "warnings": [], "category": category(&path),
        });
        if extension != "md3" {
            let warning = format!(
                "{} is inventoried but conversion is not implemented in this increment.",
                extension.to_uppercase()
            );
            self.report_only(entry, "unsupported", warning);
            return Ok(());
        }
        let model = match md3::parse(source.bytes) {
            Ok(model) => model,
            Err(error) => {
                self.report_only(entry, "failed", error.to_string());
                return Ok(());
            }
        };
        record_inventory(&mut entry, &model);
        let payload_name = format!("{}.json", source.digest);
        let payload_path = format!("{MODEL_DIR}{payload_name}");
        let mut look = Look::discover(&model, &path, package, packages, &mut self.images);
        look.apply(
            &mut entry,
            &format!("{MODEL_ALIAS}{payload_name}"),
            &source.digest,
        );
        let config_path = format!("{}/animation.cfg", directory(&path));
        if let Some(bytes) = package.members.get(&config_path)
            && let Some(clips) = clips(
                bytes,
                &config_path,
                path_stem(&path),
                model.frames.len(),
                &mut look.warnings,
            )
        {
            entry["clips"] = json!(clips);
        }
        entry["warnings"] = json!(look.warnings);
        if !self.files.contains_key(&payload_path) {
            self.files
                .insert(payload_path.clone(), model.payload(whole)?);
        }
        let (selected, skin) = look.selected(&self.images);
        match glb::export(&model, &payload_path, fps, &selected, embed_tga) {
            Ok((binary, materials)) => {
                let filename = glb_filename(&path, &id);
                let length = binary.len();
                self.files.insert(format!("{GLB_DIR}{filename}"), binary);
                self.index.push(export_metadata(
                    &model, &entry, &filename, length, fps, materials, skin,
                )?);
            }
            Err(error) => self.index.push(
                json!({"source_id": id, "status": "failed", "warnings": [error.to_string()]}),
            ),
        }
        self.entries.push(entry);
        Ok(())
    }

    fn report_only(&mut self, mut entry: Value, status: &str, warning: String) {
        entry["status"] = json!(status);
        entry["warnings"] = Value::Array(vec![Value::String(warning)]);
        self.index.push(
            json!({"source_id": entry["id"], "status": status, "warnings": entry["warnings"]}),
        );
        self.entries.push(entry);
    }

    fn finish(mut self, packages: &[Package<'a>]) -> Result<Catalogue, Error> {
        let counts = coverage(&self.entries);
        let assemblies = assemblies(&self.entries);
        let packages: Vec<_> = packages
            .iter()
            .map(|archive| json!({"path": archive.path, "sha256": archive.sha256}))
            .collect();
        let mut manifest = json!({
            "schema_version": 1, "tool": {"name": "asset_catalogue", "version": "0.2.0"}, "reference_root": "",
            "packages": packages, "entries": self.entries, "coverage": counts,
        });
        if !assemblies.is_empty() {
            manifest["assemblies"] = json!(assemblies);
        }
        let index = json!({"schema_version": 1, "tool": "export_glb.py", "entries": self.index});
        self.files.insert(
            "asset_catalogue/manifest.json".to_owned(),
            pretty(&manifest)?,
        );
        self.files
            .insert(format!("{GLB_DIR}glb-index.json"), pretty(&index)?);
        for (filename, bytes) in self.images {
            self.files
                .insert(format!("{TEXTURE_DIR}{filename}"), bytes.to_vec());
        }
        Ok(Catalogue { files: self.files })
    }
}

fn coverage(entries: &[Value]) -> Map<String, Value> {
    ["discovered", "imported", "partial", "failed", "unsupported"]
        .into_iter()
        .map(|status| {
            let count = entries
                .iter()
                .filter(|entry| entry["status"] == status)
                .count();
            (status.to_owned(), json!(count))
        })
        .collect()
}

fn record_inventory(entry: &mut Value, model: &md3::Model) {
    let tags: BTreeSet<_> = model
        .tags
        .iter()
        .flatten()
        .map(|tag| tag.name.as_str())
        .collect();
    let surfaces: Vec<_> = model
        .surfaces
        .iter()
        .map(|surface| surface.name.as_str())
        .collect();
    let shaders: Vec<_> = model
        .surfaces
        .iter()
        .flat_map(|surface| surface.shaders.iter().map(|shader| shader.name.as_str()))
        .collect();
    entry["frame_count"] = json!(model.frames.len());
    entry["tag_count"] = json!(model.tag_count);
    entry["tag_names"] = json!(tags);
    entry["surface_count"] = json!(model.surfaces.len());
    entry["surface_names"] = json!(surfaces);
    entry["shader_names"] = json!(shaders);
}

fn glb_filename(path: &str, id: &str) -> String {
    let digest = sha256_bytes(id.as_bytes());
    let stem: String = path_stem(path)
        .chars()
        .map(|character| {
            if character.is_alphanumeric() || matches!(character, '-' | '_') {
                character
            } else {
                '_'
            }
        })
        .collect();
    format!("{stem}_{}.glb", &digest[..20])
}

fn export_metadata(
    model: &md3::Model,
    entry: &Value,
    filename: &str,
    length: usize,
    fps: f64,
    materials: usize,
    skin: Option<&str>,
) -> Result<Value, Error> {
    let frames = u32::try_from(model.frames.len()).map_err(|_| Error::Size)?;
    let targets = frames.saturating_sub(1);
    Ok(json!({
        "source_id": entry["id"], "skin": skin, "requested_skin": null, "frames": frames,
        "duration_seconds": f64::from(targets) / fps, "fps": fps, "morph_targets": targets,
        "tags": model.tag_count, "materials_embedded": materials, "bytes": length,
        "path": format!("{GLB_ALIAS}{filename}"), "status": "exported", "warnings": entry["warnings"],
    }))
}
