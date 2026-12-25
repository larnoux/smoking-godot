use std::fs::{File, OpenOptions};
use std::io;
use std::path::Path;

#[cfg(windows)]
pub use sg_windows_names::{delete_file, rename_no_clobber, replace_file};

#[cfg(windows)]
use std::os::windows::fs::OpenOptionsExt;

#[cfg(windows)]
const SHARE_READ: u32 = 1;
#[cfg(windows)]
const SHARE_WRITE: u32 = 2;
#[cfg(windows)]
const SHARE_DELETE: u32 = 4;
#[cfg(windows)]
const DELETE_ACCESS: u32 = 0x0001_0000;
#[cfg(windows)]
const BACKUP_SEMANTICS: u32 = 0x0200_0000;

pub fn open_shared_read(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    options.share_mode(SHARE_READ | SHARE_WRITE);
    options.open(path)
}

#[cfg(windows)]
pub fn open_deny_write(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .read(true)
        .share_mode(SHARE_READ)
        .open(path)
}

#[cfg(windows)]
pub fn open_exclusive(path: &Path) -> io::Result<File> {
    OpenOptions::new().read(true).share_mode(0).open(path)
}

#[cfg(windows)]
pub fn open_lock_file(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .share_mode(0)
        .open(path)
}

#[cfg(windows)]
#[must_use]
pub fn lock_conflict(error: &io::Error) -> bool {
    matches!(error.raw_os_error(), Some(32 | 33))
}

#[cfg(windows)]
pub(super) fn create_log(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .share_mode(SHARE_READ | SHARE_WRITE)
        .open(path)
}

#[cfg(windows)]
#[must_use]
pub fn directory_released(path: &Path) -> bool {
    let result = OpenOptions::new()
        .access_mode(DELETE_ACCESS)
        .share_mode(SHARE_READ | SHARE_WRITE | SHARE_DELETE)
        .custom_flags(BACKUP_SEMANTICS)
        .open(path);
    !matches!(result, Err(error) if error.raw_os_error() == Some(32))
}

#[cfg(target_os = "linux")]
fn linux_lock(
    path: &Path,
    flags: rustix::fs::OFlags,
    operation: rustix::fs::FlockOperation,
) -> io::Result<File> {
    use rustix::fs::{Mode, OFlags, flock, open};
    let file = File::from(open(
        path,
        flags | OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::NONBLOCK,
        Mode::RUSR | Mode::WUSR,
    )?);
    if !file.metadata()?.is_file() {
        return Err(io::Error::from(io::ErrorKind::InvalidData));
    }
    flock(&file, operation)?;
    Ok(file)
}

#[cfg(target_os = "linux")]
pub fn open_lock_file(path: &Path) -> io::Result<File> {
    use rustix::fs::{FlockOperation, OFlags};
    linux_lock(
        path,
        OFlags::RDWR | OFlags::CREATE,
        FlockOperation::NonBlockingLockExclusive,
    )
}

#[cfg(target_os = "linux")]
pub fn open_exclusive(path: &Path) -> io::Result<File> {
    use rustix::fs::{FlockOperation, OFlags};
    linux_lock(
        path,
        OFlags::RDONLY,
        FlockOperation::NonBlockingLockExclusive,
    )
}

#[cfg(target_os = "linux")]
pub fn open_lease_shared(path: &Path) -> io::Result<File> {
    use rustix::fs::{FlockOperation, OFlags};
    linux_lock(path, OFlags::RDONLY, FlockOperation::NonBlockingLockShared)
}

#[cfg(target_os = "linux")]
#[must_use]
pub fn lock_conflict(error: &io::Error) -> bool {
    error.kind() == io::ErrorKind::WouldBlock
}

#[cfg(target_os = "linux")]
pub fn rename_no_clobber(source: &Path, target: &Path) -> io::Result<()> {
    use rustix::fs::{CWD, RenameFlags, renameat_with};
    renameat_with(CWD, source, CWD, target, RenameFlags::NOREPLACE).map_err(Into::into)
}
