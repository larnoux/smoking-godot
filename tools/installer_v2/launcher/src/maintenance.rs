//! Guarded file removal for the pinned distribution and imported data.

use crate::package::{ENGINE, Entry, Manifest, WORKER};
use sha2::{Digest, Sha256};
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::io::{self, Read};
use std::mem::{offset_of, size_of, size_of_val};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::io::{AsRawHandle, FromRawHandle};
use std::path::{Component, Path, Prefix};
use std::ptr::{null, null_mut};
use windows_sys::Wdk::Foundation::OBJECT_ATTRIBUTES;
use windows_sys::Wdk::Storage::FileSystem::{
    FILE_OPEN, FILE_OPEN_NO_RECALL, FILE_OPEN_REPARSE_POINT, FILE_SYNCHRONOUS_IO_NONALERT,
    NtCreateFile,
};
use windows_sys::Win32::Foundation::{
    ERROR_HANDLE_EOF, OBJ_CASE_INSENSITIVE, OBJ_DONT_REPARSE, RtlNtStatusToDosError, UNICODE_STRING,
};
use windows_sys::Win32::Storage::FileSystem::{
    BY_HANDLE_FILE_INFORMATION, DELETE, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_REPARSE_POINT,
    FILE_DISPOSITION_INFO, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_READ_ATTRIBUTES, FILE_READ_DATA, FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE,
    FILE_STREAM_INFO, FILE_TRAVERSE, FileDispositionInfo, FileStreamInfo, GetDriveTypeW,
    GetFileInformationByHandle, GetFileInformationByHandleEx, GetVolumeInformationByHandleW,
    SYNCHRONIZE, SetFileInformationByHandle,
};
use windows_sys::Win32::System::IO::IO_STATUS_BLOCK;

const PACKAGE_MANIFEST: &str = "package.json";
const DIRECTORY_ACCESS: u32 = FILE_TRAVERSE | FILE_READ_ATTRIBUTES;
const DIRECTORY_SHARE: u32 = FILE_SHARE_READ | FILE_SHARE_WRITE;
const FILE_NAMED_STREAMS: u32 = 0x0004_0000;

#[derive(Default)]
pub(crate) struct RemovalReport {
    pub(crate) removed: Vec<String>,
    pub(crate) preserved: Vec<(String, String)>,
}

pub(crate) fn uninstall(
    exe: &Path,
    manifest: &Manifest,
    pinned_manifest_sha256: &str,
) -> Result<RemovalReport, String> {
    remove_payload(exe, manifest, pinned_manifest_sha256, false)
}

pub(crate) fn remove_payload(
    exe: &Path,
    manifest: &Manifest,
    pinned_manifest_sha256: &str,
    keep_inventory: bool,
) -> Result<RemovalReport, String> {
    let app_dir = exe
        .parent()
        .ok_or("The application folder could not be identified.")?;
    let directories =
        open_application(app_dir).map_err(|err| format!("Application folder: {err}"))?;
    let data_directory = open_directory(directories.last().unwrap(), OsStr::new("GameData"))
        .map_err(|err| format!("GameData: {err}"))?;
    let data = &data_directory;
    let named_streams = volume_has_named_streams(data).map_err(|err| format!("GameData: {err}"))?;

    for relative in manifest.files.keys() {
        if relative.eq_ignore_ascii_case(PACKAGE_MANIFEST) {
            return Err("The distribution manifest lists itself as a payload file.".into());
        }
        relative_parts(relative)
            .map_err(|err| format!("Invalid package path {relative}: {err}"))?;
    }

    let mut manifest_file = open_child(
        data,
        OsStr::new(PACKAGE_MANIFEST),
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
        0,
    )
    .map_err(|err| format!("{PACKAGE_MANIFEST}: {err}"))?;
    let manifest_info = checked_info(&manifest_file, false).map_err(|err| err.to_string())?;
    if manifest_info.nNumberOfLinks != 1 {
        return Err("The package manifest has another hard link.".into());
    }
    let verified = verifies(&mut manifest_file, None, pinned_manifest_sha256)
        .map_err(|err| format!("{PACKAGE_MANIFEST}: {err}"))?;
    if !verified {
        return Err("The package manifest has changed.".into());
    }

    let mut report = RemovalReport::default();
    for (relative, entry) in &manifest.files {
        match remove_entry(data, relative, entry, manifest, named_streams) {
            Ok(true) => report.removed.push(relative.clone()),
            Ok(false) => {}
            Err(reason) => report.preserved.push((relative.clone(), reason)),
        }
    }
    if report.preserved.is_empty() && !keep_inventory {
        let result = mark_verified_file(
            data,
            OsStr::new(PACKAGE_MANIFEST),
            &manifest_file,
            named_streams,
            1,
        );
        drop(manifest_file);
        match result {
            Ok(()) => report.removed.push(PACKAGE_MANIFEST.into()),
            Err(reason) => report.preserved.push((PACKAGE_MANIFEST.into(), reason)),
        }
    }
    Ok(report)
}

