#![cfg(windows)]

use std::fs::{self, File, OpenOptions};
use std::io;
use std::mem::{align_of, offset_of, size_of};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::AsRawHandle;
use std::path::{self, Component, Path, PathBuf, Prefix};

use windows_sys::Win32::Foundation::{ERROR_ALREADY_EXISTS, ERROR_INVALID_PARAMETER};
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_REPARSE_POINT, FILE_DISPOSITION_FLAG_DELETE,
    FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE, FILE_DISPOSITION_FLAG_POSIX_SEMANTICS,
    FILE_DISPOSITION_INFO_EX, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_READ_ATTRIBUTES, FILE_RENAME_INFO, FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE,
    FILE_TYPE_DISK, FileDispositionInfoEx, FileRenameInfo, FileRenameInfoEx, GetFileType,
    SetFileInformationByHandle,
};

const SHARE_ALL: u32 = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
const RENAME_REPLACE_IF_EXISTS: u32 = 1;
const RENAME_POSIX_SEMANTICS: u32 = 2;
const RENAME_IGNORE_READONLY: u32 = 0x40;
const MAX_WIDE_PATH: usize = 32_767;
const WORD_BYTES: usize = 8;
const RENAME_FLAGS_OFFSET: usize = offset_of!(FILE_RENAME_INFO, Anonymous);
const RENAME_LENGTH_OFFSET: usize = offset_of!(FILE_RENAME_INFO, FileNameLength);
const RENAME_NAME_OFFSET: usize = offset_of!(FILE_RENAME_INFO, FileName);
const DISPOSITION_BYTES: u32 = 4;

const _: () = {
    assert!(RENAME_FLAGS_OFFSET == 0);
    assert!(offset_of!(FILE_RENAME_INFO, RootDirectory) == size_of::<usize>());
    assert!(RENAME_LENGTH_OFFSET == 2 * size_of::<usize>());
    assert!(RENAME_NAME_OFFSET == RENAME_LENGTH_OFFSET + size_of::<u32>());
    assert!(size_of::<RenameWord>() == WORD_BYTES);
    assert!(align_of::<RenameWord>() >= align_of::<FILE_RENAME_INFO>());
    assert!(size_of::<FILE_DISPOSITION_INFO_EX>() == DISPOSITION_BYTES as usize);
    assert!(offset_of!(FILE_DISPOSITION_INFO_EX, Flags) == 0);
};

#[derive(Clone, Copy)]
#[repr(C, align(8))]
struct RenameWord([u8; WORD_BYTES]);

struct RenameInfo {
    buffer: Vec<RenameWord>,
    bytes: u32,
}

impl RenameInfo {
    fn new(target: &Path, flags: u32) -> io::Result<Self> {
        let name: Vec<_> = target
            .as_os_str()
            .encode_wide()
            .take(MAX_WIDE_PATH)
            .collect();
        if name.len() == MAX_WIDE_PATH {
            return Err(invalid_path(
                "rename target exceeds the Windows path length limit",
            ));
        }
        let name_bytes = name.len() * size_of::<u16>();
        let total = size_of::<FILE_RENAME_INFO>() + name_bytes;
        let mut buffer = vec![RenameWord([0; WORD_BYTES]); total.div_ceil(WORD_BYTES)];
        write_bytes(&mut buffer, RENAME_FLAGS_OFFSET, flags.to_le_bytes());
        let length = u32::try_from(name_bytes).map_err(io::Error::other)?;
        write_bytes(&mut buffer, RENAME_LENGTH_OFFSET, length.to_le_bytes());
        for (index, character) in name.into_iter().enumerate() {
            write_bytes(
                &mut buffer,
                RENAME_NAME_OFFSET + index * size_of::<u16>(),
                character.to_le_bytes(),
            );
        }
        let bytes = u32::try_from(total).map_err(io::Error::other)?;
        Ok(Self { buffer, bytes })
    }
}

fn write_bytes(words: &mut [RenameWord], offset: usize, bytes: impl IntoIterator<Item = u8>) {
    for (index, byte) in (offset..).zip(bytes) {
        words[index / WORD_BYTES].0[index % WORD_BYTES] = byte;
    }
}

struct DiskName(File);

