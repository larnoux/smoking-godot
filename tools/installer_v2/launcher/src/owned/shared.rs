use super::*;
use serde_json::Value;
use std::path::PathBuf;

const EMPTY_SHA: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

pub(crate) struct Shared {
    store: PathBuf,
    root_id: FileId,
    entries: BTreeMap<String, Entry>,
    directories: BTreeMap<String, FileId>,
    bytes: u64,
}

struct Entry {
    item: OwnedFile,
    links: u32,
    record: bool,
}

struct Record {
    value: Value,
    entry: Entry,
}

struct Pinned {
    file: File,
    parents: Vec<File>,
}

impl Shared {
    pub(crate) fn inspect(store: &Path) -> Result<Self, String> {
        let pins = open_application(store).map_err(folder_error)?;
        let root = pins.last().unwrap();
        let streams = volume_has_named_streams(root).map_err(folder_error)?;
        let mut names = Inventory::default();
        walk(store, root, "Content", 0, &mut names).map_err(folder_error)?;
        let mut shared = Self {
            store: store.to_owned(),
            root_id: FileId::from(&checked_info(root, true).map_err(folder_error)?),
            entries: BTreeMap::new(),
            directories: BTreeMap::new(),
            bytes: 0,
        };
        let active = read_record(root, "active.json", streams)?;
        let mut selections = BTreeMap::new();
        insert_selection(&mut selections, &active)?;
        shared.insert(active.entry);
        if names.names.contains_key("content/previous.json") {
            let previous = read_record(root, "previous.json", streams)?;
            insert_selection(&mut selections, &previous)?;
            shared.insert(previous.entry);
        }
        let mut generations = BTreeMap::new();
        let mut builds = BTreeSet::new();
        let mut digests = BTreeMap::new();
        for path in names.names.values() {
            let relative = path.strip_prefix("Content/").unwrap();
            let parts: Vec<_> = relative.split('/').collect();
            if let ["generations", prefix, "registration.json"] = parts.as_slice()
                && hex(prefix, GENERATION_DIR_CHARS)
            {
                let record = read_record(root, relative, streams)?;
                let id = registration_id(&record.value)
                    .ok_or_else(|| "An earlier Alpha registration is invalid.".to_owned())?;
                if !id.starts_with(prefix)
                    || selections
                        .get(id)
                        .is_some_and(|sha| *sha != record.entry.item.sha256)
                {
                    return Err(
                        "An earlier Alpha registration does not match its selection.".into(),
                    );
                }
                let source = record.value["source"]["source_digest"].as_str().unwrap();
                for row in record.value["builds"].as_array().unwrap() {
                    if let Some(key) = row["build_key"].as_str().filter(|key| hex(key, 64)) {
                        builds.insert((key.to_owned(), source.to_owned()));
                    }
                }
                let mut registered = BTreeSet::new();
                for row in record.value["files"].as_array().unwrap() {
                    let (file, bytes, sha) = file_row(row, "path").ok_or_else(|| {
                        "An earlier Alpha registration has an invalid file.".to_owned()
                    })?;
                    let path = format!("generations/{prefix}/{file}");
                    if !registered.insert(path.to_lowercase())
                        || !matches!(
                            scope(&format!("Content/{path}")),
                            Some(Scope::Listed { .. })
                        )
                    {
                        return Err(
                            "An earlier Alpha registration has an unexpected file path.".into()
                        );
                    }
                    shared.add(root, &path, bytes, sha);
                    digests.insert(sha.to_owned(), bytes);
                }
                generations.insert(id.to_owned(), record.entry.item.sha256.clone());
                shared.insert(record.entry);
            }
        }
        if selections
            .iter()
            .any(|(id, sha)| generations.get(id) != Some(sha))
        {
            return Err("The earlier Alpha has no matching prepared registration.".into());
        }
        for id in generations.keys() {
            shared.add(root, &format!("leases/{id}.lock"), 0, EMPTY_SHA);
            if !shared.entries.contains_key(&format!("leases/{id}.lock")) {
                return Err("An earlier Alpha generation has no verifiable lease.".into());
            }
        }
        for (sha, bytes) in digests {
            shared.add(root, &format!("objects/sha256/{sha}"), bytes, &sha);
        }
        for path in names.names.values() {
            let relative = path.strip_prefix("Content/").unwrap();
            let parts: Vec<_> = relative.split('/').collect();
            match scope(path) {
                Some(Scope::Empty) => shared.add(root, relative, 0, EMPTY_SHA),
                Some(Scope::Object(sha)) if relative == "README.txt" => {
                    if let Ok(entry) = candidate(root, relative, sha, false) {
                        shared.insert(entry);
                    }
                }
                Some(Scope::Document(schema)) if !shared.entries.contains_key(relative) => {
                    let Ok(record) = read_record(root, relative, streams) else {
                        continue;
                    };
                    let value = &record.value;
                    let valid = match (schema, parts.as_slice()) {
                        ("sg.content.artifact/1", ["artifacts", name]) => value["build_key"]
                            .as_str()
                            .zip(value["source_digest"].as_str())
                            .is_some_and(|(key, source)| {
                                name.strip_suffix(".json") == Some(key)
                                    && builds.contains(&(key.to_owned(), source.to_owned()))
                            }),
                        ("sg.content.checked/1", ["checked", name]) => {
                            value["generation_id"].as_str().is_some_and(|id| {
                                generations.get(id).is_some_and(|sha| {
                                    name.strip_suffix(".json") == Some(&id[..GENERATION_DIR_CHARS])
                                        && value["registration_sha256"] == *sha
                                })
                            })
                        }
                        ("sg.content.report/1", ["reports", name]) => {
                            value["run_id"].as_str().is_some_and(|id| {
                                name.strip_suffix(".json") == Some(id)
                                    && value["result"]["generation_id"].as_str().is_some_and(
                                        |generation| {
                                            generations.get(generation).is_some_and(|sha| {
                                                value["result"]["registration_sha256"] == *sha
                                            })
                                        },
                                    )
                            })
                        }
                        ("sg.maps.unit/1", ["cache", "units", key, "unit.json"]) => {
                            value["key"] == *key
                                && value["outputs"].as_array().is_some_and(|rows| {
                                    !rows.is_empty()
                                        && rows.iter().all(|row| {
                                            file_row(row, "file").is_some_and(|(file, _, _)| {
                                                matches!(
                                                    scope(&format!(
                                                        "Content/cache/units/{key}/{file}"
                                                    )),
                                                    Some(Scope::Listed { .. })
                                                )
                                            })
                                        })
                                })
                        }
                        _ => false,
                    };
                    if valid {
                        if schema == "sg.maps.unit/1" {
                            for row in value["outputs"].as_array().unwrap() {
                                let (file, bytes, sha) = file_row(row, "file").unwrap();
                                shared.add(
                                    root,
                                    &format!("cache/units/{}/{file}", parts[2]),
                                    bytes,
                                    sha,
                                );
                            }
                        }
                        shared.insert(record.entry);
                    }
                }
                _ => {}
            }
        }
        if !shared.entries.contains_key("store.lock") {
            return Err("The earlier Alpha store lock could not be checked.".into());
        }
        for path in shared.entries.keys() {
            if let Ok((parents, _)) = open_parent(root, path) {
                for ((end, _), pin) in path.match_indices('/').zip(parents) {
                    if let Ok(info) = checked_info(&pin, true) {
                        shared
                            .directories
                            .insert(path[..end].to_owned(), FileId::from(&info));
                    }
                }
            }
        }
        let mut sizes = BTreeMap::new();
        for entry in shared.entries.values() {
            let size = sizes
                .entry(entry.item.id)
                .or_insert((entry.item.bytes, entry.links, 0u32));
            size.2 += 1;
        }
        shared.bytes = sizes
            .values()
            .filter(|(_, links, count)| links == count)
            .map(|(size, _, _)| *size)
            .sum();
        Ok(shared)
    }

