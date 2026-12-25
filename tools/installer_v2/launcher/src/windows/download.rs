//! Windows-only transport and publication for the verified 1.1 source.
use crate::{
    download_data::{self, Archive, MARKER, Marker},
    maintenance,
    owned::FileId,
};
use sha2::{Digest, Sha256};
use std::{
    ffi::{OsStr, c_void},
    fs::{self, File},
    io::{self, Read, Seek, SeekFrom, Write},
    mem::{offset_of, size_of},
    os::windows::{ffi::OsStrExt, fs::OpenOptionsExt, io::AsRawHandle},
    path::{Path, PathBuf},
    ptr::{null, null_mut},
    sync::atomic::AtomicBool,
};
use windows_sys::Win32::{
    Networking::WinHttp::*,
    Storage::FileSystem::{
        DELETE, FILE_READ_ATTRIBUTES, FILE_READ_DATA, FILE_RENAME_INFO, FILE_SHARE_READ,
        FILE_SHARE_WRITE, FILE_TRAVERSE, FileRenameInfo, SetFileInformationByHandle,
    },
};

const HOST: &str = "github.com";
pub const REPOSITORY: &str = "perpetual-hydrofoil/smokinguns";
pub const TAG: &str = "v1.1-1";

pub fn release_page() -> String {
    format!("https://{HOST}/{REPOSITORY}/releases/tag/{TAG}")
}

fn resource() -> String {
    format!("/{REPOSITORY}/releases/download/{TAG}/smokinguns.tar.gz")
}

const TIMEOUT: i32 = 30_000;
const BUFFER_BYTES: usize = 64 * 1024;
const MARKER_LIMIT: u64 = 64 * 1024;

fn disk(error: impl std::fmt::Display) -> String {
    format!("The original game download folder could not be used: {error}")
}

fn network(action: &str) -> String {
    format!("{action}: {}", io::Error::last_os_error())
}

fn wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain([0]).collect()
}

struct HttpHandle(*mut c_void);

impl HttpHandle {
    fn new(value: *mut c_void, action: &str) -> Result<Self, String> {
        if value.is_null() {
            return Err(network(action));
        }
        Ok(Self(value))
    }

    fn option(&self, option: u32, value: u32) -> Result<(), String> {
        // SAFETY: The handle and the DWORD option value are valid for this synchronous call.
        if unsafe {
            WinHttpSetOption(
                self.0,
                option,
                (&raw const value).cast(),
                size_of::<u32>() as u32,
            )
        } == 0
        {
            return Err(network("Could not configure the download"));
        }
        Ok(())
    }
}

impl Drop for HttpHandle {
    fn drop(&mut self) {
        // SAFETY: This owns a successfully acquired WinHTTP handle.
        unsafe { WinHttpCloseHandle(self.0) };
    }
}

