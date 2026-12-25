mod bags;
mod ladder_geometry;
mod ladders;
mod math;
mod movement;
mod walking;

use std::collections::BTreeMap;
use std::ops::Range;

use num_traits::ToPrimitive;
use serde::Serialize;
use serde_json::{Map, Value, json};
use thiserror::Error;

use crate::bsp::{self, BrushModelEntity, BspCollision, Model, Vec3};
use crate::canonical::sha256_bytes;
use crate::navgraph::Graph;
use crate::prune::{self, Checkpoint, keep_ladder_returns_with, label_components_with};

use math::distance;
use movement::Movement;

const UNITS_PER_METRE: f64 = 32.0;
const MAX_DROP: f64 = 4.0;
const MAX_GRID_CELLS: i64 = 1_000_000;
const BIDIRECTIONAL: i32 = 0x100;
const WALK: i32 = 0;
const WALK_OFF_LEDGE: i32 = 1;
const NEIGHBOURS: [Cell; 4] = [(1, 0), (0, 1), (1, 1), (1, -1)];
const CONFIRM_ABOVE: f64 = 4.0;
const CONFIRM_BELOW: f64 = 12.0;
const SAME_FLOOR_EPSILON: f64 = 2.0;

type Cell = (i32, i32);
type Cells = BTreeMap<Cell, Column>;
type Span = [f64; 2];

#[derive(Debug, Error)]
pub enum Error {
    #[error("navigation generation was cancelled")]
    Cancelled,
    #[error(transparent)]
    Bsp(#[from] bsp::Error),
    #[error(transparent)]
    Topology(prune::Error),
    #[error("unsafe map id {0:?}")]
    MapId(String),
    #[error("navigation spacing must be positive and finite")]
    Spacing,
    #[error(
        "navigation grid has {columns} columns by {rows} rows and exceeds {MAX_GRID_CELLS} cells"
    )]
    GridTooLarge { columns: i32, rows: i32 },
    #[error("navigation value exceeds the supported coordinate or index range")]
    Range,
    #[error("invalid config/movement.cfg: {0}")]
    Movement(String),
    #[error("invalid value in brush entity {0}")]
    Entity(usize),
}

impl From<prune::Error> for Error {
    fn from(error: prune::Error) -> Self {
        match error {
            prune::Error::Cancelled => Self::Cancelled,
            error => Self::Topology(error),
        }
    }
}

#[derive(Clone, Copy)]
struct Grid {
    origin: [f64; 2],
    columns: i32,
    rows: i32,
    heights: Span,
}

impl Grid {
    fn new(world: &Model, step: f64) -> Result<Self, Error> {
        let dimension = |axis: usize| {
            ((world.maxs[axis] - world.mins[axis]) / step)
                .floor()
                .max(1.0)
                .to_i32()
                .ok_or(Error::Range)
        };
        let columns = dimension(0)?;
        let rows = dimension(1)?;
        if i64::from(columns) * i64::from(rows) > MAX_GRID_CELLS {
            return Err(Error::GridTooLarge { columns, rows });
        }
        Ok(Self {
            origin: std::array::from_fn(|axis| world.mins[axis] + step * 0.5),
            columns,
            rows,
            heights: [world.mins[2], world.maxs[2]],
        })
    }
}

struct Column {
    brushes: Vec<usize>,
    waypoints: Range<usize>,
}

#[derive(Clone, Copy, Debug)]
struct Waypoint {
    origin: Vec3,
    cell: Cell,
    cluster: i32,
    lift: f64,
}

impl Waypoint {
    fn xy(self) -> [f64; 2] {
        [self.origin[0], self.origin[1]]
    }

    fn z(self) -> f64 {
        self.origin[2]
    }

    fn feet(self) -> f64 {
        self.z() - movement::ORIGIN_BELOW
    }

    fn godot(self) -> Vec3 {
        to_godot([self.origin[0], self.origin[1], self.feet()])
    }
}

#[derive(Default, Serialize)]
struct Stats {
    columns_scanned: usize,
    floor_traces: usize,
    link_traces: usize,
    proposals: usize,
    rejected_slope: usize,
    rejected_hazard: usize,
    rejected_liquid: usize,
    rejected_outside: usize,
    confirm_start_solid: usize,
    confirm_flush_recovered: usize,
}

struct Builder<'bsp> {
    bsp: &'bsp BspCollision,
    check: &'bsp Checkpoint<'bsp>,
    movement: Movement,
    step: f64,
    spacing: f64,
    mins: Vec3,
    maxs: Vec3,
    stats: Stats,
    hazards: Vec<BrushModelEntity<'bsp>>,
}

pub fn build(data: &[u8], map_id: &str, spacing: f64) -> Result<Graph, Error> {
    build_cancellable(data, map_id, spacing, &|| false)
}

