use std::sync::LazyLock;

use serde::Serialize;

use super::Error;

const HEADER_BYTES: i128 = 108;
const MAX_INPUT_BYTES: usize = 8 * 1024 * 1024;
const MAX_FRAMES: i32 = 1024;
const MAX_SURFACES: i32 = 32;
const MAX_TAGS: i32 = 16;
const MAX_VERTICES: i32 = 4096;
const MAX_TRIANGLES: i32 = 8192;
const MAX_SHADERS: i32 = 256;

#[derive(Serialize)]
pub(super) struct Model {
    schema_version: u32,
    format: &'static str,
    pub(super) name: String,
    #[serde(skip)]
    pub(super) tag_count: usize,
    pub(super) frames: Vec<Frame>,
    pub(super) tags: Vec<Vec<Tag>>,
    pub(super) surfaces: Vec<Surface>,
}

#[derive(Serialize)]
pub(super) struct Frame {
    bounds_min: [f64; 3],
    bounds_max: [f64; 3],
    local_origin: [f64; 3],
    radius: f64,
    name: String,
}

#[derive(Serialize)]
pub(super) struct Tag {
    pub(super) name: String,
    pub(super) origin: [f64; 3],
    pub(super) basis_vectors: [[f64; 3]; 3],
}

#[derive(Serialize)]
pub(super) struct Surface {
    pub(super) name: String,
    pub(super) shaders: Vec<Shader>,
    pub(super) triangles: Vec<[u32; 3]>,
    pub(super) uv: Vec<[f64; 2]>,
    pub(super) frames: Vec<Vec<[f64; 6]>>,
}

#[derive(Serialize)]
pub(super) struct Shader {
    pub(super) name: String,
    index: i32,
}

#[derive(Serialize)]
struct Slim<'a> {
    schema_version: u32,
    format: &'a str,
    name: &'a str,
    tags: &'a [Vec<Tag>],
}

#[derive(Clone, Copy)]
struct Reader<'a>(&'a [u8]);

pub(super) fn parse(bytes: &[u8]) -> Result<Model, Error> {
    if bytes.len() > MAX_INPUT_BYTES {
        return Err(Error::Size);
    }
    let mut header = Reader(block(bytes, 0, HEADER_BYTES, "MD3 header")?);
    let ident = header.take::<4>()?;
    let version = header.integer()?;
    if ident != *b"IDP3" || version != 15 {
        return Err(Error::Format(format!(
            "expected MD3 IDP3/version 15, got {}/{version}",
            bytes_repr(&ident)
        )));
    }
    let name = text(&header.take::<64>()?);
    header.integer()?;
    let [
        frames,
        tags,
        surfaces,
        skins,
        frame_offset,
        tag_offset,
        mut surface_offset,
        end,
    ] = header.integers()?;
    if [
        frames,
        tags,
        surfaces,
        skins,
        frame_offset,
        tag_offset,
        surface_offset,
        end,
    ]
    .iter()
    .any(|&value| value < 0)
    {
        return Err(Error::Format("negative MD3 count or offset".to_owned()));
    }
    if frames > MAX_FRAMES || tags > MAX_TAGS || surfaces > MAX_SURFACES {
        return Err(Error::Size);
    }
    let declared = block(bytes, 0, i128::from(end), "MD3 declared file")?;
    if declared.len() != bytes.len() {
        return Err(Error::Format(format!(
            "MD3 declared size {end} differs from actual size {}",
            bytes.len()
        )));
    }
    let frame_bytes = i128::from(frames) * 56;
    let tag_bytes = i128::from(frames) * i128::from(tags) * 112;
    let frames_data = block(bytes, i128::from(frame_offset), frame_bytes, "MD3 frames")?;
    let tag_data = block(bytes, i128::from(tag_offset), tag_bytes, "MD3 tags")?;
    let surface_bytes = if surfaces == 0 {
        0
    } else {
        i128::from(end) - i128::from(surface_offset)
    };
    validate_sections(
        i128::from(end),
        [
            (i128::from(frame_offset), frame_bytes),
            (i128::from(tag_offset), tag_bytes),
            (i128::from(surface_offset), surface_bytes),
        ],
        "MD3",
    )?;
    let tag_count = usize::try_from(tags).map_err(|_| Error::Size)?;
    let frames_data = frames_data
        .as_chunks::<56>()
        .0
        .iter()
        .map(parse_frame)
        .collect::<Result<Vec<_>, _>>()?;
    let tag_sets = grouped(tag_data, frames_data.len(), tag_count, parse_tag)?;
    let mut surface_data = Vec::new();
    for index in 0..surfaces {
        let (surface, size) = parse_surface(bytes, i128::from(surface_offset), frames, index)?;
        surface_data.push(surface);
        surface_offset = surface_offset.checked_add(size).ok_or(Error::Size)?;
    }
    if surface_offset > end {
        return Err(Error::Format(
            "surface data extends after declared file".to_owned(),
        ));
    }
    Ok(Model {
        schema_version: 1,
        format: "md3-json-v1",
        name,
        tag_count,
        frames: frames_data,
        tags: tag_sets,
        surfaces: surface_data,
    })
}

