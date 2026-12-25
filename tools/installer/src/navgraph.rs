mod reader;

use crate::python_json;
use reader::Reader;
use serde::Deserialize;
use serde_json::{Map, Value};
use thiserror::Error;

const MAGIC: [u8; 4] = *b"SGNV";
const CONDITIONAL: [u8; 4] = *b"SGNC";
const DOOR_SWINGS: [u8; 4] = *b"SGND";
const LADDERS: [u8; 4] = *b"SGNL";
const VERSION: u32 = 1;

#[derive(Debug, Error)]
pub enum Error {
    #[error("invalid navigation graph magic")]
    Magic,
    #[error("unsupported {section} version {version}")]
    Version { section: &'static str, version: u32 },
    #[error("truncated navigation graph")]
    Truncated,
    #[error("navigation graph size exceeds the format or address space")]
    Size,
    #[error("unrecognized, duplicate or out-of-order navigation graph section")]
    TrailingSection,
    #[error("position and attribute counts differ")]
    AttributeCount,
    #[error("edge and cost counts differ")]
    CostCount,
    #[error("invalid navigation graph JSON: {0}")]
    Json(#[from] serde_json::Error),
    #[error("could not encode navigation graph JSON: {0}")]
    Encoding(#[from] python_json::Error),
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Graph {
    pub header: Map<String, Value>,
    pub positions: Vec<[f32; 3]>,
    pub attributes: Vec<[i32; 4]>,
    pub edges: Vec<[i32; 3]>,
    pub costs: Vec<f32>,
    pub conditional: Option<Conditional>,
    pub door_swings: Option<DoorSwings>,
    pub ladders: Vec<LadderLink>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Conditional {
    pub entities: Vec<Map<String, Value>>,
    pub conditions: Vec<Vec<i32>>,
    pub waypoints: Vec<[i32; 2]>,
    pub links: Vec<ConditionalLink>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ConditionalLink {
    pub source: i32,
    pub target: i32,
    pub travel: i32,
    pub condition: i32,
    pub cost: f32,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DoorSwings {
    pub doors: Vec<String>,
    pub links: Vec<[i32; 4]>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LadderLink {
    pub source: i32,
    pub target: i32,
    pub ladder: i32,
    pub column_x: f32,
    pub column_z: f32,
    pub into_x: f32,
    pub into_z: f32,
    pub exit_y: f32,
}

#[derive(Deserialize)]
struct ConditionalMetadata {
    entities: Vec<Map<String, Value>>,
    conditions: Vec<Vec<i32>>,
}

#[derive(Deserialize)]
struct DoorMetadata {
    doors: Vec<String>,
}

impl Graph {
    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        let mut reader = Reader::new(bytes);
        if reader.take(4)? != MAGIC {
            return Err(Error::Magic);
        }
        reader.version("SGNV")?;
        let header = reader.json()?;

        let point_count = reader.length()?;
        let positions = reader.rows(point_count, 12, Reader::float_row)?;
        let attributes = reader.rows(point_count, 16, Reader::integer_row)?;

        let edge_count = reader.length()?;
        let edges = reader.rows(edge_count, 12, Reader::integer_row)?;
        let costs = reader.rows(edge_count, 4, Reader::float)?;

        let conditional = reader
            .tag(CONDITIONAL)
            .then(|| Conditional::decode(&mut reader))
            .transpose()?;
        let door_swings = reader
            .tag(DOOR_SWINGS)
            .then(|| DoorSwings::decode(&mut reader))
            .transpose()?;
        let ladders = if reader.tag(LADDERS) {
            reader.version("SGNL")?;
            let count = reader.length()?;
            reader.rows(count, 32, LadderLink::decode)?
        } else {
            Vec::new()
        };
        if !reader.is_empty() {
            return Err(Error::TrailingSection);
        }

        Ok(Self {
            header,
            positions,
            attributes,
            edges,
            costs,
            conditional,
            door_swings,
            ladders,
        })
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        if self.positions.len() != self.attributes.len() {
            return Err(Error::AttributeCount);
        }
        if self.edges.len() != self.costs.len() {
            return Err(Error::CostCount);
        }

        let mut output = Vec::new();
        write_json_section(&mut output, MAGIC, &self.header)?;
        write_length(&mut output, self.positions.len())?;
        for point in &self.positions {
            write_floats(&mut output, point);
        }
        for attributes in &self.attributes {
            write_integers(&mut output, attributes);
        }

        write_length(&mut output, self.edges.len())?;
        for edge in &self.edges {
            write_integers(&mut output, edge);
        }
        write_floats(&mut output, &self.costs);

        if let Some(conditional) = &self.conditional {
            conditional.encode(&mut output)?;
        }
        if let Some(door_swings) = &self.door_swings {
            door_swings.encode(&mut output)?;
        }
        if !self.ladders.is_empty() {
            write_section(&mut output, LADDERS);
            write_length(&mut output, self.ladders.len())?;
            for link in &self.ladders {
                link.encode(&mut output);
            }
        }
        Ok(output)
    }
}

impl Conditional {
    fn decode(reader: &mut Reader<'_>) -> Result<Self, Error> {
        reader.version("SGNC")?;
        let ConditionalMetadata {
            entities,
            conditions,
        } = reader.json()?;

        let point_count = reader.length()?;
        let waypoints = reader.rows(point_count, 8, Reader::integer_row)?;
        let link_count = reader.length()?;
        let records = reader.rows(link_count, 16, Reader::integer_row)?;
        let costs = reader.rows(link_count, 4, Reader::float)?;
        let links = records
            .into_iter()
            .zip(costs)
            .map(
                |([source, target, travel, condition], cost)| ConditionalLink {
                    source,
                    target,
                    travel,
                    condition,
                    cost,
                },
            )
            .collect();

        Ok(Self {
            entities,
            conditions,
            waypoints,
            links,
        })
    }

    fn encode(&self, output: &mut Vec<u8>) -> Result<(), Error> {
        let metadata = Map::from_iter([
            ("entities".to_owned(), serde_json::to_value(&self.entities)?),
            (
                "conditions".to_owned(),
                serde_json::to_value(&self.conditions)?,
            ),
        ]);
        write_json_section(output, CONDITIONAL, &metadata)?;
        write_length(output, self.waypoints.len())?;
        for row in &self.waypoints {
            write_integers(output, row);
        }

        write_length(output, self.links.len())?;
        for link in &self.links {
            write_integers(
                output,
                &[link.source, link.target, link.travel, link.condition],
            );
        }
        for link in &self.links {
            output.extend_from_slice(&link.cost.to_le_bytes());
        }
        Ok(())
    }
}

impl DoorSwings {
    fn decode(reader: &mut Reader<'_>) -> Result<Self, Error> {
        reader.version("SGND")?;
        let DoorMetadata { doors } = reader.json()?;
        let count = reader.length()?;
        let links = reader.rows(count, 16, Reader::integer_row)?;
        Ok(Self { doors, links })
    }

    fn encode(&self, output: &mut Vec<u8>) -> Result<(), Error> {
        if self.links.is_empty() {
            return Ok(());
        }
        let metadata = Map::from_iter([("doors".to_owned(), serde_json::to_value(&self.doors)?)]);
        write_json_section(output, DOOR_SWINGS, &metadata)?;
        write_length(output, self.links.len())?;
        for row in &self.links {
            write_integers(output, row);
        }
        Ok(())
    }
}

impl LadderLink {
    fn decode(reader: &mut Reader<'_>) -> Result<Self, Error> {
        let [source, target, ladder] = reader.integer_row()?;
        let [column_x, column_z, into_x, into_z, exit_y] = reader.float_row()?;
        Ok(Self {
            source,
            target,
            ladder,
            column_x,
            column_z,
            into_x,
            into_z,
            exit_y,
        })
    }

    fn encode(self, output: &mut Vec<u8>) {
        write_integers(output, &[self.source, self.target, self.ladder]);
        write_floats(
            output,
            &[
                self.column_x,
                self.column_z,
                self.into_x,
                self.into_z,
                self.exit_y,
            ],
        );
    }
}

fn write_section(output: &mut Vec<u8>, tag: [u8; 4]) {
    output.extend_from_slice(&tag);
    output.extend_from_slice(&VERSION.to_le_bytes());
}

fn write_json_section(
    output: &mut Vec<u8>,
    tag: [u8; 4],
    metadata: &Map<String, Value>,
) -> Result<(), Error> {
    let json = python_json::encode(metadata)?;
    write_section(output, tag);
    write_length(output, json.len())?;
    output.extend_from_slice(json.as_bytes());
    Ok(())
}

fn write_length(output: &mut Vec<u8>, length: usize) -> Result<(), Error> {
    let count = u32::try_from(length).map_err(|_| Error::Size)?;
    output.extend_from_slice(&count.to_le_bytes());
    Ok(())
}

fn write_floats(output: &mut Vec<u8>, row: &[f32]) {
    for value in row {
        output.extend_from_slice(&value.to_le_bytes());
    }
}

fn write_integers(output: &mut Vec<u8>, row: &[i32]) {
    for value in row {
        output.extend_from_slice(&value.to_le_bytes());
    }
}
