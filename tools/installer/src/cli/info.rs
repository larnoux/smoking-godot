use std::path::Path;

use serde_json::{Value, json};

use super::{Context, Error, Handler, report::write_report};

#[derive(Clone, Debug)]
pub struct IdentityData {
    pub manifest: Value,
    pub verdict: Value,
}

pub(super) fn identity(
    handler: &mut impl Handler,
    context: &mut Context<'_>,
    path: &Path,
) -> Result<(), Error> {
    context.require_package()?;
    let IdentityData { manifest, verdict } = handler.identity()?;
    let files = manifest["files"].as_array().ok_or_else(|| {
        Error::new(
            5,
            "package_manifest_invalid",
            "manifest.json has no files list",
        )
    })?;
    context.emit(
        "identity",
        json!({"module_id": "package", "reason": "verifying", "done": 0, "total": files.len()}),
    )?;
    let declared = &manifest["digest"];
    let total_bytes: u64 = files.iter().filter_map(|file| file["size"].as_u64()).sum();
    let problem = verdict_error(declared, &verdict);
    let report = json!({
        "schema": "sg.content.report.identity/1",
        "python": context.runtime,
        "python_manifest": manifest["python"],
        "launcher": manifest["launcher"],
        "godot_worker": manifest.get("godot_worker").cloned().unwrap_or_else(|| json!({"included": false})),
        "package": {
            "digest": declared, "verified_digest": verdict["digest"], "file_count": files.len(),
            "total_bytes": total_bytes, "files": files, "unlisted_files": verdict["extras"],
        },
        "content_abi": 1,
        "fixture_modules": context.fixture_modules,
        "mismatches": verdict["mismatches"],
        "missing": verdict["missing"],
        "status": if problem.is_some() { "failed" } else { "ok" },
    });
    write_report(path, &report)
        .map_err(|error| Error::unhandled(format!("cannot write {}: {error}", path.display())))?;
    if let Some(error) = problem {
        context.diagnostic(&format!("integrity failure: {}", error.message));
        return Err(error);
    }
    context.merge_extra(
        json!({"digest": declared, "content_abi": 1, "fixture_modules": context.fixture_modules}),
    );
    Ok(())
}

fn verdict_error(declared: &Value, verdict: &Value) -> Option<Error> {
    if let Some(first) = verdict["mismatches"]
        .as_array()
        .and_then(|items| items.first())
    {
        let file = first["path"].as_str().unwrap_or_default();
        let files: Vec<_> = verdict["mismatches"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|item| &item["path"])
            .collect();
        return Some(
            Error::new(
                5,
                "file_hash_mismatch",
                format!("{file} does not match manifest.json"),
            )
            .with_details(json!({"file": file, "files": files})),
        );
    }
    if let Some(file) = verdict["missing"]
        .as_array()
        .and_then(|items| items.first())
        .and_then(Value::as_str)
    {
        return Some(
            Error::new(
                5,
                "file_missing",
                format!("{file} is listed in manifest.json but absent"),
            )
            .with_details(json!({"file": file, "files": verdict["missing"]})),
        );
    }
    if verdict["digest"] != *declared {
        return Some(Error::new(
            5,
            "package_digest_mismatch",
            "the digest recomputed from the files differs from the manifest's",
        ));
    }
    None
}
