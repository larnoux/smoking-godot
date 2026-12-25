use crate::directories::{Directory, pin_absolute, regular, reparse};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::Instant;

use crate::canonical::sha256_bytes;
use crate::map_input::{derive_reader, inputs, staging};
use crate::source::{SourceSnapshot, normalize_member_path};

use super::toolchain::{file_rows, read_kit};
use super::{
    CONSUMER_EXE_NAME, EXE_NAME, KIT_MANIFEST, LinkMethod, NAV_DIR, SHARED_KEYS, StageError,
    StagedRoot, TEMPLATE_FILE, USER_DIR, check_set_kit, seconds, valid_map_id,
};

const MATERIALS: &str = "scripts/presentation/maps/map_materials.gd";
const LINK_ROOT_SKIP: [&str; 4] = ["override.cfg", "logs", NAV_DIR, USER_DIR];

pub trait StageSource {
    fn archive_paths(&self) -> Vec<String>;
    fn members(&self, archive: &str) -> Result<Vec<String>, StageError>;
    fn read(&self, archive: &str, member: &str) -> Result<Vec<u8>, StageError>;
}

impl StageSource for SourceSnapshot {
    fn archive_paths(&self) -> Vec<String> {
        self.profile
            .archives()
            .iter()
            .map(|entry| entry.path.clone())
            .collect()
    }

    fn members(&self, archive: &str) -> Result<Vec<String>, StageError> {
        Ok(self
            .members(Some(archive))
            .map_err(|error| StageError::new(error.reason, error.message))?
            .map(|entry| entry.original_name.clone())
            .collect())
    }

    fn read(&self, archive: &str, member: &str) -> Result<Vec<u8>, StageError> {
        inputs::read_member(self, archive, member)
            .map_err(|error| StageError::new(error.reason, error.message))
    }
}

pub struct StageOptions<'a> {
    pub vendor_dir: &'a Path,
    pub map_ids: Option<&'a [String]>,
    pub math_newline: &'a [u8],
    pub shared_keys: Option<&'a [u8]>,
    pub file_overrides: Option<&'a BTreeMap<String, Vec<u8>>>,
    pub skip_dependencies: bool,
}

impl<'a> StageOptions<'a> {
    #[must_use]
    pub fn new(vendor_dir: &'a Path) -> Self {
        Self {
            vendor_dir,
            map_ids: None,
            math_newline: b"\n",
            shared_keys: None,
            file_overrides: None,
            skip_dependencies: false,
        }
    }
}

pub fn stage_root(
    root: &Path,
    kit: &Path,
    template: &Path,
    source: &dyn StageSource,
    maps: &[inputs::MapInput],
    options: &StageOptions<'_>,
) -> Result<StagedRoot, StageError> {
    let started = Instant::now();
    let base = empty_root(root)?;
    let kit_manifest = read_kit(kit)?;
    let selected = select(maps, options.map_ids)?;
    let rows = file_rows(&kit_manifest)?;
    let mut derived = derive(kit, options)?;
    for (name, bytes) in options.file_overrides.into_iter().flatten() {
        let target = derived
            .get_mut(name)
            .ok_or_else(|| StageError::new("unknown_override", name))?;
        target.clone_from(bytes);
    }
    let ids = selected.iter().map(|map| map.map_id.clone()).collect();
    let mut staged = prepare(&base, template, EXE_NAME, ids, kit_manifest.clone())?;
    let consumer = kit_manifest["consumer_binary"].as_str();
    for path in rows.into_iter().chain([KIT_MANIFEST]) {
        if Some(path) != consumer {
            staged
                .kit_how
                .record(link_or_copy(&kit.join(path), &base.join(path))?);
        }
    }
    for (relative, bytes) in &derived {
        write_tree(
            &base,
            &format!("{}/{relative}", staging::REFERENCE_MAPS),
            bytes,
        )?;
        staged.derived_files += 1;
    }
    let (hashes, shaders) = write_map_sources(&mut staged, source, &selected)?;
    let dependencies = if options.skip_dependencies {
        Dependencies::default()
    } else {
        let code = code_texts(kit, &kit_manifest, &derived)?;
        write_dependencies(&mut staged, source, &selected, &code)?
    };
    for map in &selected {
        staged.inventory.insert(
            map.map_id.clone(),
            dependencies.inventory(map, &shaders[&map.map_id]),
        );
    }
    let map_rows =
        inputs::manifest_map_rows(&selected, &hashes, inputs::UPSTREAM_RES, inputs::LOADER_RES)
            .map_err(|error| StageError::new(error.reason, error.message))?;
    staged.manifest = staging::build_manifest(&derived, map_rows, options.vendor_dir)
        .map_err(|error| input_error(&error))?;
    write_tree(
        &base,
        staging::MANIFEST_FILE,
        &staging::manifest_bytes(&staged.manifest).map_err(|error| input_error(&error))?,
    )?;
    if let Some(bytes) = options.shared_keys {
        write_tree(&base, SHARED_KEYS, bytes)?;
    }
    create_user_dir(&base)?;
    staged.seconds = seconds(started.elapsed());
    Ok(staged)
}

