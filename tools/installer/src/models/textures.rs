use std::collections::{BTreeMap, HashMap, HashSet};

use serde_json::{Value, json};

use crate::canonical::sha256_bytes;

use super::md3::Model;
use super::metadata::{latin1, source_lines, whitespace};
use super::{
    Archive, Member, SelectedTexture, TEXTURE_ALIAS, basename, directory, path_stem, suffix,
};

const IMAGE_SUFFIXES: [&str; 4] = [".tga", ".jpg", ".jpeg", ".png"];

pub(super) struct Package<'a> {
    pub(super) path: &'a str,
    pub(super) sha256: &'a str,
    pub(super) models: Vec<Member<'a>>,
    pub(super) members: HashMap<String, &'a [u8]>,
    member_order: Vec<String>,
}

impl<'a> Package<'a> {
    pub(super) fn from_archive(archive: Archive<'a>) -> Option<Self> {
        let mut models = Vec::new();
        let mut members = HashMap::new();
        let mut member_order = Vec::new();
        for &member in archive.members {
            let path = member.path.replace('\\', "/").to_lowercase();
            let extension = catalogue_suffix(&path);
            if is_model(extension) {
                models.push(member);
            } else if !matches!(extension, ".skin" | ".cfg" | ".shader")
                && !IMAGE_SUFFIXES.contains(&extension)
            {
                continue;
            }
            if !members.contains_key(&path) {
                member_order.push(path.clone());
            }
            members.insert(path, member.bytes);
        }
        if models.is_empty() {
            return None;
        }
        models.sort_by_key(|member| member.path.to_lowercase());
        member_order.sort_unstable();
        Some(Self {
            path: archive.path,
            sha256: archive.sha256,
            models,
            members,
            member_order,
        })
    }
}

pub(super) fn is_model(extension: &str) -> bool {
    matches!(
        extension,
        ".md3"
            | ".obj"
            | ".md2"
            | ".mdc"
            | ".md4"
            | ".md5mesh"
            | ".ase"
            | ".3ds"
            | ".lwo"
            | ".iqm"
            | ".fbx"
            | ".dae"
    )
}

type Mappings = BTreeMap<String, Option<String>>;

struct Skin {
    source: String,
    materials: Mappings,
}

#[derive(Default)]
pub(super) struct Look {
    base: Mappings,
    skins: Vec<Skin>,
    paths: Vec<String>,
    provenance: Vec<Value>,
    pub(super) warnings: Vec<String>,
}

impl Look {
    pub(super) fn discover<'a>(
        model: &Model,
        path: &str,
        package: &Package<'a>,
        packages: &[Package<'a>],
        images: &mut BTreeMap<String, &'a [u8]>,
    ) -> Self {
        let mut look = Self::default();
        let directory_prefix = format!("{}/", directory(path));
        let stem = path_stem(path);
        let stem_prefix = format!("{stem}_");
        for skin_path in &package.member_order {
            let skin_stem = path_stem(skin_path);
            if !skin_path.starts_with(&directory_prefix)
                || suffix(skin_path) != ".skin"
                || (skin_stem != stem && !skin_stem.starts_with(&stem_prefix))
            {
                continue;
            }
            let mut materials = BTreeMap::new();
            for (surface, texture) in skin_mappings(package.members[skin_path]) {
                let image = resolve(&texture, path, package, packages)
                    .map(|texture| look.record(&texture, images, "skin"));
                if image.is_none() {
                    look.warnings.push(format!(
                        "Skin {skin_path} surface {surface} references missing texture {texture}"
                    ));
                }
                materials.insert(surface, image);
            }
            look.skins.push(Skin {
                source: skin_path.clone(),
                materials,
            });
        }
        for surface in &model.surfaces {
            let shader = surface
                .shaders
                .iter()
                .find(|shader| !shader.name.is_empty())
                .map_or("", |shader| shader.name.as_str());
            let image = resolve(shader, path, package, packages)
                .map(|texture| look.record(&texture, images, "md3_shader"));
            if image.is_none() {
                look.warnings.push(format!(
                    "Surface {} has no resolvable direct image shader",
                    surface.name
                ));
            }
            look.base.insert(surface.name.clone(), image);
        }
        look
    }

