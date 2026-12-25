use thiserror::Error;

pub const EXTENSION: &str = "mapvis";
pub const KEPT_LUMPS: [usize; 6] = [2, 3, 4, 5, 7, 16];
const LUMP_COUNT: usize = 17;
const HEADER_SIZE: usize = 8 + LUMP_COUNT * 8;
const ALIGNMENT: usize = 4;

#[derive(Debug, Error, PartialEq, Eq)]
#[error("{0}")]
pub struct VisSidecarError(pub String);

impl VisSidecarError {
    #[must_use]
    pub fn reason(&self) -> &str {
        &self.0
    }
}

pub fn sidecar_bytes(bsp: &[u8]) -> Result<Vec<u8>, VisSidecarError> {
    let header = bsp
        .first_chunk::<HEADER_SIZE>()
        .ok_or_else(|| refuse("truncated_header"))?;
    if header[..8] != *b"IBSP\x2e\0\0\0" {
        return Err(refuse("not_ibsp46"));
    }
    let mut source: [&[u8]; LUMP_COUNT] = [&[]; LUMP_COUNT];
    for (index, row) in header[8..].as_chunks::<8>().0.iter().enumerate() {
        let offset = i32::from_le_bytes([row[0], row[1], row[2], row[3]]);
        let length = i32::from_le_bytes([row[4], row[5], row[6], row[7]]);
        source[index] = slice_lump(bsp, offset, length)
            .ok_or_else(|| VisSidecarError(format!("lump_out_of_bounds_{index}")))?;
    }
    let mut output = header.to_vec();
    for (index, content) in source.into_iter().enumerate() {
        let content = if KEPT_LUMPS.contains(&index) {
            content
        } else {
            &[]
        };
        let offset = i32::try_from(output.len()).map_err(|_| refuse("sidecar_too_large"))?;
        let length = i32::try_from(content.len()).map_err(|_| refuse("sidecar_too_large"))?;
        let aligned = content
            .len()
            .checked_next_multiple_of(ALIGNMENT)
            .ok_or_else(|| refuse("sidecar_too_large"))?;
        let end = output
            .len()
            .checked_add(aligned)
            .filter(|&end| i32::try_from(end).is_ok())
            .ok_or_else(|| refuse("sidecar_too_large"))?;
        let row = 8 + index * 8;
        output[row..row + 4].copy_from_slice(&offset.to_le_bytes());
        output[row + 4..row + 8].copy_from_slice(&length.to_le_bytes());
        output.extend_from_slice(content);
        output.resize(end, 0);
    }
    Ok(output)
}

fn slice_lump(bytes: &[u8], offset: i32, length: i32) -> Option<&[u8]> {
    let offset = usize::try_from(offset)
        .ok()
        .filter(|&offset| offset >= HEADER_SIZE)?;
    let length = usize::try_from(length).ok()?;
    bytes.get(offset..offset.checked_add(length)?)
}

fn refuse(reason: &str) -> VisSidecarError {
    VisSidecarError(reason.to_owned())
}
