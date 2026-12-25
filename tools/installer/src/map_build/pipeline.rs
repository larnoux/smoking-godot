use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::time::Instant;

use serde::Deserialize;
use serde_json::{Value, json};

use crate::canonical::{sha256_bytes, sha256_file};
use crate::generate;
use crate::map_input::inputs::MapInput;
use crate::map_input::staging::{self, InputDigests, MAP_TESTER};
use crate::map_input::units::{UnitEvents, default_unit_node};
use crate::map_input::vis_sidecar;
use crate::navgraph::Graph;
use crate::prune;
use crate::stage::{self, BakeOptions, MapsToolchain, NavCheckOptions, StagedRoot};

use super::cache::UnitCache;
use super::record::is_hex;
use super::scheduler::{self, Job, Outcome};
use super::verify::files_below;
use super::{
    BuildOptions, Failure, MapSetError, NAVIGATION_LANE, Run, STORE_PREFIX, StepRecord, elapsed,
    string_map, valid_id,
};

const SPACING: &[u8] = include_bytes!("../../../content_importer/recipes/navgraph_spacing.json");
const BUILDER_FILES: &[(&str, &[u8])] = &[
    ("bsp.rs", include_bytes!("../bsp.rs")),
    (
        "bsp/brush_order.rs",
        include_bytes!("../bsp/brush_order.rs"),
    ),
    ("bsp/entity.rs", include_bytes!("../bsp/entity.rs")),
    ("bsp/reader.rs", include_bytes!("../bsp/reader.rs")),
    ("bsp/trace.rs", include_bytes!("../bsp/trace.rs")),
    ("generate.rs", include_bytes!("../generate.rs")),
    ("generate/bags.rs", include_bytes!("../generate/bags.rs")),
    (
        "generate/ladder_geometry.rs",
        include_bytes!("../generate/ladder_geometry.rs"),
    ),
    (
        "generate/ladders.rs",
        include_bytes!("../generate/ladders.rs"),
    ),
    ("generate/math.rs", include_bytes!("../generate/math.rs")),
    (
        "generate/movement.rs",
        include_bytes!("../generate/movement.rs"),
    ),
    (
        "generate/walking.rs",
        include_bytes!("../generate/walking.rs"),
    ),
    ("navgraph.rs", include_bytes!("../navgraph.rs")),
    (
        "navgraph/reader.rs",
        include_bytes!("../navgraph/reader.rs"),
    ),
    ("prune.rs", include_bytes!("../prune.rs")),
    ("prune/ladders.rs", include_bytes!("../prune/ladders.rs")),
    ("prune/topology.rs", include_bytes!("../prune/topology.rs")),
    ("prune/verdicts.rs", include_bytes!("../prune/verdicts.rs")),
    (
        "prune/waypoints.rs",
        include_bytes!("../prune/waypoints.rs"),
    ),
    ("python_json.rs", include_bytes!("../python_json.rs")),
];

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Spacing {
    schema: String,
    provenance: String,
    max_drop: f64,
    allow_crouch: bool,
    maps: Vec<Pin>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Pin {
    map_id: String,
    bsp_sha256: String,
    spacing: f64,
}

impl Spacing {
    fn read() -> Result<Self, Failure> {
        let table: Self =
            serde_json::from_slice(SPACING).map_err(|_| Failure::one("spacing_table_invalid"))?;
        if table.schema != "sg.content.recipe.navgraph_spacing/1"
            || table.provenance.trim().is_empty()
            || !table.max_drop.is_finite()
            || table.max_drop <= 0.0
            || table.maps.is_empty()
            || table
                .maps
                .windows(2)
                .any(|rows| rows[0].map_id >= rows[1].map_id)
            || table.maps.iter().any(|pin| {
                !valid_id(&pin.map_id)
                    || !is_hex(&pin.bsp_sha256, 64)
                    || !pin.spacing.is_finite()
                    || pin.spacing <= 0.0
            })
        {
            return Err(Failure::one("spacing_table_invalid"));
        }
        if table.max_drop.to_bits() != 4.0_f64.to_bits() || table.allow_crouch {
            return Err(Failure::one("spacing_recipe_options_unsupported"));
        }
        Ok(table)
    }

    fn pin(&self, id: &str, bsp_sha: &str) -> Result<f64, Failure> {
        let index = self
            .maps
            .binary_search_by(|pin| pin.map_id.as_str().cmp(id))
            .map_err(|_| Failure::one("spacing:spacing_not_pinned"))?;
        let pin = &self.maps[index];
        if pin.bsp_sha256 != bsp_sha {
            return Err(Failure::one("spacing:spacing_bsp_mismatch"));
        }
        Ok(pin.spacing)
    }
}

#[derive(Default)]
pub(super) struct Produced {
    pub headers: BTreeMap<String, Value>,
    pub graphs: BTreeMap<String, Value>,
    pub facts: BTreeMap<String, Value>,
    pub keys: Vec<String>,
    pub survey: Value,
    pub invalid_grids: BTreeSet<String>,
    pub builder_digest: String,
}

struct Navigation {
    recipe: Spacing,
    builder: String,
    spacing_digest: String,
}

impl Navigation {
    fn new() -> Result<Self, Failure> {
        let recipe = Spacing::read()?;
        let mut lines = String::new();
        for (path, bytes) in BUILDER_FILES {
            lines.push_str(path);
            lines.push(':');
            lines.push_str(&sha256_bytes(bytes));
            lines.push('\n');
        }
        Ok(Self {
            recipe,
            builder: sha256_bytes(lines.as_bytes()),
            spacing_digest: sha256_bytes(SPACING),
        })
    }
}

struct Execution<'a> {
    base: &'a Path,
    staged: &'a StagedRoot,
    check_root: &'a StagedRoot,
    options: &'a BuildOptions<'a>,
    events: &'a UnitEvents<'a>,
    cache: Option<(UnitCache, InputDigests)>,
    navigation: Result<Navigation, Failure>,
}

