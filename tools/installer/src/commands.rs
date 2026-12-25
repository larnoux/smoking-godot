mod pruning;
mod state;

use serde_json::json;

use crate::cleanup;
use crate::cli::{self, ActivateTarget, Context, Report, VerifyTarget};
use crate::records::selection::{Retry, Slot};
use crate::store::{self, Store, VerificationReport};

pub use pruning::{prune, prune_after_import};
pub use state::{ActiveState, orphaned_staging, previous_generation_id, read_active};

impl From<store::Error> for cli::Error {
    fn from(error: store::Error) -> Self {
        Self::new(error.exit_code, error.reason, error.message).with_details(error.details)
    }
}

pub fn verify(
    store: &Store,
    target: &VerifyTarget,
    context: &mut Context<'_>,
    report: &mut Report,
) -> Result<(), cli::Error> {
    store.require_exists()?;
    context.emit("generation", json!({"reason": "verify", "total": 1}))?;
    context.checkpoint()?;
    let result = match target {
        VerifyTarget::Generation(id) => store.verify_generation(id, None)?,
        VerifyTarget::Selection(slot) => store.verify_selection(*slot, Retry::default())?,
    };
    report.document["verification"] = json!({
        "generation_id": result.generation_id,
        "which": result.which,
        "ok": result.ok,
        "findings": result.findings,
        "files_checked": result.files_checked,
        "bytes_checked": result.bytes_checked,
    });
    report.document["orphaned_staging"] = orphaned_staging(store, "");
    context.emit(
        "generation",
        json!({
            "reason": "verified", "done": 1, "total": 1, "findings": result.findings.len(),
        }),
    )?;
    verification_result(&result)
}

fn verification_result(result: &VerificationReport) -> Result<(), cli::Error> {
    let Some(first) = result.findings.first() else {
        return Ok(());
    };
    let codes: Vec<_> = result.findings.iter().map(|finding| finding.code).collect();
    if codes.contains(&"selection_missing") {
        return Err(cli::Error::new(3, "selection_missing", &first.message)
            .with_details(json!({"findings": codes})));
    }
    if codes == ["generation_missing"] {
        return Err(cli::Error::new(3, "generation_missing", &first.message)
            .with_details(json!({"findings": codes})));
    }
    Err(
        cli::Error::new(5, first.code, &first.message).with_details(json!({
            "findings": codes.iter().take(20).collect::<Vec<_>>(),
            "finding_count": codes.len(),
        })),
    )
}

pub fn activate(
    store: &Store,
    target: &ActivateTarget,
    context: &mut Context<'_>,
) -> Result<(), cli::Error> {
    store.require_exists()?;
    if let ActivateTarget::Generation(id) = target
        && store::check_hex64(id, "generation_id").is_err()
    {
        return Err(cli::Error::new(
            2,
            "invalid_generation_id",
            format!("{id:?} is not 64 lowercase hex digits"),
        ));
    }
    let locked = store.lock()?;
    let id = match target {
        ActivateTarget::Generation(id) => id.clone(),
        ActivateTarget::Previous => {
            cleanup::read_selection(store, Slot::Previous)?
                .ok_or_else(|| {
                    cli::Error::new(
                        3,
                        "selection_missing",
                        format!("there is no previous.json in {}", store.root().display()),
                    )
                })?
                .generation_id
        }
    };
    let current = read_active(store);
    context.emit("activate", json!({"reason": "start", "generation_id": id}))?;
    context.checkpoint()?;
    locked.activate(&id, Retry::default())?;
    let activated = !current.usable() || current.generation_id.as_deref() != Some(id.as_str());
    let reason = if activated {
        "activated"
    } else {
        "already_active"
    };
    context.emit("activate", json!({"reason": reason, "generation_id": id}))?;
    context.merge_extra(json!({"generation_id": id, "activated": activated}));
    Ok(())
}