fn remove_entry(
    data: &File,
    relative: &str,
    entry: &Entry,
    manifest: &Manifest,
    named_streams: bool,
) -> Result<bool, String> {
    let (parents, name) = match open_parent(data, relative) {
        Ok(opened) => opened,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(err) => return Err(format!("Folder cannot be verified: {err}")),
    };
    let parent = parents.last().unwrap_or(data);
    let mut file = match open_child(
        parent,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
        0,
    ) {
        Ok(file) => file,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(err) => return Err(format!("File cannot be opened exclusively: {err}")),
    };

    let info = checked_info(&file, false).map_err(|err| err.to_string())?;
    if !verifies(&mut file, Some(entry.bytes), &entry.sha256).map_err(|err| err.to_string())? {
        return Err("The file has changed.".into());
    }
    if info.nNumberOfLinks != 1 && !is_private_runtime_pair(data, relative, entry, manifest, &file)?
    {
        return Err("The file has an additional hard link.".into());
    }
    mark_verified_file(parent, name, &file, named_streams, info.nNumberOfLinks)?;
    Ok(true)
}

fn is_private_runtime_pair(
    data: &File,
    relative: &str,
    entry: &Entry,
    manifest: &Manifest,
    file: &File,
) -> Result<bool, String> {
    let peer = match relative {
        ENGINE => WORKER,
        WORKER => ENGINE,
        _ => return Ok(false),
    };
    let Some(peer_entry) = manifest.files.get(peer) else {
        return Ok(false);
    };
    if peer_entry.bytes != entry.bytes || peer_entry.sha256 != entry.sha256 {
        return Ok(false);
    }
    let actual = checked_info(file, false).map_err(|err| err.to_string())?;
    if actual.nNumberOfLinks != 2 {
        return Ok(false);
    }
    let (parents, name) =
        open_parent(data, peer).map_err(|err| format!("Engine hard link: {err}"))?;
    // An attributes-only handle does not share data access with our deletion handle.
    let alias = open_child(
        parents.last().unwrap_or(data),
        name,
        FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_DELETE,
    )
    .map_err(|err| format!("Engine hard link: {err}"))?;
    let alias_info = checked_info(&alias, false).map_err(|err| err.to_string())?;
    Ok(alias_info.nNumberOfLinks == 2 && same_file(&actual, &alias_info))
}