fn receive(
    file: &mut File,
    cancel: &AtomicBool,
    progress: &dyn Fn(u8, &str),
) -> Result<(), String> {
    download_data::check_cancel(cancel)?;
    progress(0, "Connecting to GitHub");
    let agent = wide("SmokinGunsGodot-ContentSetup/1");
    // SAFETY: All strings passed to WinHTTP are terminated and remain live across the synchronous calls.
    let session = HttpHandle::new(
        unsafe {
            WinHttpOpen(
                agent.as_ptr(),
                WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                null(),
                null(),
                0,
            )
        },
        "Could not open the download session",
    )?;
    session.option(
        WINHTTP_OPTION_REDIRECT_POLICY,
        WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP,
    )?;
    session.option(WINHTTP_OPTION_MAX_HTTP_AUTOMATIC_REDIRECTS, 8)?;
    // SAFETY: WinHTTP owns the live session; all timeouts are in milliseconds.
    if unsafe { WinHttpSetTimeouts(session.0, TIMEOUT, TIMEOUT, TIMEOUT, TIMEOUT) } == 0 {
        return Err(network("Could not set download timeouts"));
    }

    let host = wide(HOST);
    // SAFETY: The host string and session remain valid through the call.
    let connection = HttpHandle::new(
        unsafe { WinHttpConnect(session.0, host.as_ptr(), 443, 0) },
        "Could not connect to GitHub",
    )?;
    let resource = wide(&resource());
    let method = wide("GET");
    // SAFETY: The connection and request strings remain live during the call. The
    // initial request is HTTPS and redirects to HTTP are disabled on the session.
    let request = HttpHandle::new(
        unsafe {
            WinHttpOpenRequest(
                connection.0,
                method.as_ptr(),
                resource.as_ptr(),
                null(),
                null(),
                null(),
                WINHTTP_FLAG_SECURE,
            )
        },
        "Could not start the HTTPS download",
    )?;
    request.option(
        WINHTTP_OPTION_DISABLE_FEATURE,
        WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION,
    )?;
    download_data::check_cancel(cancel)?;
    // SAFETY: The live request has no extra headers or request body.
    if unsafe { WinHttpSendRequest(request.0, null(), 0, null(), 0, 0, 0) } == 0 {
        return Err(network("The download request failed"));
    }
    download_data::check_cancel(cancel)?;
    // SAFETY: The request handle is valid, and the reserved argument is null.
    if unsafe { WinHttpReceiveResponse(request.0, null_mut()) } == 0 {
        return Err(network("The download server did not respond"));
    }
    download_data::check_cancel(cancel)?;

    let mut status = 0u32;
    let mut length = size_of::<u32>() as u32;
    // SAFETY: The numerical status header is copied into the matching DWORD buffer.
    if unsafe {
        WinHttpQueryHeaders(
            request.0,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            null(),
            (&raw mut status).cast(),
            &mut length,
            null_mut(),
        )
    } == 0
    {
        return Err(network("Could not read the download status"));
    }
    if status != 200 {
        return Err(format!("The download server returned HTTP {status}."));
    }
    // A Content-Length is optional. If supplied, reject a changed release before
    // downloading; in all cases enforce the same size against the streamed body.
    let mut announced = 0u64;
    let mut length = size_of::<u64>() as u32;
    // SAFETY: NUMBER64 requests an unsigned 64-bit result in the provided buffer.
    let has_length = unsafe {
        WinHttpQueryHeaders(
            request.0,
            WINHTTP_QUERY_CONTENT_LENGTH | WINHTTP_QUERY_FLAG_NUMBER64,
            null(),
            (&raw mut announced).cast(),
            &mut length,
            null_mut(),
        )
    } != 0;
    if has_length && announced != download_data::DOWNLOAD_BYTES {
        return Err("The GitHub release has an unexpected download size.".into());
    }

    let mut buffer = [0u8; BUFFER_BYTES];
    let mut total = 0u64;
    let mut last = 0;
    loop {
        download_data::check_cancel(cancel)?;
        let mut read = 0u32;
        // SAFETY: The request and writable buffer are live; its capacity is passed explicitly.
        if unsafe {
            WinHttpReadData(
                request.0,
                buffer.as_mut_ptr().cast(),
                buffer.len() as u32,
                &mut read,
            )
        } == 0
        {
            return Err(network("The download was interrupted"));
        }
        if read == 0 {
            break;
        }
        total += u64::from(read);
        if total > download_data::DOWNLOAD_BYTES {
            return Err("The original game download exceeds its expected size.".into());
        }
        file.write_all(&buffer[..read as usize]).map_err(disk)?;
        let percent = (total * 70 / download_data::DOWNLOAD_BYTES) as u8;
        if percent != last {
            last = percent;
            progress(percent, "Downloading Smokin' Guns 1.1");
        }
    }
    if total != download_data::DOWNLOAD_BYTES {
        return Err("The original game download ended before it was complete.".into());
    }
    file.seek(SeekFrom::Start(0)).map_err(disk)?;
    Ok(())
}

