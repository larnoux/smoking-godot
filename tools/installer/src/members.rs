mod recipe;
mod wav;

use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use serde::Serialize;
use thiserror::Error;

use crate::source::{Occurrence, SourceError, SourceSnapshot, lanes};

pub use recipe::{Recipe, Selection};
pub use wav::wav_findings;

const PROFILE: &str = "sg11";
const CLIENT: &[&str] = &["client"];
const CLIENT_SERVER: &[&str] = &["client", "server"];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Module {
    ActorFacts,
    Audio,
    Images,
}

#[derive(Debug, Error)]
pub enum Error {
    #[error("the run was cancelled")]
    Cancelled,
    #[error("recipe {recipe}.json: {why}")]
    RecipeInvalid { recipe: &'static str, why: String },
    #[error("recipe {recipe} selects from '{archive}', which the source profile does not list")]
    ArchiveUnknown {
        module_id: &'static str,
        recipe: &'static str,
        archive: String,
    },
    #[error("{module_id}: required members are missing from the source: {missing}", missing = .selections.join("; "))]
    RequiredMembersMissing {
        module_id: &'static str,
        selections: Vec<String>,
    },
    #[error("{asset_id}: extracted {size} bytes, the archive's directory says {expected}")]
    MemberSizeMismatch {
        module_id: &'static str,
        asset_id: String,
        size: u64,
        expected: u64,
    },
    #[error("module {module_id} has no kind for {member:?}")]
    UnknownKind {
        module_id: &'static str,
        member: String,
    },
    #[error("output root must be empty: {}", .0.display())]
    OutputRootNotEmpty(PathBuf),
    #[error("output root {}: {error}", .path.display())]
    OutputRoot {
        path: PathBuf,
        #[source]
        error: io::Error,
    },
    #[error("size of copied members exceeds the supported range")]
    Size,
    #[error(transparent)]
    Source(#[from] SourceError),
    #[error(transparent)]
    Lane(#[from] lanes::LaneError),
}

impl Error {
    #[must_use]
    pub fn reason(&self) -> &'static str {
        match self {
            Self::Cancelled => "cancelled",
            Self::RecipeInvalid { .. } => "recipe_invalid",
            Self::ArchiveUnknown { .. } => "recipe_archive_unknown",
            Self::RequiredMembersMissing { .. } => "required_members_missing",
            Self::MemberSizeMismatch { .. } => "member_size_mismatch",
            Self::UnknownKind { .. } => "member_kind_unknown",
            Self::OutputRootNotEmpty(_) => "destination_exists",
            Self::OutputRoot { .. } => "destination_unwritable",
            Self::Size => "member_size_overflow",
            Self::Source(error) => error.reason,
            Self::Lane(error) => error.reason,
        }
    }

    #[must_use]
    pub fn exit_code(&self) -> u8 {
        match self {
            Self::Cancelled => 7,
            Self::RequiredMembersMissing { .. } => 3,
            Self::MemberSizeMismatch { .. }
            | Self::OutputRootNotEmpty(_)
            | Self::OutputRoot { .. } => 4,
            Self::Source(error) => error.exit_code,
            _ => 8,
        }
    }
}

#[derive(Serialize)]
pub struct Description {
    pub module_id: &'static str,
    pub module_version: u32,
    pub output_schema: &'static str,
    pub implementation_files: [&'static str; 3],
    pub recipe_ids: [&'static str; 1],
    pub uses_godot_worker: bool,
    pub depends_on: [&'static str; 0],
}

#[derive(Serialize)]
pub struct NodeSpec {
    pub node_id: &'static str,
    pub options: NodeOptions,
    pub depends_on: [&'static str; 0],
    pub capabilities: &'static [&'static str],
}

#[derive(Serialize)]
pub struct NodeOptions {
    pub profile_id: &'static str,
    pub recipe_id: &'static str,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct OutputFile {
    pub path: String,
    pub kind: &'static str,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct AssetEntry {
    pub asset_id: String,
    pub kind: &'static str,
    pub capabilities: &'static [&'static str],
    pub outputs: [String; 1],
    pub depends_on: [&'static str; 0],
}

#[derive(Debug, Serialize)]
pub struct BuildResult {
    pub outputs: Vec<OutputFile>,
    pub assets: Vec<AssetEntry>,
    pub metrics: CopyMetrics,
}

#[derive(Debug)]
pub struct Extracted {
    pub result: BuildResult,
    pub reads: Vec<String>,
    pub hashes: BTreeMap<String, String>,
}

#[derive(Debug, Serialize)]
pub struct CopyMetrics {
    pub files: usize,
    pub bytes: u64,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Finding {
    pub code: &'static str,
    pub message: String,
}

#[derive(Debug, Serialize)]
pub struct ValidationResult {
    pub passed: bool,
    pub findings: Vec<Finding>,
}

#[derive(Debug)]
pub struct PlannedMember<'a> {
    pub occurrence: &'a Occurrence,
    pub output: OutputFile,
    pub asset: AssetEntry,
}

#[derive(Debug)]
pub struct CopyPlan<'a> {
    module: Module,
    members: Vec<PlannedMember<'a>>,
}

impl Module {
    #[must_use]
    pub fn id(self) -> &'static str {
        match self {
            Self::ActorFacts => "actor_facts",
            Self::Audio => "audio",
            Self::Images => "images",
        }
    }

    #[must_use]
    pub fn recipe_id(self) -> &'static str {
        match self {
            Self::ActorFacts => "actor_fact_members",
            Self::Audio => "audio_members",
            Self::Images => "image_members",
        }
    }

    #[must_use]
    pub fn describe(self) -> Description {
        let (output_schema, own_file) = match self {
            Self::ActorFacts => (
                "sg.content.actor_fact_members/1",
                "content_importer/modules/actor_facts/__init__.py",
            ),
            Self::Audio => (
                "sg.content.audio_members/1",
                "content_importer/modules/audio/__init__.py",
            ),
            Self::Images => (
                "sg.content.image_members/1",
                "content_importer/modules/images/__init__.py",
            ),
        };
        Description {
            module_id: self.id(),
            module_version: 1,
            output_schema,
            implementation_files: [
                own_file,
                "content_importer/modules/members.py",
                "content_importer/modules/lanes.py",
            ],
            recipe_ids: [self.recipe_id()],
            uses_godot_worker: false,
            depends_on: [],
        }
    }

    pub fn recipe(self) -> Result<Recipe, Error> {
        let bytes: &[u8] = match self {
            Self::ActorFacts => {
                include_bytes!("../../content_importer/recipes/actor_fact_members.json")
            }
            Self::Audio => include_bytes!("../../content_importer/recipes/audio_members.json"),
            Self::Images => include_bytes!("../../content_importer/recipes/image_members.json"),
        };
        self.parse_recipe(bytes)
    }

    pub fn parse_recipe(self, bytes: &[u8]) -> Result<Recipe, Error> {
        recipe::parse(self, bytes)
    }

    pub fn plan(self, profile_id: &str, archives: &[&str]) -> Result<Option<NodeSpec>, Error> {
        if profile_id != PROFILE {
            return Ok(None);
        }
        self.recipe()?.plan(profile_id, archives)
    }

    pub fn select(self, source: &SourceSnapshot) -> Result<CopyPlan<'_>, Error> {
        let archives: Vec<_> = source
            .profile
            .archives()
            .iter()
            .map(|archive| archive.path.as_str())
            .collect();
        self.recipe()?.select(&archives, source.members(None)?)
    }

    fn capabilities(self) -> &'static [&'static str] {
        if self == Self::ActorFacts {
            CLIENT_SERVER
        } else {
            CLIENT
        }
    }

