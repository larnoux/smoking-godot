use serde_json::json;

use crate::cleanup::{self, Hooks, Progress, PruneResult, Request};
use crate::cli::{self, Context, Report};
use crate::plan::Plan;
use crate::store::{LockedStore, Store};

pub fn prune(
    store: &Store,
    dry_run: bool,
    context: &mut Context<'_>,
    report: &mut Report,
) -> Result<(), cli::Error> {
    store.require_exists()?;
    let locked = store.lock()?;
    let request = Request {
        dry_run,
        cancel: Some(&context.cancel),
        ..Request::new(context.run_id())
    };
    let PruneResult {
        block,
        error,
        cancelled,
    } = report.timed("prune", |_| run(&locked, &request, context));
    report.document["prune"] = block;
    if cancelled {
        return Err(cli::Error::new(7, "cancelled", "the prune was cancelled"));
    }
    if let Some(error) = error {
        return Err(error.into());
    }
    if let Some(skipped) = report.document["prune"].get("skipped") {
        let message = skipped["message"]
            .as_str()
            .unwrap_or("the active generation did not verify");
        return Err(cli::Error::new(5, "prune_precondition_failed", message)
            .with_details(json!({"finding": skipped["finding"]})));
    }
    Ok(())
}

pub fn prune_after_import(
    locked: &LockedStore<'_>,
    plan: &Plan,
    generation_id: &str,
    enabled: bool,
    context: &mut Context<'_>,
    report: &mut Report,
) {
    if !enabled {
        report.document["prune"] =
            cleanup::not_run_block("no_prune", "the import was run with --no-prune");
        return;
    }
    let keep_build_keys: Vec<_> = plan
        .nodes
        .iter()
        .map(|node| node.build_key.clone())
        .collect();
    let request = Request {
        cancel: Some(&context.cancel),
        keep_build_keys: &keep_build_keys,
        reserve_report: true,
        verified_active: Some(generation_id),
        ..Request::new(context.run_id())
    };
    let PruneResult { block, error, .. } =
        report.timed("prune", |_| run(locked, &request, context));
    if let Some(error) = error {
        context.diagnostic(&format!(
            "prune: {}: {} (the import itself finished)",
            error.reason, error.message
        ));
    }
    report.document["prune"] = block;
}

fn run(locked: &LockedStore<'_>, request: &Request<'_>, context: &Context<'_>) -> PruneResult {
    let mut emit = |progress: Progress| {
        let _emitted = context.emit("prune", json!(progress));
    };
    cleanup::prune_store(
        locked,
        request,
        &mut Hooks {
            events: Some(&mut emit),
            fault: None,
        },
    )
}
