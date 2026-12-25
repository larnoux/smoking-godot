use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, ReadDir};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;

#[cfg(windows)]
use std::{fs::OpenOptions, os::windows::fs::OpenOptionsExt};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::cli::Error;
use crate::directories::{self, Directory};
use crate::members::OutputFile;
use crate::plan::PlanNode;
use crate::store::LockedStore;

use super::Options;
use super::modules::{Build, Built};

const CHUNK_BYTES: usize = 64 * 1024;

pub(super) struct NodeDirectories {
    pub(super) staging: PathBuf,
    pub(super) scratch: PathBuf,
    parents: [PathBuf; 2],
    held_parents: Vec<Directory>,
    held_nodes: Vec<Directory>,
}

impl NodeDirectories {
    pub(super) fn create(
        cache: &LockedStore<'_>,
        run_id: &str,
        index: usize,
        node: &PlanNode,
    ) -> Result<Self, Error> {
        let store = cache.store();
        let run = store.staging_dir().join(run_id);
        let parents = [run.join("b"), run.join("s")];
        let mut held_parents = Vec::new();
        for parent in &parents {
            held_parents.extend(
                directories::pin_to(store.root(), parent, true)
                    .map_err(|error| stage_io(node, parent, &error))?,
            );
        }
        let index = index.to_string();
        let staging = parents[0].join(&index);
        let scratch = parents[1].join(&index);
        create_leaf(node, &scratch, "scratch")?;
        if let Err(error) = create_leaf(node, &staging, "staging") {
            let _ = crate::cleanup::remove_tree(&scratch);
            return Err(error);
        }
        let mut paths = Self {
            staging,
            scratch,
            parents,
            held_parents,
            held_nodes: Vec::new(),
        };
        for path in [&paths.staging, &paths.scratch] {
            paths
                .held_nodes
                .push(directories::pin(path).map_err(|error| stage_io(node, path, &error))?);
        }
        Ok(paths)
    }
}

impl Drop for NodeDirectories {
    fn drop(&mut self) {
        self.held_nodes.clear();
        for path in [&self.staging, &self.scratch] {
            let _ = crate::cleanup::remove_tree(path);
        }
        self.held_parents.clear();
        for path in &self.parents {
            let _ = fs::remove_dir(path);
        }
    }
}

fn create_leaf(node: &PlanNode, path: &Path, class: &str) -> Result<(), Error> {
    fs::create_dir(path).map_err(|error| {
        if error.kind() == io::ErrorKind::AlreadyExists {
            Error::new(
                8,
                "staging_collision",
                format!("{class} directory for {} already exists", node.reference),
            )
            .with_details(json!({"node": node.reference}))
        } else {
            stage_io(node, path, &error)
        }
    })
}

pub(super) fn stage_io(node: &PlanNode, path: &Path, error: &io::Error) -> Error {
    Error::new(4, "staging_io", format!("{}: {}: {error}", node.reference, path.display())).with_details(json!({"node": node.reference, "path": path.to_string_lossy(), "winerror": error.raw_os_error()}))
}

pub(super) struct Staged {
    pub(super) paths: BTreeMap<String, PathBuf>,
    pub(super) sizes: BTreeMap<String, u64>,
}

struct Entry {
    path: PathBuf,
    size: u64,
    regular: bool,
}

struct Walk {
    entries: ReadDir,
    _directory: Directory,
}

fn open_dir(path: &Path) -> io::Result<Walk> {
    let directory = directories::pin(path)?;
    let entries = fs::read_dir(path)?;
    Ok(Walk {
        entries,
        _directory: directory,
    })
}

fn staged_files(node: &PlanNode, root: &Path) -> Result<BTreeMap<String, Entry>, Error> {
    let mut found = BTreeMap::new();
    let mut stack = vec![open_dir(root).map_err(|error| stage_io(node, root, &error))?];
    while let Some(directory) = stack.last_mut() {
        let Some(entry) = directory.entries.next() else {
            drop(stack.pop());
            continue;
        };
        let path = entry.map_err(|error| stage_io(node, root, &error))?.path();
        let metadata =
            fs::symlink_metadata(&path).map_err(|error| stage_io(node, &path, &error))?;
        if directories::real_directory(&metadata) {
            stack.push(open_dir(&path).map_err(|error| stage_io(node, &path, &error))?);
        } else {
            let relative = path
                .strip_prefix(root)
                .map_err(|_| rejected(node, &path.to_string_lossy(), "is outside staging"))?;
            let name = relative
                .iter()
                .map(|part| part.to_string_lossy())
                .collect::<Vec<_>>()
                .join("/");
            let regular = metadata.is_file() && !directories::reparse(&metadata);
            found.insert(
                name,
                Entry {
                    path,
                    size: metadata.len(),
                    regular,
                },
            );
        }
    }
    Ok(found)
}