impl Model {
    pub(super) fn payload(&self, whole: bool) -> Result<Vec<u8>, Error> {
        let value = if whole {
            serde_json::to_value(self)?
        } else {
            serde_json::to_value(Slim {
                schema_version: self.schema_version,
                format: self.format,
                name: &self.name,
                tags: &self.tags,
            })?
        };
        super::compact(&value)
    }
}

fn grouped<T, const WIDTH: usize>(
    bytes: &[u8],
    count: usize,
    per_group: usize,
    parse: fn(&[u8; WIDTH]) -> Result<T, Error>,
) -> Result<Vec<Vec<T>>, Error> {
    let (items, tail) = bytes.as_chunks::<WIDTH>();
    if !tail.is_empty() || count.checked_mul(per_group) != Some(items.len()) {
        return Err(Error::Size);
    }
    let mut items = items.iter();
    (0..count)
        .map(|_| items.by_ref().take(per_group).map(parse).collect())
        .collect()
}

fn parse_frame(data: &[u8; 56]) -> Result<Frame, Error> {
    let mut fields = Reader(data);
    let [xmin, ymin, zmin, xmax, ymax, zmax, ox, oy, oz, radius] = fields.floats()?;
    let mins = [xmin, zmin, -ymin];
    let maxs = [xmax, zmax, -ymax];
    let bounds_min = std::array::from_fn(|axis| {
        if maxs[axis] < mins[axis] {
            maxs[axis]
        } else {
            mins[axis]
        }
    });
    let bounds_max = std::array::from_fn(|axis| {
        if maxs[axis] > mins[axis] {
            maxs[axis]
        } else {
            mins[axis]
        }
    });
    Ok(Frame {
        bounds_min,
        bounds_max,
        local_origin: [ox, oz, -oy],
        radius,
        name: text(&fields.take::<16>()?),
    })
}

fn parse_tag(data: &[u8; 112]) -> Result<Tag, Error> {
    let mut fields = Reader(data);
    let name = text(&fields.take::<64>()?);
    let origin = basis(fields.floats()?);
    let [ax, ay, az, bx, by, bz, cx, cy, cz] = fields.floats()?;
    let basis_vectors = [[ax, az, -ay], [cx, cz, -cy], [-bx, -bz, by]]
        .map(|column| column.map(|value| if value == 0.0 { 0.0 } else { value }));
    Ok(Tag {
        name,
        origin,
        basis_vectors,
    })
}