    fn by_name(self, name: &str) -> Option<&'static str> {
        (self == Self::ActorFacts && name == "animation.cfg").then_some("animation_cfg")
    }

    fn by_extension(self, extension: &str) -> Option<&'static str> {
        match (self, extension) {
            (Self::ActorFacts, "hit") => Some("hit_volumes"),
            (Self::ActorFacts, "cfg") | (Self::Images, "txt" | "cfg") => Some("text"),
            (Self::Audio, "wav") => Some("sound_wav"),
            (Self::Images, "tga" | "jpg" | "jpeg" | "png" | "pcx" | "bmp") => Some("image"),
            (Self::Images, "shader") => Some("shader_script"),
            (Self::Images, "skin") => Some("skin"),
            (Self::Images, "dat") => Some("font_table"),
            _ => None,
        }
    }

    fn kind(self, member: &str) -> Result<&'static str, Error> {
        let name = filename(member);
        self.by_name(name)
            .or_else(|| extension(name).and_then(|value| self.by_extension(value)))
            .ok_or_else(|| Error::UnknownKind {
                module_id: self.id(),
                member: member.to_owned(),
            })
    }
}

impl<'a> CopyPlan<'a> {
    #[must_use]
    pub fn members(&self) -> &[PlannedMember<'a>] {
        &self.members
    }

