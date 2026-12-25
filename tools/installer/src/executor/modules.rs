use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde_json::{Value, json};

use crate::cli::{Error, Events};
use crate::estimate::{GraphOptions, NodeInput, Reserve, Schedule, UnitRow, UnitStream};
use crate::map_build::{self, BuildOptions, module as maps};
use crate::map_input::units;
use crate::members::{self, AssetEntry, OutputFile};
use crate::plan::PlanNode;
use crate::source::SourceSnapshot;
use crate::stage::{StageError, StageSource};

use super::models;
use super::output::NodeDirectories;
use super::{MapOptions, Options, emit, events_error};

#[derive(Clone, Copy)]
pub(super) enum Module {
    Member(members::Module),
    Models,
    Maps,
}

pub(super) struct Build<'a, 'run> {
    pub(super) node: &'a PlanNode,
    pub(super) source: &'a SourceSnapshot,
    pub(super) options: &'a Options<'run>,
    pub(super) directories: &'a NodeDirectories,
    pub(super) stream: &'a UnitStream<'run>,
    pub(super) events: &'a NodeEvents<'a>,
    pub(super) store_root: &'a Path,
}

#[derive(Default)]
pub(super) struct Built {
    pub(super) outputs: Vec<OutputFile>,
    pub(super) assets: Vec<AssetEntry>,
    pub(super) reads: Vec<String>,
    pub(super) hashes: BTreeMap<String, String>,
    pub(super) metrics: BTreeMap<String, u64>,
}

pub(super) struct NodeEvents<'a> {
    node: &'a PlanNode,
    events: Option<&'a dyn Events>,
    error: Mutex<Option<io::Error>>,
}

impl<'a> NodeEvents<'a> {
    pub(super) fn new(node: &'a PlanNode, events: Option<&'a dyn Events>) -> Self {
        Self {
            node,
            events,
            error: Mutex::new(None),
        }
    }

    pub(super) fn progress(&self, done: usize, total: usize, reason: &str) {
        if let Ok(mut error) = self.error.lock()
            && error.is_none()
        {
            *error = emit(self.events, "progress", json!({"module_id": self.node.module_id, "node": self.node.reference, "reason": if reason.is_empty() {None} else {Some(reason)}, "done": done, "total": total})).err();
        }
    }

    fn record(&self, result: io::Result<()>) {
        if let Err(error) = result
            && let Ok(mut prior) = self.error.lock()
            && prior.is_none()
        {
            *prior = Some(error);
        }
    }

    pub(super) fn checkpoint(&self) -> Result<(), Error> {
        let mut error = self
            .error
            .lock()
            .map_err(|_| events_error(io::Error::other("progress state is poisoned")))?;
        error
            .take()
            .map_or(Ok(()), |error| Err(events_error(error)))
    }
}

impl Module {
    pub(super) fn new(module: &str) -> Result<Self, Error> {
        match module {
            "actor_facts" => Ok(Self::Member(members::Module::ActorFacts)),
            "audio" => Ok(Self::Member(members::Module::Audio)),
            "images" => Ok(Self::Member(members::Module::Images)),
            "models" => Ok(Self::Models),
            "maps" => Ok(Self::Maps),
            _ => Err(Error::new(
                8,
                "unknown_module",
                format!("the plan needs module {module:?}, which was not supplied"),
            )
            .with_details(json!({"module_id": module}))),
        }
    }

    pub(super) fn build(self, context: &Build<'_, '_>) -> Result<Built, Error> {
        match self {
            Self::Member(module) => build_member(module, context),
            Self::Models => models::build(context),
            Self::Maps => build_maps(context),
        }
    }

    pub(super) fn validate(
        self,
        context: &Build<'_, '_>,
        outputs: &BTreeMap<String, PathBuf>,
    ) -> Result<Value, Error> {
        match self {
            Self::Member(module) => {
                let selection = module.select(context.source).map_err(member_error)?;
                Ok(json!(selection.validate(outputs).findings))
            }
            Self::Models => models::validate(context, outputs),
            Self::Maps => validate_maps(context.node, outputs),
        }
    }
}