fn rejected(node: &PlanNode, name: &str, detail: &str) -> Error {
    Error::new(
        4,
        "output_path_rejected",
        format!("{}: output path {name:?} {detail}", node.reference),
    )
    .with_details(json!({"node": node.reference, "path": name}))
}

pub(super) fn check_outputs(
    node: &PlanNode,
    root: &Path,
    outputs: &[OutputFile],
) -> Result<Staged, Error> {
    let mut declared = BTreeSet::new();
    for output in outputs {
        if !crate::source::is_normalized_rel_path(&output.path) {
            return Err(rejected(
                node,
                &output.path,
                "is not a normalized relative path",
            ));
        }
        if !declared.insert(output.path.as_str()) {
            return Err(rejected(node, &output.path, "is listed twice"));
        }
    }
    let found = staged_files(node, root)?;
    let names: BTreeSet<_> = found.keys().map(String::as_str).collect();
    let undeclared: Vec<_> = names.difference(&declared).copied().collect();
    if !undeclared.is_empty() {
        return Err(Error::new(
            4,
            "undeclared_output",
            format!(
                "{}: files written but not declared: {}",
                node.reference,
                undeclared.join(", ")
            ),
        )
        .with_details(json!({"node": node.reference, "paths": undeclared})));
    }
    let missing: Vec<_> = declared.difference(&names).copied().collect();
    if !missing.is_empty() {
        return Err(Error::new(
            4,
            "missing_output",
            format!(
                "{}: declared outputs not written: {}",
                node.reference,
                missing.join(", ")
            ),
        )
        .with_details(json!({"node": node.reference, "paths": missing})));
    }
    let mut paths = BTreeMap::new();
    let mut sizes = BTreeMap::new();
    for (name, file) in found {
        if !file.regular {
            return Err(rejected(node, &name, "is not a regular file"));
        }
        sizes.insert(name.clone(), file.size);
        paths.insert(name, file.path);
    }
    Ok(Staged { paths, sizes })
}

fn open_file(root: &Path, path: &Path) -> io::Result<(File, Vec<Directory>)> {
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::other("output has no parent"))?;
    let held = directories::pin_to(root, parent, false)?;
    #[cfg(windows)]
    let file = OpenOptions::new()
        .read(true)
        .share_mode(1)
        .custom_flags(0x0020_0000)
        .open(path)?;
    #[cfg(not(windows))]
    let file = File::open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() || directories::reparse(&metadata) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "staged output is not a regular file",
        ));
    }
    Ok((file, held))
}

pub(super) fn read(root: &Path, path: &Path) -> io::Result<Vec<u8>> {
    let (mut file, _held) = open_file(root, path)?;
    let mut value = Vec::new();
    file.read_to_end(&mut value)?;
    Ok(value)
}

fn hash(root: &Path, path: &Path) -> io::Result<(u64, String)> {
    let (mut file, _held) = open_file(root, path)?;
    let mut buffer = vec![0; CHUNK_BYTES];
    let mut size = 0;
    let mut digest = Sha256::new();
    loop {
        let count = match file.read(&mut buffer) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            count => count?,
        };
        if count == 0 {
            break;
        }
        size += count as u64;
        digest.update(&buffer[..count]);
    }
    Ok((size, hex::encode(digest.finalize())))
}

type IndexedHash = (usize, Result<(u64, String), Error>);