fn parse_surface(
    bytes: &[u8],
    offset: i128,
    frames: i32,
    index: i32,
) -> Result<(Surface, i32), Error> {
    let mut header = Reader(block(bytes, offset, HEADER_BYTES, "MD3 surface header")?);
    if header.take::<4>()? != *b"IDP3" {
        return Err(Error::Format(format!(
            "surface {index} has invalid IDP3 marker"
        )));
    }
    let name = text(&header.take::<64>()?);
    header.integer()?;
    let [
        frame_count,
        shaders,
        vertices,
        triangles,
        tri_offset,
        shader_offset,
        uv_offset,
        vertex_offset,
        end,
    ] = header.integers()?;
    if frame_count != frames
        || [
            shaders,
            vertices,
            triangles,
            tri_offset,
            shader_offset,
            uv_offset,
            vertex_offset,
            end,
        ]
        .iter()
        .any(|&value| value < 0)
        || i128::from(end) < HEADER_BYTES
    {
        return Err(Error::Format(format!(
            "surface {index} has invalid counts or frame count"
        )));
    }
    if shaders > MAX_SHADERS || vertices > MAX_VERTICES || triangles > MAX_TRIANGLES {
        return Err(Error::Size);
    }
    let label = format!("surface {index}");
    block(bytes, offset, i128::from(end), &label)?;
    let sections = [
        ("triangles", tri_offset, i128::from(triangles) * 12),
        ("shaders", shader_offset, i128::from(shaders) * 68),
        ("UVs", uv_offset, i128::from(vertices) * 8),
        (
            "vertices",
            vertex_offset,
            i128::from(frame_count) * i128::from(vertices) * 8,
        ),
    ];
    let [tri_data, shader_data, uv_data, vertex_data] = sections.map(|(kind, at, length)| {
        block(
            bytes,
            offset + i128::from(at),
            length,
            &format!("{label} {kind}"),
        )
    });
    let (tri_data, shader_data, uv_data, vertex_data) =
        (tri_data?, shader_data?, uv_data?, vertex_data?);
    validate_sections(
        i128::from(end),
        sections.map(|(_, at, length)| (i128::from(at), length)),
        &label,
    )?;

    let triangles = tri_data
        .as_chunks::<12>()
        .0
        .iter()
        .map(|data| triangle(data, vertices, index))
        .collect::<Result<_, _>>()?;
    let shaders = parse_shaders(shader_data)?;
    let uv = parse_uv(uv_data)?;
    let vertex_count = usize::try_from(vertices).map_err(|_| Error::Size)?;
    let frames = grouped(
        vertex_data,
        usize::try_from(frame_count).map_err(|_| Error::Size)?,
        vertex_count,
        |data: &[u8; 8]| parse_vertex(data),
    )?;
    Ok((
        Surface {
            name,
            shaders,
            triangles,
            uv,
            frames,
        },
        end,
    ))
}

fn parse_uv(data: &[u8]) -> Result<Vec<[f64; 2]>, Error> {
    data.as_chunks::<8>()
        .0
        .iter()
        .map(|data| Reader(data).floats())
        .collect()
}

fn parse_shaders(data: &[u8]) -> Result<Vec<Shader>, Error> {
    data.as_chunks::<68>().0.iter().map(parse_shader).collect()
}

fn parse_shader(data: &[u8; 68]) -> Result<Shader, Error> {
    let mut fields = Reader(data);
    Ok(Shader {
        name: text(&fields.take::<64>()?),
        index: fields.integer()?,
    })
}

fn triangle(data: &[u8], vertices: i32, index: i32) -> Result<[u32; 3], Error> {
    let [a, b, c] = Reader(data).integers()?;
    let unsigned = |value| u32::try_from(value).map_err(|_| Error::Size);
    if [a, b, c]
        .iter()
        .any(|&value| value < 0 || value >= vertices)
    {
        return Err(Error::Format(format!(
            "surface {index} triangle index is outside vertex count"
        )));
    }
    Ok([unsigned(a)?, unsigned(b)?, unsigned(c)?])
}

