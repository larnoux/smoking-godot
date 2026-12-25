use std::fs::{self, DirEntry, File, Metadata, ReadDir};
use std::io;
use std::path::{Path, PathBuf};

use std::time::Duration;

pub(super) use crate::directories::{Directory, pin_to, real_directory, reparse};
use crate::directories::{pin, pin_absolute};
#[cfg(windows)]
use crate::process::winfs;
use crate::records::selection::Retry;
use crate::store::Error;
use crate::store::fs_ops;
#[cfg(windows)]
use std::os::windows::fs::MetadataExt;

use super::{OUTSIDE, io_failure};

const REMOVE_ATTEMPTS: usize = 20;
const REMOVE_DELAY: Duration = Duration::from_millis(50);
#[cfg(windows)]
const DIRECTORY: u32 = 0x10;
pub(super) fn real_file(metadata: &Metadata) -> bool {
    metadata.is_file() && !reparse(metadata)
}

pub(super) fn present(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok()
}

fn invalid_path() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "path is not a real directory inside the store",
    )
}

pub(super) fn outside(path: &Path) -> Error {
    Error::new(
        5,
        OUTSIDE,
        format!(
            "{} does not resolve to a real name in its store class; it was not touched",
            path.display()
        ),
        serde_json::json!({"path": path.to_string_lossy()}),
    )
}

pub(super) fn guard(
    root: &Path,
    class: &Path,
    path: &Path,
) -> Result<Option<Vec<Directory>>, Error> {
    if path.parent() != Some(class) || path.file_name().is_none() {
        return Err(outside(path));
    }
    let held = match pin_to(root, class, false) {
        Ok(held) => held,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(outside(path)),
    };
    match fs::symlink_metadata(path) {
        Ok(metadata) if reparse(&metadata) => Err(outside(path)),
        Ok(_) => Ok(Some(held)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(io_failure(path, &error)),
    }
}

pub(super) fn entries(path: &Path) -> Result<Vec<DirEntry>, Error> {
    let mut children = match fs::read_dir(path) {
        Ok(result) => result
            .collect::<io::Result<Vec<_>>>()
            .map_err(|error| io_failure(path, &error))?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(io_failure(path, &error)),
    };
    children.sort_unstable_by_key(DirEntry::file_name);
    Ok(children)
}

pub(super) fn bytes(path: &Path) -> u64 {
    fs::symlink_metadata(path).map_or(0, |metadata| metadata.len())
}

pub(crate) fn measure_tree(path: &Path) -> u64 {
    let Ok(info) = fs::symlink_metadata(path) else {
        return 0;
    };
    if real_file(&info) {
        return info.len();
    }
    let Ok(root) = open_tree(path.to_owned()) else {
        return 0;
    };
    let mut stack = vec![root];
    let mut bytes = 0u64;
    while let Some(tree) = stack.last_mut() {
        match tree.contents.next() {
            Some(Ok(entry)) => {
                let path = entry.path();
                let Ok(info) = fs::symlink_metadata(&path) else {
                    continue;
                };
                if real_directory(&info) {
                    if let Ok(child) = open_tree(path) {
                        stack.push(child);
                    }
                } else if real_file(&info) {
                    bytes = bytes.saturating_add(info.len());
                }
            }
            Some(Err(_)) => {}
            None => {
                stack.pop();
            }
        }
    }
    bytes
}

pub(super) use crate::store::fs_ops::sharing_failure as busy;
const REMOVE_RETRY: Retry = Retry {
    retries: REMOVE_ATTEMPTS,
    delay: REMOVE_DELAY,
};

fn retry_remove(action: impl FnMut() -> io::Result<()>) -> io::Result<()> {
    match fs_ops::retry_io(REMOVE_RETRY, action) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        result => result,
    }
}

pub(super) fn read(path: &Path, limit: u64) -> io::Result<Vec<u8>> {
    fs_ops::read_retrying(path, Retry::default(), limit)
}