fn build_member(module: members::Module, context: &Build<'_, '_>) -> Result<Built, Error> {
    let selection = module.select(context.source).map_err(member_error)?;
    let copied = selection
        .extract_into(
            context.source,
            &context.directories.staging,
            || context.options.cancelled(),
            |done, total| context.events.progress(done, total, "copied"),
        )
        .map_err(member_error)?;
    Ok(Built {
        outputs: copied.result.outputs,
        assets: copied.result.assets,
        reads: copied.reads,
        hashes: copied.hashes,
        metrics: BTreeMap::from([
            ("bytes".into(), copied.result.metrics.bytes),
            ("files".into(), copied.result.metrics.files as u64),
        ]),
    })
}

fn member_error(error: members::Error) -> Error {
    match error {
        members::Error::Source(source) => source.into(),
        error => {
            let extra = match &error {
                members::Error::RequiredMembersMissing {
                    module_id,
                    selections,
                } => json!({"module_id": module_id, "selections": selections}),
                members::Error::ArchiveUnknown {
                    module_id, archive, ..
                } => json!({"module_id": module_id, "archive": archive}),
                members::Error::MemberSizeMismatch {
                    module_id,
                    asset_id,
                    ..
                } => json!({"module_id": module_id, "asset_id": asset_id}),
                members::Error::RecipeInvalid { recipe, why } => {
                    json!({"recipe": format!("{recipe}.json"), "why": why})
                }
                _ => json!({}),
            };
            Error::new(error.exit_code(), error.reason(), error.to_string()).with_details(extra)
        }
    }
}

fn map_ids(node: &PlanNode) -> Result<Vec<String>, Error> {
    let list = node.spec.options["maps"].as_array().and_then(|ids| {
        ids.iter()
            .map(|id| id.as_str().map(str::to_owned))
            .collect::<Option<Vec<_>>>()
    });
    list.filter(|ids| !ids.is_empty()).ok_or_else(|| {
        Error::new(4, "options_invalid", "the node carries no valid map list")
            .with_details(json!({"node": node.node_id}))
    })
}

pub(super) fn unit_input(node: &PlanNode, maps: Option<MapOptions<'_>>) -> NodeInput {
    let mut input = NodeInput::new(&node.module_id, &node.node_id);
    if node.module_id != "maps" {
        return input;
    }
    let Ok(ids) = map_ids(node) else { return input };
    let rows = units::plan_units(&ids)
        .into_iter()
        .map(|unit| {
            let weight = units::unit_weight(unit.kind, unit.map_id.as_deref(), None);
            UnitRow {
                unit: unit.unit_id,
                kind: unit.kind.to_owned(),
                map: unit.map_id,
                weight,
            }
        })
        .collect();
    let model = map_build::execution_model(
        &ids,
        maps.map_or_else(map_build::Widths::default, |maps| maps.widths),
    );
    input.units = Some(rows);
    input.schedule = Schedule::Graph(GraphOptions {
        dependencies: model.dependencies,
        widths: model.widths,
        budget: model.budget,
        slots: model.slots,
        memory: model.memory,
        peaks: model.peaks,
        default_width: model.default_width,
        priority: Some(model.priority),
        reserve: Some(Reserve {
            kinds: model.reserve_kinds,
            slots: model.reserve_slots,
            memory: model.reserve_memory,
        }),
    });
    input
}

struct MapSource<'a> {
    source: &'a SourceSnapshot,
    reads: Mutex<BTreeSet<String>>,
}

impl StageSource for MapSource<'_> {
    fn archive_paths(&self) -> Vec<String> {
        StageSource::archive_paths(self.source)
    }

    fn members(&self, archive: &str) -> Result<Vec<String>, StageError> {
        StageSource::members(self.source, archive)
    }

    fn read(&self, archive: &str, member: &str) -> Result<Vec<u8>, StageError> {
        let occurrence = self
            .source
            .occurrence(archive, member)
            .map_err(source_stage_error)?;
        let data = self
            .source
            .read(occurrence, None)
            .map_err(source_stage_error)?;
        self.reads
            .lock()
            .map_err(|_| StageError::new("maps_io", "source reads cannot be recorded"))?
            .insert(occurrence.asset_id());
        Ok(data)
    }
}