fn hashes(
    node: &PlanNode,
    root: &Path,
    files: &BTreeMap<String, PathBuf>,
    options: &Options<'_>,
) -> Result<Vec<(u64, String)>, Error> {
    let ordered: Vec<_> = files.values().collect();
    let count = options
        .workers
        .unwrap_or_else(|| {
            thread::available_parallelism()
                .map_or(1, usize::from)
                .min(8)
        })
        .min(ordered.len());
    if count < 2 {
        return ordered
            .into_iter()
            .map(|path| {
                options.checkpoint()?;
                hash(root, path).map_err(|error| stage_io(node, path, &error))
            })
            .collect();
    }
    let next = AtomicUsize::new(0);
    let mut outputs = thread::scope(|scope| {
        let mut threads = Vec::new();
        for _ in 0..count {
            let worker = || {
                let mut output = Vec::<IndexedHash>::new();
                while !options.cancelled() {
                    let index = next.fetch_add(1, Ordering::Relaxed);
                    let Some(path) = ordered.get(index) else {
                        break;
                    };
                    let value = hash(root, path).map_err(|error| stage_io(node, path, &error));
                    let failed = value.is_err();
                    output.push((index, value));
                    if failed {
                        break;
                    }
                }
                output
            };
            threads.push(
                thread::Builder::new()
                    .spawn_scoped(scope, worker)
                    .map_err(|error| stage_io(node, root, &error))?,
            );
        }
        let mut outputs = Vec::with_capacity(ordered.len());
        for worker in threads {
            let values = worker
                .join()
                .map_err(|_| Error::new(8, "unhandled_exception", "output hash worker failed"))?;
            outputs.extend(values);
        }
        Ok::<_, Error>(outputs)
    })?;
    outputs.sort_unstable_by_key(|(index, _)| *index);
    let values = outputs
        .into_iter()
        .map(|(_, result)| result)
        .collect::<Result<Vec<_>, _>>()?;
    options.checkpoint()?;
    Ok(values)
}

fn check_identity(
    node: &PlanNode,
    built: &Built,
    staged: &Staged,
    name: &str,
    identity: &(u64, String),
) -> Result<(), Error> {
    if staged.sizes.get(name).copied() != Some(identity.0)
        || built
            .hashes
            .get(name)
            .is_some_and(|expected| *expected != identity.1)
    {
        return Err(Error::new(
            4,
            "validate_modified_output",
            format!(
                "{}: staged output {name:?} changed before publication",
                node.reference
            ),
        )
        .with_details(json!({"node": node.reference, "path": name})));
    }
    Ok(())
}

pub(super) fn record(
    node: &PlanNode,
    source: &Value,
    mut built: Built,
    staged: &Staged,
    findings: &Value,
    context: &Build<'_, '_>,
) -> Result<Value, Error> {
    let measured = hashes(
        node,
        &context.directories.staging,
        &staged.paths,
        context.options,
    )?;
    let kinds: BTreeMap<_, _> = built
        .outputs
        .iter()
        .map(|output| (output.path.as_str(), output.kind))
        .collect();
    let outputs: Vec<_> = staged.paths.keys().zip(measured).map(|(name, identity)| {
        check_identity(node, &built, staged, name, &identity)?;
        Ok(json!({"path": name, "kind": kinds[name.as_str()], "size": identity.0, "sha256": identity.1}))
    }).collect::<Result<_, Error>>()?;
    built
        .assets
        .sort_unstable_by(|a, b| a.asset_id.cmp(&b.asset_id));
    let assets: Vec<_> = built.assets.into_iter().map(|asset| {
        let mut caps = asset.capabilities.to_vec();
        let mut outputs = asset.outputs;
        let mut deps = asset.depends_on;
        caps.sort_unstable();
        outputs.sort_unstable();
        deps.sort_unstable();
        json!({"id": asset.asset_id, "kind": asset.kind, "capabilities": caps, "outputs": outputs, "depends_on": deps})
    }).collect();
    let mut dependencies: Vec<_> = node.dependencies.iter().collect();
    dependencies.sort_unstable();
    dependencies.dedup();
    built.reads.sort_unstable();
    built.reads.dedup();
    let record = json!({
        "schema": "sg.content.artifact/1",
        "build_key": node.build_key, "module_id": node.module_id, "node_id": node.node_id, "module_digest": node.module_digest,
        "output_schema": node.output_schema, "recipe_digest": node.recipe_digest, "options": node.spec.options, "engine": node.engine,
        "source_digest": source["source_digest"], "dependencies": dependencies,
        "outputs": outputs, "assets": assets, "reads": built.reads, "validation": {"passed": true, "findings": findings}, "metrics": built.metrics,
    });
    crate::records::validate("artifact", &record).map_err(|error| {
        Error::new(4, "artifact_record_invalid", format!("{}: the artifact record is invalid: {error}", node.reference))
            .with_details(json!({"node": node.reference, "record_reason": error.reason, "record_path": error.path}))
    })?;
    Ok(record)
}
