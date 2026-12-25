#!/usr/bin/env python3
"""Build the map-worker kit: everything of a staged map-worker root that does not depend on the user's files (I06, slice 2).

    python build_map_worker.py --out <empty dir> [--repo-root <checkout>] [--godot <editor exe or folder>]

A release export template cannot run a script by path (`--script`, `--path` and `--main-pack` do not exist in it), so a map is baked by a
LOOSE PROJECT: a folder holding the template, `project.binary`, the game's code as text, `.godot/global_script_class_cache.cfg`, the
inputs under their `res://` layout, and receiving the outputs. The kit is the part of that folder the user's files do not touch:

    scripts/ scenes/ config/ tools/maps/   the game code the bake reaches, byte-identical to the repository's (the bundle key hashes it)
    sg_map_worker/*.gd                      the entry points: main loops that extend the bake tool, the light-grid tool, a comparison tool, the
                                            pack writer (`PCKPacker`) and the consumer-root load
    .godot/global_script_class_cache.cfg    made by an editor run on a code-only root; the template cannot make it and needs it
    project.binary                          the game's settings, the custom feature `editor`, a project name of its own, the default entry
    project.consumer.binary                 the same settings WITHOUT the feature `editor` and with the load entry: what `stage_consumer_root` installs
                                            as `project.binary`, so that `OS.has_feature("editor")` is false as in a shipped game
    sg_map_worker/map_nav_check_loop.gd     (one of the entry points above) the navigation graph's engine check, `tools/maps/navgraph_engine_check.gd`
    sg_map_worker/navtools/*.py             the five Python navigation tools (`navgraph.TOOL_FILES`, flat, byte for byte): a packaged importer needs no checkout
    sg_map_worker/kit.json                  the manifest of all of the above (written last; it lists every other file). It also holds what
                                            `modules/maps/kit_identity.py` hashes in place of the files the editor writes: the sha256 of the two derived
                                            settings texts (`settings_sha256`) and of the two export preset files (`preset_sha256`)

How the code set is chosen. The roots are the two tools the worker runs plus the six files `tests/maps/map_bundle_key_test.gd` starts its
walk from, plus the navigation engine check and the game's start checks of a map pack (see CLOSURE_ROOTS). From them the build follows every `res://` reference under `scripts/`, `scenes/`, `materials/`, `tools/` and `addons/` (the
test's walk), records `config/` files without following them, and also follows every script reached only through a `class_name` identifier
(a template resolves those through the class cache, so the file has to be there). A script that LOADS an imported resource (an image, a sound, a
model, a font: the literal is the argument of `preload(` or `load(`) refuses the build: the template cannot load one without `.godot/imported` and
the kit does not paper over that by shipping a copy of it. A name that only sits in a table nothing loads (the speaker bank's 75 sound names) is
recorded in the manifest as `imported_names` and does not refuse. Measured on the tree at bfe40049 (2026-10-09): the closure is 76 files, 996,837 bytes (the whole kit lists 84 files,
about 1.05 MB, with the wrappers, the class cache, `project.binary` and the template), against the 9.3 MB of the whole of `scripts/`, `scenes/`,
`config/` and `tools/maps/` the first experiment used; the numbers move with the code. Every path of `MapBundleFormat.BAKE_SOURCES` is in it (a
test checks that).

Why `project.binary`. A custom feature tag is the one way to give a template the feature `editor`, and only an export writes the tag, into
`project.binary` (`_custom_features`). `MapArena.load_into` refuses a map load that would fall back to the live import (`OS.has_feature("editor")`
false) with `bundle_required_in_build_<reason>`, `<reason>` being the bundle's refusal or `_bundle_not_tried_reason()` (REL-013, d5b9efd9); a bake
is that live import, so a template without the tag bakes nothing and says `bundle_required_in_build_allow_bundle_off`. The binary is produced by the editor's `--export-pack` from a scratch project holding the derived settings and the
preset `project_binary_preset.cfg`; no export template is involved. It replaces `project.godot` entirely, so it carries every setting the
game's `project.godot` has except the autoloads (they would need game files) and `run/main_scene`.

One kit, several entry points. The entry point is `application/run/main_loop_type`, a global class. A dispatching main loop is not possible
without editing the tools (they are `SceneTree` scripts that act in `_initialize`/`_init`, so their class is the main loop). The kit's
`project.binary` names the bake loop; a run for another entry point writes `override.cfg` into the root (see staging.py), which a template
reads from its own folder. Determinism: the file set, sizes and hashes of everything copied from the repository are a function of the
repository; the class cache and `project.binary` are written by the editor and are checked for stability by the tests, not guaranteed.

Standard library plus the importer's own `process` and `prune` helpers.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from typing import Any, Iterable

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parents[3]
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from content_importer.coordinator import process, prune  # noqa: E402
from content_importer.modules.maps import navgraph  # noqa: E402

KIT_SCHEMA = "sg.content.map_worker_kit/1"
WORKER_DIR = "sg_map_worker"
MANIFEST_PATH = f"{WORKER_DIR}/kit.json"
CACHE_PATH = ".godot/global_script_class_cache.cfg"
PROJECT_BINARY = "project.binary"
CONSUMER_BINARY = "project.consumer.binary"
PROJECT_NAME = "SG Content Map Worker"  # its own user:// (the run also points APPDATA into the root, see staging.py)
DEFAULT_ENTRY = "bake"
# A template that is given no main scene stops with "Can't run project: no main scene defined" and then never exits, even when the main loop
# is a script class. The scene is an empty node; the tools run from the main loop and quit.
MAIN_SCENE = f"res://{WORKER_DIR}/idle.tscn"

# name -> the global class the wrapper declares, the wrapper's file in the kit, the tool it extends (None: standalone).
ENTRY_POINTS: dict[str, dict[str, Any]] = {
    "bake": {"class_name": "SgMapWorkerBake", "script": f"{WORKER_DIR}/map_bake_loop.gd", "tool": "tools/maps/map_bundle_tool.gd", "arguments": "bakeall <id,id,...> <collision|play>"},
    "light_grid": {"class_name": "SgMapWorkerLightGrid", "script": f"{WORKER_DIR}/map_light_grid_loop.gd", "tool": "tools/maps/light_grid_tool.gd", "arguments": "write <id,id,...>"},
    "probe": {"class_name": "SgMapWorkerProbe", "script": f"{WORKER_DIR}/map_probe_loop.gd", "tool": None, "arguments": "(none)"},
    "compare": {"class_name": "SgMapWorkerCompare", "script": f"{WORKER_DIR}/map_compare_loop.gd", "tool": None, "arguments": "a=<.mapbundle> b=<.mapbundle> scene_a=<.scene.res> scene_b=<.scene.res> [mask=<key,key>] [sharing=ignore] [auto_names=ignore]"},
    "pack": {"class_name": "SgMapWorkerPack", "script": f"{WORKER_DIR}/map_pack_loop.gd", "tool": None, "arguments": "out=<abs .pck> maps=<id,id,...> listing=<abs .json> [profiles=play,collision]"},
    "load": {"class_name": "SgMapWorkerLoad", "script": f"{WORKER_DIR}/map_load_loop.gd", "tool": None, "arguments": "pack=<abs .pck> maps=<id,id,...> [profiles=collision,play] [record=<abs bake_record.json>]"},
    "nav_check": {"class_name": "SgMapWorkerNavCheck", "script": f"{WORKER_DIR}/map_nav_check_loop.gd", "tool": "tools/maps/navgraph_engine_check.gd",
                  "arguments": "(none; the environment: SMOKING_NAV_MAP=<id>, SMOKING_NAV_GRAPH=<res:// raw graph>, SMOKING_NAV_ENGINE_OUT=<res:// engine .json>, [SMOKING_NAV_DOORS=0])"},
}
CONSUMER_ENTRY = "load"
NAVTOOLS_DIR = f"{WORKER_DIR}/navtools"  # the Python navigation tools (`navgraph.TOOL_FILES`, flat), so that a packaged importer needs no checkout

# The walk starts here. The key test (tests/maps/map_bundle_key_test.gd) starts from `MapBundleFormat.CLOSURE_ROOTS`: the format, the bake tool, the texture
# store, the bundle reader, `map_arena.gd` and `map_materials.gd` (six files, all in the list below). The worker adds two roots of its own, the light-grid
# tool and `map_light_grid.gd`. The last root, the navigation engine check (`nav_check`), is NOT a root of the key test either: it widens the walk by 27
# files (the capture driver, the speaker bank, the content resolver, the round-reset rules ...), none of them a bake source, so the bundle key does not
# see them; they are in the kit because a template must compile every `preload` of a script it runs. The last two roots are the start checks of a generation's map
# pack (`map_pack_checks.gd`, with `map_bake_record.gd` behind it) and the game's own format constants (`map_game_format.gd`): the `load` entry point runs both
# on the pack it mounts, `load()`ing the second by path, which no walk from the roots above would find. Neither is referenced from `scripts/adapters/maps/`,
# so no bake source is behind them either.
CLOSURE_ROOTS: tuple[str, ...] = (
    "tools/maps/map_bundle_tool.gd",
    "tools/maps/light_grid_tool.gd",
    "scripts/adapters/maps/map_bundle_format.gd",
    "scripts/adapters/maps/map_texture_store.gd",
    "scripts/adapters/maps/map_bundle_reader.gd",
    "scripts/adapters/maps/map_arena.gd",
    "scripts/presentation/maps/map_materials.gd",
    "scripts/adapters/maps/map_light_grid.gd",
    "tools/maps/navgraph_engine_check.gd",
    "scripts/adapters/content/map_pack_checks.gd",
    "scripts/adapters/release/map_game_format.gd",
)
# The test's REFERENCE_PATTERN, FOLLOWED_PREFIXES and RECORDED_PREFIXES.
_REFERENCE = re.compile(r"res://[A-Za-z0-9_./\-]+")
# A script LOADS a resource when the literal is the argument of `preload(`, `load(` or `ResourceLoader.load(` (comments are stripped first). A name that
# sits in a table nothing loads in this run is only recorded (`imported_names`).
_LOAD_CALL = re.compile(r"""\b(?:preload|load)\s*\(\s*["'](res://[A-Za-z0-9_./\-]+)["']""")
_CODE_SUFFIXES = (".gdshaderinc", ".gdshader", ".tscn", ".tres", ".material", ".gd")
_FOLLOWED = ("scripts/", "scenes/", "materials/", "tools/", "addons/")
_RECORDED = ("config/",)
_TEXT_SUFFIXES = (".gd", ".tscn", ".tres", ".gdshader", ".gdshaderinc")
# What the template can only load from `.godot/imported`.
_IMPORTED_SUFFIXES = (".png", ".jpg", ".jpeg", ".webp", ".svg", ".tga", ".bmp", ".exr", ".hdr", ".wav", ".ogg", ".mp3", ".glb", ".gltf", ".obj", ".fbx", ".ttf", ".otf", ".woff", ".woff2", ".fnt")
_CLASS_NAME = re.compile(r"^class_name\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
_IDENTIFIER = re.compile(r"\b[A-Z][A-Za-z0-9_]*\b")
_CLASS_SCAN_DIRS = ("scripts", "tools", "addons")
_SKIP_PARTS = {"content_importer", ".godot", "work", "tests"}
_DROP_SECTIONS = {"autoload", "editor_plugins"}


class KitError(Exception):
    """The kit cannot be built; the message names what was missing or unexpected."""


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


# -- the code closure ----------------------------------------------------------------------------------------------------------


def _strip_comment(line: str) -> str:
    """The code part of a GDScript line: everything before a `#` that is not inside a string."""
    quote = ""
    index = 0
    while index < len(line):
        char = line[index]
        if quote:
            if char == "\\":
                index += 1
            elif char == quote:
                quote = ""
        elif char in "\"'":
            quote = char
        elif char == "#":
            return line[:index]
        index += 1
    return line


def _class_table(repo_root: Path) -> dict[str, list[str]]:
    table: dict[str, list[str]] = {}
    for directory in _CLASS_SCAN_DIRS:
        base = repo_root / directory
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.gd")):
            relative = path.relative_to(repo_root)
            if _SKIP_PARTS & set(relative.parts):
                continue
            text = path.read_text(encoding="utf-8", errors="replace")
            for match in _CLASS_NAME.finditer(text):
                table.setdefault(match.group(1), []).append(relative.as_posix())
    return table


def code_closure(repo_root: Path, roots: Iterable[str] = CLOSURE_ROOTS) -> dict[str, Any]:
    """The files the roots reach. Returns `{"files": [...], "unresolved": [...], "external": {...}, "by_class_name": {...}}`.

    `files` are repository-relative POSIX paths of existing files; `unresolved` are followed references to files that do not exist;
    `external` maps every other `res://` path the closure names (the data lanes, mostly) to the files that name it.
    `imported_names` maps a script to the imported resources (images, sounds, models, fonts) it names in code without loading them
    (a table of sound names, say): the kit does not load them, and says what it names. Raises `KitError` for a script that LOADS an imported
    resource (the literal is the argument of `preload(` / `load(` / `ResourceLoader.load(`), for any reference to one in a file that is not a GDScript
    (a scene or resource file names what it loads), and for a class name declared by two scripts.
    """
    classes = _class_table(repo_root)
    clashes = {name: paths for name, paths in classes.items() if len(paths) > 1}
    if clashes:
        raise KitError(f"a class_name is declared by more than one script: {clashes}")
    seen: set[str] = set()
    unresolved: list[str] = []
    external: dict[str, set[str]] = {}
    by_class: dict[str, str] = {}
    imported: dict[str, set[str]] = {}
    pending = list(roots)
    while pending:
        relative = pending.pop()
        if relative in seen:
            continue
        seen.add(relative)
        path = repo_root / relative
        if not path.is_file():
            seen.discard(relative)
            unresolved.append(relative)
            continue
        if relative.startswith(_RECORDED[0]) or not relative.endswith(_TEXT_SUFFIXES):
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        code = "\n".join(_strip_comment(line) for line in text.splitlines()) if relative.endswith(".gd") else text
        loaded = {found.group(1)[len("res://"):].rstrip(".") for found in _LOAD_CALL.finditer(code)} if relative.endswith(".gd") else set()
        named = {found.group(0)[len("res://"):].rstrip(".") for found in _REFERENCE.finditer(code)}
        for match in _REFERENCE.finditer(text):
            reference = match.group(0)[len("res://"):].rstrip(".")
            if reference.endswith(_IMPORTED_SUFFIXES):
                if not relative.endswith(".gd") or reference in loaded:
                    raise KitError(f"{relative} loads the imported resource res://{reference}; the template cannot load it without .godot/imported")
                if reference in named:  # in code, not only in a comment, and not loaded: recorded
                    imported.setdefault(relative, set()).add(reference)
                continue
            followed = reference.startswith(_FOLLOWED) and reference.endswith(_CODE_SUFFIXES)
            recorded = reference.startswith(_RECORDED) and reference.endswith((".cfg", ".json"))
            if followed:
                pending.append(reference)
            elif recorded:
                pending.append(reference)  # recorded, not scanned (see the endswith check above)
            else:
                external.setdefault(reference, set()).add(relative)
        if relative.endswith(".gd"):
            code = "\n".join(_strip_comment(line) for line in text.splitlines())
            for identifier in sorted(set(_IDENTIFIER.findall(code))):
                for target in classes.get(identifier, ()):
                    if target != relative and target not in seen:
                        by_class.setdefault(target, f"{relative} uses {identifier}")
                        pending.append(target)
    return {
        "files": sorted(seen),
        "unresolved": sorted(set(unresolved)),
        "external": {key: sorted(value) for key, value in sorted(external.items())},
        "by_class_name": dict(sorted(by_class.items())),
        "imported_names": {key: sorted(f"res://{name}" for name in value) for key, value in sorted(imported.items())},
    }


# -- the project settings ------------------------------------------------------------------------------------------------------


def derive_project_godot(game_text: str, main_loop_class: str = ENTRY_POINTS[DEFAULT_ENTRY]["class_name"]) -> str:
    """The worker's `project.godot` text from the game's: every section but the autoloads and editor plugins, a name of its own, an empty main scene,
    and `application/run/main_loop_type` naming the default entry point. Comment lines are dropped."""
    sections: list[tuple[str, list[str]]] = []
    for raw in game_text.splitlines():
        line = raw.strip()
        if not line or line.startswith(";"):
            continue
        if line.startswith("[") and line.endswith("]"):
            sections.append((line[1:-1], []))
        elif sections:
            sections[-1][1].append(line)
        elif not line.startswith("config_version"):
            raise KitError(f"project.godot: a setting before any section: {line!r}")
    out = ["; Map worker project (generated by build_map_worker.py from the game's project.godot). Do not edit.", "", "config_version=5", ""]
    found_application = False
    for name, lines in sections:
        if name in _DROP_SECTIONS:
            continue
        if name == "application":
            found_application = True
            lines = [line for line in lines if not line.startswith(("config/name=", "run/main_scene=", "run/main_loop_type="))]
            lines = [f'config/name="{PROJECT_NAME}"', f'run/main_scene="{MAIN_SCENE}"', f'run/main_loop_type="{main_loop_class}"'] + lines
        out.append(f"[{name}]")
        out.append("")
        out.extend(lines)
        out.append("")
    if not found_application:
        out += ["[application]", "", f'config/name="{PROJECT_NAME}"', f'run/main_scene="{MAIN_SCENE}"', f'run/main_loop_type="{main_loop_class}"', ""]
    return "\n".join(out)


# -- running the editor --------------------------------------------------------------------------------------------------------


def find_editor(explicit: str | os.PathLike[str] | None) -> Path:
    """The editor binary: `explicit` (a file or a folder holding `Godot_v*_win64.exe`), else the one `build_worker_pack` finds."""
    sys.path.insert(0, str(HERE.parent))
    try:
        import build_worker_pack  # noqa: E402
    finally:
        sys.path.pop(0)
    found = build_worker_pack.find_godot_editor(explicit)
    if found is None:
        raise KitError("no Godot editor found (use --godot or SMOKING_GODOT)")
    return Path(found)


def private_editor(editor: Path, folder: Path) -> Path:
    """The editor and its console wrapper hard-linked (copied when linking fails) into `folder` beside an empty `._sc_`, so that the
    editor's own data (`editor_data`) is written there and not beside the original or in the user's profile. Returns the exe to run."""
    folder.mkdir(parents=True, exist_ok=True)
    names = {editor.name}
    for sibling in editor.parent.glob("Godot_v*_win64*.exe"):
        names.add(sibling.name)
    for name in sorted(names):
        source, target = editor.parent / name, folder / name
        try:
            os.link(source, target)
        except OSError:
            target.write_bytes(source.read_bytes())
    (folder / "._sc_").write_bytes(b"")
    return folder / editor.name


def run_editor(exe: Path, project: Path, arguments: list[str], *, log: Path, timeout: float) -> process.ChildResult:
    """`exe --headless --path <project> --log-file <log> <arguments>`; raises `KitError` on a timeout, a nonzero exit or a SCRIPT ERROR."""
    # APPDATA points into the scratch folder, so the project's user:// (the editor writes `objectdb_snapshots` there) is not the user's profile.
    appdata = log.parent / "appdata"
    appdata.mkdir(exist_ok=True)
    result = process.run_child(
        [exe, "--headless", "--path", project, "--log-file", log, *arguments],
        cwd=project, timeout=timeout, stdout_path=log.with_suffix(".stdout.txt"), stderr_path=log.with_suffix(".stderr.txt"),
        env=process.child_environment({"APPDATA": str(appdata)}),
    )
    text = log.read_text(encoding="utf-8", errors="replace") if log.is_file() else ""
    if result.timed_out:
        raise KitError(f"the editor did not finish in {timeout:.0f} s: {arguments}")
    if result.returncode != 0:
        raise KitError(f"the editor exited {result.returncode}: {arguments}\n{text[-1500:]}")
    if "SCRIPT ERROR" in text:
        raise KitError(f"the editor logged SCRIPT ERROR: {arguments}\n{text[-1500:]}")
    return result


def engine_version(exe: Path, scratch: Path) -> str:
    """The engine's version string (`--version`), for the manifest. Works for an editor and for a template."""
    out = scratch / f"version-{exe.stem}.txt"
    result = process.run_child([exe, "--version"], cwd=scratch, timeout=60, stdout_path=out, stderr_path=scratch / f"version-{exe.stem}.err.txt")
    text = out.read_text(encoding="utf-8", errors="replace").strip() if out.is_file() else ""
    if result.returncode != 0 or not text:
        raise KitError(f"{exe.name} --version gave exit {result.returncode} and {text!r}")
    return text.splitlines()[-1].strip()


# -- the kit -------------------------------------------------------------------------------------------------------------------


def _write(root: Path, relative: str, data: bytes) -> None:
    target = root.joinpath(*relative.split("/"))
    target.parent.mkdir(parents=True, exist_ok=True)
    with open(target, "xb") as stream:
        stream.write(data)


def _file_rows(root: Path, skip: set[str]) -> list[dict[str, Any]]:
    rows = []
    for path in sorted(root.rglob("*")):
        if path.is_file():
            relative = path.relative_to(root).as_posix()
            if relative not in skip:
                data = path.read_bytes()
                rows.append({"path": relative, "size": len(data), "sha256": sha256_bytes(data)})
    return rows


def export_project_binary(editor: Path, work: Path, name: str, settings: str, preset: str, timeout: float) -> bytes:
    """`project.binary` of a scratch project holding `settings` and the export preset file `preset` of this folder (the editor's `--export-pack`
    writes it, with the preset's custom features, into the zip; no export template is involved)."""
    folder = work / name
    folder.mkdir()
    (folder / "project.godot").write_bytes(settings.encode("utf-8"))
    (folder / "export_presets.cfg").write_bytes((HERE / preset).read_bytes())
    (folder / "x.gd").write_bytes(b"extends Node\n")
    archive = work / f"out-{name}" / "p.zip"
    archive.parent.mkdir()
    run_editor(editor, folder, ["--export-pack", "MapWorker", archive], log=work / f"{name}.log", timeout=timeout)
    with zipfile.ZipFile(archive) as bundle:
        binary = bundle.read("project.binary")
    if not binary.startswith(b"ECFG"):
        raise KitError(f"the exported {name} project.binary does not start with ECFG")
    return binary


def build_kit(out_dir: str | os.PathLike[str], *, repo_root: str | os.PathLike[str], godot_editor: str | os.PathLike[str] | None, timeout: float = 240.0) -> dict[str, Any]:
    """Build the kit in `out_dir` (absent or empty) from the repository at `repo_root` with the editor `godot_editor`. Returns the manifest,
    which is also written to `sg_map_worker/kit.json`. Raises `KitError` (and leaves `out_dir` for inspection) when anything is missing."""
    repo = Path(repo_root).resolve()
    out = Path(out_dir)
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        raise KitError(f"the kit folder is not empty: {out}")
    out.mkdir(parents=True, exist_ok=True)
    editor = find_editor(godot_editor)
    closure = code_closure(repo)
    for relative in closure["files"]:
        _write(out, relative, (repo / relative).read_bytes())
    wrappers = sorted(list(HERE.glob("*.gd")) + list(HERE.glob("*.tscn")))
    for path in wrappers:
        _write(out, f"{WORKER_DIR}/{path.name}", path.read_bytes())
    # Not game code: the template the staged `bsp_test_reader.gd` is derived from (staging.py reads it from the kit, not from a checkout).
    _write(out, f"{WORKER_DIR}/bsp_test_reader.gd.template", (repo / "tools/maps/bsp_test_reader.gd.template").read_bytes())
    for name, entry in ENTRY_POINTS.items():
        if not (out / entry["script"]).is_file():
            raise KitError(f"entry point {name}: {entry['script']} is missing from {HERE}")
    # The Python navigation tools, flat, byte for byte (`navgraph.stage_tools`); `navgraph.builder_digest` of this folder is the builder's identity.
    try:
        navgraph.stage_tools(out / NAVTOOLS_DIR, repo_root=repo)
    except navgraph.NavgraphError as error:
        raise KitError(f"the navigation tools cannot be copied: {error}") from error
    settings = derive_project_godot((repo / "project.godot").read_text(encoding="utf-8"))
    work = Path(tempfile.mkdtemp(prefix="sg-mapkit-"))
    try:
        private = private_editor(editor, work / "editor")
        version = engine_version(private, work)
        # 1. the class cache: an editor scan of a code-only root.
        scan = work / "scan"
        scan.mkdir()
        for path in sorted(out.rglob("*")):
            if path.is_file():
                target = scan / path.relative_to(out)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(path.read_bytes())
        (scan / "project.godot").write_bytes(settings.encode("utf-8"))
        run_editor(private, scan, ["--editor", "--quit"], log=work / "scan.log", timeout=timeout)
        cache = scan / ".godot" / "global_script_class_cache.cfg"
        if not cache.is_file():
            raise KitError("the editor wrote no global_script_class_cache.cfg")
        cache_bytes = cache.read_bytes()
        for name, entry in ENTRY_POINTS.items():
            if f'"class": &"{entry["class_name"]}"'.encode() not in cache_bytes:
                raise KitError(f"the class cache does not list {entry['class_name']}")
        if b"\r" in cache_bytes or re.search(rb"(?<![A-Za-z])[A-Za-z]:[/\\]", cache_bytes):
            raise KitError("the class cache has a carriage return or a drive path in it")
        _write(out, CACHE_PATH, cache_bytes)
        # 2. project.binary: an export-pack of a scratch project that carries the settings and the custom feature.
        binary = export_project_binary(private, work, "pack", settings, "project_binary_preset.cfg", timeout)
        if b"editor" not in binary:
            raise KitError("the exported project.binary does not look like one carrying the custom feature")
        _write(out, PROJECT_BINARY, binary)
        # 3. project.consumer.binary: the same settings with the load entry and no custom feature, for a root that must behave as a shipped game does.
        consumer_settings = derive_project_godot((repo / "project.godot").read_text(encoding="utf-8"), ENTRY_POINTS[CONSUMER_ENTRY]["class_name"])
        consumer = export_project_binary(private, work, "consumer", consumer_settings, "project_binary_consumer_preset.cfg", timeout)
        # The two binaries are not byte-stable as far as the manifest promises, but their INPUTS are: the derived settings texts and the preset files.
        # `kit_identity` hashes these in place of the binaries.
        settings_sha256 = {"default": sha256_bytes(settings.encode("utf-8")), "consumer": sha256_bytes(consumer_settings.encode("utf-8"))}
        preset_sha256 = {"default": sha256_bytes((HERE / "project_binary_preset.cfg").read_bytes()),
                         "consumer": sha256_bytes((HERE / "project_binary_consumer_preset.cfg").read_bytes())}
        if b"_custom_features" in consumer:
            raise KitError("the consumer project.binary carries a custom feature")
        _write(out, CONSUMER_BINARY, consumer)
    finally:
        prune.remove_tree(work)
    manifest = {
        "schema": KIT_SCHEMA,
        "engine_editor": version,
        "default_entry": DEFAULT_ENTRY,
        "entry_points": ENTRY_POINTS,
        "custom_features": ["editor"],
        "consumer_binary": CONSUMER_BINARY,
        "consumer_custom_features": [],
        "consumer_entry": CONSUMER_ENTRY,
        "project_name": PROJECT_NAME,
        "code_roots": list(CLOSURE_ROOTS),
        "code_files": closure["files"],
        "by_class_name": closure["by_class_name"],
        "unresolved_references": closure["unresolved"],
        "external_references": closure["external"],
        "imported_names": closure["imported_names"],
        "navtools_dir": NAVTOOLS_DIR,
        "settings_sha256": settings_sha256,
        "preset_sha256": preset_sha256,
        "not_deterministic": [CACHE_PATH, PROJECT_BINARY, CONSUMER_BINARY],
        "files": _file_rows(out, set()),
    }
    # No build time in the manifest (I09 W85): a number that moves with the machine's load made the importer package's digest differ between two
    # builds of one tree. `main` times the build and prints it.
    with open(out / MANIFEST_PATH, "xb") as stream:
        stream.write((json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8"))
    return manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out", required=True, help="the kit folder (absent or empty)")
    parser.add_argument("--repo-root", default=str(HERE.parents[4]), help="the checkout the code is taken from (default: this one)")
    parser.add_argument("--godot", help="Godot editor binary (file or folder); default SMOKING_GODOT, tools/godot here, then the main checkout's")
    parser.add_argument("--timeout", type=float, default=240.0)
    args = parser.parse_args(argv)
    started = time.monotonic()
    try:
        manifest = build_kit(args.out, repo_root=args.repo_root, godot_editor=args.godot, timeout=args.timeout)
    except KitError as error:
        print(f"error: {error}", file=sys.stderr)
        return 4
    total = sum(row["size"] for row in manifest["files"])
    print(f"kit: {args.out}")
    print(f"files: {len(manifest['files'])}  bytes: {total}  engine: {manifest['engine_editor']}  seconds: {round(time.monotonic() - started, 2)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
