use thiserror::Error;

const MAX_PATH_BYTES: usize = 240;

#[derive(Clone, Copy, Debug, Error, PartialEq, Eq)]
#[error("{reason}")]
pub struct PathRejected {
    pub reason: &'static str,
}

pub fn normalize_member_path(raw: &str) -> Result<String, PathRejected> {
    let path = raw.replace('\\', "/").to_ascii_lowercase();
    let rejected = |reason| Err(PathRejected { reason });
    if path.is_empty() {
        return rejected("empty_path");
    }
    if path.starts_with('/') || matches!(path.as_bytes(), [b'a'..=b'z', b':', ..]) {
        return rejected("absolute_path");
    }
    let segments = path.split('/');
    if segments
        .clone()
        .any(|segment| matches!(segment, "" | "." | ".."))
    {
        return rejected("traversal");
    }
    if path.bytes().any(|byte| byte.is_ascii_control()) {
        return rejected("control_character");
    }
    if !path.is_ascii() {
        return rejected("non_ascii");
    }
    if path.contains([':', '*', '?', '"', '<', '>', '|']) {
        return rejected("forbidden_character");
    }
    if segments
        .clone()
        .any(|segment| segment.ends_with(['.', ' ']))
    {
        return rejected("trailing_dot_or_space");
    }
    if segments
        .map(|segment| {
            segment
                .split_once('.')
                .map_or(segment, |(stem, _)| stem)
                .trim_end_matches(' ')
        })
        .any(is_device_name)
    {
        return rejected("device_name");
    }
    if path.len() > MAX_PATH_BYTES {
        return rejected("path_too_long");
    }
    Ok(path)
}

fn is_device_name(stem: &str) -> bool {
    matches!(stem, "con" | "prn" | "aux" | "nul" | "conin$" | "conout$")
        || matches!(
            stem.as_bytes(),
            [b'c', b'o', b'm', b'1'..=b'9'] | [b'l', b'p', b't', b'1'..=b'9']
        )
}

#[must_use]
pub fn is_normalized_rel_path(path: &str) -> bool {
    normalize_member_path(path).is_ok_and(|normalized| normalized == path)
}