pub fn build_cancellable(
    data: &[u8],
    map_id: &str,
    spacing: f64,
    cancel: &dyn Fn() -> bool,
) -> Result<Graph, Error> {
    let check = Checkpoint::new(cancel);
    check.poll()?;
    if map_id.is_empty()
        || !map_id
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
    {
        return Err(Error::MapId(map_id.to_owned()));
    }
    let step = spacing * UNITS_PER_METRE;
    if step <= 0.0 || !step.is_finite() {
        return Err(Error::Spacing);
    }
    let bsp = BspCollision::parse(data)?;
    let movement = Movement::load()?;
    let mut builder = Builder {
        bsp: &bsp,
        check: &check,
        movement,
        step,
        spacing,
        mins: movement.mins(),
        maxs: movement.maxs(),
        stats: Stats::default(),
        hazards: bsp.brush_model_entities(&["trigger_hurt"])?,
    };
    let grid = Grid::new(&bsp.models()[0], step)?;
    check.poll()?;
    let (cells, mut waypoints) = builder.scan_grid(grid)?;
    let mut graph = Graph::default();
    builder.link_grid(&cells, &waypoints, &mut graph)?;
    let bag_seats = if map_id.starts_with("br_") {
        builder.seat_bags(grid, &cells, &mut waypoints, &mut graph)?
    } else {
        None
    };
    store_waypoints(&waypoints, &mut graph, &check)?;
    let (component_count, largest_component) = label_components_with(&mut graph, &check)?;
    graph.header = header(&builder, data, map_id, grid, &waypoints, &graph)?;
    graph
        .header
        .insert("component_count".into(), json!(component_count));
    graph
        .header
        .insert("largest_component".into(), json!(largest_component));
    if let Some(seats) = bag_seats {
        graph.header.insert("bag_seats".into(), seats);
    }
    builder.make_ladders(&waypoints, &mut graph)?;
    if graph.header.contains_key("ladders") {
        keep_ladder_returns_with(&mut graph, &check)?;
    }
    check.poll()?;
    Ok(graph)
}

fn header(
    builder: &Builder<'_>,
    data: &[u8],
    map_id: &str,
    grid: Grid,
    waypoints: &[Waypoint],
    graph: &Graph,
) -> Result<Map<String, Value>, Error> {
    let mut directed_count = 0usize;
    for edge in &graph.edges {
        builder.check.tick()?;
        directed_count += if edge[2] & BIDIRECTIONAL != 0 { 2 } else { 1 };
    }
    Ok([
        ("schema_version", json!(1)),
        ("builder_version", json!(2)),
        ("map_id", json!(map_id)),
        ("bsp_sha256", json!(sha256_bytes(data))),
        ("bsp_name", json!(format!("{map_id}.bsp"))),
        ("spacing", json!(builder.spacing)),
        ("max_drop", json!(MAX_DROP)),
        ("allow_crouch", json!(false)),
        ("movement", json!(builder.movement)),
        ("units_per_metre", json!(UNITS_PER_METRE)),
        (
            "grid_origin_godot",
            json!([
                -grid.origin[0] / UNITS_PER_METRE,
                grid.origin[1] / UNITS_PER_METRE
            ]),
        ),
        ("waypoint_count", json!(waypoints.len())),
        ("link_count", json!(graph.edges.len())),
        ("directed_link_count", json!(directed_count)),
        ("columns", json!(grid.columns)),
        ("rows", json!(grid.rows)),
        (
            "bounds_godot",
            json!(bounds_godot(waypoints, builder.check)?),
        ),
        ("stats", json!(builder.stats)),
    ]
    .into_iter()
    .map(|(name, value)| (name.to_owned(), value))
    .collect())
}

fn store_waypoints(
    waypoints: &[Waypoint],
    graph: &mut Graph,
    check: &Checkpoint<'_>,
) -> Result<(), Error> {
    graph.positions.reserve(waypoints.len());
    graph.attributes.reserve(waypoints.len());
    for waypoint in waypoints {
        check.tick()?;
        let [x, y, z] = waypoint.godot();
        graph.positions.push([to_f32(x)?, to_f32(y)?, to_f32(z)?]);
        graph.attributes.push([0, 0, waypoint.cluster, 0]);
    }
    Ok(())
}

fn bounds_godot(waypoints: &[Waypoint], check: &Checkpoint<'_>) -> Result<[Vec3; 2], Error> {
    let Some((first, others)) = waypoints.split_first() else {
        return Ok([[0.0; 3]; 2]);
    };
    let mut bounds = [first.godot(); 2];
    for point in others {
        check.tick()?;
        for (axis, coordinate) in point.godot().into_iter().enumerate() {
            if coordinate < bounds[0][axis] {
                bounds[0][axis] = coordinate;
            }
            if coordinate > bounds[1][axis] {
                bounds[1][axis] = coordinate;
            }
        }
    }
    Ok(bounds)
}

fn to_godot([x, y, z]: Vec3) -> Vec3 {
    [
        -x / UNITS_PER_METRE,
        z / UNITS_PER_METRE,
        y / UNITS_PER_METRE,
    ]
}

fn to_f32(value: f64) -> Result<f32, Error> {
    value
        .to_f32()
        .filter(|value| value.is_finite())
        .ok_or(Error::Range)
}

fn point_id(index: usize) -> Result<i32, Error> {
    i32::try_from(index).map_err(|_| Error::Range)
}

fn nearby_cells((ix, iy): Cell, radius: i32) -> impl Iterator<Item = Cell> {
    (-radius..=radius).flat_map(move |dx| {
        (-radius..=radius).filter_map(move |dy| Some((ix.checked_add(dx)?, iy.checked_add(dy)?)))
    })
}

fn append_link(
    graph: &mut Graph,
    source: (usize, Waypoint),
    target: (usize, Waypoint),
    travel: i32,
    spacing: f64,
) -> Result<(), Error> {
    let cost = if travel & !BIDIRECTIONAL == WALK_OFF_LEDGE {
        let flat = distance(source.1.xy(), target.1.xy()) / UNITS_PER_METRE;
        let drop = (source.1.z() - target.1.z()) / UNITS_PER_METRE;
        flat + 0.0_f64.max(drop) * 0.5 + spacing
    } else {
        distance(source.1.origin, target.1.origin) / UNITS_PER_METRE
    };
    graph
        .edges
        .push([point_id(source.0)?, point_id(target.0)?, travel]);
    graph.costs.push(to_f32(cost)?);
    Ok(())
}
