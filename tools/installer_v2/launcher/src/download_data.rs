//! Fixed inputs from the same source profile the importer will inspect. The
//! mirror's tar paths are used only to select streams. They are never used as
//! output paths.
use flate2::read::MultiGzDecoder;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    io::{self, Read, Write},
    sync::atomic::{AtomicBool, Ordering},
};

pub const DOWNLOAD_BYTES: u64 = 493_757_359;
pub const MARKER: &str = "unpack-complete.json";
pub const SCHEMA: &str = "sg.original_download/1";
pub const PATHS: [&str; 3] = [
    "smokinguns/sg_pak0.pk3",
    "smokinguns/included_fanpak0.pk3",
    "baseq3/pak0.pk3",
];
const PROFILE: &str = include_str!("../../../content_importer/source_profiles/sg11.json");
const TAR_LIMIT: u64 = 3 * 1024 * 1024 * 1024;
const ENTRY_LIMIT: usize = 65_536;
const META_LIMIT: u64 = 1024 * 1024;
const BLOCK: usize = 512;
const CHUNK: usize = 64 * 1024;

#[derive(Debug, Deserialize, Serialize)]
pub struct Archive {
    pub path: String,
    pub size: u64,
    pub sha256: String,
}

#[derive(Deserialize)]
struct Profile {
    profile_id: String,
    archives: Vec<Archive>,
}

#[derive(Deserialize, Serialize)]
pub struct Marker {
    pub schema: String,
    pub files: Vec<Member>,
}

#[derive(Deserialize, Serialize)]
pub struct Member {
    pub path: String,
    pub size: u64,
}

pub fn profile() -> Result<Vec<Archive>, String> {
    let profile: Profile = serde_json::from_str(PROFILE).map_err(|e| e.to_string())?;
    if profile.profile_id != "sg11"
        || profile.archives.len() != PATHS.len()
        || PATHS.iter().any(|path| {
            profile
                .archives
                .iter()
                .filter(|file| file.path == *path)
                .count()
                != 1
        })
        || profile.archives.iter().any(|file| {
            file.size == 0
                || file.size > 1024 * 1024 * 1024
                || file.sha256.len() != 64
                || !file.sha256.bytes().all(|b| b.is_ascii_hexdigit())
        })
    {
        return Err("The launcher's 1.1 source profile is invalid.".into());
    }
    Ok(profile.archives)
}

impl Marker {
    pub fn from_profile(archives: &[Archive]) -> Self {
        Self {
            schema: SCHEMA.into(),
            files: archives
                .iter()
                .map(|file| Member {
                    path: file.path.clone(),
                    size: file.size,
                })
                .collect(),
        }
    }

    pub fn matches(&self, archives: &[Archive]) -> bool {
        self.schema == SCHEMA
            && self.files.len() == archives.len()
            && archives.iter().all(|file| {
                self.files
                    .iter()
                    .filter(|member| member.path == file.path && member.size == file.size)
                    .count()
                    == 1
            })
    }
}

pub fn check_cancel(cancel: &AtomicBool) -> Result<(), String> {
    if cancel.load(Ordering::Relaxed) {
        return Err("Download cancelled.".into());
    }
    Ok(())
}

fn archive_error(error: impl std::fmt::Display) -> String {
    format!("The original game archive could not be read: {error}")
}

fn field(bytes: &[u8]) -> &[u8] {
    bytes.split(|b| *b == 0).next().unwrap_or_default()
}