pub(super) fn unlink(path: &Path) -> io::Result<()> {
    #[cfg(windows)]
    {
        retry_remove(|| sg_windows_names::delete_file(path))
    }
    #[cfg(not(windows))]
    {
        retry_remove(|| fs::remove_file(path))
    }
}

fn unlink_reparse(path: &Path, info: &Metadata) -> io::Result<()> {
    #[cfg(windows)]
    if info.file_attributes() & DIRECTORY != 0 {
        return rmdir(path);
    }
    #[cfg(not(windows))]
    let _ = info;
    retry_remove(|| fs::remove_file(path))
}

pub(super) fn rmdir(path: &Path) -> io::Result<()> {
    retry_remove(|| fs::remove_dir(path))
}

pub(super) fn rename(source: &Path, destination: &Path) -> io::Result<()> {
    #[cfg(windows)]
    {
        fs_ops::retry_io(REMOVE_RETRY, || {
            sg_windows_names::rename_no_clobber(source, destination)
        })
    }
    #[cfg(not(windows))]
    {
        let _ = (source, destination);
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "generation removal requires a supported game lease protocol",
        ))
    }
}

pub(super) enum Lease {
    Absent,
    #[cfg_attr(not(windows), allow(dead_code))]
    Free(File),
    #[cfg_attr(not(windows), allow(dead_code))]
    Held,
    Unprobeable,
}

#[cfg(windows)]
pub(super) fn probe(path: &Path) -> Lease {
    match fs::symlink_metadata(path) {
        Ok(info) if real_file(&info) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Lease::Absent,
        _ => return Lease::Unprobeable,
    }
    match winfs::open_exclusive(path) {
        Ok(handle) => Lease::Free(handle),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Lease::Absent,
        Err(error) if winfs::lock_conflict(&error) => Lease::Held,
        Err(_) => Lease::Unprobeable,
    }
}

#[cfg(not(windows))]
pub(super) fn probe(_path: &Path) -> Lease {
    Lease::Unprobeable
}

struct Tree {
    path: PathBuf,
    contents: ReadDir,
    pin: Directory,
}

fn open_tree(path: PathBuf) -> io::Result<Tree> {
    let pin = pin(&path)?;
    let contents = fs::read_dir(&path)?;
    Ok(Tree {
        path,
        contents,
        pin,
    })
}

fn remove_leaf(path: &Path, info: &Metadata) -> io::Result<u64> {
    if reparse(info) {
        unlink_reparse(path, info)?;
        Ok(0)
    } else {
        unlink(path)?;
        Ok(info.len())
    }
}

pub(super) fn remove_bytes(path: &Path) -> io::Result<u64> {
    let info = match fs::symlink_metadata(path) {
        Ok(info) => info,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(0),
        Err(error) => return Err(error),
    };
    if !real_directory(&info) {
        return remove_leaf(path, &info);
    }
    let mut stack = vec![open_tree(path.to_owned())?];
    let mut bytes = 0u64;
    while let Some(tree) = stack.last_mut() {
        if let Some(entry) = tree.contents.next() {
            let path = entry?.path();
            let info = fs::symlink_metadata(&path)?;
            if real_directory(&info) {
                stack.push(open_tree(path)?);
            } else {
                bytes = bytes.saturating_add(remove_leaf(&path, &info)?);
            }
        } else if let Some(Tree {
            path,
            contents,
            pin,
        }) = stack.pop()
        {
            drop(contents);
            drop(pin);
            rmdir(&path)?;
        }
    }
    Ok(bytes)
}

pub fn remove_tree(path: &Path) -> io::Result<()> {
    let path = std::path::absolute(path)?;
    let parent = path.parent().ok_or_else(invalid_path)?;
    let _pin = match pin_absolute(parent, false) {
        Ok(pin) => pin,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    remove_bytes(&path).map(|_| ())
}
