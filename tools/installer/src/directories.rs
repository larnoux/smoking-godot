use std::fs::{self, File, Metadata};
use std::io;
use std::path::{Component, Path, PathBuf};

#[cfg(windows)]
use std::fs::OpenOptions;
#[cfg(windows)]
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};

#[cfg(windows)]
const REPARSE: u32 = 0x400;
#[cfg(windows)]
const OPEN_REPARSE: u32 = 0x0020_0000;
#[cfg(windows)]
const BACKUP_SEMANTICS: u32 = 0x0200_0000;
#[cfg(windows)]
const READ_ATTRIBUTES: u32 = 0x80;
#[cfg(windows)]
const SHARE_READ_WRITE: u32 = 3;

pub(crate) struct Directory {
    _handle: File,
}

pub(crate) fn reparse(metadata: &Metadata) -> bool {
    #[cfg(windows)]
    {
        metadata.file_attributes() & REPARSE != 0
    }
    #[cfg(not(windows))]
    {
        metadata.file_type().is_symlink()
    }
}

pub(crate) fn real_directory(metadata: &Metadata) -> bool {
    metadata.is_dir() && !reparse(metadata)
}

fn invalid_path() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "path is not a real directory inside the store",
    )
}

pub(crate) fn pin(path: &Path) -> io::Result<Directory> {
    #[cfg(windows)]
    let handle = OpenOptions::new()
        .access_mode(READ_ATTRIBUTES)
        .share_mode(SHARE_READ_WRITE)
        .custom_flags(OPEN_REPARSE | BACKUP_SEMANTICS)
        .open(path)?;
    #[cfg(not(windows))]
    let handle = {
        if !real_directory(&fs::symlink_metadata(path)?) {
            return Err(invalid_path());
        }
        File::open(path)?
    };
    if !real_directory(&handle.metadata()?) {
        return Err(invalid_path());
    }
    Ok(Directory { _handle: handle })
}

pub(crate) fn pin_to(root: &Path, path: &Path, create: bool) -> io::Result<Vec<Directory>> {
    let relative = path.strip_prefix(root).map_err(|_| invalid_path())?;
    let mut here = root.to_owned();
    let mut held = vec![pin(&here)?];
    for part in relative.components() {
        let Component::Normal(name) = part else {
            return Err(invalid_path());
        };
        here.push(name);
        match pin(&here) {
            Ok(directory) => held.push(directory),
            Err(error) if create && error.kind() == io::ErrorKind::NotFound => {
                match fs::create_dir(&here) {
                    Ok(()) => {}
                    Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                    Err(error) => return Err(error),
                }
                held.push(pin(&here)?);
            }
            Err(error) => return Err(error),
        }
    }
    Ok(held)
}

pub(crate) fn pin_absolute(path: &Path, create: bool) -> io::Result<Vec<Directory>> {
    let path = std::path::absolute(path)?;
    let root = path.ancestors().last().ok_or_else(invalid_path)?;
    if !root.has_root() {
        return Err(invalid_path());
    }
    pin_to(root, &path, create)
}

pub(crate) fn is_inside(path: &Path, folder: &Path) -> io::Result<bool> {
    let path = resolve(path)?;
    let folder = resolve(folder)?;
    #[cfg(windows)]
    {
        let path = path.to_string_lossy().to_lowercase();
        let folder = folder.to_string_lossy().to_lowercase();
        Ok(Path::new(&path).starts_with(Path::new(&folder)))
    }
    #[cfg(not(windows))]
    {
        Ok(path.starts_with(folder))
    }
}

pub(crate) fn resolve(path: &Path) -> io::Result<PathBuf> {
    let absolute = std::path::absolute(path)?;
    let mut suffix = Vec::new();
    for ancestor in absolute.ancestors() {
        match fs::canonicalize(ancestor) {
            Ok(mut found) => {
                for part in suffix.into_iter().rev() {
                    found.push(part);
                }
                return Ok(found);
            }
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
                ) =>
            {
                if let Some(name) = ancestor.file_name() {
                    suffix.push(name.to_owned());
                }
            }
            Err(error) => return Err(error),
        }
    }
    Ok(absolute)
}

pub(crate) fn regular(path: &Path, lock: bool) -> io::Result<File> {
    let mut options = fs::OpenOptions::new();
    options.read(true);
    if lock {
        options.write(true).create(true).truncate(false);
    }
    #[cfg(windows)]
    options
        .custom_flags(OPEN_REPARSE)
        .share_mode(if lock { SHARE_READ_WRITE } else { 1 });
    #[cfg(not(windows))]
    if fs::symlink_metadata(path).is_ok_and(|info| reparse(&info)) {
        return Err(invalid_path());
    }
    let file = options.open(path)?;
    let meta = file.metadata()?;
    if !meta.is_file() || reparse(&meta) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "expected an ordinary file",
        ));
    }
    Ok(file)
}
