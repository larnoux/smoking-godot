use md5::Md5;
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashSet};
use std::io::{self, Read, Seek, SeekFrom};
use thiserror::Error;

const HEADER_BYTES: u64 = 40;
const ENCRYPTED: u32 = 1;
const RELATIVE: u32 = 2;
const REMOVAL: u32 = 2;
const MAX_PATH: usize = 4096;

#[derive(Debug, Error)]
pub enum Error {
    #[error("bad_magic")]
    Magic,
    #[error("unsupported_format_version")]
    Version,
    #[error("table_truncated")]
    Truncated,
    #[error("encrypted_directory")]
    EncryptedDirectory,
    #[error("unsupported_pack_flags")]
    PackFlags,
    #[error("encrypted_entry")]
    EncryptedEntry,
    #[error("duplicate_path")]
    Duplicate,
    #[error("entry_out_of_range")]
    Range,
    #[error("unreadable")]
    Unreadable(#[source] io::Error),
}

impl From<io::Error> for Error {
    fn from(error: io::Error) -> Self {
        match error.kind() {
            io::ErrorKind::UnexpectedEof => Self::Truncated,
            _ => Self::Unreadable(error),
        }
    }
}

#[derive(Debug, Serialize)]
pub struct Header {
    pub format_version: u32,
    pub engine_version: [u32; 3],
    pub flags: u32,
    pub file_base: u64,
    pub directory_offset: u64,
    pub count: u32,
    pub file_size: u64,
}

#[derive(Debug, Serialize)]
pub struct Entry {
    pub path: String,
    pub stored: String,
    pub offset: u128,
    pub size: u64,
    pub md5: String,
    pub flags: u32,
}

#[derive(Debug, Serialize)]
pub struct Pack {
    pub header: Header,
    pub entries: Vec<Entry>,
}

fn bytes<const N: usize>(reader: &mut impl Read) -> Result<[u8; N], Error> {
    let mut data = [0; N];
    reader.read_exact(&mut data)?;
    Ok(data)
}

fn word(reader: &mut impl Read) -> Result<u32, Error> {
    Ok(u32::from_le_bytes(bytes(reader)?))
}

fn wide(reader: &mut impl Read) -> Result<u64, Error> {
    Ok(u64::from_le_bytes(bytes(reader)?))
}

impl Header {
    fn read(reader: &mut (impl Read + Seek)) -> Result<Self, Error> {
        let file_size = reader.seek(SeekFrom::End(0))?;
        reader.rewind()?;
        if file_size < 8 || bytes(reader)? != *b"GDPC" {
            return Err(Error::Magic);
        }
        let format_version = word(reader)?;
        if format_version != 4 {
            return Err(Error::Version);
        }
        let engine_version = [word(reader)?, word(reader)?, word(reader)?];
        let flags = word(reader)?;
        let file_base = wide(reader)?;
        let directory_offset = wide(reader)?;
        if flags & ENCRYPTED != 0 {
            return Err(Error::EncryptedDirectory);
        }
        if flags != RELATIVE {
            return Err(Error::PackFlags);
        }
        if !(HEADER_BYTES..=file_size).contains(&directory_offset) {
            return Err(Error::Truncated);
        }
        reader.seek(SeekFrom::Start(directory_offset))?;
        let count = word(reader)?;
        Ok(Self {
            format_version,
            engine_version,
            flags,
            file_base,
            directory_offset,
            count,
            file_size,
        })
    }
}

impl Entry {
    fn read(reader: &mut impl Read, base: u64) -> Result<Self, Error> {
        let length = word(reader)? as usize;
        let mut buffer = [0; MAX_PATH];
        let name = buffer.get_mut(..length).ok_or(Error::Truncated)?;
        reader.read_exact(name)?;
        let stored = String::from_utf8_lossy(name)
            .trim_end_matches('\0')
            .to_owned();
        let path = if stored.contains("://") {
            stored.clone()
        } else {
            format!("res://{stored}")
        };
        let relative = wide(reader)?;
        let size = wide(reader)?;
        let md5 = hex::encode(bytes::<16>(reader)?);
        let flags = word(reader)?;
        if flags & ENCRYPTED != 0 {
            return Err(Error::EncryptedEntry);
        }
        let offset = u128::from(relative) + u128::from(base);
        Ok(Self {
            path,
            stored,
            offset,
            size,
            md5,
            flags,
        })
    }
}

impl Pack {
    pub fn read(reader: &mut (impl Read + Seek)) -> Result<Self, Error> {
        let header = Header::read(reader)?;
        let mut entries = Vec::new();
        let mut seen = HashSet::new();
        for _ in 0..header.count {
            let entry = Entry::read(reader, header.file_base)?;
            if !seen.insert(entry.path.clone()) {
                return Err(Error::Duplicate);
            }
            if entry.flags & REMOVAL == 0
                && entry.offset + u128::from(entry.size) > u128::from(header.file_size)
            {
                return Err(Error::Range);
            }
            entries.push(entry);
        }
        Ok(Self { header, entries })
    }

    #[must_use]
    pub fn check_table(&self, expected: &BTreeMap<String, u64>) -> Vec<String> {
        let mut reasons = Vec::new();
        let mut found = BTreeMap::new();
        for entry in &self.entries {
            let name = &entry.path;
            if found.insert(name, entry.size).is_some() {
                reasons.push(format!("duplicate:{name}"));
            }
            if entry.flags & REMOVAL != 0 {
                reasons.push(format!("removal_entry:{name}"));
            }
        }
        for (name, size) in expected {
            match found.get(name) {
                None => reasons.push(format!("missing:{name}")),
                Some(actual) if actual != size => {
                    reasons.push(format!("size:{name}:{actual}/{size}"));
                }
                _ => {}
            }
        }
        for name in found.keys() {
            if !expected.contains_key(*name) {
                reasons.push(format!("unexpected:{name}"));
            }
        }
        reasons
    }

    pub fn verify_contents(
        &self,
        reader: &mut (impl Read + Seek),
        expected: &BTreeMap<String, String>,
    ) -> io::Result<Vec<String>> {
        let mut reasons = Vec::new();
        let entries: BTreeMap<_, _> = self.entries.iter().map(|e| (&e.path, e)).collect();
        let mut buffer = vec![0; 1 << 20];
        for (name, digest) in expected {
            let Some(entry) = entries.get(name) else {
                reasons.push(format!("missing:{name}"));
                continue;
            };
            let offset = u64::try_from(entry.offset).map_err(io::Error::other)?;
            reader.seek(SeekFrom::Start(offset))?;
            let mut data = reader.take(entry.size);
            let mut sha = Sha256::new();
            let mut md5 = Md5::new();
            loop {
                let n = data.read(&mut buffer)?;
                if n == 0 {
                    break;
                }
                sha.update(&buffer[..n]);
                md5.update(&buffer[..n]);
            }
            if data.limit() != 0 || hex::encode(sha.finalize()) != *digest {
                reasons.push(format!("content:{name}"));
            } else if hex::encode(md5.finalize()) != entry.md5 {
                reasons.push(format!("md5:{name}"));
            }
        }
        Ok(reasons)
    }
}
