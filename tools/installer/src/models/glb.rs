use std::collections::HashMap;

use num_traits::ToPrimitive;
use serde_json::{Value, json};

use super::md3::{Model, Surface};
use super::{Error, SelectedTexture, TEXTURE_ALIAS, compact, suffix};

const VERTEX: u32 = 34962;
const INDEX: u32 = 34963;
const FLOAT: u32 = 5126;
const UINT: u32 = 5125;
const MAX_GLB_BYTES: usize = 64 * 1024 * 1024;

#[derive(Default)]
struct Buffer {
    bytes: Vec<u8>,
    views: Vec<Value>,
    accessors: Vec<Value>,
}

#[derive(Default)]
struct MaterialTable<'a> {
    cache: HashMap<&'a str, usize>,
    samplers: Vec<Value>,
    images: Vec<Value>,
    textures: Vec<Value>,
    materials: Vec<Value>,
}

pub(super) fn export(
    model: &Model,
    payload: &str,
    fps: f64,
    textures: &[SelectedTexture<'_>],
    embed_tga: &mut impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
) -> Result<(Vec<u8>, usize), Error> {
    if !fps.is_finite() || fps <= 0.0 {
        return Err(Error::Format("fps must be finite and positive".to_owned()));
    }
    let first_tags = model.tags.first().ok_or_else(index_error)?;
    let frame_count = u32::try_from(model.frames.len()).map_err(|_| Error::Size)?;
    let targets = frame_count - 1;
    check_geometry_size(model)?;
    let mut buffer = Buffer::default();
    let mut materials = MaterialTable::default();
    let mut primitives = Vec::with_capacity(model.surfaces.len());
    for surface in &model.surfaces {
        primitives.push(primitive(
            surface,
            &mut buffer,
            &mut materials,
            textures,
            embed_tga,
        )?);
    }
    let mut mesh = json!({"name": model.name, "primitives": primitives});
    if targets != 0 {
        mesh["weights"] = json!(vec![
            0.0;
            usize::try_from(targets).map_err(|_| Error::Size)?
        ]);
    }
    let (nodes, animations) = animate(model, first_tags, frame_count, fps, &mut buffer)?;
    align(&mut buffer.bytes, 0);
    let mut document = json!({
        "asset": {"version": "2.0", "generator": "asset_catalogue export_glb.py"},
        "buffers": [{"byteLength": buffer.bytes.len()}],
        "bufferViews": buffer.views,
        "accessors": buffer.accessors,
        "meshes": [mesh],
        "nodes": nodes,
        "scenes": [{"nodes": [0]}],
        "scene": 0,
        "extras": {"restricted": true, "source_payload": payload},
        "samplers": materials.samplers,
        "images": materials.images,
        "textures": materials.textures,
        "materials": materials.materials,
    });
    if let Some(animations) = animations {
        document["animations"] = animations;
    }
    let count = materials.cache.len();
    Ok((assemble(compact(&document)?, &buffer.bytes)?, count))
}

fn check_geometry_size(model: &Model) -> Result<(), Error> {
    let frames = model.frames.len();
    let mesh_bytes = model
        .surfaces
        .iter()
        .try_fold(0_usize, |total, surface| {
            let vertex_bytes = frames.checked_mul(24)?.checked_add(8)?;
            let triangle_bytes = surface.triangles.len().checked_mul(12)?;
            total
                .checked_add(surface.uv.len().checked_mul(vertex_bytes)?)?
                .checked_add(triangle_bytes)
        })
        .ok_or(Error::Size)?;
    let animation_bytes = if frames > 1 {
        let tags = model.tag_count.checked_mul(32).ok_or(Error::Size)?;
        let weights_and_time = frames.checked_mul(4).ok_or(Error::Size)?;
        frames
            .checked_mul(tags.checked_add(weights_and_time).ok_or(Error::Size)?)
            .ok_or(Error::Size)?
    } else {
        0
    };
    mesh_bytes
        .checked_add(animation_bytes)
        .filter(|&size| size <= MAX_GLB_BYTES)
        .ok_or(Error::Size)?;
    Ok(())
}

fn primitive<'a>(
    surface: &Surface,
    buffer: &mut Buffer,
    materials: &mut MaterialTable<'a>,
    textures: &[SelectedTexture<'a>],
    embed_tga: &mut impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
) -> Result<Value, Error> {
    let base = surface.frames.first().ok_or_else(index_error)?;
    let xyz = buffer.floats(
        base.iter().map(|row| [row[0], row[1], row[2]]),
        Some(VERTEX),
        true,
    )?;
    let normal = buffer.floats(
        base.iter().map(|row| [row[3], row[4], row[5]]),
        Some(VERTEX),
        false,
    )?;
    let uv = buffer.floats(surface.uv.iter().copied(), Some(VERTEX), false)?;
    let indices = buffer.indices(&surface.triangles)?;
    let mut primitive = json!({
        "attributes": {"POSITION": xyz, "NORMAL": normal, "TEXCOORD_0": uv},
        "indices": indices,
    });
    if let Some(texture) = textures
        .iter()
        .find(|texture| texture.surface == surface.name)
        && let Some(material) = materials.add(buffer, texture, embed_tga)?
    {
        primitive["material"] = json!(material);
    }
    if surface.frames.len() > 1 {
        let mut targets = Vec::with_capacity(surface.frames.len() - 1);
        for frame in &surface.frames[1..] {
            let position = buffer.floats(deltas(frame, base, 0), Some(VERTEX), true)?;
            let normal = buffer.floats(deltas(frame, base, 3), Some(VERTEX), false)?;
            targets.push(json!({"POSITION": position, "NORMAL": normal}));
        }
        primitive["targets"] = json!(targets);
    }
    Ok(primitive)
}

fn deltas<'a>(
    frame: &'a [[f64; 6]],
    base: &'a [[f64; 6]],
    start: usize,
) -> impl Iterator<Item = [f64; 3]> + 'a {
    frame
        .iter()
        .zip(base)
        .map(move |(next, front)| std::array::from_fn(|i| next[start + i] - front[start + i]))
}

