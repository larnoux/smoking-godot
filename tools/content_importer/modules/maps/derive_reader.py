"""Derives the staged map-reader code from the vendored tech3bsp files, in memory (plan 13.6, I06 slice S1).

`tools/maps/prepare_reference_maps.ps1` (lines 99-160 and 204-214) builds the "staged" lane
`assets/_restricted_derivatives/reference_maps/` by patching a hand-made clone of the tech3bsp addon with ordinal text
replacements, and by writing a few files of its own. This module does the same from the unmodified files versioned at
`tools/content_importer/modules/maps/vendor/tech3bsp/` and from two tracked project sources, and returns the result as
bytes. It writes nothing. The recorded hashes of those files feed the key of every baked map bundle, so the result has
to be byte for byte what the script wrote; `tests/content_importer/test_maps_derive.py` pins every file.

Every replacement is counted. An anchor found a different number of times than expected raises `DerivationError`
naming the file and the anchor: the script's `String.Replace` calls cannot fail, so a changed upstream or template
would pass through them silently and move the key. Two further guards the script does not have: a text input must be
valid UTF-8 without a byte-order mark (the script's `ReadAllText` would drop a BOM and replace bad bytes), and the
vendored reader and scene script must be LF-only (the script had a CRLF branch for a CRLF clone; the vendored files
are pinned at LF, so a CRLF copy means the checkout converted them).
"""
from __future__ import annotations

import hashlib
from pathlib import Path

LANE_PREFIX = "res://assets/_restricted_derivatives/reference_maps"
ADDON_PREFIX = LANE_PREFIX + "/addons/tech3bsp"

_UPSTREAM_ADDON = ("upstream", "addons", "tech3bsp")
# prepare_reference_maps.ps1 copies these two directories whole; they are checked by name so a vendored folder that
# gained or lost a file is refused instead of staged differently.
_EXAMPLES = (
    "entities.cfg",
    "func_door.tscn",
    "func_static.tscn",
    "lava_example_template.tscn",
    "slime_example_template.tscn",
    "trigger_example.tscn",
    "water_example_template.tscn",
)
_SHADERS = (
    "example_entity.gdshader",
    "example_liquid.gdshader",
    "example_missing_texture.gdshader",
    "example_second_pass_lightmap.gdshader",
    "example_sky.gdshader",
    "example_surface_solid.gdshader",
    "example_surface_translucent.gdshader",
    "example_vertex_lighting.gdshader",
)

# Lane-relative paths (what `prepare_reference_maps.ps1` records in `dependencies[]` beyond the shaders).
READER = "addons/tech3bsp/tech3bsp_reader.gd"
SCENE = "addons/tech3bsp/BSPScene.gd"
MATH = "addons/tech3bsp/reference_tech3_math.gd"
BRIDGE_READER = "bsp_test_reader.gd"
BRIDGE_MATERIALS = "bridge_materials.gd"
ENTITIES = "entities.cfg"
STATIC_ENTITY = "static_entity.tscn"
LICENSE = "TECH3BSP-LICENSE"
WATER_SCENE = "addons/tech3bsp/examples/water_example_template.tscn"
SLIME_SCENE = "addons/tech3bsp/examples/slime_example_template.tscn"
LAVA_SCENE = "addons/tech3bsp/examples/lava_example_template.tscn"

# The script's `$runtimeFiles`: the files whose hashes the manifest records and the bundle key reads. The three other
# example scenes and `examples/entities.cfg` are copied into the lane but not recorded.
RUNTIME_FILES = frozenset(
    {BRIDGE_READER, BRIDGE_MATERIALS, READER, SCENE, MATH, ENTITIES, STATIC_ENTITY, LICENSE, WATER_SCENE, SLIME_SCENE, LAVA_SCENE}
    | {"addons/tech3bsp/shaders/" + name for name in _SHADERS}
)

_MATH_LINES = (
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
)


class DerivationError(Exception):
    """An input is not the file the derivation was written for."""


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _check_text(name: str, data: bytes, *, lf_only: bool = False) -> None:
    if data.startswith(b"\xef\xbb\xbf"):
        raise DerivationError(f"{name}: starts with a byte-order mark; the script's ReadAllText would drop it")
    try:
        data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise DerivationError(f"{name}: not valid UTF-8 ({error})") from error
    if lf_only and b"\r" in data:
        raise DerivationError(f"{name}: contains a carriage return; the vendored bytes are LF-only (was the folder converted on checkout?)")