pub(crate) fn mark_verified_file(
    parent: &File,
    name: &OsStr,
    file: &File,
    named_streams: bool,
    expected_links: u32,
) -> Result<(), String> {
    // Keep a verified Zone.Identifier stream open with no write sharing until
    // the disposition is recorded. Other named streams represent unknown data.
    let _zone = if named_streams {
        check_streams(parent, name, file)?
    } else {
        None
    };
    if checked_info(file, false)
        .map_err(|err| err.to_string())?
        .nNumberOfLinks
        != expected_links
    {
        return Err("The file's hard links changed during verification.".into());
    }

    // Imported objects are deliberately read-only and can be hard-linked.
    // Remove this verified name without changing attributes on any other link.
    use windows_sys::Win32::Storage::FileSystem::{
        FILE_ATTRIBUTE_READONLY, FILE_DISPOSITION_FLAG_DELETE,
        FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE, FILE_DISPOSITION_INFO_EX,
        FileDispositionInfoEx,
    };
    if checked_info(file, false)
        .map_err(|e| e.to_string())?
        .dwFileAttributes
        & FILE_ATTRIBUTE_READONLY
        != 0
    {
        let disposition = FILE_DISPOSITION_INFO_EX {
            Flags: FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE,
        };
        // SAFETY: the verified file remains open with delete access for this call.
        if unsafe {
            SetFileInformationByHandle(
                file.as_raw_handle(),
                FileDispositionInfoEx,
                (&raw const disposition).cast(),
                size_of_val(&disposition) as u32,
            )
        } == 0
        {
            return Err(io::Error::last_os_error().to_string());
        }
        return Ok(());
    }
    mark_disposition(file)
}

pub(crate) fn mark_empty_directory(file: &File, named_streams: bool) -> Result<(), String> {
    if named_streams && inspect_streams(file, true)? {
        return Err("The directory contains a data stream.".into());
    }
    // Windows refuses this disposition if any directory entry remains.
    mark_disposition(file)
}

fn mark_disposition(file: &File) -> Result<(), String> {
    set_disposition(file, true)
}

pub(crate) fn set_disposition(file: &File, delete: bool) -> Result<(), String> {
    let delete = FILE_DISPOSITION_INFO { DeleteFile: delete };
    // SAFETY: The verified File still owns the live delete-access handle, and
    // the pointer refers to the matching Win32 disposition structure.
    let result = unsafe {
        SetFileInformationByHandle(
            file.as_raw_handle(),
            FileDispositionInfo,
            (&raw const delete).cast(),
            size_of_val(&delete) as u32,
        )
    };
    if result == 0 {
        return Err(format!(
            "Windows kept the file: {}",
            io::Error::last_os_error()
        ));
    }
    Ok(())
}

pub(crate) fn volume_has_named_streams(dir: &File) -> io::Result<bool> {
    let mut flags = 0;
    // SAFETY: The handle stays live and flags is writable. Optional output
    // fields we do not request are null with zero buffer lengths.
    let result = unsafe {
        GetVolumeInformationByHandleW(
            dir.as_raw_handle(),
            null_mut(),
            0,
            null_mut(),
            null_mut(),
            &mut flags,
            null_mut(),
            0,
        )
    };
    if result == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(flags & FILE_NAMED_STREAMS != 0)
}

pub(crate) fn check_streams(
    parent: &File,
    name: &OsStr,
    file: &File,
) -> Result<Option<File>, String> {
    let zone_required = inspect_streams(file, false)?;
    if !zone_required {
        return Ok(None);
    }
    let mut stream_name = OsString::from(name);
    stream_name.push(":Zone.Identifier:$DATA");
    let mut zone = open_child(
        parent,
        &stream_name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_DELETE,
    )
    .map_err(|err| format!("Windows download metadata is in use: {err}"))?;
    let mut metadata = Vec::new();
    (&mut zone)
        .take(4097)
        .read_to_end(&mut metadata)
        .map_err(|err| format!("Windows download metadata cannot be read: {err}"))?;
    if !is_windows_zone_metadata(&metadata) {
        return Err("The file contains unrecognized Windows download metadata.".into());
    }
    inspect_streams(file, false)?;
    Ok(Some(zone))
}