pub fn stage_consumer_root(
    root: &Path,
    kit: &Path,
    template: &Path,
) -> Result<StagedRoot, StageError> {
    let base = empty_root(root)?;
    let manifest = check_set_kit(kit, &["load"])?;
    let consumer = manifest["consumer_binary"]
        .as_str()
        .ok_or_else(|| StageError::new("kit_without_consumer_binary", ""))?;
    let mut staged = prepare(
        &base,
        template,
        CONSUMER_EXE_NAME,
        Vec::new(),
        manifest.clone(),
    )?;
    for name in file_rows(&manifest)?.into_iter().chain([KIT_MANIFEST]) {
        if name != "project.binary" && name != consumer {
            staged
                .kit_how
                .record(link_or_copy(&kit.join(name), &base.join(name))?);
        }
    }
    copy_new(&kit.join(consumer), &base.join("project.binary"))?;
    create_user_dir(&base)?;
    Ok(staged)
}

pub fn link_root(staged: &StagedRoot, root: &Path) -> Result<StagedRoot, StageError> {
    let started = Instant::now();
    let base = empty_root(root)?;
    if crate::directories::is_inside(&base, &staged.root)
        .map_err(|error| StageError::io(&base, error))?
    {
        return Err(StageError::new(
            "root_inside_stage",
            base.display().to_string(),
        ));
    }
    let name = staged
        .exe
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| StageError::new("invalid_executable", staged.exe.display().to_string()))?;
    let mut second = StagedRoot::new(
        base.clone(),
        name,
        LinkMethod::Hardlink,
        staged.map_ids.clone(),
        staged.kit_manifest.clone(),
    );
    second.input_files = staged.input_files;
    second.input_bytes = staged.input_bytes;
    second.dependency_files = staged.dependency_files;
    second.dependency_bytes = staged.dependency_bytes;
    second.derived_files = staged.derived_files;
    second.extra_files = staged.extra_files;
    second.extra_bytes = staged.extra_bytes;
    second.manifest.clone_from(&staged.manifest);
    second.inventory.clone_from(&staged.inventory);
    let mut pending = vec![PathBuf::new()];
    while let Some(relative) = pending.pop() {
        let from = staged.root.join(&relative);
        let to = base.join(&relative);
        let _to = pin_absolute(&to, true).map_err(|error| StageError::io(&to, error))?;
        for entry in from
            .read_dir()
            .map_err(|error| StageError::io(&from, error))?
        {
            let entry = entry.map_err(|error| StageError::io(&from, error))?;
            let name = entry.file_name();
            if relative.as_os_str().is_empty() && LINK_ROOT_SKIP.iter().any(|skip| name == *skip) {
                continue;
            }
            let path = entry.path();
            let kind = entry
                .file_type()
                .map_err(|error| StageError::io(&path, error))?;
            if reparse(
                &entry
                    .metadata()
                    .map_err(|error| StageError::io(&path, error))?,
            ) {
                return Err(StageError::new("staged_link", path.display().to_string()));
            }
            if kind.is_dir() {
                pending.push(relative.join(&name));
            } else {
                second.kit_how.record(link_or_copy(&path, &to.join(&name))?);
            }
        }
    }
    create_user_dir(&base)?;
    if second.kit_how.copy != 0 {
        second.exe_how = LinkMethod::Copy;
    }
    second.seconds = seconds(started.elapsed());
    Ok(second)
}

fn select(
    maps: &[inputs::MapInput],
    ids: Option<&[String]>,
) -> Result<Vec<inputs::MapInput>, StageError> {
    let by_id: BTreeMap<_, _> = maps
        .iter()
        .map(|entry| (entry.map_id.as_str(), entry))
        .collect();
    let explicit: Vec<_> = ids.map_or_else(
        || by_id.keys().copied().collect(),
        |ids| ids.iter().map(String::as_str).collect(),
    );
    let unknown: Vec<_> = explicit
        .iter()
        .copied()
        .filter(|id| !by_id.contains_key(id))
        .collect();
    if !unknown.is_empty() {
        return Err(StageError::new("unknown_map", unknown.join(", ")));
    }
    explicit
        .into_iter()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .map(|id| {
            if !valid_map_id(id) {
                return Err(StageError::new("unsafe_map_id", id));
            }
            Ok(by_id[id].clone())
        })
        .collect()
}