#[derive(Default)]
struct Recipe {
    inputs: Value,
    deps: Vec<String>,
    outputs: Vec<String>,
    profile: &'static str,
    store_extras: bool,
}

fn nav_path(id: &str, suffix: &str) -> String {
    format!("navigation/{id}/{id}.{suffix}")
}

fn bsp_path(id: &str) -> String {
    format!("root/{MAP_TESTER}/{id}.bsp")
}

fn graph_path(id: &str) -> String {
    format!("root/{NAVIGATION_LANE}/{id}.navgraph")
}

fn root_paths(names: Vec<String>) -> Vec<String> {
    names
        .into_iter()
        .map(|path| format!("root/{path}"))
        .collect()
}

impl Execution<'_> {
    fn run(&self, job: &Job<'_>) -> Result<Outcome, Failure> {
        if job.kind.ends_with("_end") {
            return self.pass_end();
        }
        let start = Instant::now();
        if self.options.expired() {
            return Err(Failure::one("cancelled"));
        }
        let recipe = self.recipe(job)?;
        let cache = self.cache.as_ref().map(|(cache, _)| cache);
        let key = if job.kind == "play" {
            None
        } else {
            cache.and_then(|cache| cache.key(job, recipe.profile, &recipe.inputs, &recipe.deps))
        };
        if let Some((seconds, facts)) = cache.zip(key.as_deref()).and_then(|(cache, key)| {
            cache.restore(key, job, self.base, &recipe.outputs, recipe.store_extras)
        }) {
            self.events.reused(&job.id);
            return Ok(Outcome {
                facts,
                reused: true,
                runs: 0,
                seconds,
            });
        }
        self.events.running(&job.id);
        let result = self.build(job, &recipe, key.is_some(), start);
        let seconds = elapsed(start);
        match result {
            Ok((facts, outputs, runs)) => {
                if let Some((cache, key)) = cache.zip(key.as_deref()) {
                    cache.commit(key, job, self.base, &outputs, seconds, &facts);
                }
                self.events.done(&job.id, Some(seconds));
                Ok(Outcome {
                    facts,
                    reused: false,
                    runs,
                    seconds,
                })
            }
            Err(mut error) => {
                if ["trace", "check", "prune"].contains(&job.kind) {
                    for reason in &mut error.reasons {
                        *reason = format!("{}:{reason}", job.kind);
                    }
                }
                self.events.failed(&job.id, Some(seconds));
                Err(error)
            }
        }
    }

    fn recipe(&self, job: &Job<'_>) -> Result<Recipe, Failure> {
        let id = job.map.unwrap_or_default();
        let ids = &self.staged.map_ids;
        let mut recipe = Recipe::default();
        let map_digest = self
            .cache
            .as_ref()
            .and_then(|(_, input)| input.maps.get(id));
        match job.kind {
            "survey" => {
                recipe.profile = "play";
                recipe.inputs = json!({"map": map_digest});
                recipe.outputs = vec![format!("root/{}", stage::survey_keys_path(id))];
            }
            "survey_union" => {
                recipe.inputs = json!({"maps": ids});
                recipe.deps.clone_from(&job.deps);
                recipe.outputs =
                    root_paths(vec![stage::SHARED_KEYS.into(), stage::SURVEY_FILE.into()]);
            }
            "collision" | "play" => {
                let shared_path = self.staged.root.join(stage::SHARED_KEYS);
                let share = !self.shared()?.is_empty();
                recipe.profile = job.kind;
                recipe.inputs = json!({"map": map_digest, "shared_keys": sha256_file(&shared_path)?.1, "share": share});
                recipe.deps = vec!["survey_union".into()];
                recipe.store_extras = job.kind == "collision";
                recipe.outputs =
                    root_paths(stage::expected_outputs("bake", &[id.into()], job.kind));
            }
            "light_grid" => {
                let set = self.cache.as_ref().map(|(_, input)| &input.set);
                recipe.inputs = json!({"maps": ids, "set": set});
                recipe.outputs = root_paths(stage::expected_outputs("light_grid", ids, ""));
            }
            "visibility" => {
                recipe.inputs = json!({"bsp": sha256_file(&self.base.join(bsp_path(id)))?.1});
                recipe.outputs = vec![format!("root/{}/{id}.mapvis", stage::BUNDLE_LANE)];
            }
            "trace" => {
                let nav = self
                    .navigation
                    .as_ref()
                    .map_err(|error| Failure::one(error.reasons.join(", ")))?;
                let bsp = sha256_file(&self.base.join(bsp_path(id)))?.1;
                let spacing = nav.recipe.pin(id, &bsp)?;
                recipe.inputs = json!({"bsp": bsp, "spacing": spacing, "spacing_table": nav.spacing_digest,
                    "builder": nav.builder, "max_drop": nav.recipe.max_drop, "allow_crouch": nav.recipe.allow_crouch});
                recipe.outputs = vec![nav_path(id, "raw.navgraph")];
            }
            "check" => {
                recipe.inputs = json!({"map": map_digest, "raw": self.hash(&nav_path(id, "raw.navgraph"))?,
                    "doors": self.options.doors});
                recipe.deps.clone_from(&job.deps);
                recipe.outputs = vec![nav_path(id, "engine.json")];
            }
            "prune" => {
                recipe.inputs = json!({"raw": self.hash(&nav_path(id, "raw.navgraph"))?,
                    "engine": self.hash(&nav_path(id, "engine.json"))?});
                recipe.deps.clone_from(&job.deps);
                recipe.outputs = vec![graph_path(id)];
            }
            _ => return Err(Failure::one("unknown_unit")),
        }
        Ok(recipe)
    }

    fn hash(&self, path: &str) -> Result<String, Failure> {
        Ok(sha256_file(&self.base.join(path))?.1)
    }

    fn shared(&self) -> Result<Vec<String>, Failure> {
        let keys: Value =
            serde_json::from_reader(File::open(self.staged.root.join(stage::SHARED_KEYS))?)?;
        Ok(string_map(&keys["keys"]))
    }

    fn pass_end(&self) -> Result<Outcome, Failure> {
        let reasons: Vec<_> = files_below(&self.staged.root, STORE_PREFIX)?
            .into_iter()
            .filter(|path| path.ends_with(".tmp.res"))
            .map(|path| format!("store_temporary_left:{path}"))
            .collect();
        if reasons.is_empty() {
            Ok(Outcome {
                facts: Value::Null,
                reused: false,
                runs: 0,
                seconds: 0.0,
            })
        } else {
            Err(Failure { reasons, runs: 0 })
        }
    }

    fn build(
        &self,
        job: &Job<'_>,
        recipe: &Recipe,
        saving: bool,
        started: Instant,
    ) -> Result<(Value, Vec<String>, usize), Failure> {
        let id = job.map.unwrap_or_default();
        let options = self.options.run_options(job.kind);
        let mut outputs = recipe.outputs.clone();
        let mut runs = 1;
        let facts = match job.kind {
            "survey" => {
                let (facts, count) = self.survey(id, options)?;
                runs = count;
                facts
            }
            "survey_union" => {
                let union = stage::survey_union(self.staged, &self.staged.map_ids)?;
                runs = 0;
                json!({"keys": union.keys, "document": union.document})
            }
            "collision" | "play" => self.bake(job, recipe, saving, &mut outputs)?,
            "light_grid" => {
                let grid = stage::run_light_grid(self.staged, &self.staged.map_ids, options)?;
                Failure::run(&grid)?;
                let invalid: Vec<_> = grid
                    .tool_lines
                    .iter()
                    .filter_map(|line| {
                        let mut words = line.text.split_whitespace();
                        (words.next()? == "LIGHT_GRID_SIDECAR").then_some(())?;
                        let id = words.next()?;
                        (words.next()? == "valid=false").then_some(id)
                    })
                    .collect();
                json!({"wall_seconds": grid.wall_seconds, "invalid_grids": invalid})
            }
            "visibility" => {
                let bsp = fs::read(self.base.join(bsp_path(id)))?;
                let data = vis_sidecar::sidecar_bytes(&bsp)
                    .map_err(|error| Failure::one(error.reason()))?;
                self.write_native(&outputs[0], &data, started, job.kind)?;
                json!({"size": data.len()})
            }
            "trace" => {
                let bsp = fs::read(self.base.join(bsp_path(id)))?;
                if recipe.inputs["bsp"].as_str() != Some(sha256_bytes(&bsp).as_str()) {
                    return Err(Failure::one("bsp_changed"));
                }
                let spacing = recipe.inputs["spacing"]
                    .as_f64()
                    .ok_or_else(|| Failure::one("spacing_invalid"))?;
                let graph = generate::build_cancellable(&bsp, id, spacing, &|| {
                    self.stopped(started, "trace")
                })
                .map_err(|error| {
                    if matches!(error, generate::Error::Cancelled) {
                        self.interrupted()
                    } else {
                        Failure::one(error.to_string())
                    }
                })?;
                self.write_graph(&outputs[0], &graph, started, job.kind)?;
                json!({})
            }
            "check" => {
                let checked = stage::run_nav_check(
                    self.check_root,
                    id,
                    NavCheckOptions {
                        raw_graph: &self.base.join(nav_path(id, "raw.navgraph")),
                        out_path: &self.base.join(&outputs[0]),
                        doors: self.options.doors,
                    },
                    options,
                )?;
                Failure::run(&checked)?;
                json!({"wall_seconds": checked.wall_seconds})
            }
            "prune" => {
                let graph = self.prune(id, started)?;
                self.write_graph(&outputs[0], &graph, started, job.kind)?;
                Value::Object(graph.header)
            }
            _ => return Err(Failure::one("unknown_unit")),
        };
        Ok((facts, outputs, runs))
    }

    fn survey(&self, id: &str, options: stage::RunOptions<'_>) -> Result<(Value, usize), Failure> {
        let first = stage::run_map_survey(self.staged, id, options)?;
        let retry =
            first.move_failed() && !first.run.ok && !first.run.cancelled && !self.options.expired();
        let old = retry.then(|| first.run.failures.clone());
        let surveyed = if retry {
            stage::run_map_survey(self.staged, id, options)?
        } else {
            first
        };
        let runs = 1 + usize::from(retry);
        Failure::run(&surveyed.run).map_err(|mut error| {
            error.runs = runs;
            error
        })?;
        Ok((
            json!({"wall_seconds": surveyed.run.wall_seconds, "retried": old}),
            runs,
        ))
    }

    fn bake(
        &self,
        job: &Job<'_>,
        recipe: &Recipe,
        saving: bool,
        outputs: &mut Vec<String>,
    ) -> Result<Value, Failure> {
        let storing = saving && recipe.store_extras;
        let before: BTreeSet<_> = if storing {
            files_below(&self.staged.root, STORE_PREFIX)?
                .into_iter()
                .collect()
        } else {
            BTreeSet::new()
        };
        let share = recipe.inputs["share"].as_bool().unwrap_or(false);
        let baked = stage::run_bake(
            self.staged,
            &[job.map.unwrap_or_default().into()],
            job.kind,
            BakeOptions {
                share,
                isolated: true,
                texture_floors: None,
            },
            self.options.run_options(job.kind),
        )?;
        Failure::run(&baked)?;
        if storing {
            let files = files_below(&self.staged.root, STORE_PREFIX)?;
            outputs.extend(
                files
                    .into_iter()
                    .filter(|path| {
                        !before.contains(path)
                            && path.strip_suffix(".res").is_some()
                            && !path.ends_with(".tmp.res")
                            && texture_resource_end(&self.staged.root.join(path)).is_some()
                    })
                    .map(|path| format!("root/{path}")),
            );
        }
        Ok(json!({"wall_seconds": baked.wall_seconds, "headers": baked.headers}))
    }

    fn stopped(&self, start: Instant, kind: &str) -> bool {
        self.options.expired() || start.elapsed() > self.options.run_options(kind).timeout
    }

    fn interrupted(&self) -> Failure {
        Failure::one(if self.options.expired() {
            "cancelled"
        } else {
            "timed_out"
        })
    }

    fn prune(&self, id: &str, started: Instant) -> Result<Graph, Failure> {
        let raw = fs::read(self.base.join(nav_path(id, "raw.navgraph")))?;
        let raw = Graph::decode(&raw).map_err(|error| Failure::one(error.to_string()))?;
        let verdict =
            serde_json::from_reader(File::open(self.base.join(nav_path(id, "engine.json")))?)?;
        let graph = prune::prune_cancellable(raw, &verdict, &|| self.stopped(started, "prune"))
            .map_err(|error| {
                if matches!(error, prune::Error::Cancelled) {
                    self.interrupted()
                } else {
                    Failure::one(error.reason())
                }
            })?;
        let count = graph.header.get("waypoint_count").and_then(Value::as_u64);
        let largest = graph
            .header
            .get("largest_component")
            .and_then(Value::as_u64);
        let (Some(count), Some(largest)) = (count, largest) else {
            return Err(Failure::one("header_incomplete"));
        };
        if count < 64 || largest < 32 {
            return Err(Failure::one("withheld_too_small"));
        }
        Ok(graph)
    }

    fn write_graph(
        &self,
        relative: &str,
        graph: &Graph,
        started: Instant,
        kind: &str,
    ) -> Result<(), Failure> {
        if self.stopped(started, kind) {
            return Err(self.interrupted());
        }
        let bytes = graph
            .encode()
            .map_err(|error| Failure::one(error.to_string()))?;
        self.write_native(relative, &bytes, started, kind)
    }

    fn write_native(
        &self,
        relative: &str,
        data: &[u8],
        started: Instant,
        kind: &str,
    ) -> Result<(), Failure> {
        if self.stopped(started, kind) {
            return Err(self.interrupted());
        }
        stage::write_tree(self.base, relative, data)?;
        Ok(())
    }
}