fn inspect_streams(file: &File, directory: bool) -> Result<bool, String> {
    let mut buffer = [0u64; 64];
    // SAFETY: Win32 receives an aligned writable buffer for FILE_STREAM_INFO
    // records. The handle and buffer both remain live through the call.
    let result = unsafe {
        GetFileInformationByHandleEx(
            file.as_raw_handle(),
            FileStreamInfo,
            buffer.as_mut_ptr().cast(),
            size_of_val(&buffer) as u32,
        )
    };
    if result == 0 {
        let error = io::Error::last_os_error();
        if directory && error.raw_os_error() == Some(ERROR_HANDLE_EOF as i32) {
            return Ok(false);
        }
        return Err(format!(
            "The file's data streams cannot be verified: {error}"
        ));
    }

    // SAFETY: The underlying u64 buffer was fully initialized and is still live.
    let mut records =
        unsafe { std::slice::from_raw_parts(buffer.as_ptr().cast::<u8>(), size_of_val(&buffer)) };
    let mut default_seen = false;
    let mut zone_seen = false;
    let header = offset_of!(FILE_STREAM_INFO, StreamName);
    loop {
        let Some(fixed) = records.get(..header) else {
            return Err("The file has unexpected data stream information.".into());
        };
        let next = u32::from_le_bytes(fixed[..4].try_into().unwrap()) as usize;
        let length = u32::from_le_bytes(fixed[4..8].try_into().unwrap()) as usize;
        if directory && next == 0 && length == 0 && !default_seen && !zone_seen {
            return Ok(false);
        }
        let end = header
            .checked_add(length)
            .ok_or("Invalid stream name length.")?;
        let raw_name = records
            .get(header..end)
            .ok_or("Invalid stream name length.")?;
        let stream_matches = |name: &str| {
            raw_name
                .iter()
                .copied()
                .eq(name.encode_utf16().flat_map(u16::to_le_bytes))
        };
        if !default_seen && stream_matches("::$DATA") {
            default_seen = true;
        } else if !zone_seen && stream_matches(":Zone.Identifier:$DATA") {
            zone_seen = true;
        } else {
            return Err("The file contains an additional data stream.".into());
        }
        if next == 0 && default_seen {
            return Ok(zone_seen);
        }
        if next < end {
            return Err("The file has unexpected data stream information.".into());
        }
        records = records.get(next..).ok_or("Invalid stream record offset.")?;
    }
}

fn is_windows_zone_metadata(bytes: &[u8]) -> bool {
    if bytes.len() > 4096 {
        return false;
    }
    let Ok(text) = std::str::from_utf8(bytes) else {
        return false;
    };
    let mut lines = text.strip_prefix('\u{feff}').unwrap_or(text).lines();
    if lines.next() != Some("[ZoneTransfer]") {
        return false;
    }
    let mut zone = false;
    let mut host = false;
    let mut referrer = false;
    for line in lines {
        let Some((key, value)) = line.split_once('=') else {
            return false;
        };
        match key {
            "ZoneId" if !zone && matches!(value, "0" | "1" | "2" | "3" | "4") => zone = true,
            "HostUrl" if !host && is_zone_url(value) => host = true,
            "ReferrerUrl" if !referrer && is_zone_url(value) => referrer = true,
            _ => return false,
        }
    }
    zone
}

fn is_zone_url(value: &str) -> bool {
    if value == "about:internet" {
        return true;
    }
    ["https://", "http://", "file://"].iter().any(|scheme| {
        value.strip_prefix(scheme).is_some_and(|remainder| {
            !remainder.is_empty() && !remainder.chars().any(char::is_control)
        })
    })
}

pub(crate) fn verifies(file: &mut File, bytes: Option<u64>, sha256: &str) -> io::Result<bool> {
    if let Some(expected) = bytes
        && file.metadata()?.len() != expected
    {
        return Ok(false);
    }
    let mut hasher = Sha256::new();
    io::copy(file, &mut hasher)?;
    Ok(format!("{:x}", hasher.finalize()) == sha256)
}

fn same_file(a: &BY_HANDLE_FILE_INFORMATION, b: &BY_HANDLE_FILE_INFORMATION) -> bool {
    a.dwVolumeSerialNumber == b.dwVolumeSerialNumber
        && a.nFileIndexHigh == b.nFileIndexHigh
        && a.nFileIndexLow == b.nFileIndexLow
}