fn animate(
    model: &Model,
    tags: &[super::md3::Tag],
    frame_count: u32,
    fps: f64,
    buffer: &mut Buffer,
) -> Result<(Vec<Value>, Option<Value>), Error> {
    let mut nodes = vec![json!({"mesh": 0, "name": model.name})];
    let mut animation = Animation {
        samplers: Vec::new(),
        channels: Vec::new(),
    };
    let times = || (0..frame_count).map(|index| [f64::from(index) / fps]);
    if frame_count > 1 {
        let time = buffer.floats(times(), None, true)?;
        let weights = (0..frame_count).flat_map(|frame| {
            (1..frame_count).map(move |target| [if frame == target { 1.0 } else { 0.0 }])
        });
        let weights = buffer.floats(weights, None, false)?;
        animation.channel(time, weights, 0, "weights");
    }
    for (index, tag) in tags.iter().enumerate() {
        let node = nodes.len();
        nodes.push(json!({"name": tag.name, "translation": tag.origin, "rotation": quaternion(tag.basis_vectors)?, "extras": {"md3_tag": true}}));
        if frame_count > 1 {
            let time = buffer.floats(times(), None, true)?;
            let translations = model.tags.iter().map(|tags| tags[index].origin);
            let rotations = model
                .tags
                .iter()
                .map(|tags| quaternion(tags[index].basis_vectors))
                .collect::<Result<Vec<_>, _>>()?;
            let translation = buffer.floats(translations, None, false)?;
            let rotation = buffer.floats(rotations, None, false)?;
            animation.channel(time, translation, node, "translation");
            animation.channel(time, rotation, node, "rotation");
        }
    }
    if nodes.len() > 1 {
        nodes[0]["children"] = json!((1..nodes.len()).collect::<Vec<_>>());
    }
    let animation = (!animation.channels.is_empty()).then(|| json!([{
        "name": "md3_raw_frames",
        "samplers": animation.samplers,
        "channels": animation.channels,
        "extras": {"fps": fps, "timing": "operator-supplied raw-frame presentation rate; named animation.cfg clip timing is not inferred"},
    }]));
    Ok((nodes, animation))
}

struct Animation {
    samplers: Vec<Value>,
    channels: Vec<Value>,
}

