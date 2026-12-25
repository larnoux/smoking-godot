use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::Path;

use serde_json::{Map, Value, json};
use thiserror::Error;

use crate::canonical::sha256_bytes;

pub const LANE_PREFIX: &str = "res://assets/_restricted_derivatives/reference_maps";
pub const ADDON_PREFIX: &str =
    "res://assets/_restricted_derivatives/reference_maps/addons/tech3bsp";
const UPSTREAM_ADDON: &str = "upstream/addons/tech3bsp";
const EXAMPLES: [&str; 7] = [
    "entities.cfg",
    "func_door.tscn",
    "func_static.tscn",
    "lava_example_template.tscn",
    "slime_example_template.tscn",
    "trigger_example.tscn",
    "water_example_template.tscn",
];
const SHADERS: [&str; 8] = [
    "example_entity.gdshader",
    "example_liquid.gdshader",
    "example_missing_texture.gdshader",
    "example_second_pass_lightmap.gdshader",
    "example_sky.gdshader",
    "example_surface_solid.gdshader",
    "example_surface_translucent.gdshader",
    "example_vertex_lighting.gdshader",
];

pub const READER: &str = "addons/tech3bsp/tech3bsp_reader.gd";
pub const SCENE: &str = "addons/tech3bsp/BSPScene.gd";
pub const MATH: &str = "addons/tech3bsp/reference_tech3_math.gd";
pub const BRIDGE_READER: &str = "bsp_test_reader.gd";
pub const BRIDGE_MATERIALS: &str = "bridge_materials.gd";
pub const ENTITIES: &str = "entities.cfg";
pub const STATIC_ENTITY: &str = "static_entity.tscn";
pub const LICENSE: &str = "TECH3BSP-LICENSE";
pub const WATER_SCENE: &str = "addons/tech3bsp/examples/water_example_template.tscn";
pub const SLIME_SCENE: &str = "addons/tech3bsp/examples/slime_example_template.tscn";
pub const LAVA_SCENE: &str = "addons/tech3bsp/examples/lava_example_template.tscn";
pub const RESOURCE_ROWS: [(&str, &str, &str); 5] = [
    ("reader_resource", "reader_sha256", BRIDGE_READER),
    ("material_resource", "material_sha256", BRIDGE_MATERIALS),
    ("tool_reader_resource", "tool_reader_sha256", READER),
    ("tool_scene_resource", "tool_scene_sha256", SCENE),
    ("tool_math_resource", "tool_math_sha256", MATH),
];
const MATH_LINES: [&str; 13] = [
    "extends RefCounted",
    "const UNIT_SCALE: float = 32.0",
    "static func tech3_to_gd(value: Variant, scale: bool = true) -> Variant:",
    "    var result: Variant",
    "    if value is Vector3:",
    "        result = Vector3(-value.x, value.z, value.y)",
    "    elif value is Vector3i:",
    "        result = Vector3i(-value.x, value.z, value.y)",
    "    else:",
    "        return null",
    "    return result * (1.0 / UNIT_SCALE) if scale else result",
    "static func to_signed32(value: int) -> int:",
    "    return value - 0x100000000 if value >= 0x80000000 else value",
];

pub type DerivedFiles = BTreeMap<String, Vec<u8>>;

#[derive(Debug, Error)]
#[error("{0}")]
pub struct DerivationError(String);

