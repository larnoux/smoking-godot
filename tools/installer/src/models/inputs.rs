use crate::source::{Occurrence, SourceSnapshot};
use crate::texture::tga_to_png;
use serde::Deserialize;

use super::{Archive, Catalogue, Error, Member, Options, catalogue, suffix, textures};

pub struct Converted {
    pub catalogue: Catalogue,
    pub reads: Vec<String>,
}

#[derive(Deserialize)]
struct Recipe {
    schema: String,
    module_id: String,
    fps: f64,
    whole_payloads: Vec<String>,
}

fn needed(occurrence: &Occurrence) -> bool {
    let extension = suffix(&occurrence.member);
    textures::is_model(extension)
        || matches!(
            extension,
            ".skin" | ".cfg" | ".shader" | ".jpg" | ".jpeg" | ".png" | ".tga"
        )
}

pub fn from_snapshot(
    source: &SourceSnapshot,
    mut cancelled: impl FnMut() -> bool,
    mut progress: impl FnMut(usize, usize, &str),
) -> Result<Converted, Error> {
    let recipe: Recipe = serde_json::from_str(include_str!(
        "../../../content_importer/recipes/model_catalogue.json"
    ))?;
    if recipe.schema != "sg.content.recipe.model_catalogue/1"
        || recipe.module_id != "models"
        || !recipe.fps.is_finite()
        || recipe.fps <= 0.0
    {
        return Err(Error::Format("invalid model recipe".into()));
    }
    let pinned = source.profile.archives();
    let mut checkpoint = |done: usize, total: usize, phase: &str| {
        if done.is_multiple_of(25) || done == total {
            progress(done, total, phase);
        }
        if cancelled() {
            Err(Error::Cancelled)
        } else {
            Ok(())
        }
    };
    let total = source.members(None)?.filter(|entry| needed(entry)).count();
    let mut reads = Vec::with_capacity(total);
    checkpoint(0, total, "reference")?;
    let mut buffers = Vec::new();
    for archive in pinned {
        let mut package = Vec::new();
        for occurrence in source
            .members(Some(&archive.path))?
            .filter(|entry| needed(entry))
        {
            package.push((
                occurrence.original_name.as_str(),
                source.read(occurrence, None)?,
            ));
            reads.push(occurrence.asset_id());
            checkpoint(reads.len(), total, "reference")?;
        }
        buffers.push(package);
    }
    let members: Vec<Vec<Member<'_>>> = buffers
        .iter()
        .map(|package| {
            package
                .iter()
                .map(|(path, bytes)| Member { path, bytes })
                .collect()
        })
        .collect();
    let archives: Vec<_> = pinned
        .iter()
        .zip(&members)
        .map(|(archive, members)| Archive {
            path: &archive.path,
            sha256: &archive.sha256,
            members,
        })
        .collect();
    let whole: Vec<_> = recipe.whole_payloads.iter().map(String::as_str).collect();
    let options = Options {
        fps: recipe.fps,
        whole_payloads: &whole,
    };
    let catalogue = catalogue::build(
        &archives,
        options,
        |input| tga_to_png(input).map_err(|error| error.to_string()),
        |done, total| checkpoint(done, total, "catalogue"),
    )?;
    reads.sort_unstable();
    Ok(Converted { catalogue, reads })
}