fn dir_with_delete(parent: &File, name: &OsStr) -> io::Result<File> {
    let directory = maintenance::open_child(
        parent,
        name,
        FILE_TRAVERSE | FILE_READ_ATTRIBUTES | DELETE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
    )?;
    maintenance::checked_info(&directory, true)?;
    Ok(directory)
}

fn checked_file(parent: &File, name: &OsStr) -> Result<File, String> {
    let file = maintenance::open_child(
        parent,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )
    .map_err(disk)?;
    let info = maintenance::checked_info(&file, false).map_err(disk)?;
    if info.nNumberOfLinks != 1 {
        return Err("The downloaded game archive has another hard link.".into());
    }
    Ok(file)
}

fn reuse(
    root: &File,
    profile: &[Archive],
    cancel: &AtomicBool,
    progress: &dyn Fn(u8, &str),
) -> Result<(), String> {
    progress(0, "Checking the previously downloaded game");
    let marker = checked_file(root, OsStr::new(MARKER))?;
    if marker.metadata().map_err(disk)?.len() > MARKER_LIMIT {
        return Err("The existing download marker is too large.".into());
    }
    let marker: Marker = serde_json::from_reader(marker.take(MARKER_LIMIT)).map_err(disk)?;
    if !marker.matches(profile) {
        return Err(
            "The existing original game download is incomplete or belongs to a different release."
                .into(),
        );
    }
    let mut buffer = [0u8; BUFFER_BYTES];
    let mut done = 0u64;
    let total = profile.iter().map(|item| item.size).sum::<u64>();
    let mut last = 0;
    for item in profile {
        let (parents, name) = maintenance::open_parent(root, &item.path).map_err(disk)?;
        let mut input = checked_file(parents.last().unwrap(), name)?;
        if input.metadata().map_err(disk)?.len() != item.size {
            return Err(format!(
                "The existing {} has an unexpected size.",
                item.path
            ));
        }
        let mut digest = Sha256::new();
        loop {
            download_data::check_cancel(cancel)?;
            let count = input.read(&mut buffer).map_err(disk)?;
            if count == 0 {
                break;
            }
            digest.update(&buffer[..count]);
            done += count as u64;
            let percent = (done * 99 / total) as u8;
            if percent != last {
                last = percent;
                progress(percent, "Checking the previously downloaded game");
            }
        }
        if format!("{:x}", digest.finalize()) != item.sha256 {
            return Err(format!("The existing {} has changed.", item.path));
        }
    }
    Ok(())
}

struct Stage {
    path: PathBuf,
    root: File,
    directories: Vec<(String, File)>,
    files: Vec<(String, FileId)>,
    published: bool,
}

impl Stage {
    fn new(cache: &Path, cache_handle: &File) -> Result<Self, String> {
        // A fresh random staging name prevents overwriting anything left by a
        // crash or by a different program. Disable TempDir's recursive removal.
        let path = tempfile::Builder::new()
            .prefix("original-unpacking-")
            .tempdir_in(cache)
            .map_err(disk)?
            .keep();
        let root = dir_with_delete(cache_handle, path.file_name().unwrap()).map_err(disk)?;
        let mut stage = Self {
            path,
            root,
            directories: Vec::new(),
            files: Vec::new(),
            published: false,
        };
        for name in ["smokinguns", "baseq3"] {
            fs::create_dir(stage.path.join(name)).map_err(disk)?;
            let handle = dir_with_delete(&stage.root, OsStr::new(name)).map_err(disk)?;
            stage.directories.push((name.into(), handle));
        }
        Ok(stage)
    }

    fn create(&mut self, relative: &str) -> Result<File, String> {
        // Every component comes from the fixed verified source profile. The
        // directory handles above deny rename and deletion as we write.
        let file = File::options()
            .write(true)
            .create_new(true)
            .share_mode(0)
            .open(self.path.join(relative))
            .map_err(disk)?;
        let id = FileId::from(&maintenance::checked_info(&file, false).map_err(disk)?);
        self.files.push((relative.to_owned(), id));
        Ok(file)
    }

