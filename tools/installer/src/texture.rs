use flate2::{Compress, Compression, FlushCompress, Status};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum Error {
    #[error("{0}")]
    Unsupported(String),
    #[error("{0}")]
    Corrupt(String),
    #[error("image exceeds size limit")]
    Size,
    #[error("PNG compression failed: {0}")]
    Compression(#[from] flate2::CompressError),
}

const MAX_DECODED_BYTES: usize = 256 * 1024 * 1024;

struct Layout {
    width: u16,
    height: u16,
    channels: usize,
    descriptor: u8,
    rle: bool,
}

impl Layout {
    fn read(blob: &[u8]) -> Result<(Self, &[u8]), Error> {
        let Some(header) = blob.first_chunk::<18>() else {
            return Err(Error::Corrupt(
                "file is shorter than the 18-byte TGA header".into(),
            ));
        };
        let word = |index: usize| u16::from_le_bytes([header[index], header[index + 1]]);
        let kind = header[2];
        let grey = match kind {
            1 | 9 | 32 | 33 => {
                return Err(Error::Unsupported(format!(
                    "colour-mapped TGA (type {kind}) is not supported"
                )));
            }
            3 | 11 => true,
            2 | 10 => false,
            _ => {
                let label = if kind == 0 {
                    "no image data"
                } else {
                    "unknown"
                };
                return Err(Error::Unsupported(format!(
                    "TGA image type {kind} ({label}) is not supported"
                )));
            }
        };
        let width = word(12);
        let height = word(14);
        if width == 0 || height == 0 {
            return Err(Error::Corrupt("image has a zero dimension".into()));
        }
        let depth = header[16];
        let channels = match (grey, depth) {
            (true, 8) => 1,
            (false, 24 | 32) => usize::from(depth / 8),
            (true, _) => {
                return Err(Error::Unsupported(format!(
                    "{depth}-bit greyscale TGA is not supported (8 bit only)"
                )));
            }
            (false, _) => {
                return Err(Error::Unsupported(format!(
                    "{depth}-bit true-colour TGA is not supported (24 and 32 bit only)"
                )));
            }
        };
        let mut offset = 18 + usize::from(header[0]);
        if header[1] == 1 {
            offset += usize::from(word(5)) * usize::from(header[7]).div_ceil(8);
        }
        let data = blob.get(offset..).ok_or_else(|| {
            Error::Corrupt("header, image ID or colour map extends past the end of the file".into())
        })?;
        Ok((
            Self {
                width,
                height,
                channels,
                descriptor: header[17],
                rle: kind >= 10,
            },
            data,
        ))
    }

    fn decode(&self, mut data: &[u8]) -> Result<Vec<u8>, Error> {
        let width = usize::from(self.width);
        let height = usize::from(self.height);
        let channels = self.channels.max(3);
        let total = width * height;
        let need = total.checked_mul(self.channels).ok_or(Error::Size)?;
        if !self.rle && data.len() < need {
            return Err(Error::Corrupt(format!(
                "pixel data is truncated: need {need} bytes, have {}",
                data.len()
            )));
        }
        let stride = width * channels + 1;
        let size = stride
            .checked_mul(height)
            .filter(|&bytes| bytes <= MAX_DECODED_BYTES)
            .ok_or(Error::Size)?;
        let mut rows = vec![0; size];
        let mut written = 0;
        while written < total {
            let (count, repeated) = if self.rle {
                let Some((&header, rest)) = data.split_first() else {
                    return Err(Error::Corrupt(
                        "RLE stream ends before the image is complete".into(),
                    ));
                };
                data = rest;
                (usize::from(header & 127) + 1, header >= 128)
            } else {
                (total, false)
            };
            if count > total - written {
                return Err(Error::Corrupt(
                    "RLE packet runs past the end of the image".into(),
                ));
            }
            let bytes = if repeated {
                self.channels
            } else {
                count * self.channels
            };
            let Some((pixels, rest)) = data.split_at_checked(bytes) else {
                let kind = if repeated { "run" } else { "raw" };
                return Err(Error::Corrupt(format!("RLE {kind} packet is truncated")));
            };
            data = rest;
            for pixel in pixels.chunks_exact(self.channels).cycle().take(count) {
                let (mut y, mut x) = (written / width, written % width);
                if self.descriptor & 32 == 0 {
                    y = height - y - 1;
                }
                if self.descriptor & 16 != 0 {
                    x = width - x - 1;
                }
                let offset = y * stride + 1 + x * channels;
                let dest = &mut rows[offset..offset + channels];
                if self.channels == 1 {
                    dest.fill(pixel[0]);
                } else {
                    dest.copy_from_slice(pixel);
                    dest.swap(0, 2);
                }
                written += 1;
            }
        }
        Ok(rows)
    }
}

fn chunk(output: &mut Vec<u8>, kind: [u8; 4], payload: &[u8]) -> Result<(), Error> {
    output.extend(
        u32::try_from(payload.len())
            .map_err(|_| Error::Size)?
            .to_be_bytes(),
    );
    let start = output.len();
    output.extend(kind);
    output.extend(payload);
    output.extend(crc32fast::hash(&output[start..]).to_be_bytes());
    Ok(())
}

fn compress_rows(rows: &[u8]) -> Result<Vec<u8>, Error> {
    const PYTHON_BLOCKS_KIB: [usize; 15] = [
        32, 64, 256, 1024, 4096, 8192, 16384, 16384, 32768, 32768, 32768, 32768, 65536, 65536,
        131_072,
    ];
    let mut encoder = Compress::new(Compression::new(6), true);
    let mut compressed = Vec::new();
    for kib in PYTHON_BLOCKS_KIB {
        let start = compressed.len();
        compressed.resize(start + kib * 1024, 0);
        let input = usize::try_from(encoder.total_in()).map_err(|_| Error::Size)?;
        let status = encoder.compress(
            &rows[input..],
            &mut compressed[start..],
            FlushCompress::Finish,
        )?;
        let end = usize::try_from(encoder.total_out()).map_err(|_| Error::Size)?;
        if status == Status::StreamEnd
            && encoder.total_in() == u64::try_from(rows.len()).map_err(|_| Error::Size)?
        {
            compressed.truncate(end);
            return Ok(compressed);
        }
        if end != compressed.len() {
            return Err(Error::Size);
        }
    }
    Err(Error::Size)
}

pub fn tga_to_png(blob: &[u8]) -> Result<Vec<u8>, Error> {
    let (layout, pixels) = Layout::read(blob)?;
    let mut header = Vec::with_capacity(13);
    header.extend(u32::from(layout.width).to_be_bytes());
    header.extend(u32::from(layout.height).to_be_bytes());
    header.extend([8, if layout.channels == 4 { 6 } else { 2 }, 0, 0, 0]);
    let rows = layout.decode(pixels)?;
    let compressed = compress_rows(&rows)?;
    let mut output = b"\x89PNG\r\n\x1a\n".to_vec();
    chunk(&mut output, *b"IHDR", &header)?;
    chunk(&mut output, *b"IDAT", &compressed)?;
    chunk(&mut output, *b"IEND", &[])?;
    Ok(output)
}
