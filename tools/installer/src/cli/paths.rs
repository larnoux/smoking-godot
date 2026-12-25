use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde_json::{Map, Value, json};

use crate::source::SourceProfile;
use crate::{canonical, source};

use super::request::{BuildArgs, Command, ConvertArgs, SourceArgs};
use super::{Error, MAX_RECORD_BYTES};

pub fn is_inside(path: &Path, folder: &Path) -> std::io::Result<bool> {
    crate::directories::is_inside(path, folder)
}

pub fn require_outside(
    path: &Path,
    folder: &Path,
    what: &str,
    reason: &'static str,
) -> Result<(), Error> {
    if is_inside(path, folder).map_err(|error| {
        Error::new(
            2,
            "path_unreadable",
            format!(
                "cannot compare {} and {}: {error}",
                path.display(),
                folder.display()
            ),
        )
    })? {
        return Err(Error::new(
            2,
            reason,
            format!(
                "{what} {} must not be inside the source folder {}",
                path.display(),
                folder.display()
            ),
        ));
    }
    Ok(())
}

use crate::directories::resolve;

pub(super) fn guard(command: &mut Command) -> Result<(), Error> {
    match command {
        Command::Inspect { source, report } => {
            check_source(&source.root, None, report.as_deref(), false)
        }
        Command::Plan(build) => check_build(build, true),
        Command::Import { build, .. } => check_build(build, false),
        Command::Verify {
            store,
            report: Some(report),
            ..
        }
        | Command::Prune {
            store,
            report: Some(report),
            ..
        } => require_outside(report, store, "the report", "report_inside_store"),
        Command::ProofConvert(args) | Command::ProofE2e(args) => guard_convert(args),
        _ => Ok(()),
    }
}

fn check_build(build: &BuildArgs, read_only: bool) -> Result<(), Error> {
    check_source(
        &build.source.root,
        Some(&build.store),
        build.report.as_deref(),
        read_only,
    )
}

fn check_source(
    source: &Path,
    store: Option<&Path>,
    report: Option<&Path>,
    read_only: bool,
) -> Result<(), Error> {
    if let Some(report) = report {
        require_outside(report, source, "the report", "report_inside_source")?;
    }
    if let Some(store) = store {
        require_outside(store, source, "the store", "store_inside_source")?;
        if let Some(report) = report.filter(|_| read_only) {
            require_outside(report, store, "the report", "report_inside_store")?;
        }
    }
    Ok(())
}

fn guard_convert(args: &mut ConvertArgs) -> Result<(), Error> {
    args.source = absolute(&args.source, true)?;
    args.staging = absolute(&args.staging, true)?;
    args.report = absolute(&args.report, true)?;
    if let Some(ffmpeg) = &mut args.ffmpeg {
        *ffmpeg = absolute(ffmpeg, true)?;
    }
    require_outside(
        &args.report,
        &args.source,
        "the report",
        "report_inside_source",
    )?;
    require_outside(
        &args.staging,
        &args.source,
        "the staging folder",
        "staging_inside_source",
    )?;
    if is_inside(&args.source, &args.staging)
        .map_err(|error| Error::new(2, "path_unreadable", error.to_string()))?
    {
        return Err(Error::new(
            2,
            "source_inside_staging",
            "the source folder must not be inside the staging folder",
        ));
    }
    if !args.source.is_dir() {
        return Err(Error::new(
            3,
            "source_missing",
            format!("{} is not a folder", args.source.display()),
        ));
    }
    Ok(())
}

pub(super) fn request_section(command: &Command) -> Result<Value, Error> {
    let mut request = Map::new();
    let store = match command {
        Command::Plan(build) | Command::Import { build, .. } => {
            request.insert("profile".to_owned(), json!(build.profile.as_str()));
            request.insert("replace_profile".to_owned(), json!(build.replace_profile));
            Some(&build.store)
        }
        Command::Verify { store, .. } | Command::Prune { store, .. } => Some(store),
        _ => None,
    };
    if let Some(source) = command.source_args() {
        let source = absolute(&source.root, false)?;
        request.insert("source_root".to_owned(), json!(source.to_string_lossy()));
    }
    if let Some(store) = store {
        let store = absolute(store, false)?;
        request.insert("store_root".to_owned(), json!(store.to_string_lossy()));
    }
    Ok(Value::Object(request))
}

fn absolute(path: &Path, links: bool) -> Result<PathBuf, Error> {
    let path_error = |error| {
        Error::new(
            2,
            "path_unreadable",
            format!("cannot resolve {}: {error}", path.display()),
        )
    };
    if links {
        resolve(path).map(display_path).map_err(path_error)
    } else {
        std::path::absolute(path).map_err(path_error)
    }
}

#[cfg(windows)]
fn display_path(path: PathBuf) -> PathBuf {
    use std::ffi::OsString;
    use std::os::windows::ffi::{OsStrExt, OsStringExt};

    let units: Vec<_> = path.as_os_str().encode_wide().collect();
    let prefix: Vec<_> = r"\\?\UNC\".encode_utf16().collect();
    if let Some(remainder) = units.strip_prefix(prefix.as_slice()) {
        let network: Vec<_> = r"\\"
            .encode_utf16()
            .chain(remainder.iter().copied())
            .collect();
        return PathBuf::from(OsString::from_wide(&network));
    }
    let prefix: Vec<_> = r"\\?\".encode_utf16().collect();
    if let Some(remainder) = units.strip_prefix(prefix.as_slice())
        && remainder.get(1) == Some(&u16::from(b':'))
    {
        return PathBuf::from(OsString::from_wide(remainder));
    }
    path
}

#[cfg(not(windows))]
fn display_path(path: PathBuf) -> PathBuf {
    path
}

pub fn source_profile(args: &SourceArgs, fixtures: bool) -> Result<SourceProfile, Error> {
    let Some(file) = &args.profile_file else {
        return source::load_profile(
            args.profile_id
                .as_deref()
                .filter(|id| !id.is_empty())
                .unwrap_or("sg11"),
        )
        .map_err(Error::from);
    };
    if args.profile_id.is_some() {
        return Err(Error::arguments(
            "--profile-id and --profile-file exclude each other",
        ));
    }
    if !fixtures {
        return Err(Error::arguments(
            "--profile-file is accepted only where the fixture modules are present",
        ));
    }
    let wrap = |message| {
        Error::new(
            2,
            "invalid_profile",
            format!("cannot read the profile file {}: {message}", file.display()),
        )
    };
    let mut data = Vec::new();
    File::open(file)
        .and_then(|input| input.take(MAX_RECORD_BYTES + 1).read_to_end(&mut data))
        .map_err(|error| wrap(error.to_string()))?;
    if u64::try_from(data.len()).map_or(true, |length| length > MAX_RECORD_BYTES) {
        return Err(wrap("the profile exceeds the record size limit".to_owned()));
    }
    let document = canonical::parse_document(&data).map_err(|error| wrap(error.to_string()))?;
    SourceProfile::from_value(&document).map_err(Error::from)
}