    fn publish(&mut self, final_path: &Path) -> Result<(), String> {
        // Closing child handles allows Windows to rename their parent. The root
        // remains pinned with DELETE access. Publish by that handle and refuse
        // to replace an existing destination, even when another writer races us.
        for (relative, created) in &self.files {
            let file = File::open(self.path.join(relative)).map_err(disk)?;
            let info = maintenance::checked_info(&file, false).map_err(disk)?;
            if FileId::from(&info) != *created || info.nNumberOfLinks != 1 {
                return Err("A temporary file changed during the download.".into());
            }
        }
        self.directories.clear();
        let name: Vec<u16> = final_path.as_os_str().encode_wide().chain([0]).collect();
        let bytes = offset_of!(FILE_RENAME_INFO, FileName) + name.len() * size_of::<u16>();
        let mut buffer = vec![0usize; bytes.div_ceil(size_of::<usize>())];
        let info = buffer.as_mut_ptr().cast::<FILE_RENAME_INFO>();
        // SAFETY: The aligned buffer holds the full variable-length structure and
        // UTF-16 name. RootDirectory and ReplaceIfExists remain zero.
        let success = unsafe {
            (*info).FileNameLength = ((name.len() - 1) * size_of::<u16>()) as u32;
            std::ptr::copy_nonoverlapping(
                name.as_ptr(),
                (&raw mut (*info).FileName).cast(),
                name.len(),
            );
            SetFileInformationByHandle(
                self.root.as_raw_handle(),
                FileRenameInfo,
                info.cast(),
                bytes as u32,
            )
        };
        if success == 0 {
            return Err(disk(io::Error::last_os_error()));
        }
        self.published = true;
        Ok(())
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        if self.published {
            return;
        }
        // Never traverse a junction or recursively remove the staging folder.
        // Remove only the fixed files created by this attempt, then empty dirs.
        // Retained handles were opened for deletion without sharing DELETE.
        // If they were closed for a failed publication, reopen by the pinned root.
        if self.directories.is_empty() && !self.files.is_empty() {
            for name in ["smokinguns", "baseq3"] {
                if let Ok(handle) = dir_with_delete(&self.root, OsStr::new(name)) {
                    self.directories.push((name.into(), handle));
                }
            }
        }
        for (relative, created) in &self.files {
            let (parent, name) = match relative.split_once('/') {
                Some((directory, name)) => {
                    let Some((_, handle)) =
                        self.directories.iter().find(|(dir, _)| dir == directory)
                    else {
                        continue;
                    };
                    (handle, name)
                }
                None => (&self.root, relative.as_str()),
            };
            if let Ok(file) =
                maintenance::open_child(parent, OsStr::new(name), DELETE | FILE_READ_ATTRIBUTES, 0)
                && let Ok(info) = maintenance::checked_info(&file, false)
                && FileId::from(&info) == *created
            {
                let _ = maintenance::set_disposition(&file, true);
            }
        }
        for (_, directory) in self.directories.drain(..) {
            let _ = maintenance::set_disposition(&directory, true);
        }
        let _ = maintenance::set_disposition(&self.root, true);
    }
}