fn prepare(
    base: &Path,
    template: &Path,
    name: &str,
    map_ids: Vec<String>,
    manifest: serde_json::Value,
) -> Result<StagedRoot, StageError> {
    if !template.is_file() {
        return Err(StageError::new(
            "template_missing",
            template.display().to_string(),
        ));
    }
    let _base = pin_absolute(base, true).map_err(|error| StageError::io(base, error))?;
    let method = link_or_copy(template, &base.join(name))?;
    Ok(StagedRoot::new(
        base.to_path_buf(),
        name,
        method,
        map_ids,
        manifest,
    ))
}

fn empty_root(root: &Path) -> Result<PathBuf, StageError> {
    let path = std::path::absolute(root).map_err(|error| StageError::io(root, error))?;
    match fs::symlink_metadata(&path) {
        Ok(info) if reparse(&info) || !info.is_dir() => {
            return Err(StageError::new(
                "root_not_empty",
                path.display().to_string(),
            ));
        }
        Ok(_) => {
            if path
                .read_dir()
                .map_err(|error| StageError::io(&path, error))?
                .next()
                .is_some()
            {
                return Err(StageError::new(
                    "root_not_empty",
                    path.display().to_string(),
                ));
            }
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(StageError::io(&path, error)),
    }
    Ok(path)
}

fn derive(
    kit: &Path,
    options: &StageOptions<'_>,
) -> Result<derive_reader::DerivedFiles, StageError> {
    let materials = read_file(&kit.join(MATERIALS))?;
    let template = read_file(&kit.join(TEMPLATE_FILE))?;
    derive_reader::derive_staged_files(
        options.vendor_dir,
        &materials,
        &template,
        options.math_newline,
    )
    .map_err(|error| StageError::new("derive_reader", error.to_string()))
}

type ShaderLists = BTreeMap<String, Vec<String>>;

fn write_map_sources(
    staged: &mut StagedRoot,
    source: &dyn StageSource,
    maps: &[inputs::MapInput],
) -> Result<(BTreeMap<String, inputs::MapHashes>, ShaderLists), StageError> {
    let mut hashes = BTreeMap::new();
    let mut shaders = BTreeMap::new();
    for map in maps {
        let (bsp, tex) =
            inputs::read_map_files_with(map, |archive, member| source.read(archive, member))?;
        let id = &map.map_id;
        shaders.insert(
            id.clone(),
            staging::bsp_shader_names(&bsp).map_err(|error| input_error(&error))?,
        );
        for (suffix, bytes) in [("bsp", &bsp), ("tex", &tex)] {
            write_tree(
                &staged.root,
                &format!("{}/{id}.{suffix}", staging::MAP_TESTER),
                bytes,
            )?;
        }
        hashes.insert(
            id.clone(),
            inputs::MapHashes {
                bsp_sha256: sha256_bytes(&bsp),
                tex_sha256: sha256_bytes(&tex),
            },
        );
        staged.input_files += 2;
        staged.input_bytes += bsp.len() as u64 + tex.len() as u64;
    }
    Ok((hashes, shaders))
}

#[derive(Default)]
struct Dependencies {
    stems: BTreeMap<String, BTreeSet<String>>,
    scripts: BTreeMap<String, BTreeSet<String>>,
    script_texts: Vec<String>,
}

impl Dependencies {
    fn add(&mut self, lane: &str, member: &str, data: &[u8]) {
        let folded = member.to_lowercase();
        if inputs::IMAGE_EXTENSIONS
            .iter()
            .any(|ext| folded.ends_with(ext))
        {
            if let Some((stem, _)) = folded.rsplit_once('.') {
                self.stems
                    .entry(lane.to_owned())
                    .or_default()
                    .insert(stem.to_owned());
            }
        } else if folded.starts_with("scripts/") && folded.ends_with(".shader") {
            let text: String = data.iter().copied().map(char::from).collect();
            self.scripts
                .entry(lane.to_owned())
                .or_default()
                .extend(staging::shader_script_names(&text));
            self.script_texts.push(text);
        }
    }

    fn inventory(&self, map: &inputs::MapInput, shaders: &[String]) -> staging::TextureInventory {
        let inspect = |data: &BTreeMap<String, BTreeSet<String>>| {
            map.material_roots
                .iter()
                .filter_map(|lane| data.get(lane))
                .flatten()
                .cloned()
                .collect()
        };
        staging::texture_inventory(shaders, &inspect(&self.stems), &inspect(&self.scripts))
    }
}

fn write_dependencies(
    staged: &mut StagedRoot,
    source: &dyn StageSource,
    maps: &[inputs::MapInput],
    code: &[String],
) -> Result<Dependencies, StageError> {
    let mut collected = Dependencies::default();
    for (archive, member) in inputs::all_dependency_members(maps) {
        let data = source.read(archive, member)?;
        let lane = inputs::archive_lane(archive)
            .ok_or_else(|| StageError::new("unknown_archive", archive))?;
        write_tree(
            &staged.root,
            &format!("{}/{lane}/{member}", staging::MAP_TESTER),
            &data,
        )?;
        staged.dependency_files += 1;
        staged.dependency_bytes += data.len() as u64;
        collected.add(lane, member, &data);
    }
    if !collected.script_texts.is_empty()
        && let Some(base) = source
            .archive_paths()
            .into_iter()
            .find(|path| inputs::archive_lane(path) == Some("sg_pak0"))
    {
        let mut listing = BTreeMap::new();
        for raw in source
            .members(&base)?
            .into_iter()
            .filter(|name| !name.ends_with('/'))
        {
            let name = inputs::entry_name(&raw)
                .map_err(|error| StageError::new(error.reason, error.message))?;
            listing.insert(name.to_lowercase(), name);
        }
        let extras = staging::outside_images(
            collected.script_texts.iter().map(String::as_str),
            &listing,
            code.iter().map(String::as_str),
        );
        for name in extras {
            let data = source.read(&base, &name)?;
            write_tree(
                &staged.root,
                &format!("{}/{name}", staging::PAK_LANE),
                &data,
            )?;
            staged.extra_files += 1;
            staged.extra_bytes += data.len() as u64;
        }
    }
    Ok(collected)
}

fn code_texts(
    kit: &Path,
    manifest: &serde_json::Value,
    derived: &derive_reader::DerivedFiles,
) -> Result<Vec<String>, StageError> {
    let mut code = Vec::new();
    for name in file_rows(manifest)? {
        if name.strip_suffix(".gd").is_some()
            && (name.starts_with("scripts/") || name.starts_with("tools/"))
        {
            code.push(String::from_utf8_lossy(&read_file(&kit.join(name))?).into_owned());
        }
    }
    for (name, data) in derived {
        if name.strip_suffix(".gd").is_some() {
            code.push(
                std::str::from_utf8(data)
                    .map_err(|error| {
                        StageError::new("derived_encoding", format!("{name}: {error}"))
                    })?
                    .to_owned(),
            );
        }
    }
    Ok(code)
}

pub(super) fn relative_path(path: &str) -> Result<&str, StageError> {
    if path.contains('\\') || normalize_member_path(path).is_err() {
        Err(StageError::new("unsafe_relative_path", path))
    } else {
        Ok(path)
    }
}

pub(super) fn read_file(path: &Path) -> Result<Vec<u8>, StageError> {
    fs::read(path).map_err(|error| StageError::io(path, error))
}

pub(crate) fn write_tree(root: &Path, relative: &str, data: &[u8]) -> Result<(), StageError> {
    let path = root.join(relative_path(relative)?);
    let _guard = create_parent(&path)?;
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&path)
        .map_err(|error| StageError::io(&path, error))?;
    file.write_all(data)
        .map_err(|error| StageError::io(&path, error))
}