pub fn derive_staged_files(
    vendor: &Path,
    materials_source: &[u8],
    template_source: &[u8],
    math_newline: &[u8],
) -> Result<DerivedFiles, DerivationError> {
    let newline = match math_newline {
        b"\n" => "\n",
        b"\r\n" => "\r\n",
        _ => {
            return Err(DerivationError(
                "math_newline must be LF or CRLF".to_owned(),
            ));
        }
    };
    let reader = read(vendor, &format!("{UPSTREAM_ADDON}/tech3bsp_reader.gd"))?;
    let scene = read(vendor, &format!("{UPSTREAM_ADDON}/BSPScene.gd"))?;
    let mut files = BTreeMap::from([
        (READER.to_owned(), patch_reader(&reader)?),
        (SCENE.to_owned(), patch_scene(&scene)?),
        (MATH.to_owned(), MATH_LINES.join(newline).into_bytes()),
    ]);
    for (folder, expected) in [("examples", &EXAMPLES[..]), ("shaders", &SHADERS[..])] {
        let names = names(vendor, folder)?;
        if names != expected {
            return Err(DerivationError(format!(
                "addons/tech3bsp/{folder}: the vendored folder holds {names:?}, expected {expected:?}"
            )));
        }
        for name in names {
            let bytes = read(vendor, &format!("{UPSTREAM_ADDON}/{folder}/{name}"))?;
            files.insert(format!("addons/tech3bsp/{folder}/{name}"), bytes);
        }
    }
    files.insert(BRIDGE_READER.to_owned(), patch_bridge(template_source)?);
    files.insert(
        BRIDGE_MATERIALS.to_owned(),
        patch_materials(materials_source)?,
    );
    let mut entities = "[entities]\n".to_owned();
    for name in [
        "func_breakable",
        "func_door",
        "func_door_rotating",
        "func_plat",
        "func_train",
        "func_static",
    ] {
        let _ = writeln!(entities, "{name}=\"{LANE_PREFIX}/static_entity.tscn\"");
    }
    files.insert(ENTITIES.to_owned(), entities.into_bytes());
    files.insert(
        STATIC_ENTITY.to_owned(),
        b"[gd_scene format=3]\n[node name=\"StaticMapEntity\" type=\"Node3D\"]\n".to_vec(),
    );
    files.insert(LICENSE.to_owned(), read(vendor, "LICENSE")?);
    Ok(files)
}

pub fn manifest_resource_rows(files: &DerivedFiles) -> Result<Map<String, Value>, DerivationError> {
    let mut runtime = runtime_files();
    let mut missing: Vec<_> = runtime
        .iter()
        .filter(|path| !files.contains_key(*path))
        .collect();
    if !missing.is_empty() {
        missing.sort_unstable();
        return Err(DerivationError(format!(
            "manifest rows need {missing:?}, which are not among the derived files"
        )));
    }
    let resource = |relative: &str| format!("{LANE_PREFIX}/{relative}");
    let mut rows = Map::new();
    for (resource_key, hash_key, relative) in RESOURCE_ROWS {
        rows.insert(resource_key.to_owned(), json!(resource(relative)));
        rows.insert(hash_key.to_owned(), json!(sha256_bytes(&files[relative])));
    }
    for (key, relative) in [
        ("water_scene", WATER_SCENE),
        ("slime_scene", SLIME_SCENE),
        ("lava_scene", LAVA_SCENE),
    ] {
        rows.insert(key.to_owned(), json!(resource(relative)));
    }
    runtime.sort_by_cached_key(|relative| relative.to_lowercase());
    rows.insert(
        "dependencies".to_owned(),
        json!(
            runtime
                .iter()
                .map(|relative| json!({
                    "resource": resource(relative),
                    "sha256": sha256_bytes(&files[relative]),
                }))
                .collect::<Vec<_>>()
        ),
    );
    Ok(rows)
}

#[must_use]
pub fn runtime_files() -> Vec<String> {
    [
        BRIDGE_READER,
        BRIDGE_MATERIALS,
        READER,
        SCENE,
        MATH,
        ENTITIES,
        STATIC_ENTITY,
        LICENSE,
        WATER_SCENE,
        SLIME_SCENE,
        LAVA_SCENE,
    ]
    .into_iter()
    .map(str::to_owned)
    .chain(
        SHADERS
            .into_iter()
            .map(|name| format!("addons/tech3bsp/shaders/{name}")),
    )
    .collect()
}

fn patch_reader(bytes: &[u8]) -> Result<Vec<u8>, DerivationError> {
    let name = "tech3bsp_reader.gd";
    let text = checked_text(name, bytes, true)?;
    let extending = format!(
        "extends Node\nconst RuntimeBSPScene = preload(\"{ADDON_PREFIX}/BSPScene.gd\")\nconst RuntimeTech3Math = preload(\"{ADDON_PREFIX}/reference_tech3_math.gd\")\n"
    );
    let addon = format!("{ADDON_PREFIX}/");
    patch(
        name,
        text,
        &[
            ("class_name Tech3BSPReader\n", "", 1),
            ("extends Node\n", &extending, 1),
            ("Tech3BSPReader.", "RuntimeTech3Math.", 39),
            ("var bsp_scene: BSPScene", "var bsp_scene: Node3D", 1),
            (
                "bsp_scene = BSPScene.new()",
                "bsp_scene = RuntimeBSPScene.new()",
                1,
            ),
            ("res://addons/tech3bsp/", &addon, 6),
        ],
    )
}