    pub(crate) fn bytes(&self) -> u64 {
        self.bytes
    }

    fn insert(&mut self, entry: Entry) {
        self.entries.insert(entry.item.path.clone(), entry);
    }

    fn add(&mut self, root: &File, path: &str, bytes: u64, sha: &str) {
        if let Ok(entry) = candidate(root, path, sha, false)
            && entry.item.bytes == bytes
        {
            self.insert(entry);
        }
    }

    pub(crate) fn remove(self) -> Result<usize, String> {
        let pins = open_application(&self.store).map_err(folder_error)?;
        let root = pins.last().unwrap();
        if FileId::from(&checked_info(root, true).map_err(folder_error)?) != self.root_id {
            return Err("The earlier Alpha store was replaced.".into());
        }
        let streams = volume_has_named_streams(root).map_err(folder_error)?;
        let lock = pin_entry(root, &self.entries["store.lock"], streams)?;
        if !self.entries.contains_key("previous.json") {
            match open_child(
                root,
                OsStr::new("previous.json"),
                FILE_READ_ATTRIBUTES,
                FILE_SHARE_READ,
            ) {
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                _ => return Err("The earlier Alpha selection changed.".into()),
            }
        }
        let mut locked = BTreeMap::new();
        let leases = open_directory(root, OsStr::new("leases")).map_err(folder_error)?;
        for item in fs::read_dir(self.store.join("leases")).map_err(folder_error)? {
            let item = item.map_err(folder_error)?;
            let name = item.file_name();
            if let Some(name) = name.to_str().filter(|name| hex_file(name, ".lock", 64)) {
                let path = format!("leases/{name}");
                let entry = self
                    .entries
                    .get(&path)
                    .ok_or_else(|| "The earlier Alpha leases changed.".to_owned())?;
                locked.insert(path, pin_entry(root, entry, streams)?);
            }
        }
        if self
            .entries
            .keys()
            .any(|path| path.starts_with("leases/") && !locked.contains_key(path))
        {
            return Err("The earlier Alpha leases changed.".into());
        }
        drop(leases);
        for entry in self.entries.values().filter(|entry| entry.record) {
            locked.insert(entry.item.path.clone(), pin_entry(root, entry, streams)?);
        }
        for entry in self.entries.values().filter(|entry| {
            !entry.record
                && entry.item.path != "store.lock"
                && !entry.item.path.starts_with("leases/")
        }) {
            remove_file(root, &entry.item, streams).map_err(|error| {
                format!("Some earlier Alpha data could not be removed. The registration and leases were kept for retry. {error}")
            })?;
        }
        for (path, file) in locked {
            let _ = dispose(root, &self.entries[&path], &file, streams);
        }
        for (path, id) in self.directories.iter().rev() {
            let item = OwnedFile {
                path: path.clone(),
                id: *id,
                bytes: 0,
                sha256: String::new(),
                directory: true,
            };
            let _ = remove_file(root, &item, streams);
        }
        dispose(root, &self.entries["store.lock"], &lock, streams)?;
        drop(lock);
        let mut remaining = Inventory::default();
        walk(&self.store, root, "Content", 0, &mut remaining).map_err(folder_error)?;
        Ok(remaining.files)
    }
}

