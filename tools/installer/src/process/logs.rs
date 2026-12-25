use std::io::{self, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use super::winfs::open_shared_read;

const WATCH_CHUNK_BYTES: usize = 8192;
const WATCH_BYTES_PER_PATH: u64 = 8 * 1024 * 1024;

#[derive(Debug)]
struct WatchPath {
    path: PathBuf,
    offset: u64,
    matched: usize,
}

#[derive(Debug)]
pub struct TextWatcher {
    needle: Vec<u8>,
    fallback: Vec<usize>,
    paths: Vec<WatchPath>,
    found: bool,
}

impl TextWatcher {
    #[must_use]
    pub fn new(paths: &[PathBuf], needle: &str) -> Self {
        Self {
            needle: needle.as_bytes().to_vec(),
            fallback: prefix_table(needle.as_bytes()),
            paths: paths
                .iter()
                .map(|path| WatchPath {
                    path: path.clone(),
                    offset: 0,
                    matched: 0,
                })
                .collect(),
            found: false,
        }
    }

    #[must_use]
    pub fn seen(&mut self) -> bool {
        if !self.found && !self.needle.is_empty() {
            self.found = self.paths.iter_mut().any(|path| {
                path.read_new_bytes(&self.needle, &self.fallback)
                    .unwrap_or(false)
            });
        }
        self.found
    }
}

impl WatchPath {
    fn read_new_bytes(&mut self, needle: &[u8], fallback: &[usize]) -> io::Result<bool> {
        let mut file = open_shared_read(&self.path)?;
        if !file.metadata()?.is_file() {
            return Ok(false);
        }
        file.seek(SeekFrom::Start(self.offset))?;
        let mut file = file.take(WATCH_BYTES_PER_PATH);
        let mut buffer = [0; WATCH_CHUNK_BYTES];
        loop {
            let count = match file.read(&mut buffer) {
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                count => count?,
            };
            if count == 0 {
                return Ok(false);
            }
            self.offset = self.offset.saturating_add(count as u64);
            for &byte in &buffer[..count] {
                self.matched = advance(needle, fallback, self.matched, byte);
                if self.matched == needle.len() {
                    return Ok(true);
                }
            }
        }
    }
}

fn prefix_table(needle: &[u8]) -> Vec<usize> {
    let mut table = vec![0; needle.len()];
    for position in 1..needle.len() {
        table[position] = advance(needle, &table, table[position - 1], needle[position]);
    }
    table
}

fn advance(needle: &[u8], fallback: &[usize], mut matched: usize, byte: u8) -> usize {
    while matched != 0 && byte != needle[matched] {
        matched = fallback[matched - 1];
    }
    matched + usize::from(byte == needle[matched])
}

pub fn tail_text(path: Option<&Path>, limit: usize) -> io::Result<String> {
    let Some(path) = path.filter(|path| path.is_file()) else {
        return Ok(String::new());
    };
    let mut file = open_shared_read(path)?;
    let length = file.metadata()?.len();
    let bytes = if limit == 0 {
        length
    } else {
        length.min(limit as u64)
    };
    file.seek(SeekFrom::Start(length - bytes))?;
    let mut data = Vec::new();
    file.take(bytes).read_to_end(&mut data)?;
    Ok(String::from_utf8_lossy(&data).into_owned())
}