fn texture_resource_end(path: &Path) -> Option<u64> {
    let mut file = File::open(path).ok()?;
    let len = file.metadata().ok()?.len();
    let mut header = [0; 16];
    file.read_exact(&mut header).ok()?;
    let [
        b'R',
        b'S',
        b'C',
        b'C',
        _,
        _,
        _,
        _,
        b0,
        b1,
        b2,
        b3,
        t0,
        t1,
        t2,
        t3,
    ] = header
    else {
        return None;
    };
    let block = u64::from(u32::from_le_bytes([b0, b1, b2, b3]));
    let total = u64::from(u32::from_le_bytes([t0, t1, t2, t3]));
    let count = total.checked_div(block)? + 1;
    let mut end = 16 + count * 4 + 4;
    if end > len {
        return None;
    }
    let mut field = [0; 4];
    for _ in 0..count {
        file.read_exact(&mut field).ok()?;
        end += u64::from(u32::from_le_bytes(field));
        if end > len {
            return None;
        }
    }
    file.seek(SeekFrom::Start(end - 4)).ok()?;
    file.read_exact(&mut field).ok()?;
    (field == *b"RSCC").then_some(end)
}

fn unit_cache(
    options: &BuildOptions<'_>,
    staged: &StagedRoot,
    maps: &[MapInput],
    tool: &MapsToolchain,
    movement: &str,
) -> Result<Option<(UnitCache, InputDigests)>, Failure> {
    let Some(dir) = options.unit_cache_dir else {
        return Ok(None);
    };
    let mut trees = files_below(&staged.root, staging::REFERENCE_MAPS)?;
    trees.extend(files_below(&staged.root, staging::PAK_LANE)?);
    let inputs = staging::map_input_digests(
        &staged.manifest,
        &staged.map_ids,
        maps,
        &trees,
        |relative| {
            let file = staged.root.join(relative);
            if file.is_file() {
                Ok(Some(sha256_file(&file)?.1))
            } else {
                Ok(None)
            }
        },
    )
    .map_err(|error| Failure::one(error.to_string()))?;
    let code = sha256_file(&std::env::current_exe()?)?.1;
    let node = options.unit_node.cloned().map_or_else(
        || default_unit_node(&staged.map_ids, &tool.kit_identity, &tool.template_sha256),
        Ok,
    )?;
    let identity = json!({"kit_identity": tool.kit_identity, "template_sha256": tool.template_sha256,
        "movement_cfg_sha256": movement, "code": code, "implementation": "rust",
        "implementation_digest": options.unit_code_digest});
    Ok(Some((UnitCache::new(dir, node, identity), inputs)))
}

