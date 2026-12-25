use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::Value;

use super::{BUNDLE_LANE, OutputFile, StageError};

const TOOL_TAGS: [&str; 17] = [
    "MAP_BUNDLE_BAKEALL",
    "MAP_BUNDLE_BAKEALL_TOTAL",
    "MAP_BUNDLE_SHARING",
    "MAP_BUNDLE_SURVEYALL",
    "MAP_BUNDLE_SURVEYALL_MAP",
    "BAKEALL_FAILURE",
    "LIGHT_GRID_SIDECAR",
    "LIGHT_GRID_SIDECAR_TOTAL",
    "MAP_COMPARE",
    "SG_MAP_WORKER_PROBE",
    "MAP_PACK_FAILURE",
    "MAP_PACK_TOTAL",
    "MAP_LOAD",
    "MAP_LOAD_MOUNT",
    "MAP_LOAD_RECORD",
    "MAP_LOAD_TOTAL",
    "NAVGRAPH_ENGINE_CHECK",
];
const TOTAL_TAGS: [&str; 4] = [
    "MAP_BUNDLE_BAKEALL_TOTAL",
    "LIGHT_GRID_SIDECAR_TOTAL",
    "MAP_PACK_TOTAL",
    "MAP_LOAD_TOTAL",
];
const RECORD_STEPS: [&str; 3] = ["read", "probe", "compatible"];
const MAX_BUNDLE_HEADER: u32 = 16 << 20;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ToolLine {
    pub tag: String,
    pub text: String,
    pub fields: BTreeMap<String, String>,
}

impl ToolLine {
    #[must_use]
    pub fn field(&self, name: &str) -> Option<&str> {
        self.fields.get(name).map(String::as_str)
    }

    #[must_use]
    pub fn integer(&self, name: &str) -> Option<i64> {
        let value = self.field(name)?;
        let digits = value.strip_prefix('-').unwrap_or(value);
        if digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        value.parse().ok()
    }
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct BakeRun {
    pub entry: String,
    pub ok: bool,
    pub failure: String,
    pub failures: Vec<String>,
    pub exit_code: Option<u32>,
    pub timed_out: bool,
    pub wall_seconds: f64,
    pub log_path: PathBuf,
    pub stdout_path: PathBuf,
    pub stderr_path: PathBuf,
    pub tool_lines: Vec<ToolLine>,
    pub outputs: BTreeMap<String, OutputFile>,
    pub headers: BTreeMap<String, Value>,
    pub fallback_lines: usize,
    pub textures: BTreeMap<String, i64>,
    pub arguments: Vec<String>,
    pub cancelled: bool,
}

impl BakeRun {
    pub(super) fn fail(&mut self, reason: impl Into<String>) {
        let reason = reason.into();
        if self.failure.is_empty() {
            self.failure.clone_from(&reason);
        }
        self.ok = false;
        self.failures.push(reason);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NavState {
    Ok,
    Missing,
    Unreadable,
    NotObject,
}

impl NavState {
    fn name(self) -> &'static str {
        match self {
            Self::Ok => "ok",
            Self::Missing => "missing",
            Self::Unreadable => "unreadable",
            Self::NotObject => "not_object",
        }
    }
}

pub struct NavOutput<'a> {
    pub path: &'a str,
    pub state: NavState,
}

pub struct Classification<'a> {
    pub entry: &'a str,
    pub exit_code: Option<u32>,
    pub timed_out: bool,
    pub log_text: &'a str,
    pub map_ids: &'a [String],
    pub profile: &'a str,
    pub outputs: &'a BTreeMap<String, OutputFile>,
    pub texture_floors: Option<&'a BTreeMap<String, usize>>,
    pub nav_output: Option<NavOutput<'a>>,
    pub expected: Option<&'a [String]>,
}

#[must_use]
pub fn parse_tool_lines(text: &str) -> Vec<ToolLine> {
    text.lines()
        .map(str::trim)
        .filter_map(|line| {
            let tag = line.split_once(' ').map_or(line, |(first, _)| first);
            TOOL_TAGS.contains(&tag).then(|| ToolLine {
                tag: tag.to_owned(),
                text: line.to_owned(),
                fields: fields(line),
            })
        })
        .collect()
}

