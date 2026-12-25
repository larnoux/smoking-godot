mod brush_order;
mod entity;
mod reader;
mod trace;

use std::collections::BTreeMap;
use std::ops::Range;

use serde::Serialize;
use thiserror::Error;

pub type Vec3 = [f64; 3];

pub const CONTENTS_SOLID: i32 = 0x1;
pub const CONTENTS_LAVA: i32 = 0x8;
pub const CONTENTS_SLIME: i32 = 0x10;
pub const CONTENTS_WATER: i32 = 0x20;
pub const CONTENTS_FOG: i32 = 0x40;
pub const CONTENTS_PLAYERCLIP: i32 = 0x10000;
pub const CONTENTS_BODY: i32 = 0x0200_0000;
pub const CONTENTS_TRIGGER: i32 = 0x4000_0000;
pub const MASK_PLAYERSOLID: i32 = CONTENTS_SOLID | CONTENTS_PLAYERCLIP | CONTENTS_BODY;
pub const MASK_LIQUID: i32 = CONTENTS_LAVA | CONTENTS_SLIME | CONTENTS_WATER;
pub const MASK_ALL: i32 = -1;
pub const SURFACE_CLIP_EPSILON: f64 = 0.125;
pub const PLAYER_MINS: Vec3 = [-15.0, -15.0, -24.0];
pub const PLAYER_MAXS: Vec3 = [15.0, 15.0, 32.0];

#[derive(Debug, Error, PartialEq, Eq)]
pub enum Error {
    #[error("truncated IBSP v46 header")]
    TruncatedHeader,
    #[error("expected IBSP version 46")]
    InvalidHeader,
    #[error("lump {0} is outside file bounds")]
    LumpBounds(usize),
    #[error("{0} lump is not a whole number of records")]
    RecordSize(&'static str),
    #[error("the BSP has no models lump entry for the world")]
    MissingWorldModel,
    #[error("invalid {0} reference in {1}")]
    BadReference(&'static str, &'static str),
    #[error("non-finite coordinate in {0}")]
    NonFinite(&'static str),
    #[error("node {0} is part of a BSP tree cycle")]
    NodeCycle(usize),
    #[error("{0}")]
    EntitySyntax(String),
    #[error("invalid origin in brush entity {0}")]
    EntityOrigin(usize),
}

#[derive(Clone, Copy, Debug)]
pub struct Plane {
    pub normal: Vec3,
    pub dist: f64,
}

#[derive(Clone, Debug)]
pub struct Shader {
    pub name: String,
    pub flags: i32,
    pub contents: i32,
}

#[derive(Clone, Copy, Debug)]
pub struct BrushSide {
    pub plane: usize,
    pub shader: usize,
}

#[derive(Clone, Copy, Debug)]
pub struct Brush {
    pub index: i32,
    pub first_side: usize,
    pub side_count: usize,
    pub shader: usize,
    pub contents: i32,
    pub mins: Vec3,
    pub maxs: Vec3,
}

#[derive(Clone, Debug)]
pub struct Model {
    pub mins: Vec3,
    pub maxs: Vec3,
    pub first_brush: usize,
    pub brush_count: usize,
}

#[derive(Clone, Debug)]
pub struct Entity {
    pub index: usize,
    pub classname: String,
    pub fields: BTreeMap<String, String>,
    pub pairs: Vec<[String; 2]>,
}

#[derive(Clone, Debug)]
pub struct BrushModelEntity<'bsp> {
    pub entity_index: usize,
    pub classname: String,
    pub model: usize,
    pub origin: Vec3,
    pub mins: Vec3,
    pub maxs: Vec3,
    pub fields: &'bsp BTreeMap<String, String>,
}

#[derive(Clone, Debug)]
pub enum Brushes<'brushes> {
    World,
    Indices(&'brushes [usize]),
    Range(Range<usize>),
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Trace<'bsp> {
    pub fraction: f64,
    pub end: Vec3,
    pub all_solid: bool,
    pub start_solid: bool,
    pub plane_normal: Option<Vec3>,
    pub plane_dist: f64,
    pub shader: &'bsp str,
    pub brush: i32,
    pub contents: i32,
}

impl Trace<'_> {
    #[must_use]
    pub fn hit(&self) -> bool {
        self.fraction < 1.0 || self.start_solid
    }
}

impl Default for Trace<'_> {
    fn default() -> Self {
        Self {
            fraction: 1.0,
            end: [0.0; 3],
            all_solid: false,
            start_solid: false,
            plane_normal: None,
            plane_dist: 0.0,
            shader: "",
            brush: -1,
            contents: 0,
        }
    }
}

#[derive(Clone, Copy, Debug)]
enum TreeChild {
    Node(usize),
    Leaf(usize),
}

#[derive(Clone, Copy, Debug)]
struct Node {
    plane: usize,
    front: TreeChild,
    back: TreeChild,
}

#[derive(Clone, Debug)]
struct Leaf {
    cluster: i32,
    brush_span: Range<usize>,
}

#[derive(Debug)]
pub struct BspCollision {
    shaders: Vec<Shader>,
    planes: Vec<Plane>,
    nodes: Vec<Node>,
    shared_nodes: bool,
    leaves: Vec<Leaf>,
    leaf_brushes: Vec<usize>,
    models: Vec<Model>,
    brushes: Vec<Brush>,
    brush_sides: Vec<BrushSide>,
    entities: Vec<Entity>,
}

impl BspCollision {
    #[must_use]
    pub fn brushes(&self) -> &[Brush] {
        &self.brushes
    }

    #[must_use]
    pub fn brush_sides(&self) -> &[BrushSide] {
        &self.brush_sides
    }

    #[must_use]
    pub fn planes(&self) -> &[Plane] {
        &self.planes
    }

    #[must_use]
    pub fn shaders(&self) -> &[Shader] {
        &self.shaders
    }

    #[must_use]
    pub fn models(&self) -> &[Model] {
        &self.models
    }

    #[must_use]
    pub fn entities(&self) -> &[Entity] {
        &self.entities
    }

    #[must_use]
    pub fn model_brushes(&self, model: usize) -> Option<Range<usize>> {
        let model = self.models.get(model)?;
        Some(model.first_brush..model.first_brush + model.brush_count)
    }

    #[must_use]
    pub fn point_leaf(&self, point: Vec3) -> usize {
        if self.nodes.is_empty() {
            return 0;
        }
        let mut child = TreeChild::Node(0);
        loop {
            match child {
                TreeChild::Leaf(index) => return index,
                TreeChild::Node(index) => {
                    let node = self.nodes[index];
                    let plane = self.planes[node.plane];
                    child = if dot(plane.normal, point) - plane.dist > 0.0 {
                        node.front
                    } else {
                        node.back
                    };
                }
            }
        }
    }

    #[must_use]
    pub fn point_cluster(&self, point: Vec3) -> i32 {
        self.leaves
            .get(self.point_leaf(point))
            .map_or(-1, |leaf| leaf.cluster)
    }
}

fn dot(left: Vec3, right: Vec3) -> f64 {
    left[0] * right[0] + left[1] * right[1] + left[2] * right[2]
}
