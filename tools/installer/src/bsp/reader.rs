use std::ops::Range;

use super::{
    Brush, BrushSide, BspCollision, Error, Leaf, Model, Node, Plane, Shader, TreeChild, Vec3,
};

const LUMP_COUNT: usize = 17;
const HEADER_BYTES: usize = 8 + 8 * LUMP_COUNT;

impl BspCollision {
    pub fn parse(data: &[u8]) -> Result<Self, Error> {
        let lumps = bounded_lumps(data)?;
        let shaders = records::<72>(lumps[1], "shaders")?
            .iter()
            .map(read_shader)
            .collect::<Vec<_>>();
        let planes = records::<16>(lumps[2], "planes")?
            .iter()
            .map(read_plane)
            .collect::<Result<Vec<_>, _>>()?;
        let node_rows = records::<36>(lumps[3], "nodes")?;
        let leaf_rows = records::<48>(lumps[4], "leafs")?;
        let brush_rows = records::<12>(lumps[8], "brushes")?;
        let leaf_brushes = records::<4>(lumps[6], "leafbrushes")?
            .iter()
            .map(|row| index(signed(row, 0), brush_rows.len(), "brush", "leafbrushes"))
            .collect::<Result<Vec<_>, _>>()?;
        let nodes = node_rows
            .iter()
            .map(|row| read_node(row, planes.len(), node_rows.len(), leaf_rows.len()))
            .collect::<Result<Vec<_>, _>>()?;
        let shared_nodes = validate_tree(&nodes, leaf_rows.len())?;
        let leaves = leaf_rows
            .iter()
            .map(|row| read_leaf(row, leaf_brushes.len()))
            .collect::<Result<Vec<_>, _>>()?;
        check_population(
            leaves.iter().map(|leaf| leaf.brush_span.len()),
            leaf_brushes.len(),
            "leafbrushes",
        )?;
        let models = records::<40>(lumps[7], "models")?
            .iter()
            .map(|row| read_model(row, brush_rows.len()))
            .collect::<Result<Vec<_>, _>>()?;
        if models.is_empty() {
            return Err(Error::MissingWorldModel);
        }
        let brush_sides = records::<8>(lumps[9], "brushsides")?
            .iter()
            .copied()
            .map(|row| read_brush_side(row, planes.len(), shaders.len()))
            .collect::<Result<Vec<_>, _>>()?;
        check_population(
            brush_rows.iter().map(|row| word(row, 4) as usize),
            brush_sides.len(),
            "brushsides",
        )?;
        let brushes = brush_rows
            .iter()
            .enumerate()
            .map(|(row, bytes)| read_brush(bytes, row, &planes, &shaders, &brush_sides))
            .collect::<Result<Vec<_>, _>>()?;
        if !lumps[10].len().is_multiple_of(44) || !lumps[13].len().is_multiple_of(104) {
            return Err(Error::RecordSize("faces or vertexes"));
        }
        let entities = super::entity::parse(lumps[0])?;
        Ok(Self {
            shaders,
            planes,
            nodes,
            shared_nodes,
            leaves,
            leaf_brushes,
            models,
            brushes,
            brush_sides,
            entities,
        })
    }
}

fn check_population(
    mut counts: impl Iterator<Item = usize>,
    limit: usize,
    table: &'static str,
) -> Result<(), Error> {
    counts
        .try_fold(limit, usize::checked_sub)
        .map(|_| ())
        .ok_or(Error::BadReference("aggregate span", table))
}

fn bounded_lumps(data: &[u8]) -> Result<[&[u8]; LUMP_COUNT], Error> {
    let header = data
        .first_chunk::<HEADER_BYTES>()
        .ok_or(Error::TruncatedHeader)?;
    if &header[..4] != b"IBSP" || word(header, 4) != 46 {
        return Err(Error::InvalidHeader);
    }
    let mut lumps = [&[][..]; LUMP_COUNT];
    for (index, lump) in lumps.iter_mut().enumerate() {
        let directory_entry = 8 + 8 * index;
        let offset = word(header, directory_entry) as usize;
        let length = word(header, directory_entry + 4) as usize;
        if offset < HEADER_BYTES {
            return Err(Error::LumpBounds(index));
        }
        *lump = data
            .get(offset..)
            .and_then(|remaining| remaining.get(..length))
            .ok_or(Error::LumpBounds(index))?;
    }
    Ok(lumps)
}

fn records<'data, const BYTES: usize>(
    lump: &'data [u8],
    name: &'static str,
) -> Result<&'data [[u8; BYTES]], Error> {
    let (rows, remaining) = lump.as_chunks::<BYTES>();
    if !remaining.is_empty() {
        return Err(Error::RecordSize(name));
    }
    Ok(rows)
}

fn bytes(data: &[u8], offset: usize) -> [u8; 4] {
    [
        data[offset],
        data[offset + 1],
        data[offset + 2],
        data[offset + 3],
    ]
}

fn word(data: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(bytes(data, offset))
}

fn signed(data: &[u8], offset: usize) -> i32 {
    i32::from_le_bytes(bytes(data, offset))
}

fn coordinate(data: &[u8], offset: usize) -> f64 {
    f64::from(f32::from_le_bytes(bytes(data, offset)))
}

fn position(data: &[u8], offset: usize) -> Vec3 {
    std::array::from_fn(|axis| coordinate(data, offset + 4 * axis))
}

fn index(
    value: i32,
    limit: usize,
    target: &'static str,
    source: &'static str,
) -> Result<usize, Error> {
    match usize::try_from(value) {
        Ok(value) if value < limit => Ok(value),
        _ => Err(Error::BadReference(target, source)),
    }
}