pub(crate) fn checked_info(file: &File, directory: bool) -> io::Result<BY_HANDLE_FILE_INFORMATION> {
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: Win32 receives a live handle and a writable information struct.
    if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
        return Err(io::Error::last_os_error());
    }
    if info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Err(io::Error::other("Windows reparse points are preserved."));
    }
    if (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY != 0) != directory {
        return Err(io::Error::other("The item has an unexpected file type."));
    }
    Ok(info)
}

pub(crate) fn open_application(app: &Path) -> io::Result<Vec<File>> {
    let mut components = app.components();
    let drive = match components.next() {
        Some(Component::Prefix(prefix)) => match prefix.kind() {
            Prefix::Disk(drive) | Prefix::VerbatimDisk(drive) => drive,
            _ => return Err(io::Error::other("Removal requires a local Windows drive.")),
        },
        _ => return Err(io::Error::other("An absolute Windows path is required.")),
    };
    if components.next() != Some(Component::RootDir) {
        return Err(io::Error::other("An absolute Windows path is required."));
    }
    let root_path = format!(r"\\?\{}:\", char::from(drive));
    let wide: Vec<u16> = OsStr::new(&root_path).encode_wide().chain([0]).collect();
    // SAFETY: The root path is null-terminated and live across the call.
    let drive_type = unsafe { GetDriveTypeW(wide.as_ptr()) };
    // Win32 DRIVE_REMOVABLE, DRIVE_FIXED and DRIVE_RAMDISK.
    if !matches!(drive_type, 2 | 3 | 6) {
        return Err(io::Error::other("Removal requires a local Windows drive."));
    }
    let root = File::options()
        .access_mode(DIRECTORY_ACCESS)
        .share_mode(DIRECTORY_SHARE)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(&root_path)?;
    checked_info(&root, true)?;
    let mut directories = vec![root];
    for component in components {
        let Component::Normal(name) = component else {
            return Err(io::Error::other(
                "The application path has an invalid component.",
            ));
        };
        // The outer application path may contain Unicode and spaces supplied by
        // Explorer. It still must be a single ordinary NT file-name component.
        if name.encode_wide().any(|ch| matches!(ch, 0 | 47 | 58 | 92)) {
            return Err(io::Error::other(
                "The application path has an invalid component.",
            ));
        }
        directories.push(open_directory(directories.last().unwrap(), name)?);
    }
    Ok(directories)
}

pub(crate) fn open_parent<'a>(
    data: &File,
    relative: &'a str,
) -> io::Result<(Vec<File>, &'a OsStr)> {
    let (name, rest) = relative_parts(relative)?;
    let mut directories = Vec::new();
    for part in rest {
        let parent = directories.last().unwrap_or(data);
        directories.push(open_directory(parent, OsStr::new(part))?);
    }
    Ok((directories, OsStr::new(name)))
}

pub(crate) fn relative_parts(relative: &str) -> io::Result<(&str, Vec<&str>)> {
    let mut parts: Vec<_> = relative.split('/').collect();
    for part in &parts {
        if part.is_empty()
            || part.ends_with(['.', ' '])
            || part
                .chars()
                .any(|ch| ch.is_control() || "\\:<>\"|?*".contains(ch))
        {
            return Err(io::Error::other("Expected a plain relative file path."));
        }
    }
    let name = parts
        .pop()
        .ok_or_else(|| io::Error::other("Empty package path."))?;
    Ok((name, parts))
}

pub(crate) fn open_directory(root: &File, name: &OsStr) -> io::Result<File> {
    let directory = open_child(root, name, DIRECTORY_ACCESS, DIRECTORY_SHARE)?;
    checked_info(&directory, true)?;
    Ok(directory)
}