pub(super) fn create_parent(path: &Path) -> Result<Vec<Directory>, StageError> {
    let parent = path
        .parent()
        .ok_or_else(|| StageError::new("missing_parent", path.display().to_string()))?;
    pin_absolute(parent, true).map_err(|error| StageError::io(parent, error))
}

pub(super) fn copy_new(source: &Path, target: &Path) -> Result<(), StageError> {
    let _guard = create_parent(target)?;
    let mut input = regular(source, false).map_err(|error| StageError::io(source, error))?;
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(target)
        .map_err(|error| StageError::io(target, error))?;
    let copied = io::copy(&mut input, &mut output).and_then(|_| {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let executable = input.metadata()?.permissions().mode() & 0o111;
            if executable != 0 {
                let mut permissions = output.metadata()?.permissions();
                permissions.set_mode(permissions.mode() | executable);
                output.set_permissions(permissions)?;
            }
        }
        Ok(())
    });
    drop(output);
    if let Err(error) = copied {
        let _removed = fs::remove_file(target);
        return Err(StageError::io(target, error));
    }
    Ok(())
}

fn link_or_copy(source: &Path, target: &Path) -> Result<LinkMethod, StageError> {
    let _guard = create_parent(target)?;
    let _input = regular(source, false).map_err(|error| StageError::io(source, error))?;
    if fs::hard_link(source, target).is_ok() {
        return Ok(LinkMethod::Hardlink);
    }
    copy_new(source, target)?;
    Ok(LinkMethod::Copy)
}

fn create_user_dir(root: &Path) -> Result<(), StageError> {
    let path = root.join(USER_DIR);
    fs::create_dir(&path).map_err(|error| StageError::io(&path, error))
}

fn input_error(error: &staging::StagingInputError) -> StageError {
    let reason = match error {
        staging::StagingInputError::Bsp(_) => "bsp_unreadable",
        staging::StagingInputError::UnknownArchive(_) => "unknown_archive",
        _ => "stage_input",
    };
    StageError::new(reason, error.to_string())
}
