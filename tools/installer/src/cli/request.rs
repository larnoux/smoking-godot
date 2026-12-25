use std::ffi::OsString;
use std::path::{Path, PathBuf};

use crate::records::selection::Slot;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InstallProfile {
    Client,
    Server,
}

impl InstallProfile {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Client => "client",
            Self::Server => "server",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SourceArgs {
    pub root: PathBuf,
    pub profile_id: Option<String>,
    pub profile_file: Option<PathBuf>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BuildArgs {
    pub source: SourceArgs,
    pub store: PathBuf,
    pub profile: InstallProfile,
    pub replace_profile: bool,
    pub report: Option<PathBuf>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum VerifyTarget {
    Generation(String),
    Selection(Slot),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ActivateTarget {
    Generation(String),
    Previous,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConvertArgs {
    pub source: PathBuf,
    pub staging: PathBuf,
    pub report: PathBuf,
    pub model_member: Option<String>,
    pub sound_member: Option<String>,
    pub ffmpeg: Option<PathBuf>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Probe {
    Echo(Vec<OsString>),
    Slow {
        seconds: f64,
    },
    Exit {
        code: i64,
    },
    Isolation {
        names: Vec<String>,
    },
    LeaseHold {
        file: PathBuf,
        seconds: f64,
        marker: String,
    },
    LeaseTryExclusive {
        file: PathBuf,
    },
    ReplaceWrite {
        file: PathBuf,
        count: i64,
        truncate: bool,
    },
    ReplaceRead {
        file: PathBuf,
        seconds: f64,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub enum Command {
    Identity {
        report: PathBuf,
    },
    Inspect {
        source: SourceArgs,
        report: Option<PathBuf>,
    },
    Plan(BuildArgs),
    Import {
        build: BuildArgs,
        no_prune: bool,
    },
    Verify {
        store: PathBuf,
        target: VerifyTarget,
        report: Option<PathBuf>,
    },
    Activate {
        store: PathBuf,
        target: ActivateTarget,
    },
    Prune {
        store: PathBuf,
        dry_run: bool,
        report: Option<PathBuf>,
    },
    ProofConvert(ConvertArgs),
    ProofE2e(ConvertArgs),
    Probe(Probe),
}

impl Command {
    #[must_use]
    pub const fn name(&self) -> &'static str {
        match self {
            Self::Identity { .. } => "identity",
            Self::Inspect { .. } => "inspect",
            Self::Plan(_) => "plan",
            Self::Import { .. } => "import",
            Self::Verify { .. } => "verify",
            Self::Activate { .. } => "activate",
            Self::Prune { .. } => "prune",
            Self::ProofConvert(_) => "proof-convert",
            Self::ProofE2e(_) => "proof-e2e",
            Self::Probe(Probe::Echo(_)) => "proof-echo",
            Self::Probe(Probe::Slow { .. }) => "proof-slow",
            Self::Probe(Probe::Exit { .. }) => "proof-exit",
            Self::Probe(Probe::Isolation { .. }) => "proof-isolation",
            Self::Probe(Probe::LeaseHold { .. } | Probe::LeaseTryExclusive { .. }) => "proof-lease",
            Self::Probe(Probe::ReplaceWrite { .. } | Probe::ReplaceRead { .. }) => "proof-replace",
        }
    }

    #[must_use]
    pub fn report_path(&self) -> Option<&Path> {
        match self {
            Self::Identity { report } => Some(report),
            Self::ProofConvert(args) | Self::ProofE2e(args) => Some(&args.report),
            Self::Inspect { report, .. }
            | Self::Verify { report, .. }
            | Self::Prune { report, .. } => report.as_deref(),
            Self::Plan(build) | Self::Import { build, .. } => build.report.as_deref(),
            Self::Activate { .. } | Self::Probe(_) => None,
        }
    }

    #[must_use]
    pub const fn source_args(&self) -> Option<&SourceArgs> {
        match self {
            Self::Inspect { source, .. } => Some(source),
            Self::Plan(build) | Self::Import { build, .. } => Some(&build.source),
            _ => None,
        }
    }
}
