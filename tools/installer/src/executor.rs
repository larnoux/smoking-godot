mod models;
mod modules;
mod output;

use std::collections::BTreeMap;
use std::io;
use std::path::Path;
use std::time::Instant;

use serde_json::{Value, json};

use crate::cli::{Error, Events};
use crate::estimate::{self, State, UnitStream};
use crate::map_build::Widths;
use crate::plan::{Action, Plan, PlanNode};
use crate::process::Cancellation;
use crate::source::SourceSnapshot;
use crate::stage::MapsToolchain;
use crate::store::{CachedArtifact, LockedStore, PublishedArtifact};

#[derive(Clone, Copy)]
pub struct MapOptions<'a> {
    pub tool: &'a MapsToolchain,
    pub vendor_dir: &'a Path,
    pub widths: Widths,
    pub unit_code_digest: Option<&'a str>,
}

pub struct Options<'a> {
    pub run_id: &'a str,
    pub events: Option<&'a dyn Events>,
    pub cancel: Option<&'a (dyn Cancellation + Sync)>,
    pub maps: Option<MapOptions<'a>>,
    pub workers: Option<usize>,
    pub unit_clock: Option<&'a (dyn Fn() -> f64 + Send + Sync)>,
}

impl<'a> Options<'a> {
    #[must_use]
    pub fn new(run_id: &'a str) -> Self {
        Self {
            run_id,
            events: None,
            cancel: None,
            maps: None,
            workers: None,
            unit_clock: None,
        }
    }

    fn cancelled(&self) -> bool {
        self.cancel.is_some_and(Cancellation::is_cancelled)
    }

    fn checkpoint(&self) -> Result<(), Error> {
        if self.cancelled() {
            Err(Error::cancelled())
        } else {
            Ok(())
        }
    }
}

#[derive(Debug, Default)]
pub struct RunResult {
    pub artifacts: BTreeMap<String, CachedArtifact>,
    pub built: Vec<String>,
    pub reused: Vec<String>,
    pub builder_invocations: usize,
    pub objects_replaced: usize,
}

pub fn run(
    plan: &Plan,
    source: &SourceSnapshot,
    cache: &LockedStore<'_>,
    options: &Options<'_>,
) -> Result<RunResult, Error> {
    check_options(plan, source, options)?;
    let inputs = plan
        .nodes
        .iter()
        .map(|node| modules::unit_input(node, options.maps))
        .collect();
    let nodes = estimate::plan_units(inputs);
    let own: Vec<_> = nodes.iter().map(|node| node.own).collect();
    let stream = if let Some(clock) = options.unit_clock {
        UnitStream::with_clock(options.events, nodes, clock)
    } else {
        UnitStream::new(options.events, nodes)
    };
    stream.planned().map_err(events_error)?;
    let planned = Execution {
        plan,
        source,
        cache,
        options,
        stream: &stream,
    };
    let mut result = RunResult::default();
    for (index, (node, own_units)) in plan.nodes.iter().zip(own).enumerate() {
        options.checkpoint()?;
        if node.action == Action::Reuse {
            planned.reuse(&mut result, node, index)?;
        } else {
            planned.build(&mut result, node, index, own_units)?;
        }
    }
    Ok(result)
}

fn check_options(plan: &Plan, source: &SourceSnapshot, options: &Options<'_>) -> Result<(), Error> {
    let run_id = options.run_id;
    let mut bytes = run_id.bytes();
    if run_id.len() > 64
        || !bytes
            .next()
            .is_some_and(|first| first.is_ascii_alphanumeric())
        || !bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
    {
        return Err(Error::new(
            2,
            "invalid_run_id",
            format!("run id {run_id:?} is not a short plain name"),
        )
        .with_details(json!({"run_id": run_id})));
    }
    if options.workers == Some(0) {
        return Err(Error::new(
            2,
            "invalid_workers",
            "workers must be a positive integer",
        ));
    }
    if plan.source["source_digest"] != source.source_digest {
        return Err(Error::new(
            8,
            "source_digest_mismatch",
            "the plan was made for another source snapshot",
        ));
    }
    Ok(())
}

struct Execution<'a, 'run> {
    plan: &'a Plan,
    source: &'a SourceSnapshot,
    cache: &'a LockedStore<'a>,
    options: &'a Options<'run>,
    stream: &'a UnitStream<'run>,
}