fn tar_number(bytes: &[u8]) -> Result<u64, String> {
    if bytes.first().is_some_and(|byte| byte & 0x80 != 0) {
        // GNU base-256 positive integer. Reject negative and overflowing sizes.
        if bytes[0] & 0x40 != 0 {
            return Err(archive_error("negative tar size"));
        }
        return bytes[1..]
            .iter()
            .try_fold(u64::from(bytes[0] & 0x7f), |value, byte| {
                value.checked_mul(256)?.checked_add(u64::from(*byte))
            })
            .ok_or_else(|| archive_error("tar size overflow"));
    }
    let digits = bytes.trim_ascii_start();
    let end = digits
        .iter()
        .position(|b| matches!(*b, 0 | b' '))
        .unwrap_or(digits.len());
    if digits[end..].iter().any(|b| !matches!(*b, 0 | b' ')) {
        return Err(archive_error("invalid tar number"));
    }
    digits[..end]
        .iter()
        .try_fold(0u64, |value, &byte| {
            if !(b'0'..=b'7').contains(&byte) {
                return None;
            }
            value.checked_mul(8)?.checked_add(u64::from(byte - b'0'))
        })
        .ok_or_else(|| archive_error("invalid tar number"))
}

struct Tar<R> {
    reader: R,
    bytes: u64,
}

impl<R: Read> Tar<R> {
    fn read(&mut self, data: &mut [u8], cancel: &AtomicBool) -> Result<usize, String> {
        check_cancel(cancel)?;
        let read = self.reader.read(data).map_err(archive_error)?;
        self.bytes += read as u64;
        if self.bytes > TAR_LIMIT {
            return Err(archive_error("expanded tar exceeds the size limit"));
        }
        Ok(read)
    }

    fn exact(&mut self, mut data: &mut [u8], cancel: &AtomicBool) -> Result<(), String> {
        while !data.is_empty() {
            let count = self.read(data, cancel)?;
            if count == 0 {
                return Err(archive_error(io::ErrorKind::UnexpectedEof));
            }
            data = &mut data[count..];
        }
        Ok(())
    }
}

#[derive(Default)]
struct Metadata {
    path: Option<Vec<u8>>,
    size: Option<u64>,
}

impl Metadata {
    fn read_pax(&mut self, bytes: &[u8]) -> Result<(), String> {
        let mut offset = 0;
        while offset < bytes.len() {
            let rest = &bytes[offset..];
            let space = rest
                .iter()
                .position(|&b| b == b' ')
                .ok_or_else(|| archive_error("bad pax length"))?;
            let length = std::str::from_utf8(&rest[..space])
                .ok()
                .and_then(|length| length.parse::<usize>().ok())
                .filter(|&length| length > space + 2 && length <= rest.len())
                .ok_or_else(|| archive_error("bad pax length"))?;
            let value = &rest[space + 1..length];
            if value.last() != Some(&b'\n') {
                return Err(archive_error("bad pax record"));
            }
            let pair = &value[..value.len() - 1];
            let equals = pair
                .iter()
                .position(|&b| b == b'=')
                .ok_or_else(|| archive_error("bad pax record"))?;
            match &pair[..equals] {
                b"path" => self.path = Some(pair[equals + 1..].to_vec()),
                b"size" => {
                    self.size = Some(
                        std::str::from_utf8(&pair[equals + 1..])
                            .ok()
                            .and_then(|size| size.parse::<u64>().ok())
                            .ok_or_else(|| archive_error("bad pax size"))?,
                    )
                }
                // Sparse files alter the data layout independently of the size.
                key if key.starts_with(b"GNU.sparse.") => {
                    return Err(archive_error("sparse tar member"));
                }
                _ => {}
            }
            offset += length;
        }
        Ok(())
    }
}

fn header_path(header: &[u8; BLOCK]) -> Vec<u8> {
    let mut path = Vec::new();
    // POSIX ustar prefix. GNU tar uses this part of its header differently.
    if &header[257..263] == b"ustar\0" {
        let prefix = field(&header[345..500]);
        if !prefix.is_empty() {
            path.extend(prefix);
            path.push(b'/');
        }
    }
    path.extend(field(&header[..100]));
    path
}