fn patch_scene(bytes: &[u8]) -> Result<Vec<u8>, DerivationError> {
    let name = "BSPScene.gd";
    let text = checked_text(name, bytes, true)?;
    patch(
        name,
        text,
        &[("class_name BSPScene extends Node3D", "extends Node3D", 1)],
    )
}

fn patch_bridge(bytes: &[u8]) -> Result<Vec<u8>, DerivationError> {
    let name = "bsp_test_reader.gd.template";
    let text = checked_text(name, bytes, false)?;
    let reader = format!("extends \"{ADDON_PREFIX}/tech3bsp_reader.gd\"");
    let materials = format!("{LANE_PREFIX}/bridge_materials.gd");
    let examples = format!("{ADDON_PREFIX}/examples/");
    patch(
        name,
        text,
        &[
            ("extends Tech3BSPReader", &reader, 1),
            ("res://bridge_materials.gd", &materials, 1),
            ("res://addons/tech3bsp/examples/", &examples, 0),
        ],
    )
}

fn patch_materials(bytes: &[u8]) -> Result<Vec<u8>, DerivationError> {
    let name = "map_materials.gd";
    let text = checked_text(name, bytes, false)?;
    let crlf = text.matches("class_name MapMaterials\r\n").count();
    let lf = text.matches("class_name MapMaterials\n").count();
    if crlf + lf != 1 {
        return Err(DerivationError(format!(
            "{name}: anchor 'class_name MapMaterials' + newline found {} times, expected 1",
            crlf + lf
        )));
    }
    patch(
        name,
        text,
        &[
            ("class_name MapMaterials\r\n", "", crlf),
            ("class_name MapMaterials\n", "", lf),
        ],
    )
}

fn checked_text<'a>(name: &str, data: &'a [u8], lf_only: bool) -> Result<&'a str, DerivationError> {
    if data.starts_with(&[0xef, 0xbb, 0xbf]) {
        return Err(DerivationError(format!(
            "{name}: starts with a byte-order mark; the script's ReadAllText would drop it"
        )));
    }
    let text = std::str::from_utf8(data)
        .map_err(|error| DerivationError(format!("{name}: not valid UTF-8 ({error})")))?;
    if lf_only && text.contains('\r') {
        return Err(DerivationError(format!(
            "{name}: contains a carriage return; the vendored bytes are LF-only"
        )));
    }
    Ok(text)
}

fn patch(
    name: &str,
    source: &str,
    patches: &[(&str, &str, usize)],
) -> Result<Vec<u8>, DerivationError> {
    let mut data = source.to_owned();
    for &(anchor, replacement, expected) in patches {
        let found = data.matches(anchor).count();
        if found != expected {
            return Err(DerivationError(format!(
                "{name}: anchor {anchor:?} found {found} times, expected {expected}"
            )));
        }
        if found != 0 {
            data = data.replace(anchor, replacement);
        }
    }
    Ok(data.into_bytes())
}

fn names(vendor: &Path, folder: &str) -> Result<Vec<String>, DerivationError> {
    let path = vendor.join(UPSTREAM_ADDON).join(folder);
    let error = |error| {
        DerivationError(format!(
            "{folder}: cannot list the vendored folder {} ({error})",
            path.display()
        ))
    };
    let mut found = Vec::new();
    for entry in path.read_dir().map_err(error)? {
        let name = entry
            .map_err(error)?
            .file_name()
            .to_string_lossy()
            .into_owned();
        let tail = name.rsplit('.').next().unwrap_or_default();
        if !matches!(tail, "uid" | "import") {
            found.push(name);
        }
    }
    found.sort_unstable();
    Ok(found)
}

fn read(vendor: &Path, relative: &str) -> Result<Vec<u8>, DerivationError> {
    let path = vendor.join(relative);
    std::fs::read(&path).map_err(|error| {
        DerivationError(format!(
            "{relative}: cannot read the vendored file {} ({error})",
            path.display()
        ))
    })
}