impl Execution<'_, '_> {
    fn reuse(&self, result: &mut RunResult, node: &PlanNode, index: usize) -> Result<(), Error> {
        let artifact = node
            .artifact
            .as_ref()
            .filter(|artifact| artifact.record()["build_key"] == node.build_key)
            .ok_or_else(|| {
                Error::new(
                    8,
                    "reuse_artifact_missing",
                    format!(
                        "{}: a reuse node must carry its planned artifact",
                        node.reference
                    ),
                )
                .with_details(json!({"node": node.reference}))
            })?;
        result
            .artifacts
            .insert(node.reference.clone(), artifact.clone());
        result.reused.push(node.reference.clone());
        self.build_event(node, "reused", index + 1)?;
        self.stream
            .node_state(&node.reference, State::Reused, None)
            .map_err(events_error)
    }

    fn build(
        &self,
        result: &mut RunResult,
        node: &PlanNode,
        index: usize,
        own_units: bool,
    ) -> Result<(), Error> {
        let module = modules::Module::new(&node.module_id)?;
        self.build_event(node, "start", index)?;
        result.builder_invocations += 1;
        let started = Instant::now();
        if !own_units {
            self.stream
                .node_state(&node.reference, State::Running, None)
                .map_err(events_error)?;
        }
        let published = match self.build_node(node, module, index) {
            Ok(published) => published,
            Err(error) => {
                if !own_units {
                    let _ = self.stream.node_state(
                        &node.reference,
                        State::Failed,
                        Some(started.elapsed().as_secs_f64()),
                    );
                }
                return Err(error);
            }
        };
        result.objects_replaced += published.objects_replaced;
        result
            .artifacts
            .insert(node.reference.clone(), published.artifact);
        self.stream
            .node_state(
                &node.reference,
                State::Done,
                (!own_units).then(|| started.elapsed().as_secs_f64()),
            )
            .map_err(events_error)?;
        result.built.push(node.reference.clone());
        self.build_event(node, "built", index + 1)
    }

    fn build_node(
        &self,
        node: &PlanNode,
        module: modules::Module,
        index: usize,
    ) -> Result<PublishedArtifact, Error> {
        let directories =
            output::NodeDirectories::create(self.cache, self.options.run_id, index, node)?;
        let events = modules::NodeEvents::new(node, self.options.events);
        let context = modules::Build {
            node,
            source: self.source,
            options: self.options,
            directories: &directories,
            stream: self.stream,
            events: &events,
            store_root: self.cache.store().root(),
        };
        let started = Instant::now();
        let built = module.build(&context);
        events.checkpoint()?;
        let mut built = built?;
        self.options.checkpoint()?;
        let staged = output::check_outputs(node, &directories.staging, &built.outputs)?;
        let findings = module.validate(&context, &staged.paths)?;
        if findings
            .as_array()
            .is_some_and(|findings| !findings.is_empty())
        {
            return Err(Error::new(
                4,
                "validation_failed",
                format!("{} failed validation", node.reference),
            )
            .with_details(json!({"node": node.reference, "findings": findings})));
        }
        let after = output::check_outputs(node, &directories.staging, &built.outputs)?;
        if after.sizes != staged.sizes {
            return Err(Error::new(
                4,
                "validate_modified_output",
                format!("validate changed the staged files of {}", node.reference),
            )
            .with_details(json!({"node": node.reference})));
        }
        self.options.checkpoint()?;
        let duration = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX);
        built
            .metrics
            .entry("duration_ms".into())
            .or_insert(duration);
        let record = output::record(node, &self.plan.source, built, &staged, &findings, &context)?;
        self.options.checkpoint()?;
        self.cache
            .publish_artifact(record, &staged.paths)
            .map_err(store_error)
    }

    fn build_event(&self, node: &PlanNode, reason: &'static str, done: usize) -> Result<(), Error> {
        emit(self.options.events, "build", json!({"module_id": node.module_id, "node": node.reference, "reason": reason, "done": done, "total": self.plan.nodes.len()})).map_err(events_error)
    }
}

fn emit(events: Option<&dyn Events>, phase: &str, fields: Value) -> io::Result<()> {
    events.map_or(Ok(()), |events| events.emit(phase, fields))
}

fn events_error(error: impl std::fmt::Display) -> Error {
    Error::new(
        8,
        "unhandled_exception",
        format!("cannot emit installer progress: {error}"),
    )
}

fn store_error(error: crate::store::Error) -> Error {
    Error::new(error.exit_code, error.reason, error.message).with_details(error.details)
}