pub(crate) fn open_child(root: &File, name: &OsStr, access: u32, share: u32) -> io::Result<File> {
    let mut wide: Vec<u16> = name.encode_wide().collect();
    let length = u16::try_from(size_of_val(wide.as_slice()))
        .map_err(|_| io::Error::other("The path component is too long."))?;
    let object_name = UNICODE_STRING {
        Length: length,
        MaximumLength: length,
        Buffer: wide.as_mut_ptr(),
    };
    let attrs = OBJECT_ATTRIBUTES {
        Length: size_of::<OBJECT_ATTRIBUTES>() as u32,
        RootDirectory: root.as_raw_handle(),
        ObjectName: &raw const object_name,
        Attributes: OBJ_CASE_INSENSITIVE | OBJ_DONT_REPARSE,
        SecurityDescriptor: null(),
        SecurityQualityOfService: null(),
    };
    let mut status_block = IO_STATUS_BLOCK::default();
    let mut handle = null_mut();
    // SAFETY: root is a live directory handle. The object name contains a
    // single checked component, or that name's fixed Zone.Identifier stream.
    // FILE_OPEN_REPARSE_POINT opens a reparse item itself for refusal by handle.
    // All structures and buffers outlive this synchronous call.
    let status = unsafe {
        NtCreateFile(
            &mut handle,
            access | SYNCHRONIZE,
            &attrs,
            &mut status_block,
            null(),
            0,
            share,
            FILE_OPEN,
            FILE_OPEN_REPARSE_POINT | FILE_OPEN_NO_RECALL | FILE_SYNCHRONOUS_IO_NONALERT,
            null(),
            0,
        )
    };
    if status < 0 {
        // SAFETY: RtlNtStatusToDosError accepts the status value by copy.
        let code = unsafe { RtlNtStatusToDosError(status) };
        return Err(io::Error::from_raw_os_error(code as i32));
    }
    if handle.is_null() {
        return Err(io::Error::other("Windows did not return a file handle."));
    }
    // SAFETY: On successful NtCreateFile this is a new, owned Windows handle.
    Ok(unsafe { File::from_raw_handle(handle) })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::collections::BTreeMap;
    use std::fs;
    use std::os::windows::fs::MetadataExt;
    use std::path::PathBuf;
    use tempfile::TempDir;
    use windows_sys::Win32::System::IO::DeviceIoControl;

    struct Fixture {
        _root: TempDir,
        exe: PathBuf,
        data: PathBuf,
        manifest: Manifest,
    }

    impl Fixture {
        fn new() -> Self {
            let root = tempfile::tempdir().unwrap();
            let app = root.path().join("Smokin' Guns – test");
            let data = app.join("GameData");
            let exe = app.join("Smokin' Guns.exe");
            fs::create_dir_all(&data).unwrap();
            fs::write(&exe, b"launcher").unwrap();
            Self {
                _root: root,
                exe,
                data,
                manifest: Manifest {
                    files: BTreeMap::new(),
                    version: "fixture".into(),
                },
            }
        }

        fn list(&mut self, relative: &str, contents: &[u8]) {
            self.manifest.files.insert(
                relative.into(),
                Entry {
                    bytes: contents.len() as u64,
                    sha256: format!("{:x}", Sha256::digest(contents)),
                },
            );
        }

        fn ship(&mut self, relative: &str, contents: &[u8]) -> PathBuf {
            let path = self.data.join(relative);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(&path, contents).unwrap();
            self.list(relative, contents);
            path
        }

        fn pin(&self) -> String {
            let files: serde_json::Map<String, serde_json::Value> = self
                .manifest
                .files
                .iter()
                .map(|(name, entry)| {
                    (
                        name.clone(),
                        serde_json::json!({
                            "bytes": entry.bytes, "sha256": entry.sha256,
                        }),
                    )
                })
                .collect();
            let contents = serde_json::to_vec(&serde_json::json!({
                "version": self.manifest.version, "files": files,
            }))
            .unwrap();
            fs::write(self.data.join(PACKAGE_MANIFEST), &contents).unwrap();
            format!("{:x}", Sha256::digest(contents))
        }

        fn remove(&self, pin: &str) -> Result<RemovalReport, String> {
            uninstall(&self.exe, &self.manifest, pin)
        }
    }

    #[test]
    fn removes_exact_entries_and_preserves_portable_extras() {
        let mut fixture = Fixture::new();
        let owned = fixture.ship("nested/ship.bin", b"owned");
        let unrelated = owned.with_file_name("photos.bin");
        let store = fixture.data.join("ImportedContent/active.json");
        fs::write(&unrelated, b"unrelated").unwrap();
        fs::create_dir_all(store.parent().unwrap()).unwrap();
        fs::write(&store, b"selection").unwrap();
        let original = fixture.exe.with_file_name("sg_pak0.pk3");
        fs::write(&original, b"original").unwrap();
        fixture.list("nested/absent.bin", b"missing");

        let removed = fixture.remove(&fixture.pin()).unwrap();
        assert_eq!(removed.removed, ["nested/ship.bin", PACKAGE_MANIFEST]);
        assert!(removed.preserved.is_empty());
        assert!(!owned.exists());
        assert!(unrelated.exists() && original.exists() && store.exists() && fixture.exe.exists());
    }

    #[test]
    fn preserves_altered_busy_and_shared_files_then_retries() {
        let mut fixture = Fixture::new();
        let changed = fixture.ship("altered.bin", b"same length bytes");
        fs::write(&changed, b"other valid bytes").unwrap();
        let shared = fixture.ship("shared.bin", b"owned bytes");
        let outside = fixture.exe.with_file_name("shared-original.bin");
        fs::hard_link(&shared, &outside).unwrap();
        let busy = fixture.ship("busy.bin", b"still open");
        let reader = File::open(&busy).unwrap();
        let owned = fixture.ship("owned.bin", b"verified");
        let pin = fixture.pin();

        let result = fixture.remove(&pin).unwrap();
        assert_eq!(result.removed, ["owned.bin"]);
        assert_eq!(result.preserved.len(), 3);
        assert!(!owned.exists());
        assert!(busy.exists() && outside.exists() && shared.exists() && changed.exists());
        assert!(fixture.data.join(PACKAGE_MANIFEST).exists());

        drop(reader);
        let result = fixture.remove(&pin).unwrap();
        assert_eq!(result.removed, ["busy.bin"]);
        assert_eq!(result.preserved.len(), 2);
    }

    #[test]
    fn removes_known_runtime_pair_only_when_both_links_are_private() {
        let mut fixture = Fixture::new();
        let engine = fixture.ship(ENGINE, b"engine");
        let worker = fixture.data.join(WORKER);
        fs::create_dir_all(worker.parent().unwrap()).unwrap();
        fs::hard_link(&engine, &worker).unwrap();
        fixture.list(WORKER, b"engine");
        let external = fixture.exe.with_file_name("external.exe");
        fs::hard_link(&engine, &external).unwrap();
        let pin = fixture.pin();

        let result = fixture.remove(&pin).unwrap();
        assert!(result.removed.is_empty());
        assert_eq!(result.preserved.len(), 2);
        assert!(engine.exists() && worker.exists());
        assert_eq!(fs::read(&external).unwrap(), b"engine");

        fs::remove_file(external).unwrap();
        let result = fixture.remove(&pin).unwrap();
        assert!(result.preserved.is_empty(), "{:?}", result.preserved);
        assert_eq!(result.removed, [ENGINE, WORKER, PACKAGE_MANIFEST]);
        assert!(!engine.exists() && !worker.exists());
    }

    #[test]
    fn rejects_invalid_inventory_and_a_replaced_manifest_before_removing_anything() {
        let mut fixture = Fixture::new();
        let owned = fixture.ship("owned.bin", b"owner");
        fixture.list("../owned.bin", b"other");
        assert!(fixture.remove(&fixture.pin()).is_err());
        assert!(owned.exists());

        fixture.manifest.files.remove("../owned.bin");
        let pin = fixture.pin();
        fs::write(fixture.data.join(PACKAGE_MANIFEST), b"modified").unwrap();
        assert!(fixture.remove(&pin).is_err());
        assert!(owned.exists());
    }

    #[test]
    fn preserves_unknown_data_streams_and_removes_standard_zone_metadata() {
        let mut fixture = Fixture::new();
        let marked = fixture.ship("marked.bin", b"owned");
        let changed = fixture.ship("substituted_zone.bin", b"owned");
        let private = fixture.ship("with_notes.bin", b"owned");
        let zone = b"[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.invalid/a.zip\r\n";
        fs::write(format!("{}:Zone.Identifier", marked.display()), zone).unwrap();
        fs::write(
            format!("{}:Zone.Identifier", changed.display()),
            b"private notes",
        )
        .unwrap();
        let notes = format!("{}:notes", private.display());
        fs::write(&notes, b"private notes").unwrap();

        let result = fixture.remove(&fixture.pin()).unwrap();
        assert_eq!(result.removed, ["marked.bin"], "{:?}", result.preserved);
        assert_eq!(result.preserved.len(), 2);
        assert!(changed.exists() && private.exists());
        assert_eq!(fs::read(notes).unwrap(), b"private notes");
    }

    #[test]
    fn preserves_reparse_ancestors_and_target_bytes_even_when_the_hash_matches() {
        let mut fixture = Fixture::new();
        let outside = fixture.exe.with_file_name("Originals");
        fs::create_dir(&outside).unwrap();
        fs::write(outside.join("target.bin"), b"my original").unwrap();
        let junction = fixture.data.join("redirected");
        create_junction(&junction, &outside);
        fixture.list("redirected/target.bin", b"my original");

        let result = fixture.remove(&fixture.pin()).unwrap();
        let still_junction = fs::symlink_metadata(&junction).unwrap().file_attributes()
            & FILE_ATTRIBUTE_REPARSE_POINT
            != 0;
        fs::remove_dir(&junction).unwrap();

        assert!(result.removed.is_empty());
        assert_eq!(result.preserved.len(), 1);
        assert!(still_junction);
        assert_eq!(
            fs::read(outside.join("target.bin")).unwrap(),
            b"my original"
        );
    }

    // Creating an NTFS mount-point reparse fixture needs no symlink privilege
    // or child process. Both link and target are inside the fresh TempDir.
    pub(crate) fn create_junction(link: &Path, target: &Path) {
        const FSCTL_SET_REPARSE_POINT: u32 = 0x0009_00A4;
        const IO_REPARSE_TAG_MOUNT_POINT: u32 = 0xA000_0003;

        fs::create_dir(link).unwrap();
        let dir = File::options()
            .write(true)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .open(link)
            .unwrap();
        let target_name = target.display().to_string();
        let substitute: Vec<u16> = format!(r"\??\{target_name}").encode_utf16().collect();
        let print: Vec<u16> = target_name.encode_utf16().collect();
        let substitute_bytes = size_of_val(substitute.as_slice()) as u16;
        let print_bytes = size_of_val(print.as_slice()) as u16;
        let data_bytes = 8 + substitute_bytes + print_bytes + 4;
        let mut input = Vec::new();
        input.extend(IO_REPARSE_TAG_MOUNT_POINT.to_le_bytes());
        for value in [
            data_bytes,
            0,
            0,
            substitute_bytes,
            substitute_bytes + 2,
            print_bytes,
        ] {
            input.extend(value.to_le_bytes());
        }
        for value in substitute.into_iter().chain([0]).chain(print).chain([0]) {
            input.extend(value.to_le_bytes());
        }
        let mut bytes = 0;
        // SAFETY: The fixture directory handle and the matching reparse point
        // input and output buffers are valid for this synchronous API call.
        let result = unsafe {
            DeviceIoControl(
                dir.as_raw_handle(),
                FSCTL_SET_REPARSE_POINT,
                input.as_ptr().cast(),
                input.len() as u32,
                null_mut(),
                0,
                &mut bytes,
                null_mut(),
            )
        };
        assert_ne!(result, 0, "{}", io::Error::last_os_error());
    }
}