impl Animation {
    fn channel(&mut self, input: usize, output: usize, node: usize, path: &str) {
        let sampler = self.samplers.len();
        self.samplers
            .push(json!({"input": input, "output": output, "interpolation": "LINEAR"}));
        self.channels
            .push(json!({"sampler": sampler, "target": {"node": node, "path": path}}));
    }
}

impl Buffer {
    fn floats<const N: usize>(
        &mut self,
        values: impl IntoIterator<Item = [f64; N]>,
        target: Option<u32>,
        bounds: bool,
    ) -> Result<usize, Error> {
        align(&mut self.bytes, 0);
        let offset = self.bytes.len();
        let mut count = 0;
        let mut range = None;
        for vector in values {
            self.check_room(N * 4)?;
            let [min, max] = range.get_or_insert([vector; 2]);
            for (axis, value) in vector.into_iter().enumerate() {
                let value32 = value
                    .to_f32()
                    .filter(|value| value.is_finite())
                    .ok_or_else(|| {
                        Error::Format("float too large to pack with f format".to_owned())
                    })?;
                self.bytes.extend_from_slice(&value32.to_le_bytes());
                if value < min[axis] {
                    min[axis] = value;
                }
                if value > max[axis] {
                    max[axis] = value;
                }
            }
            count += 1;
        }
        let view = self.view(offset, target);
        let kind = match N {
            1 => "SCALAR",
            2 => "VEC2",
            3 => "VEC3",
            4 => "VEC4",
            _ => return Err(Error::Size),
        };
        let mut accessor =
            json!({"bufferView": view, "componentType": FLOAT, "count": count, "type": kind});
        if bounds {
            let [min, max] = range
                .ok_or_else(|| Error::Format("min() iterable argument is empty".to_owned()))?;
            accessor["min"] = serde_json::to_value(min.as_slice())?;
            accessor["max"] = serde_json::to_value(max.as_slice())?;
        }
        let index = self.accessors.len();
        self.accessors.push(accessor);
        Ok(index)
    }

    fn indices(&mut self, triangles: &[[u32; 3]]) -> Result<usize, Error> {
        align(&mut self.bytes, 0);
        let offset = self.bytes.len();
        self.check_room(triangles.len().checked_mul(12).ok_or(Error::Size)?)?;
        for &[a, b, c] in triangles {
            for index in [a, c, b] {
                self.bytes.extend_from_slice(&index.to_le_bytes());
            }
        }
        let view = self.view(offset, Some(INDEX));
        let index = self.accessors.len();
        let count = triangles.len().checked_mul(3).ok_or(Error::Size)?;
        self.accessors.push(
            json!({"bufferView": view, "componentType": UINT, "count": count, "type": "SCALAR"}),
        );
        Ok(index)
    }

    fn blob(&mut self, bytes: &[u8]) -> Result<usize, Error> {
        align(&mut self.bytes, 0);
        let offset = self.bytes.len();
        self.check_room(bytes.len())?;
        self.bytes.extend_from_slice(bytes);
        Ok(self.view(offset, None))
    }

    fn view(&mut self, offset: usize, target: Option<u32>) -> usize {
        let view = self.views.len();
        let mut value =
            json!({"buffer": 0, "byteOffset": offset, "byteLength": self.bytes.len()-offset});
        if let Some(target) = target {
            value["target"] = json!(target);
        }
        self.views.push(value);
        view
    }

    fn check_room(&self, bytes: usize) -> Result<(), Error> {
        self.bytes
            .len()
            .checked_add(bytes)
            .filter(|&size| size <= MAX_GLB_BYTES)
            .map(|_| ())
            .ok_or(Error::Size)
    }
}