fn save_facts(result: &mut Produced, job: &Job<'_>, outcome: &Outcome) {
    if let Some(id) = job.map {
        let facts = result
            .facts
            .entry(id.to_owned())
            .or_insert_with(|| json!({}));
        facts["seconds"][job.kind] = json!(
            outcome.facts["wall_seconds"]
                .as_f64()
                .unwrap_or(outcome.seconds)
        );
        if let Some(headers) = outcome.facts["headers"].as_object() {
            for (key, header) in headers {
                result.headers.insert(key.clone(), header.clone());
                facts["headers"][key] = header.clone();
            }
        }
        if job.kind == "prune" {
            result.graphs.insert(id.into(), outcome.facts.clone());
            facts["navgraph"] = outcome.facts.clone();
        }
    } else if job.kind == "survey_union" {
        result.keys = string_map(&outcome.facts["keys"]);
        result.survey = outcome.facts["document"].clone();
    } else if job.kind == "light_grid" {
        result
            .invalid_grids
            .extend(string_map(&outcome.facts["invalid_grids"]));
    }
}

pub(super) fn run(
    run: &mut Run<'_>,
    staged: &StagedRoot,
    check_root: &StagedRoot,
    maps: &[MapInput],
    tool: &MapsToolchain,
    movement: &str,
) -> Result<Produced, Box<MapSetError>> {
    let start = Instant::now();
    let cache = match unit_cache(run.options, staged, maps, tool, movement) {
        Ok(cache) => {
            if let Some(stage) = run.steps.last_mut() {
                stage.detail["unit_cache"] = json!(if cache.is_some() { "on" } else { "off" });
            }
            cache
        }
        Err(error) => {
            if let Some(stage) = run.steps.last_mut() {
                stage.detail["unit_cache"] = json!(format!("off:{}", error.reasons.join(", ")));
            }
            None
        }
    };
    let exec = Execution {
        base: run.work,
        staged,
        check_root,
        options: run.options,
        events: &run.events,
        cache,
        navigation: Navigation::new(),
    };
    let ids = &staged.map_ids;
    let jobs = scheduler::jobs(ids);
    let mut spans = BTreeMap::new();
    let mut counters = BTreeMap::new();
    let rows = scheduler::run(
        &jobs,
        run.options.widths,
        &run.events.weights,
        || run.options.expired(),
        |job| exec.run(job),
        |job, result| {
            let now = elapsed(start);
            let span = spans.entry(job.step()).or_insert((now, now));
            span.1 = now;
            let phase = match job.kind {
                "survey" | "check" | "collision_end" | "play_end" => return,
                "trace" => "navigation_trace",
                "prune" => "navigation",
                _ => job.step(),
            };
            let total = if job.map.is_some() { ids.len() } else { 1 };
            let counter = counters.entry(phase).or_insert_with(|| {
                run.tell(phase, 0, total, "");
                0
            });
            if result.is_some() {
                *counter += 1;
                run.tell(phase, *counter, total, job.map.unwrap_or_default());
            }
        },
    );
    let digest = exec
        .navigation
        .as_ref()
        .map_or_else(|_| String::new(), |nav| nav.builder.clone());
    collect_steps(run, &jobs, rows, &spans, digest)
}