fn fields(mut text: &str) -> BTreeMap<String, String> {
    let mut output = BTreeMap::new();
    while !text.is_empty() {
        text = text.trim_start_matches(|character| !word_character(character));
        let edge = text
            .find(|character| !word_character(character))
            .unwrap_or(text.len());
        let (key, tail) = text.split_at(edge);
        text = tail;
        if let Some(value) = tail.strip_prefix('=') {
            let end = value.find(char::is_whitespace).unwrap_or(value.len());
            if end != 0 {
                output.insert(key.to_owned(), value[..end].to_owned());
                text = &value[end..];
            }
        }
    }
    output
}

fn word_character(character: char) -> bool {
    character.is_alphanumeric() || character == '_'
}

#[must_use]
pub fn survey_keys_path(map_id: &str) -> String {
    format!("{BUNDLE_LANE}/survey/{map_id}.keys.json")
}

#[must_use]
pub fn expected_outputs(entry: &str, ids: &[String], profile: &str) -> Vec<String> {
    let mut paths = Vec::new();
    for map in ids {
        match entry {
            "survey" => paths.push(survey_keys_path(map)),
            "bake" => {
                paths.push(format!("{BUNDLE_LANE}/{map}.{profile}.mapbundle"));
                paths.push(format!("{BUNDLE_LANE}/{map}.{profile}.scene.res"));
            }
            "light_grid" => paths.push(format!("{BUNDLE_LANE}/{map}.lightgrid")),
            _ => {}
        }
    }
    paths
}

#[must_use]
pub fn classify(input: &Classification<'_>) -> Vec<String> {
    let lines = parse_tool_lines(input.log_text);
    let mut reasons = Vec::new();
    if input.timed_out {
        reasons.push("timeout".to_owned());
    }
    if input.log_text.contains("SCRIPT ERROR") {
        reasons.push("script_error".to_owned());
    }
    if input.log_text.contains("bundle_required_in_build_") {
        reasons.push("bundle_required_in_build".to_owned());
    }
    let nav_errors = if input.entry == "nav_check" {
        nav_errors(input.log_text)
    } else {
        Vec::new()
    };
    reasons.extend(
        nav_errors
            .iter()
            .map(|message| format!("nav_check_error:{message}")),
    );
    let totals: Vec<_> = lines
        .iter()
        .filter(|line| TOTAL_TAGS.contains(&line.tag.as_str()))
        .collect();
    let tool_failed = lines.iter().any(|line| {
        matches!(line.tag.as_str(), "BAKEALL_FAILURE" | "MAP_PACK_FAILURE")
            || (line.tag == "LIGHT_GRID_SIDECAR" && line.text.contains("failed"))
    }) || totals
        .iter()
        .any(|line| line.integer("failures").unwrap_or(0) > 0);
    if tool_failed {
        reasons.push("tool_failures".to_owned());
    }
    if matches!(input.entry, "bake" | "light_grid" | "pack" | "load")
        && totals.is_empty()
        && !input.timed_out
    {
        reasons.push("tool_total_missing".to_owned());
    }
    if let Some(exit) = input
        .exit_code
        .filter(|&code| code != 0 && !input.timed_out)
    {
        reasons.push(format!("exit_code_{exit}"));
    }
    if input.entry == "nav_check" {
        classify_nav(input, &lines, nav_errors.is_empty(), &mut reasons);
    }
    if let Some(total) = totals.last()
        && !input.map_ids.is_empty()
        && matches!(input.entry, "bake" | "light_grid")
    {
        let counted = total.integer(if input.entry == "light_grid" {
            "written"
        } else {
            "maps"
        });
        if counted.and_then(|count| usize::try_from(count).ok()) != Some(input.map_ids.len()) {
            let found = counted.map_or_else(|| "?".to_owned(), |count| count.to_string());
            reasons.push(format!("tool_map_count:{found}/{}", input.map_ids.len()));
        }
    }
    let inferred;
    let expected = if let Some(expected) = input.expected {
        expected
    } else {
        inferred = expected_outputs(input.entry, input.map_ids, input.profile);
        &inferred
    };
    reasons.extend(
        expected
            .iter()
            .filter(|name| !input.outputs.contains_key(*name))
            .map(|name| format!("output_missing:{name}")),
    );
    if input.entry == "bake"
        && input.profile == "play"
        && let Some(floors) = input.texture_floors
    {
        let textures = bake_textures(&lines);
        for (map, floor) in floors {
            if let Some(&found) = textures.get(map)
                && i64::try_from(*floor).map_or(true, |floor| found < floor)
            {
                reasons.push(format!("textures_missing:{map}:{found}/{floor}"));
            }
        }
    }
    reasons
}