fn span(
    start: i32,
    count: i32,
    limit: usize,
    target: &'static str,
    source: &'static str,
) -> Result<Range<usize>, Error> {
    let error = || Error::BadReference(target, source);
    let start = usize::try_from(start).map_err(|_| error())?;
    let count = usize::try_from(count).map_err(|_| error())?;
    let end = start
        .checked_add(count)
        .filter(|&end| end <= limit)
        .ok_or_else(error)?;
    Ok(start..end)
}

fn read_shader(row: &[u8; 72]) -> Shader {
    Shader {
        name: row[..64]
            .iter()
            .copied()
            .take_while(|&byte| byte != 0)
            .map(char::from)
            .collect(),
        flags: signed(row, 64),
        contents: signed(row, 68),
    }
}

fn read_plane(row: &[u8; 16]) -> Result<Plane, Error> {
    let normal = position(row, 0);
    let dist = coordinate(row, 12);
    if !normal.into_iter().chain([dist]).all(f64::is_finite) {
        return Err(Error::NonFinite("planes"));
    }
    Ok(Plane { normal, dist })
}

fn read_node(row: &[u8; 36], planes: usize, nodes: usize, leaves: usize) -> Result<Node, Error> {
    let child = |value: i32| {
        if value < 0 {
            index(!value, leaves, "leaf", "nodes").map(TreeChild::Leaf)
        } else {
            index(value, nodes, "node", "nodes").map(TreeChild::Node)
        }
    };
    Ok(Node {
        plane: index(signed(row, 0), planes, "plane", "nodes")?,
        front: child(signed(row, 4))?,
        back: child(signed(row, 8))?,
    })
}

fn read_leaf(row: &[u8; 48], leaf_brushes: usize) -> Result<Leaf, Error> {
    Ok(Leaf {
        cluster: signed(row, 0),
        brush_span: span(
            signed(row, 40),
            signed(row, 44),
            leaf_brushes,
            "leafbrush span",
            "leafs",
        )?,
    })
}

fn read_model(row: &[u8; 40], brushes: usize) -> Result<Model, Error> {
    let brush_span = span(
        signed(row, 32),
        signed(row, 36),
        brushes,
        "brush span",
        "models",
    )?;
    let mins = position(row, 0);
    let maxs = position(row, 12);
    if !mins.into_iter().chain(maxs).all(f64::is_finite) {
        return Err(Error::NonFinite("models"));
    }
    Ok(Model {
        mins,
        maxs,
        first_brush: brush_span.start,
        brush_count: brush_span.len(),
    })
}

fn read_brush_side(row: [u8; 8], planes: usize, shaders: usize) -> Result<BrushSide, Error> {
    Ok(BrushSide {
        plane: index(signed(&row, 0), planes, "plane", "brushsides")?,
        shader: index(signed(&row, 4), shaders, "shader", "brushsides")?,
    })
}

fn read_brush(
    row: &[u8; 12],
    number: usize,
    planes: &[Plane],
    shaders: &[Shader],
    sides: &[BrushSide],
) -> Result<Brush, Error> {
    let side_span = span(
        signed(row, 0),
        signed(row, 4),
        sides.len(),
        "side span",
        "brushes",
    )?;
    let shader = index(signed(row, 8), shaders.len(), "shader", "brushes")?;
    let index = i32::try_from(number).map_err(|_| Error::BadReference("brush index", "brushes"))?;
    let (mins, maxs) = brush_bounds(&sides[side_span.clone()], planes);
    Ok(Brush {
        index,
        first_side: side_span.start,
        side_count: side_span.len(),
        shader,
        contents: shaders[shader].contents,
        mins,
        maxs,
    })
}

fn brush_bounds(sides: &[BrushSide], planes: &[Plane]) -> (Vec3, Vec3) {
    let mut mins = [f64::NEG_INFINITY; 3];
    let mut maxs = [f64::INFINITY; 3];
    for side in sides {
        let plane = planes[side.plane];
        for (axis, component) in plane.normal.into_iter().enumerate() {
            if component >= 0.9999 && plane.dist < maxs[axis] {
                maxs[axis] = plane.dist;
            } else if component <= -0.9999 && -plane.dist > mins[axis] {
                mins[axis] = -plane.dist;
            }
        }
    }
    (mins, maxs)
}

#[derive(Clone, Copy)]
enum Visit {
    Unseen,
    Active,
    Done,
}

fn validate_tree(nodes: &[Node], leaves: usize) -> Result<bool, Error> {
    let mut seen = vec![false; leaves];
    let mut visits = vec![Visit::Unseen; nodes.len()];
    let mut pending = Vec::new();
    let mut shared_nodes = false;
    for root in 0..nodes.len() {
        if !matches!(visits[root], Visit::Unseen) {
            continue;
        }
        pending.push((root, false));
        while let Some((index, exiting)) = pending.pop() {
            if exiting {
                visits[index] = Visit::Done;
                continue;
            }
            match visits[index] {
                Visit::Active => return Err(Error::NodeCycle(index)),
                Visit::Done => shared_nodes = true,
                Visit::Unseen => {
                    visits[index] = Visit::Active;
                    pending.push((index, true));
                    for child in [nodes[index].front, nodes[index].back] {
                        match child {
                            TreeChild::Node(child) => pending.push((child, false)),
                            TreeChild::Leaf(index) => {
                                shared_nodes |= std::mem::replace(&mut seen[index], true);
                            }
                        }
                    }
                }
            }
        }
    }
    Ok(shared_nodes)
}