fn file_row<'a>(row: &'a Value, path_key: &str) -> Option<(&'a str, u64, &'a str)> {
    let path = row[path_key].as_str()?;
    relative_parts(path).ok()?;
    Some((
        path,
        row["size"].as_u64()?,
        row["sha256"].as_str().filter(|sha| hex(sha, 64))?,
    ))
}

fn registration_id(value: &Value) -> Option<&str> {
    let id = value["generation_id"].as_str().filter(|id| hex(id, 64))?;
    if !crate::content::compatible(value)
        || value["source"]["profile_id"] != "sg11"
        || value["source"]["profile_version"] != 1
        || !value["source"]["source_digest"]
            .as_str()
            .is_some_and(|sha| hex(sha, 64))
        || !value["content_abi"].is_u64()
        || !value["builds"].is_array()
        || value["files"].as_array()?.is_empty()
    {
        return None;
    }
    let mut body = value.as_object()?.clone();
    body.remove("generation_id");
    let mut hash = Sha256::new();
    hash.update(b"sg.content.generation/1\0");
    hash.update(serde_json::to_vec(&body).ok()?);
    (format!("{:x}", hash.finalize()) == id).then_some(id)
}

fn insert_selection(
    selections: &mut BTreeMap<String, String>,
    record: &Record,
) -> Result<(), String> {
    let id = record.value["generation_id"]
        .as_str()
        .filter(|id| hex(id, 64));
    let sha = record.value["registration_sha256"]
        .as_str()
        .filter(|sha| hex(sha, 64));
    if let Some((id, sha)) = id.zip(sha)
        && selections
            .insert(id.to_owned(), sha.to_owned())
            .is_none_or(|prior| prior == sha)
    {
        return Ok(());
    }
    Err("The earlier Alpha selection is invalid.".into())
}

