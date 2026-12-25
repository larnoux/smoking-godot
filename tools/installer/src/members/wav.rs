use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;

use super::Finding;

enum Wave {
    Pcm,
    Container(&'static str),
    Encoding(u16),
    Layout { bits: u16, channels: u16 },
}

#[must_use]
pub fn wav_findings(stream: &mut (impl Read + Seek), member: &str) -> Vec<Finding> {
    match inspect(stream) {
        Ok(Wave::Pcm) => Vec::new(),
        Ok(Wave::Container(why)) => finding("wav_not_riff", member, why),
        Ok(Wave::Encoding(tag)) => finding(
            "wav_not_pcm",
            member,
            format!("format tag {tag} is not PCM (1)"),
        ),
        Ok(Wave::Layout { bits, channels }) => finding(
            "wav_unsupported_layout",
            member,
            format!(
                "{bits}-bit, {channels}-channel PCM; the loaders take 8 or 16 bits in 1 or 2 channels"
            ),
        ),
        Err(error) => unreadable(member, &error),
    }
}

pub(super) fn file_findings(file: &Path, member: &str) -> Vec<Finding> {
    match File::open(file) {
        Ok(mut stream) => wav_findings(&mut stream, member),
        Err(error) => unreadable(member, &error),
    }
}

fn inspect(stream: &mut (impl Read + Seek)) -> io::Result<Wave> {
    let mut header = [0; 12];
    if !read_header(stream, &mut header)? || &header[..4] != b"RIFF" || &header[8..] != b"WAVE" {
        return Ok(Wave::Container("does not start with a RIFF/WAVE header"));
    }
    let mut fmt = None;
    let mut data = false;
    let mut chunk = [0; 8];
    while read_header(stream, &mut chunk)? {
        let [a, b, c, d, s0, s1, s2, s3] = chunk;
        let length = u32::from_le_bytes([s0, s1, s2, s3]);
        let padded = i64::from(length) + i64::from(length & 1);
        match &[a, b, c, d] {
            b"fmt " => {
                let mut body = [0; 16];
                if length < 16 || !read_header(stream, &mut body)? {
                    return Ok(Wave::Container("the fmt chunk is shorter than 16 bytes"));
                }
                let tag = u16::from_le_bytes([body[0], body[1]]);
                let channels = u16::from_le_bytes([body[2], body[3]]);
                let bits = u16::from_le_bytes([body[14], body[15]]);
                fmt = Some((tag, channels, bits));
                stream.seek(SeekFrom::Current(padded - 16))?;
            }
            b"data" => {
                data = true;
                break;
            }
            _ => {
                stream.seek(SeekFrom::Current(padded))?;
            }
        }
    }
    let Some((tag, channels, bits)) = fmt else {
        return Ok(Wave::Container("has no fmt chunk before its data"));
    };
    if !data {
        return Ok(Wave::Container("has no data chunk"));
    }
    if tag != 1 {
        return Ok(Wave::Encoding(tag));
    }
    if !matches!(bits, 8 | 16) || !matches!(channels, 1 | 2) {
        return Ok(Wave::Layout { bits, channels });
    }
    Ok(Wave::Pcm)
}

fn read_header(stream: &mut impl Read, bytes: &mut [u8]) -> io::Result<bool> {
    match stream.read_exact(bytes) {
        Ok(()) => Ok(true),
        Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => Ok(false),
        Err(error) => Err(error),
    }
}

fn unreadable(member: &str, error: &io::Error) -> Vec<Finding> {
    finding("wav_not_riff", member, format!("cannot be read: {error}"))
}

fn finding(code: &'static str, member: &str, why: impl std::fmt::Display) -> Vec<Finding> {
    vec![Finding {
        code,
        message: format!("{member}: {why}"),
    }]
}