#[derive(Clone, Copy)]
enum Change<'a> {
    Rename(&'a RenameInfo),
    Replace(&'a RenameInfo),
    Delete(&'a FILE_DISPOSITION_INFO_EX),
}

impl DiskName {
    fn open(path: &Path, access: u32, allow_directory: bool) -> io::Result<Self> {
        let file = OpenOptions::new()
            .access_mode(access | FILE_READ_ATTRIBUTES)
            .share_mode(SHARE_ALL)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS)
            .open(path)?;
        if unsafe { GetFileType(file.as_raw_handle()) } != FILE_TYPE_DISK {
            return Err(invalid_path("name must identify a disk file"));
        }
        let metadata = file.metadata()?;
        if metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return Err(invalid_path("name must not be a reparse point"));
        }
        if !(metadata.is_file() || allow_directory && metadata.is_dir()) {
            return Err(invalid_path("name must identify a regular file"));
        }
        Ok(Self(file))
    }

    fn apply(&self, change: Change<'_>) -> io::Result<()> {
        let (class, data, bytes) = match change {
            Change::Rename(name) => (FileRenameInfo, name.buffer.as_ptr().cast(), name.bytes),
            Change::Replace(name) => (FileRenameInfoEx, name.buffer.as_ptr().cast(), name.bytes),
            Change::Delete(info) => (
                FileDispositionInfoEx,
                std::ptr::from_ref(info).cast(),
                DISPOSITION_BYTES,
            ),
        };
        if unsafe { SetFileInformationByHandle(self.0.as_raw_handle(), class, data, bytes) } == 0 {
            Err(io::Error::last_os_error())
        } else {
            Ok(())
        }
    }

    fn delete(&self, flags: u32) -> io::Result<()> {
        let disposition = FILE_DISPOSITION_INFO_EX { Flags: flags };
        self.apply(Change::Delete(&disposition))
    }
}

fn invalid_path(message: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidInput, message)
}

fn checked_path(path: &Path) -> io::Result<PathBuf> {
    let path = path::absolute(path)?;
    if path.file_name().is_none() {
        return Err(invalid_path("operation requires a file or directory name"));
    }
    for component in path.components() {
        let invalid = match component {
            Component::Prefix(prefix) => match prefix.kind() {
                Prefix::Disk(_) | Prefix::VerbatimDisk(_) => false,
                Prefix::UNC(_, share) | Prefix::VerbatimUNC(_, share) => {
                    share.eq_ignore_ascii_case("pipe") || share.eq_ignore_ascii_case("mailslot")
                }
                Prefix::DeviceNS(_) | Prefix::Verbatim(_) => true,
            },
            Component::Normal(name) => name
                .as_encoded_bytes()
                .iter()
                .any(|byte| matches!(byte, b':' | 0)),
            _ => false,
        };
        if invalid {
            return Err(invalid_path("name must identify a filesystem entry"));
        }
    }
    Ok(path)
}

pub fn rename_no_clobber(source: &Path, target: &Path) -> io::Result<()> {
    let target = checked_path(target)?;
    if fs::symlink_metadata(&target).is_ok() {
        return Err(io::Error::from_raw_os_error(
            ERROR_ALREADY_EXISTS.cast_signed(),
        ));
    }
    let info = RenameInfo::new(&target, 0)?;
    let source = DiskName::open(&checked_path(source)?, DELETE, true)?;
    match source.apply(Change::Rename(&info)) {
        Err(error)
            if error.kind() != io::ErrorKind::AlreadyExists
                && fs::symlink_metadata(&target).is_ok() =>
        {
            Err(io::Error::from_raw_os_error(
                ERROR_ALREADY_EXISTS.cast_signed(),
            ))
        }
        result => result,
    }
}

pub fn replace_file(source: &Path, target: &Path) -> io::Result<()> {
    let target = checked_path(target)?;
    let info = RenameInfo::new(
        &target,
        RENAME_REPLACE_IF_EXISTS | RENAME_POSIX_SEMANTICS | RENAME_IGNORE_READONLY,
    )?;
    let _target_name = match DiskName::open(&target, DELETE, false) {
        Ok(name) => Some(name),
        Err(error) if error.kind() == io::ErrorKind::NotFound => None,
        Err(error) => return Err(error),
    };
    DiskName::open(&checked_path(source)?, DELETE, false)?.apply(Change::Replace(&info))
}

pub fn delete_file(path: &Path) -> io::Result<()> {
    let name = DiskName::open(&checked_path(path)?, DELETE, false)?;
    let flags = FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE;
    match name.delete(flags | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS) {
        Err(error) if error.raw_os_error() == Some(ERROR_INVALID_PARAMETER.cast_signed()) => {
            name.delete(flags)
        }
        result => result,
    }
}

#[must_use]
pub fn available_memory() -> Option<u64> {
    use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    const _: () = assert!(size_of::<MEMORYSTATUSEX>() == 64);
    let mut status = MEMORYSTATUSEX {
        dwLength: 64,
        ..MEMORYSTATUSEX::default()
    };
    let ok = unsafe { GlobalMemoryStatusEx(&raw mut status) };
    (ok != 0).then_some(status.ullAvailPhys)
}