fn read_record(root: &File, path: &str, streams: bool) -> Result<Record, String> {
    let (parents, name) = open_parent(root, path).map_err(folder_error)?;
    let parent = parents.last().unwrap_or(root);
    let mut file = open_child(
        parent,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )
    .map_err(folder_error)?;
    let info = checked_info(&file, false).map_err(folder_error)?;
    if streams {
        check_streams(parent, name, &file)?;
    }
    let value = document(&mut file).map_err(folder_error)?;
    let scoped = format!("Content/{path}");
    if !matches!(scope(&scoped), Some(Scope::Document(schema)) if value["schema"] == schema) {
        return Err("An earlier Alpha record has an unexpected schema.".into());
    }
    let mut hash = Sha256::new();
    io::copy(&mut file, &mut hash).map_err(folder_error)?;
    let entry = make_entry(path, &format!("{:x}", hash.finalize()), &info, true);
    Ok(Record { value, entry })
}

fn candidate(root: &File, path: &str, sha: &str, record: bool) -> io::Result<Entry> {
    let (parents, name) = open_parent(root, path)?;
    let file = open_child(
        parents.last().unwrap_or(root),
        name,
        FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )?;
    let info = checked_info(&file, false)?;
    Ok(make_entry(path, sha, &info, record))
}

fn make_entry(path: &str, sha: &str, info: &BY_HANDLE_FILE_INFORMATION, record: bool) -> Entry {
    Entry {
        item: OwnedFile {
            path: path.to_owned(),
            id: FileId::from(info),
            bytes: words(info.nFileSizeHigh, info.nFileSizeLow),
            sha256: sha.to_owned(),
            directory: false,
        },
        links: info.nNumberOfLinks,
        record,
    }
}

fn pin_entry(root: &File, entry: &Entry, streams: bool) -> Result<Pinned, String> {
    let (parents, name) = open_parent(root, &entry.item.path).map_err(folder_error)?;
    let parent = parents.last().unwrap_or(root);
    let mut file = open_child(
        parent,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
        0,
    )
    .map_err(|error| format!("The earlier Alpha data is in use or changed. {error}"))?;
    let info = checked_info(&file, false).map_err(folder_error)?;
    if FileId::from(&info) != entry.item.id
        || !verifies(&mut file, Some(entry.item.bytes), &entry.item.sha256).map_err(folder_error)?
    {
        return Err("The earlier Alpha data changed.".into());
    }
    if streams {
        check_streams(parent, name, &file)?;
    }
    Ok(Pinned { file, parents })
}