pub fn extract<R: Read, W: Write>(
    archive: R,
    profile: &[Archive],
    cancel: &AtomicBool,
    progress: &dyn Fn(u8, &str),
    mut create: impl FnMut(&str) -> Result<W, String>,
) -> Result<(), String> {
    let mut tar = Tar {
        reader: MultiGzDecoder::new(archive),
        bytes: 0,
    };
    let mut pending = Metadata::default();
    let mut found = vec![false; profile.len()];
    let mut buf = [0u8; CHUNK];
    let mut done = 0u64;
    let total = profile.iter().map(|file| file.size).sum::<u64>();
    let mut last_progress = 72;
    progress(last_progress, "Extracting verified game archives");

    for _ in 0..ENTRY_LIMIT {
        let mut header = [0u8; BLOCK];
        tar.exact(&mut header, cancel)?;
        if header.iter().all(|&byte| byte == 0) {
            tar.exact(&mut header, cancel)?;
            if header.iter().any(|&byte| byte != 0)
                || pending.path.is_some()
                || pending.size.is_some()
            {
                return Err(archive_error("invalid end of tar"));
            }
            loop {
                let count = tar.read(&mut buf, cancel)?;
                if count == 0 {
                    break;
                }
                if buf[..count].iter().any(|&byte| byte != 0) {
                    return Err(archive_error("unexpected data after end of tar"));
                }
            }
            if found.iter().any(|&present| !present) {
                return Err(archive_error("the original game is missing an archive"));
            }
            return Ok(());
        }

        let checksum = tar_number(&header[148..156])?;
        let actual = header
            .iter()
            .enumerate()
            .map(|(n, &byte)| u64::from(if (148..156).contains(&n) { b' ' } else { byte }))
            .sum::<u64>();
        if checksum != actual {
            return Err(archive_error("invalid tar header checksum"));
        }
        let declared_size = tar_number(&header[124..136])?;
        let kind = header[156];
        let size;

        if matches!(kind, b'x' | b'g' | b'L' | b'K') {
            size = declared_size;
            if size > META_LIMIT {
                return Err(archive_error("oversized tar metadata"));
            }
            let mut metadata = vec![0; size as usize];
            tar.exact(&mut metadata, cancel)?;
            match kind {
                b'x' => pending.read_pax(&metadata)?,
                b'g' => {
                    // Global path/size overrides are not expected in this release.
                    let mut global = Metadata::default();
                    global.read_pax(&metadata)?;
                    if global.path.is_some() || global.size.is_some() {
                        return Err(archive_error("global tar path or size override"));
                    }
                }
                b'L' => pending.path = Some(field(&metadata).to_vec()),
                _ => {}
            }
        } else {
            let path = pending.path.take().unwrap_or_else(|| header_path(&header));
            size = pending.size.take().unwrap_or(declared_size);
            if size > TAR_LIMIT - tar.bytes {
                return Err(archive_error("oversized tar member"));
            }
            let selected = profile
                .iter()
                .position(|file| path.as_slice() == format!("smokinguns/{}", file.path).as_bytes());
            if let Some(index) = selected {
                let item = &profile[index];
                if !matches!(kind, 0 | b'0') || size != item.size || found[index] {
                    return Err(archive_error(format!(
                        "unexpected tar member {}",
                        item.path
                    )));
                }
                let mut out = create(&item.path)?;
                let mut digest = Sha256::new();
                let mut remaining = size;
                while remaining > 0 {
                    let chunk = remaining.min(CHUNK as u64) as usize;
                    tar.exact(&mut buf[..chunk], cancel)?;
                    out.write_all(&buf[..chunk])
                        .map_err(|error| error.to_string())?;
                    digest.update(&buf[..chunk]);
                    remaining -= chunk as u64;
                    done += chunk as u64;
                    let percent = 72 + (done * 26 / total) as u8;
                    if percent != last_progress {
                        last_progress = percent;
                        progress(percent, "Extracting verified game archives");
                    }
                }
                out.flush().map_err(|error| error.to_string())?;
                if format!("{:x}", digest.finalize()) != item.sha256 {
                    return Err(archive_error(format!(
                        "{} does not match the supported 1.1 release",
                        item.path
                    )));
                }
                found[index] = true;
            } else {
                let mut remaining = size;
                while remaining > 0 {
                    let count = remaining.min(CHUNK as u64) as usize;
                    tar.exact(&mut buf[..count], cancel)?;
                    remaining -= count as u64;
                }
            }
        }
        let padding = (BLOCK as u64 - size % BLOCK as u64) % BLOCK as u64;
        tar.exact(&mut buf[..padding as usize], cancel)?;
    }
    Err(archive_error("too many tar members"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::GzEncoder};
    use std::collections::HashMap;

    fn append(tar: &mut Vec<u8>, path: &str, data: &[u8], kind: u8) {
        let mut header = [0; BLOCK];
        header[..path.len()].copy_from_slice(path.as_bytes());
        header[124..135].copy_from_slice(format!("{:011o}", data.len()).as_bytes());
        header[148..156].fill(b' ');
        header[156] = kind;
        header[257..263].copy_from_slice(b"ustar\0");
        let checksum = header.iter().map(|&byte| u32::from(byte)).sum::<u32>();
        header[148..154].copy_from_slice(format!("{checksum:06o}").as_bytes());
        header[155] = b' ';
        tar.extend(header);
        tar.extend(data);
        tar.resize(tar.len().next_multiple_of(BLOCK), 0);
    }

    fn fixture(entries: &[(&str, &[u8], u8)]) -> Vec<u8> {
        let mut tar = Vec::new();
        for (path, data, kind) in entries {
            append(&mut tar, path, data, *kind);
        }
        tar.extend([0; BLOCK * 2]);
        let mut gzip = GzEncoder::new(Vec::new(), Compression::fast());
        gzip.write_all(&tar).unwrap();
        gzip.finish().unwrap()
    }

    #[test]
    fn only_pinned_game_paths_are_selected_and_digests_checked() {
        let file = Archive {
            path: "smokinguns/sg_pak0.pk3".into(),
            size: 3,
            sha256: format!("{:x}", Sha256::digest(b"yes")),
        };
        let cancel = AtomicBool::new(false);
        let tar = fixture(&[
            ("smokinguns/sg_pak0.pk3", b"mod", b'0'),
            ("../smokinguns/smokinguns/sg_pak0.pk3", b"bad", b'0'),
            ("smokinguns/smokinguns/sg_pak0.pk3", b"yes", b'0'),
        ]);
        let mut members = HashMap::new();
        extract(
            &tar[..],
            std::slice::from_ref(&file),
            &cancel,
            &|_, _| {},
            |name| {
                let output = members.entry(name.to_owned()).or_insert_with(Vec::new);
                // Own the write handle since FnMut cannot lend from its captures.
                Ok(std::mem::take(output))
            },
        )
        .unwrap();
        assert_eq!(members.keys().collect::<Vec<_>>(), vec![&file.path]);
        for tar in [
            fixture(&[("smokinguns/smokinguns/sg_pak0.pk3", b"bad", b'0')]),
            fixture(&[("smokinguns/smokinguns/sg_pak0.pk3", b"yes", b'2')]),
            fixture(&[
                ("smokinguns/smokinguns/sg_pak0.pk3", b"yes", b'0'),
                ("smokinguns/smokinguns/sg_pak0.pk3", b"yes", b'0'),
            ]),
            fixture(&[]),
        ] {
            assert!(
                extract(
                    &tar[..],
                    std::slice::from_ref(&file),
                    &cancel,
                    &|_, _| {},
                    |_| Ok(Vec::new())
                )
                .is_err()
            );
        }
        cancel.store(true, Ordering::Relaxed);
        assert!(extract(&tar[..], &[file], &cancel, &|_, _| {}, |_| Ok(Vec::new())).is_err());
    }

    #[test]
    fn marker_matches_importer_profile() {
        let archives = profile().unwrap();
        assert!(Marker::from_profile(&archives).matches(&archives));
    }
}
