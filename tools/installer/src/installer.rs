mod import;
mod planning;

use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde_json::json;
use sg_installer::cli::{self, Command, Context, Error, Report};
use sg_installer::process::CancelToken;
use sg_installer::{commands, convert, kit, stage, store};

pub(super) struct Installer {
    package: Result<Option<kit::Package>, Error>,
    cancel: CancelToken,
    verified: Option<Runtime>,
}

struct Runtime {
    maps: stage::MapsToolchain,
    vendor: PathBuf,
    program_sha256: String,
    program_size: u64,
}

fn package_error(error: kit::Error) -> Error {
    Error::new(error.exit_code, error.reason, error.message).with_details(error.details)
}

impl Installer {
    pub(super) fn discover(cancel: CancelToken) -> Self {
        let package = std::env::current_exe()
            .map_err(|error| Error::new(8, "program_unreadable", error.to_string()))
            .and_then(|path| kit::Package::discover(&path).map_err(package_error));
        Self {
            package,
            cancel,
            verified: None,
        }
    }

    fn package_info(&self) -> Result<&kit::Package, Error> {
        self.package
            .as_ref()
            .map_err(|error| {
                Error::new(error.exit_code, error.reason, &error.message)
                    .with_details(error.details.clone())
            })?
            .as_ref()
            .ok_or_else(|| {
                Error::new(
                    3,
                    "not_packaged",
                    "the native installer needs its manifest and worker files",
                )
            })
    }

    fn runtime_files(&self) -> Result<&Runtime, Error> {
        self.verified.as_ref().ok_or_else(|| {
            Error::new(
                3,
                "not_packaged",
                "the map worker and BSP reader must be verified before planning",
            )
        })
    }
}

impl cli::Handler for Installer {
    fn package(&self) -> cli::Package {
        match &self.package {
            Ok(Some(info)) => cli::Package {
                packaged: true,
                digest: Some(info.digest().to_owned()),
                launcher: Some(info.launcher().to_owned()),
            },
            Ok(None) => cli::Package::default(),
            Err(_) => cli::Package {
                packaged: true,
                ..cli::Package::default()
            },
        }
    }

    fn verify_package(&mut self) -> Result<(), Error> {
        let package = self.package_info()?;
        let tool = package
            .require_intact(&self.cancel)
            .map_err(package_error)?;
        let program_size = std::env::current_exe()
            .and_then(std::fs::metadata)
            .map_err(|error| Error::new(8, "program_unreadable", error.to_string()))?
            .len();
        self.verified = Some(Runtime {
            maps: stage::MapsToolchain {
                kit_dir: tool.kit_dir,
                template_exe: tool.template_exe,
                editor_version: tool.editor_version,
                kit_identity: tool.kit_identity,
                template_sha256: tool.template_sha256,
            },
            vendor: package.root().join("runtime/maps/vendor"),
            program_sha256: package.program_sha256().to_owned(),
            program_size,
        });
        Ok(())
    }

    fn identity(&mut self) -> Result<cli::IdentityData, Error> {
        let package = self.package_info()?;
        let verdict = package.verify(&self.cancel).map_err(package_error)?;
        Ok(cli::IdentityData {
            manifest: package.manifest().clone(),
            verdict: json!(verdict),
        })
    }

    fn run(
        &mut self,
        command: &Command,
        ctx: &mut Context<'_>,
        report: Option<&mut Report>,
    ) -> Result<(), Error> {
        ctx.checkpoint()?;
        if let Command::Activate { store, target } = command {
            return commands::activate(&open_store(store, &ctx.cancel)?, target, ctx);
        }
        let report =
            report.ok_or_else(|| Error::new(8, "report_missing", "missing installer report"))?;
        match command {
            Command::Inspect { source, .. } => {
                planning::snapshot(&source.root, ctx, report)?;
                report.document["source"]["profile_match"] = true.into();
                Ok(())
            }
            Command::Plan(args) => planning::preview(self.runtime_files()?, args, ctx, report),
            Command::Import { build, no_prune } => {
                import::install(self.runtime_files()?, build, !no_prune, ctx, report)
            }
            Command::Verify { store, target, .. } => {
                commands::verify(&open_store(store, &ctx.cancel)?, target, ctx, report)
            }
            Command::Prune { store, dry_run, .. } => {
                commands::prune(&open_store(store, &ctx.cancel)?, *dry_run, ctx, report)
            }
            Command::ProofConvert(args) | Command::ProofE2e(args) => convert::run_with_report(
                args,
                ctx,
                Some(&self.runtime_files()?.maps),
                report,
                matches!(command, Command::ProofE2e(_)),
            ),
            _ => Err(Error::new(
                8,
                "unhandled_command",
                "unexpected installer dispatch",
            )),
        }
    }
}

fn open_store(path: &Path, cancel: &CancelToken) -> Result<store::Store, Error> {
    let token = cancel.clone();
    Ok(store::Store::new(path)?.with_hooks(store::Hooks {
        checkpoint: Some(Arc::new(move || {
            if token.is_cancelled() {
                Err(store::Error::new(
                    7,
                    "cancelled",
                    "the operation was cancelled".into(),
                    json!({}),
                ))
            } else {
                Ok(())
            }
        })),
        ..store::Hooks::default()
    }))
}
