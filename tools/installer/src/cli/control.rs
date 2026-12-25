use std::io::{self, Read};
use std::sync::{Arc, Mutex};
use std::thread;

use crate::process::CancelToken;

pub const MAX_LINE: usize = 4096;

#[derive(Default)]
struct Lines {
    pending: Vec<u8>,
    discard: bool,
}

impl Lines {
    fn consume(&mut self, bytes: &[u8]) -> bool {
        for &byte in bytes {
            if byte == b'\n' {
                if !self.discard && trim_ascii(&self.pending) == b"cancel" {
                    return true;
                }
                self.pending.clear();
                self.discard = false;
            } else if !self.discard {
                if self.pending.len() == MAX_LINE {
                    self.pending.clear();
                    self.discard = true;
                } else {
                    self.pending.push(byte);
                }
            }
        }
        false
    }
}

fn trim_ascii(line: &[u8]) -> &[u8] {
    let whitespace = |byte| matches!(byte, b' ' | b'\t' | b'\r' | b'\n' | 0x0b | 0x0c);
    let start = line
        .iter()
        .position(|byte| !whitespace(*byte))
        .unwrap_or(line.len());
    let end = line
        .iter()
        .rposition(|byte| !whitespace(*byte))
        .map_or(start, |index| index + 1);
    &line[start..end]
}

pub fn watch_control(mut input: impl Read, mut stopped: impl FnMut() -> bool) -> bool {
    let mut lines = Lines::default();
    let mut bytes = [0; MAX_LINE];
    while !stopped() {
        match input.read(&mut bytes) {
            Ok(0) => return true,
            Ok(count) if lines.consume(&bytes[..count]) => return true,
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(_) => return true,
        }
    }
    false
}

pub(super) struct Watcher {
    stopped: Arc<Mutex<bool>>,
}

impl Watcher {
    pub(super) fn start(
        cancel: CancelToken,
        input: Option<Box<dyn Read + Send>>,
    ) -> io::Result<Self> {
        let stopped = Arc::new(Mutex::new(false));
        if let Some(reader) = input {
            let state = Arc::clone(&stopped);
            let _thread = thread::Builder::new()
                .name("sg-control-stdin".to_owned())
                .spawn(move || {
                    if watch_control(reader, || state.lock().map_or(true, |stopped| *stopped))
                        && let Ok(stopped) = state.lock()
                        && !*stopped
                    {
                        cancel.cancel();
                    }
                })?;
        } else {
            cancel.cancel();
        }
        Ok(Self { stopped })
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        if let Ok(mut stopped) = self.stopped.lock() {
            *stopped = true;
        }
    }
}