    pub fn copy(
        &self,
        mut extract: impl FnMut(&PlannedMember<'_>) -> Result<u64, Error>,
        mut cancelled: impl FnMut() -> bool,
        mut progress: impl FnMut(usize, usize),
    ) -> Result<BuildResult, Error> {
        let mut outputs = Vec::with_capacity(self.members.len());
        let mut assets = Vec::with_capacity(self.members.len());
        let mut copied = 0u64;
        for member in &self.members {
            if cancelled() {
                return Err(Error::Cancelled);
            }
            let size = extract(member)?;
            if size != member.occurrence.size {
                return Err(Error::MemberSizeMismatch {
                    module_id: self.module.id(),
                    asset_id: member.asset.asset_id.clone(),
                    size,
                    expected: member.occurrence.size,
                });
            }
            copied = copied.checked_add(size).ok_or(Error::Size)?;
            outputs.push(member.output.clone());
            assets.push(member.asset.clone());
            if outputs.len().is_multiple_of(25) || outputs.len() == self.members.len() {
                progress(outputs.len(), self.members.len());
            }
        }
        if cancelled() {
            return Err(Error::Cancelled);
        }
        Ok(BuildResult {
            metrics: CopyMetrics {
                files: outputs.len(),
                bytes: copied,
            },
            outputs,
            assets,
        })
    }

    pub fn extract_into(
        &self,
        source: &SourceSnapshot,
        root: &Path,
        cancelled: impl FnMut() -> bool,
        progress: impl FnMut(usize, usize),
    ) -> Result<Extracted, Error> {
        let output_error = |error| Error::OutputRoot {
            path: root.to_owned(),
            error,
        };
        match fs::read_dir(root) {
            Ok(mut entries) => {
                if entries.next().transpose().map_err(output_error)?.is_some() {
                    return Err(Error::OutputRootNotEmpty(root.to_owned()));
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(output_error(error)),
        }
        let mut hashes = BTreeMap::new();
        let mut reads = Vec::with_capacity(self.members.len());
        let result = self.copy(
            |member| {
                let (size, digest) =
                    source.extract(member.occurrence, &root.join(&member.output.path))?;
                hashes.insert(member.output.path.clone(), digest);
                reads.push(member.occurrence.asset_id());
                Ok(size)
            },
            cancelled,
            progress,
        )?;
        reads.sort_unstable();
        reads.dedup();
        Ok(Extracted {
            result,
            reads,
            hashes,
        })
    }

    #[must_use]
    pub fn validate(&self, outputs: &BTreeMap<String, PathBuf>) -> ValidationResult {
        let wanted: BTreeMap<_, _> = self
            .members
            .iter()
            .map(|member| (member.output.path.as_str(), member.occurrence))
            .collect();
        let mut findings = Vec::new();
        let recipe = self.module.recipe_id();
        for path in wanted.keys().filter(|path| !outputs.contains_key(**path)) {
            findings.push(Finding {
                code: "member_not_installed",
                message: format!("{path} is selected by recipe {recipe} but was not installed"),
            });
        }
        for path in outputs
            .keys()
            .filter(|path| !wanted.contains_key(path.as_str()))
        {
            findings.push(Finding {
                code: "output_not_selected",
                message: format!(
                    "{path} was installed but no selection of recipe {recipe} selects it"
                ),
            });
        }
        for (path, occurrence) in wanted {
            if let Some(file) = outputs.get(path) {
                findings.extend(self.check_file(path, file, occurrence));
            }
        }
        ValidationResult {
            passed: findings.is_empty(),
            findings,
        }
    }

    fn check_file(&self, path: &str, file: &Path, occurrence: &Occurrence) -> Vec<Finding> {
        match fs::metadata(file) {
            Err(error) => vec![Finding {
                code: "output_unreadable",
                message: format!("{path}: cannot stat: {error}"),
            }],
            Ok(metadata) if metadata.len() != occurrence.size => vec![Finding {
                code: "size_mismatch",
                message: format!(
                    "{path} is {} bytes, its archive member is {}",
                    metadata.len(),
                    occurrence.size
                ),
            }],
            Ok(_) if self.module == Module::Audio => wav::file_findings(file, &occurrence.member),
            Ok(_) => Vec::new(),
        }
    }
}

fn filename(member: &str) -> &str {
    member.rsplit_once('/').map_or(member, |(_, tail)| tail)
}

fn extension(name: &str) -> Option<&str> {
    name.rsplit_once('.').map(|(_, extension)| extension)
}