fn parse_vertex(data: &[u8]) -> Result<[f64; 6], Error> {
    static ANGLES: LazyLock<[(f64, f64); 256]> = LazyLock::new(|| {
        std::array::from_fn(|index| {
            let byte = u8::try_from(index).unwrap_or_default();
            let angle = f64::from(byte) * (2.0 * std::f64::consts::PI / 255.0);
            (angle.sin(), angle.cos())
        })
    });
    let mut fields = Reader(data);
    let x = f64::from(i16::from_le_bytes(fields.take()?)) / 64.0;
    let y = f64::from(i16::from_le_bytes(fields.take()?)) / 64.0;
    let z = f64::from(i16::from_le_bytes(fields.take()?)) / 64.0;
    let [longitude, latitude] = fields.take()?;
    let (sin_latitude, cos_latitude) = ANGLES[usize::from(latitude)];
    let (sin_longitude, cos_longitude) = ANGLES[usize::from(longitude)];
    Ok([
        x,
        z,
        -y,
        cos_latitude * sin_longitude,
        cos_longitude,
        -(sin_latitude * sin_longitude),
    ])
}

fn basis([x, y, z]: [f64; 3]) -> [f64; 3] {
    [x, z, -y]
}

fn text(bytes: &[u8]) -> String {
    bytes
        .iter()
        .copied()
        .take_while(|&byte| byte != 0)
        .map(char::from)
        .collect()
}

fn bytes_repr(bytes: &[u8]) -> String {
    use std::fmt::Write;
    let quote = if bytes.contains(&b'\'') && !bytes.contains(&b'"') {
        '"'
    } else {
        '\''
    };
    let mut result = format!("b{quote}");
    for &byte in bytes {
        let character = char::from(byte);
        match character {
            '\t' => result.push_str("\\t"),
            '\n' => result.push_str("\\n"),
            '\r' => result.push_str("\\r"),
            ' '..='~' => {
                if character == quote || character == '\\' {
                    result.push('\\');
                }
                result.push(character);
            }
            _ => {
                let _ = write!(result, "\\x{byte:02x}");
            }
        }
    }
    result.push(quote);
    result
}

fn block<'a>(bytes: &'a [u8], offset: i128, length: i128, label: &str) -> Result<&'a [u8], Error> {
    let end = offset + length;
    let range = usize::try_from(offset)
        .ok()
        .zip(usize::try_from(end).ok())
        .and_then(|(start, end)| bytes.get(start..end));
    range.ok_or_else(|| {
        Error::Format(format!(
            "{label} range [{offset}, {end}) is outside {} bytes",
            bytes.len()
        ))
    })
}

fn validate_sections<const N: usize>(
    size: i128,
    mut sections: [(i128, i128); N],
    label: &str,
) -> Result<(), Error> {
    sections.sort_unstable_by_key(|&(offset, _)| offset);
    let mut previous_end = HEADER_BYTES;
    for (start, length) in sections {
        if length == 0 {
            continue;
        }
        let end = start + length;
        if length < 0 || start < previous_end || end > size {
            return Err(Error::Format(format!(
                "{label} has overlapping or out-of-bounds sections"
            )));
        }
        previous_end = end;
    }
    Ok(())
}

impl Reader<'_> {
    fn take<const N: usize>(&mut self) -> Result<[u8; N], Error> {
        let (field, remaining) = self.0.split_first_chunk().ok_or(Error::Size)?;
        self.0 = remaining;
        Ok(*field)
    }

    fn integer(&mut self) -> Result<i32, Error> {
        Ok(i32::from_le_bytes(self.take()?))
    }

    fn integers<const N: usize>(&mut self) -> Result<[i32; N], Error> {
        let mut fields = [0; N];
        for field in &mut fields {
            *field = self.integer()?;
        }
        Ok(fields)
    }

    fn floats<const N: usize>(&mut self) -> Result<[f64; N], Error> {
        let mut fields = [0.0; N];
        for field in &mut fields {
            *field = f64::from(f32::from_le_bytes(self.take()?));
            if !field.is_finite() {
                return Err(Error::Format("MD3 has a nonfinite float".to_owned()));
            }
        }
        Ok(fields)
    }
}
