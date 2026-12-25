use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{SystemTime, UNIX_EPOCH};

pub(crate) use crate::directories::reparse as is_reparse;

use sha2::{Digest, Sha256};

use crate::process::winfs;
use crate::records::selection::Retry;

static TEMP_NUMBER: AtomicU64 = AtomicU64::new(0);
const COPY_CHUNK: usize = 64 * 1024;

pub(super) struct Temporary {
    pub(super) path: PathBuf,
    owned: bool,
}

impl Temporary {
    pub(super) fn create(parent: &Path, prefix: &str, suffix: &str) -> io::Result<(Self, File)> {
        for _ in 0..16 {
            let path = parent.join(format!("{prefix}{}{suffix}", unique_name()));
            match File::create_new(&path) {
                Ok(file) => return Ok((Self { path, owned: true }, file)),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error),
            }
        }
        Err(io::Error::from(io::ErrorKind::AlreadyExists))
    }

    pub(super) fn transferred(&mut self) {
        self.owned = false;
    }
}

impl Drop for Temporary {
    fn drop(&mut self) {
        if self.owned {
            let _removed = delete_file(&self.path);
        }
    }
}

fn unique_name() -> String {
    let clock = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let sequence = TEMP_NUMBER.fetch_add(1, Ordering::Relaxed).rotate_left(32);
    let unique =
        (clock & u128::from(u64::MAX)) ^ u128::from(sequence ^ u64::from(std::process::id()));
    format!("{unique:016x}")
}

pub(super) fn open_lock(path: &Path) -> io::Result<File> {
    #[cfg(any(windows, target_os = "linux"))]
    {
        winfs::open_lock_file(path)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = path;
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "store mutation requires the Windows store lock",
        ))
    }
}

pub(super) fn lock_conflict(error: &io::Error) -> bool {
    #[cfg(windows)]
    {
        winfs::lock_conflict(error)
    }
    #[cfg(not(windows))]
    {
        error.kind() == io::ErrorKind::WouldBlock
    }
}

pub(super) fn seal(path: &Path) -> io::Result<()> {
    let mut permissions = fs::metadata(path)?.permissions();
    if !permissions.readonly() {
        permissions.set_readonly(true);
        fs::set_permissions(path, permissions)?;
    }
    Ok(())
}

pub(super) fn delete_file(path: &Path) -> io::Result<()> {
    #[cfg(windows)]
    {
        sg_windows_names::delete_file(path)
    }
    #[cfg(not(windows))]
    {
        fs::remove_file(path)
    }
}

pub(super) fn replace_object(source: &Path, target: &Path) -> io::Result<()> {
    #[cfg(windows)]
    {
        sg_windows_names::replace_file(source, target)
    }
    #[cfg(not(windows))]
    {
        fs::rename(source, target)
    }
}

pub(super) fn rename_noreplace(source: &Path, target: &Path, retry: Retry) -> io::Result<()> {
    retry_io(retry, || {
        let result = rename_exclusive(source, target);
        if let Err(error) = result {
            if error.kind() == io::ErrorKind::AlreadyExists || fs::symlink_metadata(target).is_ok()
            {
                return Err(io::Error::from(io::ErrorKind::AlreadyExists));
            }
            return Err(error);
        }
        Ok(())
    })
}

fn rename_exclusive(source: &Path, target: &Path) -> io::Result<()> {
    #[cfg(any(windows, target_os = "linux"))]
    {
        winfs::rename_no_clobber(source, target)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = (source, target);
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "store publication requires Windows no-clobber rename",
        ))
    }
}

pub(crate) fn read_retrying(path: &Path, retry: Retry, limit: u64) -> io::Result<Vec<u8>> {
    retry_io(retry, || {
        let input = regular_file(path)?;
        if input.metadata()?.len() > limit {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "file exceeds the record size limit",
            ));
        }
        let mut result = Vec::new();
        input
            .take(limit.saturating_add(1))
            .read_to_end(&mut result)?;
        if u64::try_from(result.len()).map_err(io::Error::other)? > limit {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "file exceeds the record size limit",
            ));
        }
        Ok(result)
    })
}