fn nav_errors(text: &str) -> Vec<&str> {
    text.lines()
        .filter_map(|line| line.trim().strip_prefix("ERROR:").map(str::trim_start))
        .filter_map(|line| line.strip_prefix("NAVGRAPH_ENGINE_CHECK"))
        .filter(|tail| tail.starts_with(char::is_whitespace))
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .collect()
}

fn classify_nav(
    input: &Classification<'_>,
    lines: &[ToolLine],
    errors_absent: bool,
    reasons: &mut Vec<String>,
) {
    let asked = input.map_ids.first().map_or("", String::as_str);
    let named = lines
        .iter()
        .filter(|line| line.tag == "NAVGRAPH_ENGINE_CHECK")
        .find_map(|line| line.field("map"));
    if let Some(named) = named {
        if named != asked {
            reasons.push(format!("nav_check_map_mismatch:{named}/{asked}"));
        }
    } else if errors_absent {
        reasons.push("nav_check_line_missing".to_owned());
    }
    if let Some(nav) = &input.nav_output
        && nav.state != NavState::Ok
    {
        reasons.push(format!("output_{}:{}", nav.state.name(), nav.path));
    }
}

#[must_use]
pub fn bake_textures(lines: &[ToolLine]) -> BTreeMap<String, i64> {
    lines
        .iter()
        .filter(|line| line.tag == "MAP_BUNDLE_BAKEALL")
        .filter_map(|line| {
            Some((
                line.text.split_whitespace().nth(1)?.to_owned(),
                line.integer("textures")?,
            ))
        })
        .collect()
}

#[must_use]
pub fn load_rows(run: &BakeRun) -> Vec<BTreeMap<String, String>> {
    run.tool_lines
        .iter()
        .filter(|line| line.tag == "MAP_LOAD")
        .map(|line| line.fields.clone())
        .collect()
}

#[must_use]
pub fn record_lines(run: &BakeRun) -> Vec<BTreeMap<String, String>> {
    run.tool_lines
        .iter()
        .filter(|line| line.tag == "MAP_LOAD_RECORD")
        .map(|line| {
            let (head, detail) = line.text.split_once(" detail=").unwrap_or((&line.text, ""));
            let mut row = fields(head);
            row.insert("detail".to_owned(), detail.to_owned());
            row.insert("text".to_owned(), line.text.clone());
            row
        })
        .collect()
}

#[must_use]
pub fn record_failure(run: &BakeRun) -> String {
    let rows = record_lines(run);
    for step in RECORD_STEPS {
        let Some(row) = rows
            .iter()
            .find(|row| row.get("step").is_some_and(|name| name == step))
        else {
            return format!("record:line_missing:{step}");
        };
        if row.get("ok").is_none_or(|ok| ok != "true") {
            let reason = row.get("reason").map_or("no_reason", String::as_str);
            return format!("record:{reason}");
        }
    }
    String::new()
}

pub fn read_bundle_header(path: &Path) -> Result<Value, StageError> {
    let mut stream = File::open(path).map_err(|error| StageError::io(path, error))?;
    let truncated = || StageError::new("bundle_truncated", path.display().to_string());
    let mut prefix = [0; 12];
    stream.read_exact(&mut prefix).map_err(|_| truncated())?;
    let length = u32::from_le_bytes([prefix[8], prefix[9], prefix[10], prefix[11]]);
    if length > MAX_BUNDLE_HEADER {
        return Err(StageError::new(
            "bundle_header_too_large",
            path.display().to_string(),
        ));
    }
    let mut bytes = vec![0; length as usize];
    stream.read_exact(&mut bytes).map_err(|_| truncated())?;
    serde_json::from_slice(&bytes)
        .map_err(|error| StageError::new("bundle_header_unreadable", error.to_string()))
}