def _replace(name: str, data: bytes, anchor: bytes, replacement: bytes, expected: int) -> bytes:
    """`String.Replace(anchor, replacement)`, ordinal, all occurrences, refused unless `anchor` occurs `expected` times now."""
    found = data.count(anchor)
    if found != expected:
        raise DerivationError(f"{name}: anchor {anchor.decode('utf-8', 'replace')!r} found {found} times, expected {expected}")
    return data.replace(anchor, replacement)


def _read(directory: Path, relative: tuple[str, ...]) -> bytes:
    path = directory.joinpath(*relative)
    try:
        return path.read_bytes()
    except OSError as error:
        raise DerivationError(f"{'/'.join(relative)}: cannot read the vendored file {path} ({error})") from error


def _list_names(directory: Path, relative: str) -> list[str]:
    folder = directory.joinpath(*_UPSTREAM_ADDON, relative)
    try:
        # The script deletes `.uid` and `.import` files after copying; Godot writes them, upstream does not carry them.
        return sorted(entry.name for entry in folder.iterdir() if entry.name.rsplit(".", 1)[-1] not in ("uid", "import"))
    except OSError as error:
        raise DerivationError(f"{relative}: cannot list the vendored folder {folder} ({error})") from error


def _patch_reader(upstream: bytes) -> bytes:
    name = "tech3bsp_reader.gd"
    _check_text(name, upstream, lf_only=True)
    preloads = (
        b'const RuntimeBSPScene = preload("' + ADDON_PREFIX.encode() + b'/BSPScene.gd")\n'
        b'const RuntimeTech3Math = preload("' + ADDON_PREFIX.encode() + b'/reference_tech3_math.gd")\n'
    )
    data = _replace(name, upstream, b"class_name Tech3BSPReader\n", b"", 1)
    data = _replace(name, data, b"extends Node\n", b"extends Node\n" + preloads, 1)
    data = _replace(name, data, b"Tech3BSPReader.", b"RuntimeTech3Math.", 39)
    data = _replace(name, data, b"var bsp_scene: BSPScene", b"var bsp_scene: Node3D", 1)
    data = _replace(name, data, b"bsp_scene = BSPScene.new()", b"bsp_scene = RuntimeBSPScene.new()", 1)
    data = _replace(name, data, b"res://addons/tech3bsp/", ADDON_PREFIX.encode() + b"/", 6)
    return data


def _patch_scene(upstream: bytes) -> bytes:
    name = "BSPScene.gd"
    _check_text(name, upstream, lf_only=True)
    return _replace(name, upstream, b"class_name BSPScene extends Node3D", b"extends Node3D", 1)


def _patch_bridge_reader(template: bytes) -> bytes:
    name = "bsp_test_reader.gd.template"
    _check_text(name, template)
    data = _replace(name, template, b"extends Tech3BSPReader", b'extends "' + ADDON_PREFIX.encode() + b'/tech3bsp_reader.gd"', 1)
    data = _replace(name, data, b"res://bridge_materials.gd", (LANE_PREFIX + "/bridge_materials.gd").encode(), 1)
    # The script's third replacement. No line of the template names this path (checked 2026-10-09), so it rewrites
    # nothing; expecting zero means a template that starts to use the path is a decision, not an unseen change.
    data = _replace(name, data, b"res://addons/tech3bsp/examples/", (ADDON_PREFIX + "/examples/").encode(), 0)
    return data


def _patch_materials(source: bytes) -> bytes:
    name = "map_materials.gd"
    _check_text(name, source)
    crlf = source.count(b"class_name MapMaterials\r\n")
    lf = source.count(b"class_name MapMaterials\n")
    if crlf + lf != 1:
        raise DerivationError(f"{name}: anchor 'class_name MapMaterials' + newline found {crlf + lf} times, expected 1")
    data = _replace(name, source, b"class_name MapMaterials\r\n", b"", crlf)
    return _replace(name, data, b"class_name MapMaterials\n", b"", lf)