impl<'a> MaterialTable<'a> {
    fn add(
        &mut self,
        buffer: &mut Buffer,
        texture: &SelectedTexture<'a>,
        embed_tga: &mut impl FnMut(&[u8]) -> Result<Vec<u8>, String>,
    ) -> Result<Option<usize>, Error> {
        let filename = texture.filename;
        if let Some(&index) = self.cache.get(filename) {
            return Ok(Some(index));
        }
        let converted;
        let (mime, image) = match suffix(filename).to_ascii_lowercase().as_str() {
            ".jpg" | ".jpeg" => ("image/jpeg", texture.bytes),
            ".png" => ("image/png", texture.bytes),
            ".tga" => {
                converted = embed_tga(texture.bytes).map_err(Error::Format)?;
                ("image/png", converted.as_slice())
            }
            _ => return Ok(None),
        };
        let index = self.materials.len();
        let buffer_view = buffer.blob(image)?;
        self.images
            .push(json!({"bufferView": buffer_view, "mimeType": mime, "name": filename}));
        self.samplers
            .push(json!({"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497}));
        self.textures
            .push(json!({"sampler": index, "source": index}));
        self.materials.push(json!({
            "name": texture.surface,
            "pbrMetallicRoughness": {"baseColorTexture": {"index": index}, "metallicFactor": 0.0, "roughnessFactor": 1.0},
            "doubleSided": false,
            "extras": {"restricted_texture": format!("{TEXTURE_ALIAS}{filename}")},
        }));
        self.cache.insert(filename, index);
        Ok(Some(index))
    }
}

fn quaternion(columns: [[f64; 3]; 3]) -> Result<[f64; 4], Error> {
    let m: [[f64; 3]; 3] =
        std::array::from_fn(|row| std::array::from_fn(|column| columns[column][row]));
    let trace = m[0][0] + m[1][1] + m[2][2];
    if trace > 0.0 {
        let scale = (trace + 1.0).sqrt() * 2.0;
        return Ok([
            (m[2][1] - m[1][2]) / scale,
            (m[0][2] - m[2][0]) / scale,
            (m[1][0] - m[0][1]) / scale,
            scale / 4.0,
        ]);
    }
    let mut i = 0;
    for other in 1..3 {
        if m[other][other] > m[i][i] {
            i = other;
        }
    }
    let j = (i + 1) % 3;
    let k = (i + 2) % 3;
    let part = 1.0 + m[i][i] - m[j][j] - m[k][k];
    if part < 0.0 {
        return Err(Error::Format("math domain error".to_owned()));
    }
    let scale = part.sqrt() * 2.0;
    if scale == 0.0 {
        return Err(Error::Format("float division by zero".to_owned()));
    }
    let mut result = [0.0; 4];
    result[i] = scale / 4.0;
    result[j] = (m[i][j] + m[j][i]) / scale;
    result[k] = (m[i][k] + m[k][i]) / scale;
    result[3] = (m[k][j] - m[j][k]) / scale;
    Ok(result)
}

fn index_error() -> Error {
    Error::Format("list index out of range".to_owned())
}

fn align(bytes: &mut Vec<u8>, pad: u8) {
    let padding = (4 - bytes.len() % 4) % 4;
    bytes.resize(bytes.len() + padding, pad);
}

fn assemble(mut json: Vec<u8>, binary: &[u8]) -> Result<Vec<u8>, Error> {
    align(&mut json, b' ');
    let json_size = u32::try_from(json.len()).map_err(|_| Error::Size)?;
    let binary_size = u32::try_from(binary.len()).map_err(|_| Error::Size)?;
    let total = json_size
        .checked_add(binary_size)
        .and_then(|size| size.checked_add(28))
        .ok_or(Error::Size)?;
    let capacity = usize::try_from(total).map_err(|_| Error::Size)?;
    if capacity > MAX_GLB_BYTES {
        return Err(Error::Size);
    }
    let mut output = Vec::new();
    output
        .try_reserve_exact(capacity)
        .map_err(|_| Error::Size)?;
    output.extend_from_slice(b"glTF");
    output.extend_from_slice(&2u32.to_le_bytes());
    output.extend_from_slice(&total.to_le_bytes());
    output.extend_from_slice(&json_size.to_le_bytes());
    output.extend_from_slice(b"JSON");
    output.append(&mut json);
    output.extend_from_slice(&binary_size.to_le_bytes());
    output.extend_from_slice(b"BIN\0");
    output.extend_from_slice(binary);
    Ok(output)
}

#[cfg(test)]
mod tests {
    use super::{Buffer, MAX_GLB_BYTES};

    #[test]
    fn buffer_growth_is_bounded_before_allocation() {
        let buffer = Buffer::default();
        assert!(buffer.check_room(MAX_GLB_BYTES).is_ok());
        assert!(buffer.check_room(MAX_GLB_BYTES + 1).is_err());
    }
}