/// Download the one supported public mirror on explicit wizard request. The
/// caller owns importer invocation and ownership-ledger capture/cleanup.
pub fn fetch(
    app: &Path,
    cancel: &AtomicBool,
    progress: &dyn Fn(u8, &str),
) -> Result<PathBuf, String> {
    let profile = download_data::profile()?;
    download_data::check_cancel(cancel)?;
    let ancestors = maintenance::open_application(app).map_err(disk)?;
    let app_handle = ancestors.last().unwrap();
    let cache_path = app.join("Cache");
    match fs::create_dir(&cache_path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(disk(error)),
    }
    let cache = maintenance::open_directory(app_handle, OsStr::new("Cache")).map_err(disk)?;
    let final_path = cache_path.join("original");
    match maintenance::open_directory(&cache, OsStr::new("original")) {
        Ok(existing) => {
            reuse(&existing, &profile, cancel, progress).map_err(|e|format!(
                "Choose a different 1.1 source or move the old download out of Cache before retrying.\n{e}"
            ))?;
            progress(100, "Original game is ready");
            return Ok(final_path);
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(disk(error)),
    }

    // The Windows tempfile handle deletes the compressed transfer when closed,
    // even after process termination. Its directory is pinned throughout.
    let mut transfer = tempfile::tempfile_in(&cache_path).map_err(disk)?;
    receive(&mut transfer, cancel, progress)?;
    let mut stage = Stage::new(&cache_path, &cache)?;
    download_data::extract(transfer, &profile, cancel, progress, |path| {
        stage.create(path)
    })?;
    download_data::check_cancel(cancel)?;
    let marker = Marker::from_profile(&profile);
    let mut marker_file = stage.create(MARKER)?;
    serde_json::to_writer(&mut marker_file, &marker).map_err(disk)?;
    marker_file.write_all(b"\n").map_err(disk)?;
    marker_file.sync_all().map_err(disk)?;
    drop(marker_file);
    download_data::check_cancel(cancel)?;
    stage.publish(&final_path)?;
    progress(100, "Original game is ready");
    Ok(final_path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn link_opens_the_release_and_download_still_targets_the_archive() {
        assert_eq!(
            release_page(),
            "https://github.com/perpetual-hydrofoil/smokinguns/releases/tag/v1.1-1"
        );
        assert_eq!(
            resource(),
            "/perpetual-hydrofoil/smokinguns/releases/download/v1.1-1/smokinguns.tar.gz"
        );
    }

    #[test]
    fn finished_stage_is_published_without_replacing_an_existing_folder() {
        let home = tempfile::tempdir().unwrap();
        let cache = home.path();
        let dirs = maintenance::open_application(cache).unwrap();
        let final_path = cache.join("original");
        for replace in [false, true] {
            let mut stage = Stage::new(cache, dirs.last().unwrap()).unwrap();
            let stage_path = stage.path.clone();
            stage
                .create("baseq3/pak0.pk3")
                .unwrap()
                .write_all(b"original")
                .unwrap();
            if replace {
                assert!(stage.publish(&final_path).is_err());
            } else {
                stage.publish(&final_path).unwrap();
            }
            drop(stage);
            assert!(!stage_path.exists());
            assert_eq!(
                fs::read(final_path.join("baseq3/pak0.pk3")).unwrap(),
                b"original"
            );
        }
    }

    #[test]
    fn replaced_download_is_neither_published_nor_deleted() {
        let home = tempfile::tempdir().unwrap();
        let dirs = maintenance::open_application(home.path()).unwrap();
        let mut stage = Stage::new(home.path(), dirs.last().unwrap()).unwrap();
        let path = stage.path.join("baseq3/pak0.pk3");
        drop(stage.create("baseq3/pak0.pk3").unwrap());
        fs::rename(&path, home.path().join("saved")).unwrap();
        fs::write(&path, b"keep").unwrap();
        assert!(stage.publish(&home.path().join("original")).is_err());
        drop(stage);
        assert_eq!(fs::read(path).unwrap(), b"keep");
    }

    #[test]
    fn aborted_stage_removes_only_its_own_entries() {
        let home = tempfile::tempdir().unwrap();
        let dirs = maintenance::open_application(home.path()).unwrap();
        let mut stage = Stage::new(home.path(), dirs.last().unwrap()).unwrap();
        let path = stage.path.clone();
        stage
            .create("baseq3/pak0.pk3")
            .unwrap()
            .write_all(b"partial")
            .unwrap();
        fs::write(path.join("note.txt"), b"keep").unwrap();
        drop(stage);
        assert_eq!(fs::read(path.join("note.txt")).unwrap(), b"keep");
        assert!(!path.join("baseq3/pak0.pk3").exists());
        assert!(!path.join("smokinguns").exists());
    }
}