fn collect_steps(
    run: &mut Run<'_>,
    jobs: &[Job<'_>],
    rows: Vec<scheduler::ResultRow>,
    spans: &BTreeMap<&str, (f64, f64)>,
    builder_digest: String,
) -> Result<Produced, Box<MapSetError>> {
    let mut produced = Produced {
        builder_digest,
        ..Produced::default()
    };
    let mut notes: BTreeMap<_, _> = scheduler::STEPS
        .into_iter()
        .map(|name| {
            let seconds = spans.get(name).map_or(0.0, |(open, close)| {
                (1000.0 * (close - open)).round() / 1000.0
            });
            (
                name,
                StepRecord {
                    name,
                    seconds,
                    detail: json!({"reused": 0}),
                    ..StepRecord::default()
                },
            )
        })
        .collect();
    let stopped = run.options.expired();
    let mut all_reused = BTreeMap::<_, usize>::new();
    for (job, row) in jobs.iter().zip(rows) {
        let Some(note) = notes.get_mut(job.step()) else {
            continue;
        };
        match row {
            Some(Ok(outcome)) => {
                note.runs += outcome.runs;
                if outcome.reused {
                    *all_reused.entry(job.step()).or_default() += 1;
                }
                save_facts(&mut produced, job, &outcome);
            }
            Some(Err(error)) => {
                note.runs += error.runs;
                note.failures
                    .extend(error.reasons.into_iter().map(|reason| {
                        job.map
                            .map_or_else(|| reason.clone(), |id| format!("{id}:{reason}"))
                    }));
            }
            None if stopped && !note.failures.iter().any(|reason| super::cancelled(reason)) => {
                note.failures.push(
                    job.map
                        .map_or_else(|| "cancelled".into(), |id| format!("{id}:cancelled")),
                );
            }
            None => {}
        }
    }
    for name in scheduler::STEPS {
        let Some(mut note) = notes.remove(name) else {
            continue;
        };
        note.detail["reused"] = json!(all_reused.get(name).copied().unwrap_or_default());
        let failed = !note.failures.is_empty();
        run.steps.push(note);
        if failed {
            return Err(run.failed());
        }
    }
    Ok(produced)
}
