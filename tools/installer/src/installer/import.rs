use super::{Runtime, open_store, planning};
use serde_json::{Value, json};
use sg_installer::cli::{BuildArgs, Context, Error, Report};
use sg_installer::records::selection::Retry;
use sg_installer::store::{LockedStore, RegistrationInput};
use sg_installer::{cli, commands, executor, map_build, plan, source, store};

pub(super) fn install(
    runtime: &Runtime,
    args: &BuildArgs,
    prune: bool,
    ctx: &mut Context<'_>,
    report: &mut Report,
) -> Result<(), Error> {
    let store = open_store(&args.store, &ctx.cancel)?;
    store.require_import_path(ctx.run_id())?;
    let source = planning::snapshot(&args.source.root, ctx, report)?;
    let locked = store.lock()?;
    locked.ensure_layout()?;
    let run = locked.begin_run(ctx.run_id())?;
    report.document["result"] = json!({"activated":false});
    let outcome = execute(runtime, args, &source, &locked, prune, ctx, report);
    if outcome.is_err() {
        note_activation(&store, report);
    }
    report.finish(&outcome);
    report.document["orphaned_staging"] = commands::orphaned_staging(&store, ctx.run_id());
    let written = cli::report_bytes(&report.document)
        .map_err(|error| Error::new(8, "report_unwritable", error.to_string()))
        .and_then(|data| run.write_report(&data).map_err(Into::into));
    if let Err(error) = run.close() {
        ctx.diagnostic(&format!("cannot remove staging: {error}"));
    }
    if outcome.is_err()
        && let Err(error) = &written
    {
        ctx.diagnostic(&error.message);
    }
    outcome.and(written)
}

fn note_activation(store: &store::Store, report: &mut Report) {
    let Some(id) = report.document["result"]["generation_id"].as_str() else {
        return;
    };
    let active = commands::read_active(store);
    let activated = active.usable()
        && active.generation_id.as_deref() == Some(id)
        && report.document["active_before"]["generation_id"] != id;
    report.update_section("result",json!({"activated":activated,"previous_generation_id":commands::previous_generation_id(store)}));
}

fn execute(
    runtime: &Runtime,
    args: &BuildArgs,
    source: &source::SourceSnapshot,
    locked: &LockedStore<'_>,
    prune: bool,
    ctx: &mut Context<'_>,
    report: &mut Report,
) -> Result<(), Error> {
    let (plan, active) = planning::prepare(runtime, args, source, locked.store(), ctx, report)?;
    let mut options = executor::Options::new(ctx.run_id());
    options.events = Some(ctx.events);
    options.cancel = Some(&ctx.cancel);
    options.maps = Some(executor::MapOptions {
        tool: &runtime.maps,
        vendor_dir: &runtime.vendor,
        widths: map_build::Widths::default(),
        unit_code_digest: Some(&runtime.program_sha256),
    });
    let result = report.timed("build", |_| executor::run(&plan, source, locked, &options))?;
    report.update_section("result",json!({"built":result.built,"reused":result.reused,"builder_invocations":result.builder_invocations,"objects_replaced":result.objects_replaced}));
    ctx.checkpoint()?;
    let generation = report.timed("generation", |_| publish(locked, &plan, result, ctx))?;
    report.update_section("result",json!({"generation_id":generation.id,"registration_sha256":generation.hash,"generation_reused":generation.reused,"files_linked":generation.linked,"files_copied":generation.copied}));
    ctx.checkpoint()?;
    let id = &generation.id;
    let activated = !(active.usable() && active.generation_id.as_ref() == Some(id));
    report.timed("activate", |_| {
        ctx.emit("activate", json!({"reason":"start","generation_id":id}))?;
        locked.activate(id, Retry::default())?;
        ctx.emit(
            "activate",
            json!({"reason":if activated {"activated"} else {"already_active"},"generation_id":id}),
        )
    })?;
    report.update_section("result",json!({"activated":activated,"previous_generation_id":commands::previous_generation_id(locked.store())}));
    commands::prune_after_import(locked, &plan, id, prune, ctx, report);
    Ok(())
}

struct Generation {
    id: String,
    hash: String,
    reused: bool,
    linked: usize,
    copied: usize,
}

fn publish(
    locked: &LockedStore<'_>,
    plan: &plan::Plan,
    mut result: executor::RunResult,
    ctx: &Context<'_>,
) -> Result<Generation, Error> {
    let artifacts = plan
        .nodes
        .iter()
        .map(|node| {
            result
                .artifacts
                .remove(&node.reference)
                .ok_or_else(|| Error::new(8, "missing_artifact", &node.reference))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let registration = store::build_registration(
        &artifacts,
        RegistrationInput {
            source: &plan.source,
            profile: &plan.profile,
            capabilities: &plan.requested_capabilities,
            content_abi: 1,
            unavailable: &[],
        },
    )?;
    let id = registration
        .get("generation_id")
        .and_then(Value::as_str)
        .ok_or_else(|| Error::new(8, "generation_id_missing", "invalid registration"))?
        .to_owned();
    if let Some(hash) = locked.reuse_published(&registration)? {
        ctx.emit("generation", json!({"reason":"reused","generation_id":id}))?;
        return Ok(Generation {
            id,
            hash,
            reused: true,
            linked: 0,
            copied: 0,
        });
    }
    ctx.emit(
        "generation",
        json!({"reason":"assemble","total":artifacts.len()}),
    )?;
    let staged = locked.assemble_registered(ctx.run_id(), &artifacts, registration)?;
    ctx.emit("generation", json!({"reason":"staged","generation_id":id}))?;
    ctx.checkpoint()?;
    let id = locked.publish_generation(&staged)?;
    ctx.emit(
        "generation",
        json!({"reason":"published","generation_id":id}),
    )?;
    Ok(Generation {
        id,
        hash: staged.registration_sha256().to_owned(),
        reused: false,
        linked: staged.files_linked,
        copied: staged.files_copied,
    })
}