    fn record<'a>(
        &mut self,
        texture: &Resolved<'a>,
        images: &mut BTreeMap<String, &'a [u8]>,
        rule: &str,
    ) -> String {
        let digest = sha256_bytes(texture.bytes);
        let filename = format!("{digest}{}", suffix(&texture.path));
        let alias = format!("{TEXTURE_ALIAS}{filename}");
        images.entry(filename.clone()).or_insert(texture.bytes);
        self.paths.push(alias.clone());
        self.provenance.push(json!({
            "package": texture.package, "source_path": texture.path, "sha256": digest,
            "runtime_path": alias, "resolution": format!("{rule};{}", texture.rule),
        }));
        filename
    }

    pub(super) fn apply(&self, entry: &mut Value, model_alias: &str, digest: &str) {
        let skin_surfaces: HashSet<_> = self
            .skins
            .iter()
            .flat_map(|skin| &skin.materials)
            .filter_map(|(surface, texture)| texture.as_ref().map(|_| surface))
            .collect();
        let missing = self
            .skins
            .iter()
            .any(|skin| skin.materials.values().any(Option::is_none))
            || self
                .base
                .iter()
                .any(|(surface, image)| image.is_none() && !skin_surfaces.contains(surface));
        entry["status"] = json!(if missing { "partial" } else { "imported" });
        entry["runtime"] = json!({"kind": "md3-json-v1", "path": model_alias, "source_sha256": digest, "textures": self.paths});
        entry["skins"] = json!(self.skins.iter().map(|skin| json!({"source_path": skin.source, "surface_textures": aliases(&skin.materials)})).collect::<Vec<_>>());
        entry["materials"] = json!(aliases(&self.base));
        if !self.provenance.is_empty() {
            entry["texture_provenance"] = json!(self.provenance);
        }
    }

    pub(super) fn selected<'a>(
        &'a self,
        images: &'a BTreeMap<String, &'a [u8]>,
    ) -> (Vec<SelectedTexture<'a>>, Option<&'a str>) {
        let skin = self
            .skins
            .first()
            .filter(|_| self.base.values().all(Option::is_none));
        let mut selected = Vec::new();
        for (surface, filename) in self
            .base
            .iter()
            .filter(|(surface, _)| skin.is_none_or(|skin| !skin.materials.contains_key(*surface)))
            .chain(skin.into_iter().flat_map(|skin| &skin.materials))
        {
            if let Some((filename, bytes)) = filename
                .as_ref()
                .and_then(|filename| images.get_key_value(filename))
            {
                selected.push(SelectedTexture {
                    surface,
                    filename,
                    bytes,
                });
            }
        }
        (selected, skin.map(|skin| skin.source.as_str()))
    }
}

fn aliases(materials: &Mappings) -> BTreeMap<&str, Option<String>> {
    materials
        .iter()
        .map(|(surface, name)| {
            (
                surface.as_str(),
                name.as_ref()
                    .map(|filename| format!("{TEXTURE_ALIAS}{filename}")),
            )
        })
        .collect()
}

fn skin_mappings(bytes: &[u8]) -> Vec<(String, String)> {
    let text = latin1(bytes);
    let mut mappings = Vec::<(String, String)>::new();
    let mut indices = HashMap::<&str, usize>::new();
    for line in source_lines(&text) {
        let line = line.trim_matches(whitespace);
        if line.starts_with("//") {
            continue;
        }
        let Some((surface, texture)) = line.split_once(',') else {
            continue;
        };
        let surface = surface.trim_matches(whitespace);
        let texture = texture.trim_matches(whitespace);
        if texture.is_empty() {
            continue;
        }
        if let Some(&index) = indices.get(surface) {
            texture.clone_into(&mut mappings[index].1);
        } else {
            indices.insert(surface, mappings.len());
            mappings.push((surface.to_owned(), texture.to_owned()));
        }
    }
    mappings
}

struct Resolved<'a> {
    package: &'a str,
    path: String,
    bytes: &'a [u8],
    rule: String,
}

fn resolve<'a>(
    texture: &str,
    path: &str,
    local: &Package<'a>,
    packages: &[Package<'a>],
) -> Option<Resolved<'a>> {
    let candidates = candidates(texture, path);
    let mut fallback: Vec<_> = packages
        .iter()
        .filter(|package| package.path != local.path)
        .collect();
    fallback.sort_unstable_by_key(|package| package.path);
    for package in std::iter::once(local).chain(fallback) {
        for (candidate, rule) in &candidates {
            if !IMAGE_SUFFIXES.contains(&suffix(candidate)) {
                continue;
            }
            if let Some(&bytes) = package.members.get(candidate) {
                let rule = if package.path == local.path {
                    (*rule).to_owned()
                } else {
                    format!("{rule};package-fallback")
                };
                return Some(Resolved {
                    package: package.path,
                    path: candidate.clone(),
                    bytes,
                    rule,
                });
            }
        }
    }
    None
}

fn candidates(texture: &str, path: &str) -> Vec<(String, &'static str)> {
    let raw = texture
        .trim_matches(whitespace)
        .to_lowercase()
        .replace('\\', "/");
    let raw = raw.trim_start_matches('/');
    let normalized = raw
        .split('/')
        .filter(|part| !part.is_empty() && *part != ".")
        .collect::<Vec<_>>()
        .join("/");
    let has_drive =
        matches!(normalized.as_bytes(), [letter, b':', ..] if letter.is_ascii_alphabetic());
    let relative = if has_drive {
        &normalized[2..]
    } else {
        &normalized
    };
    let extension = catalogue_suffix(relative);
    let name = basename(relative);
    let stem = &name[..name.len() - extension.len()];
    let literal_directory = directory(relative);
    let model_directory = directory(path);
    let mut candidates = vec![(raw.to_owned(), "literal")];
    for candidate in std::iter::once(extension)
        .filter(|extension| IMAGE_SUFFIXES.contains(extension))
        .chain(
            IMAGE_SUFFIXES
                .into_iter()
                .filter(|&candidate| candidate != extension),
        )
    {
        if !extension.is_empty() && !has_drive {
            let literal = if literal_directory.is_empty() {
                format!("{stem}{candidate}")
            } else {
                format!("{literal_directory}/{stem}{candidate}")
            };
            candidates.push((literal, "literal-extension-alternative"));
        }
        candidates.push((
            format!("{model_directory}/{stem}{candidate}"),
            "model-directory-relative",
        ));
    }
    candidates
}

fn catalogue_suffix(path: &str) -> &str {
    let name = basename(path);
    if name.trim_start_matches('.').contains('.') {
        name.rfind('.').map_or("", |offset| &name[offset..])
    } else {
        ""
    }
}
