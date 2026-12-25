// SPDX-License-Identifier: GPL-2.0-or-later
use crate::package::Result;
use rustix::fs::statvfs;
use std::path::Path;

pub const IMPORT: u64 = 3_600_000_000;

pub fn version(value: &str) -> Result<[u32; 4]> {
    let mut parts = value.split('.');
    let mut release = [0; 4];
    for field in &mut release {
        let part = parts.next().ok_or("Incomplete release version.")?;
        if !part.bytes().all(|c| c.is_ascii_digit()) {
            return Err("Invalid release version.".into());
        }
        *field = part.parse()?;
    }
    if parts.next().is_some() {
        return Err("Invalid release version.".into());
    }
    Ok(release)
}

pub fn operation(candidate: &str, installed: Option<&str>) -> Result<&'static str> {
    use std::cmp::Ordering::*;
    let release = version(candidate)?;
    let Some(current) = installed else {
        return Ok("Install");
    };
    match release.cmp(&version(current)?) {
        Equal => Ok("Repair"),
        Greater => Ok("Update"),
        Less => Err(format!(
            "Version {current} is newer than Setup {candidate}. Download the latest installer."
        )
        .into()),
    }
}

pub fn needed(bytes: u64, reuse: bool) -> u64 {
    let stage = bytes.saturating_add(8_000_000).max(200_000_000);
    if reuse {
        stage
    } else {
        stage.saturating_add(IMPORT)
    }
}

pub fn available(path: &Path) -> Option<u64> {
    let disk = statvfs(path).ok()?;
    let block = if disk.f_frsize == 0 {
        disk.f_bsize
    } else {
        disk.f_frsize
    };
    disk.f_bavail.checked_mul(block)
}

pub fn size(bytes: u64) -> String {
    if bytes < 1_000 {
        format!("{bytes} B")
    } else if bytes < 1_000_000 {
        format!("{} KB", bytes.div_ceil(1_000))
    } else if bytes < 1_000_000_000 {
        format!("{} MB", bytes.div_ceil(1_000_000))
    } else {
        format!("{:.2} GB", bytes as f64 / 1e9)
    }
}

pub fn capacity(free: Option<u64>, required: u64) -> Result<()> {
    if let Some(bytes) = free
        && bytes < required
    {
        return Err(format!(
            "Free another {} on the installation drive and try again. Setup needs {}.",
            size(required - bytes),
            size(required)
        )
        .into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn numerical_order_and_repair() {
        assert_eq!(operation("0.1.0.10", None).unwrap(), "Install");
        assert_eq!(operation("0.1.0.10", Some("0.1.0.9")).unwrap(), "Update");
        assert_eq!(operation("0.1.0.10", Some("0.1.0.010")).unwrap(), "Repair");
        assert!(operation("0.1.0.9", Some("0.1.0.10")).is_err());
        for invalid in [
            "0.1.0",
            "0.1.0.10.1",
            "0.1..9",
            "0.1.0.+9",
            "0.1.0.4294967296",
        ] {
            assert!(version(invalid).is_err());
        }
    }
    #[test]
    fn stages_and_imports() {
        assert_eq!(needed(100_000_000, true), 200_000_000);
        assert_eq!(needed(100_000_000, false), 3_800_000_000);
        assert_eq!(needed(230_000_000, false), 3_838_000_000);
        assert!(capacity(None, IMPORT).is_ok());
        assert!(capacity(Some(IMPORT), IMPORT).is_ok());
        assert!(capacity(Some(IMPORT - 1), IMPORT).is_err());
    }
}
