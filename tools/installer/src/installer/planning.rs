use super::{Runtime, open_store};
use serde_json::json;
use sg_installer::cli::{BuildArgs, Context, Error, Report};
use sg_installer::source::SourceSnapshot;
use sg_installer::{commands, convert, plan, source, store};
use std::path::Path;

pub(super) fn snapshot(
    root: &Path,
    ctx: &mut Context<'_>,
    report: &mut Report,
) -> Result<SourceSnapshot, Error> {
    if !root.is_dir() {
        return Err(Error::new(
            3,
            "source_missing",
            format!("{} is not a folder", root.display()),
        ));
    }
    let profile = ctx
        .source_profile
        .take()
        .ok_or_else(|| Error::new(2, "invalid_profile", "missing source profile"))?;
    let cancel = ctx.cancel.clone();
    let mut last = None;
    let mut failure = None;
    let mut progress = |archive: &str, done: u64, total: u64| {
        let step = done.saturating_mul(10).checked_div(total).unwrap_or(10);
        if last != Some(step) && failure.is_none() {
            last = Some(step);
            failure = ctx
                .emit(
                    "snapshot",
                    json!({"module_id":"source","asset_id":archive,"done":done,"total":total}),
                )
                .err();
        }
    };
    let found = report.timed("snapshot", |_| {
        source::open_snapshot_cancellable(root, profile, Some(&mut progress), &cancel)
    });
    ctx.checkpoint()?;
    if let Some(error) = failure {
        return Err(error);
    }
    let snapshot = found?;
    let mut section = snapshot.record.clone();
    if let Some(fields) = section.as_object_mut() {
        fields.remove("schema");
    }
    section["ignored_archives"] = json!(snapshot.ignored_archives);
    let count = section["archives"].as_array().map_or(0, Vec::len);
    report.document["source"] = section;
    ctx.emit(
        "snapshot",
        json!({"module_id":"source","reason":"pinned","done":count,"total":count}),
    )?;
    Ok(snapshot)
}

pub(super) fn preview(
    runtime: &Runtime,
    args: &BuildArgs,
    ctx: &mut Context<'_>,
    report: &mut Report,
) -> Result<(), Error> {
    let store = open_store(&args.store, &ctx.cancel)?;
    let source = snapshot(&args.source.root, ctx, report)?;
    prepare(runtime, args, &source, &store, ctx, report)?;
    report.document["orphaned_staging"] = commands::orphaned_staging(&store, ctx.run_id());
    Ok(())
}

pub(super) fn prepare(
    runtime: &Runtime,
    args: &BuildArgs,
    source: &SourceSnapshot,
    store: &store::Store,
    ctx: &Context<'_>,
    report: &mut Report,
) -> Result<(plan::Plan, commands::ActiveState), Error> {
    ctx.checkpoint()?;
    let active = commands::read_active(store);
    report.document["active_before"] = active.document();
    ctx.emit("plan", json!({"reason":"start"}))?;
    let plan = report.timed("plan", |_| {
        let engine = convert::engine_identity(&runtime.maps, &ctx.cancel)?;
        let native = plan::NativeInputs {
            program_sha256: &runtime.program_sha256,
            program_size: runtime.program_size,
            maps: Some(&runtime.maps),
            map_ids: None,
            engine: Some(&engine),
            cancel: Some(&ctx.cancel),
        };
        plan::make_plan(
            store,
            source,
            args.profile.as_str(),
            args.replace_profile,
            &active.capabilities,
            &native,
        )
        .map_err(|error| {
            Error::new(error.exit_code, error.reason, error.message).with_details(error.details)
        })
    })?;
    for (index, node) in plan.nodes.iter().enumerate() {
        ctx.emit("plan",json!({"module_id":node.module_id,"node":node.reference,"reason":format!("{}:{}",node.action.as_str(),node.reason),"done":index+1,"total":plan.nodes.len()}))?;
    }
    report.document["plan"] = plan.command_report();
    Ok((plan, active))
}