def derive_staged_files(vendor_dir, materials_source: bytes, template_source: bytes, *, math_newline: bytes = b"\r\n") -> dict[str, bytes]:
    """The staged lane's files as `{path relative to the lane: exact bytes}`; nothing is written.

    `vendor_dir` is `tools/content_importer/modules/maps/vendor/tech3bsp` (it holds `LICENSE` and `upstream/`).
    `materials_source` is `scripts/presentation/maps/map_materials.gd` and `template_source` is
    `tools/maps/bsp_test_reader.gd.template`, both as bytes. The result has 23 files: the patched reader and scene
    script, the generated math file, the example scenes and shaders copied unchanged, the bridge reader, the bridge
    materials, `entities.cfg`, `static_entity.tscn` and `TECH3BSP-LICENSE`. Loaders, scenarios and `manifest.json`
    are not part of it.

    `math_newline` is the line ending of `addons/tech3bsp/reference_tech3_math.gd`. The script writes a PowerShell
    here-string, which takes the line endings of the script file as it was checked out; the main checkout's copy was CRLF
    when the maps were staged, and the recorded `tool_math_sha256` is that of the CRLF file. The default reproduces
    today's lane. A fresh staging from an LF checkout (the repository's `.gitattributes` say `eol=lf`) writes LF, which
    is the other pinned hash; use `b"\\n"` once a re-key is taken anyway, so the file no longer depends on a checkout.
    The here-string has no line break after its last line, and neither does this.

    Raises `DerivationError` when a vendored file is missing, is not the expected bytes' shape, or an anchor occurs a
    different number of times than the script's pinned inputs have it.
    """
    if math_newline not in (b"\n", b"\r\n"):
        raise DerivationError(f"math_newline must be LF or CRLF, not {math_newline!r}")
    vendor = Path(vendor_dir)
    files: dict[str, bytes] = {}
    files[READER] = _patch_reader(_read(vendor, _UPSTREAM_ADDON + ("tech3bsp_reader.gd",)))
    files[SCENE] = _patch_scene(_read(vendor, _UPSTREAM_ADDON + ("BSPScene.gd",)))
    files[MATH] = math_newline.join(line.encode("utf-8") for line in _MATH_LINES)
    for folder, expected in (("examples", _EXAMPLES), ("shaders", _SHADERS)):
        names = _list_names(vendor, folder)
        if names != sorted(expected):
            raise DerivationError(f"addons/tech3bsp/{folder}: the vendored folder holds {names}, expected {sorted(expected)}")
        for file_name in names:
            files[f"addons/tech3bsp/{folder}/{file_name}"] = _read(vendor, _UPSTREAM_ADDON + (folder, file_name))
    files[BRIDGE_READER] = _patch_bridge_reader(template_source)
    files[BRIDGE_MATERIALS] = _patch_materials(materials_source)
    static_res = f"{LANE_PREFIX}/static_entity.tscn"
    files[ENTITIES] = (
        "[entities]\n"
        + "".join(f'{entity}="{static_res}"\n' for entity in ("func_breakable", "func_door", "func_door_rotating", "func_plat", "func_train", "func_static"))
    ).encode("utf-8")
    files[STATIC_ENTITY] = b'[gd_scene format=3]\n[node name="StaticMapEntity" type="Node3D"]\n'
    files[LICENSE] = _read(vendor, ("LICENSE",))
    return files


def manifest_resource_rows(files: dict[str, bytes]) -> dict:
    """The resource/hash rows `prepare_reference_maps.ps1` writes into `manifest.json`, in its key order.

    Keys: `reader_resource`, `reader_sha256`, `material_resource`, `material_sha256`, `tool_reader_resource`,
    `tool_reader_sha256`, `tool_scene_resource`, `tool_scene_sha256`, `tool_math_resource`, `tool_math_sha256`,
    `water_scene`, `slime_scene`, `lava_scene`, then `dependencies`: one `{resource, sha256}` row for each runtime file
    (the script's `$runtimeFiles`), sorted by full path ignoring case as `Sort-Object FullName` does. The script's other
    fields (`source_tool_*_sha256`, `tool_commit`, `catalog_path`, `maps`) are not derived from these files and are not
    part of this result.
    """
    missing = sorted(RUNTIME_FILES - files.keys())
    if missing:
        raise DerivationError(f"manifest rows need {missing}, which are not among the derived files")

    def res(relative: str) -> str:
        return f"{LANE_PREFIX}/{relative}"

    rows: dict = {}
    for resource_key, hash_key, relative in (
        ("reader_resource", "reader_sha256", BRIDGE_READER),
        ("material_resource", "material_sha256", BRIDGE_MATERIALS),
        ("tool_reader_resource", "tool_reader_sha256", READER),
        ("tool_scene_resource", "tool_scene_sha256", SCENE),
        ("tool_math_resource", "tool_math_sha256", MATH),
    ):
        rows[resource_key] = res(relative)
        rows[hash_key] = _sha256(files[relative])
    rows["water_scene"] = res(WATER_SCENE)
    rows["slime_scene"] = res(SLIME_SCENE)
    rows["lava_scene"] = res(LAVA_SCENE)
    rows["dependencies"] = [
        {"resource": res(relative), "sha256": _sha256(files[relative])}
        for relative in sorted(RUNTIME_FILES, key=lambda relative: relative.lower())
    ]
    return rows