fn source_stage_error(error: crate::source::SourceError) -> StageError {
    StageError::new(error.reason, error.message)
}

fn build_maps(context: &Build<'_, '_>) -> Result<Built, Error> {
    let options = context.options.maps.ok_or_else(|| {
        Error::new(
            4,
            "maps_toolchain_absent",
            "the node was planned with a map toolchain and there is none now",
        )
        .with_details(json!({"node": context.node.node_id}))
    })?;
    let ids = map_ids(context.node)?;
    maps::check_toolchain(options.tool, &context.node.spec.options).map_err(map_error)?;
    context.options.checkpoint()?;
    let selected = maps::select(context.source, Some(&ids)).map_err(map_error)?;
    let work = context.directories.scratch.join(maps::WORK_NAME);
    let source = MapSource {
        source: context.source,
        reads: Mutex::new(BTreeSet::new()),
    };
    maps::check_path_budget(&work, options.tool, &selected, &source).map_err(map_error)?;
    let cache = map_build::cache_dir(context.store_root);
    let digest =
        crate::cleanup::unit_node_digest(&context.node.spec.options).map_err(super::store_error)?;
    let unit_node = json!({"module_id": context.node.module_id, "node_id": context.node.node_id, "options_sha256": digest});
    let emit_unit = |value: Value| {
        context
            .events
            .record(context.stream.node_event(&context.node.reference, &value));
    };
    let progress = |step: &str, done: usize, total: usize, detail: &str| {
        let reason = format!("{step} {detail}");
        context.events.progress(done, total, reason.trim());
    };
    let mut request = BuildOptions::new(options.vendor_dir);
    request.map_ids = Some(&ids);
    request.widths = options.widths;
    request.unit_cache_dir = Some(&cache);
    request.unit_node = Some(&unit_node);
    request.unit_code_digest = options.unit_code_digest;
    request.cancel = context.options.cancel;
    request.units = Some(&emit_unit);
    request.progress = Some(&progress);
    let result = map_build::build_map_set(&work, options.tool, &source, &selected, &request)
        .map_err(|error| map_step_error(context.options, &error))?;
    context.options.checkpoint()?;
    let installed =
        maps::stage_outputs(&context.directories.staging, &result, &ids).map_err(map_error)?;
    let reads = source
        .reads
        .into_inner()
        .map_err(|_| Error::new(8, "unhandled_exception", "source reads cannot be recorded"))?;
    let hashes = BTreeMap::from([(map_build::PACK_PATH.into(), result.pack_sha256)]);
    Ok(Built {
        outputs: installed.outputs,
        assets: installed.assets,
        metrics: installed.metrics,
        reads: reads.into_iter().collect(),
        hashes,
    })
}

fn map_error(error: maps::Error) -> Error {
    let exit_code = if matches!(
        error.reason,
        "maps_inputs_invalid" | "maps_unknown" | "maps_none"
    ) {
        3
    } else {
        4
    };
    Error::new(exit_code, error.reason, error.message).with_details(error.details)
}

fn map_step_error(options: &Options<'_>, error: &map_build::MapSetError) -> Error {
    if options.cancelled() || error.cancelled {
        return Error::cancelled();
    }
    Error::new(4, "maps_step_failed", format!("the map set failed in step {}: {}", error.step, error.failure))
        .with_details(json!({"step": error.step, "failure": error.failure, "failures": error.failures.iter().take(20).collect::<Vec<_>>(), "failure_count": error.failures.len()}))
}

fn validate_maps(node: &PlanNode, outputs: &BTreeMap<String, PathBuf>) -> Result<Value, Error> {
    let (Some(pack), Some(record)) = (
        outputs.get(map_build::PACK_PATH),
        outputs.get(map_build::RECORD_PATH),
    ) else {
        return Ok(
            json!([{"code": "output_missing", "message": format!("the outputs are not {} and {}", map_build::PACK_PATH, map_build::RECORD_PATH)}]),
        );
    };
    let ids = map_ids(node)?;
    let kit = node.spec.options["kit_identity"]
        .as_str()
        .unwrap_or_default();
    Ok(json!(map_build::record::validate_outputs(
        pack, record, &ids, kit
    )))
}