pub(super) fn write_replacing(path: &Path, data: &[u8], retry: Retry) -> io::Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "target has no parent"))?;
    let name = path
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "target has no file name"))?
        .to_string_lossy();
    let (mut temporary, file) = Temporary::create(parent, &format!(".{name}."), ".tmp")?;
    write_synced(file, data)?;
    retry_io(retry, || fs::rename(&temporary.path, path))?;
    temporary.transferred();
    Ok(())
}

pub(super) fn write_if_absent(path: &Path, data: &[u8]) -> io::Result<()> {
    match File::create_new(path) {
        Ok(file) => write_synced(file, data),
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Ok(()),
        Err(error) => Err(error),
    }
}

pub(super) fn write_new(path: &Path, data: &[u8]) -> io::Result<()> {
    write_synced(File::create_new(path)?, data)
}

fn write_synced(mut file: File, data: &[u8]) -> io::Result<()> {
    file.write_all(data)?;
    file.sync_all()
}

pub(crate) fn retry_io<T>(
    retry: Retry,
    mut action: impl FnMut() -> io::Result<T>,
) -> io::Result<T> {
    let mut remaining = retry.retries.max(1);
    loop {
        match action() {
            Err(error) if remaining > 1 && sharing_failure(&error) => {
                remaining -= 1;
                thread::sleep(retry.delay);
            }
            result => return result,
        }
    }
}

pub(crate) fn sharing_failure(error: &io::Error) -> bool {
    matches!(error.raw_os_error(), Some(5 | 32 | 33))
        || error.kind() == io::ErrorKind::PermissionDenied
}

fn regular_file(path: &Path) -> io::Result<File> {
    #[cfg(windows)]
    let file = {
        use std::os::windows::fs::OpenOptionsExt;
        const OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        std::fs::OpenOptions::new()
            .read(true)
            .share_mode(3)
            .custom_flags(OPEN_REPARSE_POINT)
            .open(path)?
    };
    #[cfg(not(windows))]
    let file = {
        if is_reparse(&fs::symlink_metadata(path)?) {
            return Err(io::Error::from(io::ErrorKind::InvalidData));
        }
        winfs::open_shared_read(path)?
    };
    let info = file.metadata()?;
    if !info.is_file() || is_reparse(&info) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "expected a regular file",
        ));
    }
    Ok(file)
}

pub(super) fn hash_file(path: &Path) -> io::Result<(u64, String)> {
    stream_hash(regular_file(path)?, io::sink())
}

pub(super) fn copy_hashed(source: &Path, mut target: File) -> io::Result<(u64, String)> {
    let result = stream_hash(regular_file(source)?, &mut target)?;
    target.sync_all()?;
    Ok(result)
}

fn stream_hash(mut source: File, mut target: impl Write) -> io::Result<(u64, String)> {
    let mut digest = Sha256::new();
    let mut size = 0u64;
    let mut buffer = vec![0; COPY_CHUNK];
    loop {
        let count = match source.read(&mut buffer) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            result => result?,
        };
        if count == 0 {
            break;
        }
        size += u64::try_from(count).map_err(io::Error::other)?;
        digest.update(&buffer[..count]);
        target.write_all(&buffer[..count])?;
    }
    Ok((size, hex::encode(digest.finalize())))
}

pub(super) fn can_safe_link(dir: &Path) -> bool {
    probe_link(dir).unwrap_or(false)
}

fn probe_link(dir: &Path) -> io::Result<bool> {
    let (source, file) = Temporary::create(dir, ".probe-", ".tmp")?;
    write_synced(file, b"x")?;
    seal(&source.path)?;
    let link = dir.join(format!(".probe-{}.tmp", unique_name()));
    fs::hard_link(&source.path, &link)?;
    let mut owned = Temporary {
        path: link,
        owned: true,
    };
    delete_file(&owned.path)?;
    owned.transferred();
    Ok(fs::metadata(&source.path)?.permissions().readonly()
        && fs::symlink_metadata(&owned.path)
            .is_err_and(|error| error.kind() == io::ErrorKind::NotFound))
}

pub(super) fn remove_owned_dir(parent: &Path, directory: &Path) -> io::Result<()> {
    let metadata = fs::symlink_metadata(directory)?;
    if is_reparse(&metadata)
        || !metadata.is_dir()
        || directory.canonicalize()?.parent() != Some(&parent.canonicalize()?)
    {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "refusing to remove a directory outside its staging parent",
        ));
    }
    crate::cleanup::remove_tree(directory)
}