fn dispose(root: &File, entry: &Entry, pinned: &Pinned, streams: bool) -> Result<(), String> {
    let (name, _) = relative_parts(&entry.item.path).map_err(folder_error)?;
    let info = checked_info(&pinned.file, false).map_err(folder_error)?;
    mark_verified_file(
        pinned.parents.last().unwrap_or(root),
        OsStr::new(name),
        &pinned.file,
        streams,
        info.nNumberOfLinks,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn put(root: &Path, path: &str, data: &[u8]) -> PathBuf {
        let path = root.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, data).unwrap();
        path
    }

    fn prepared(root: &Path) -> (PathBuf, PathBuf) {
        let sha = format!("{:x}", Sha256::digest(b"payload"));
        let mut registration = json!({
            "schema": "sg.content.registration/1",
            "source": {"profile_id":"sg11","profile_version":1,"source_digest":"a".repeat(64)},
            "content_abi":1, "profile":"client","capabilities":["client","server"],
            "native_format":{"version":crate::platform::NATIVE_VERSION, "physics":"Jolt Physics","platform":"Windows","arch":"x86_64"},
            "builds":[],
            "files":[{"path":"files/maps/set/map.pck","size":7,"sha256":sha}],
        });
        let mut hash = Sha256::new();
        hash.update(b"sg.content.generation/1\0");
        hash.update(serde_json::to_vec(&registration).unwrap());
        let id = format!("{:x}", hash.finalize());
        registration["generation_id"] = json!(id);
        let bytes = serde_json::to_vec(&registration).unwrap();
        let registration_sha = format!("{:x}", Sha256::digest(&bytes));
        let generation = format!("generations/{}", &id[..16]);
        put(root, &format!("{generation}/registration.json"), &bytes);
        put(root, "active.json", &serde_json::to_vec(&json!({
            "schema":"sg.content.selection/1","generation_id":id,"registration_sha256":registration_sha
        })).unwrap());
        put(root, "store.lock", b"");
        let lease = put(root, &format!("leases/{id}.lock"), b"");
        let object = put(root, &format!("objects/sha256/{sha}"), b"payload");
        let alias = root.join(generation).join("files/maps/set/map.pck");
        fs::create_dir_all(alias.parent().unwrap()).unwrap();
        fs::hard_link(&object, &alias).unwrap();
        (alias, lease)
    }

    #[test]
    fn removes_verified_generation_and_preserves_unexpected_files() {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        let (alias, _) = prepared(root);
        let unknown = put(root, "generations/personal.txt", b"notes");
        let original = put(root, "smokinguns/sg_pak0.pk3", b"original");
        let shared = Shared::inspect(root).unwrap();
        assert!(shared.bytes() > 7);
        assert_eq!(shared.remove().unwrap(), 2);
        assert!(!alias.exists());
        assert_eq!(fs::read(unknown).unwrap(), b"notes");
        assert_eq!(fs::read(original).unwrap(), b"original");
    }

    #[test]
    fn keeps_registration_for_retry_when_payload_changes() {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        let (alias, lease) = prepared(root);
        let shared = Shared::inspect(root).unwrap();
        fs::write(&alias, b"changed").unwrap();
        assert!(shared.remove().is_err());
        assert_eq!(fs::read(&alias).unwrap(), b"changed");
        assert!(root.join("active.json").is_file());
        assert!(root.join("store.lock").is_file());
        assert!(lease.is_file());
        fs::write(&alias, b"payload").unwrap();
        assert_eq!(Shared::inspect(root).unwrap().remove().unwrap(), 0);
    }

    #[test]
    fn preserves_store_under_lease_and_replaced_registration() {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        let (alias, lease) = prepared(root);
        let shared = Shared::inspect(root).unwrap();
        let held = File::open(&lease).unwrap();
        assert!(shared.remove().is_err());
        assert!(alias.exists());
        drop(held);
        let shared = Shared::inspect(root).unwrap();
        put(root, "active.json", b"changed");
        assert!(shared.remove().is_err());
        assert!(alias.exists());
    }
}
