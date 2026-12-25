"""Build the engine reference ZIP that build_native.py turns into SmokinGunsContent.

The ZIP holds the compact release template as the worker engine, the worker pack and the map kit
built by the matching editor, the vendored BSP reader inputs and the notices. It writes a complete
reference_release.json beside the ZIP as pins.json and names what differs from the current pins.
With --pin it also replaces reference_release.json. --check says without an engine whether the
pinned ZIP was made from the files of this checkout.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent
for folder in (HERE, TOOLS, TOOLS / "content_importer/workers/godot", TOOLS / "content_importer/workers/godot/map_worker"):
    sys.path.insert(0, str(folder))
import build_native
import build_map_worker
import build_worker_pack
from content_importer.coordinator import process
from content_importer.modules.maps.bundle_key import normalised_bytes
from content_importer.modules.maps.kit_identity import kit_identity
from content_importer.modules.maps.navgraph import TOOL_FILES

REPO = build_native.REPO
NOTICES = REPO / "tools/release/notices"
COMPACT_NOTICES = NOTICES / "compact"
SHARED_NOTICES = ("SMOKINGUNS-LICENSE.txt", "SMOKINGUNS-NOTICE.txt", "TECH3BSP-LICENSE.txt")
GODOT_FILES = ("GODOT-LICENSE.txt", "GODOT-COPYRIGHT.txt")
VENDOR = REPO / "tools/content_importer/modules/maps/vendor/tech3bsp"
GENERATOR = REPO / "tools/release/godot_notices.gd"
SOURCE_PATHS = ("project.godot", "tools/content_importer/workers/godot", "tools/content_importer/modules/maps/vendor",
                "tools/maps/bsp_test_reader.gd.template", "tools/release/godot_notices.gd",
                *("tools/release/notices/" + name for name in SHARED_NOTICES), *TOOL_FILES)
LINE = re.compile(r"(\d+)\.(\d+)(?:\.(\d+))?\.([a-z0-9]+)\.([a-z_]+)\.([0-9a-f]{9})")
HEADER = re.compile(r"^Engine version: (.+), commit ([0-9a-f]{40})$", re.MULTILINE)
STAMP = (1980, 1, 1, 0, 0, 0)
PACK_SCRIPT = """extends SceneTree


func _initialize() -> void:
\tvar packer := PCKPacker.new()
\tvar ok: bool = packer.pck_start(OS.get_cmdline_user_args()[0]) == OK
\tfor name: String in ["project.godot", "main.tscn", "godot_notices.gd"]:
\t\tok = ok and packer.add_file("res://" + name, ProjectSettings.globalize_path("res://" + name)) == OK
\tquit(0 if ok and packer.flush() == OK else 1)
"""
NOTICES_PROJECT = {
    "project.godot": 'config_version=5\n\n[application]\n\nconfig/name="godot_notices"\nrun/main_scene="res://main.tscn"\n',
    "main.tscn": '[gd_scene load_steps=2 format=3]\n\n[ext_resource type="Script" path="res://godot_notices.gd" id="1"]\n\n'
                 '[node name="Main" type="Node"]\nscript = ExtResource("1")\n',
}


def version_string(line):
    match = LINE.fullmatch(line)
    build_native.require(match, f"not an engine version line: {line!r}")
    major, minor, patch, status, build, _ = match.groups()
    number = f"{major}.{minor}" + (f".{patch}" if patch and patch != "0" else "")
    return f"{number}-{status} ({build})"


def notice_engine(texts, line):
    headers = {HEADER.search(text.decode("utf-8")).groups() for text in texts}
    build_native.require(len(headers) == 1, "the two Godot notices name different engines")
    version, commit = headers.pop()
    build_native.require(version == version_string(line) and commit.startswith(line.rsplit(".", 1)[1]),
                         f"the Godot notices name {version} {commit}, the engine prints {line}")
    return {"line": line, "version": version, "commit": commit}


def godot_notices(template, editor, scratch, timeout):
    project = scratch / "notices-project"
    project.mkdir()
    for name, text in {**NOTICES_PROJECT, "pack.gd": PACK_SCRIPT}.items():
        (project / name).write_bytes(text.encode("utf-8"))
    (project / "godot_notices.gd").write_bytes(GENERATOR.read_bytes())
    child = scratch / "notices-child"
    output = child / "out"
    output.mkdir(parents=True)
    build_map_worker.run_editor(editor, project, ["--script", "res://pack.gd", "--", str(child / "game.pck")],
                                log=scratch / "notices-pack.log", timeout=timeout)
    shutil.copyfile(template, child / "game.exe")
    appdata = scratch / "notices-appdata"
    appdata.mkdir()
    result = process.run_child([child / "game.exe", "--headless", "--", output], cwd=child, timeout=timeout,
                               stdout_path=scratch / "notices.out.txt", stderr_path=scratch / "notices.err.txt",
                               env=process.child_environment({"APPDATA": str(appdata), "LOCALAPPDATA": str(appdata)}))
    build_native.require(result.returncode == 0 and not result.timed_out,
                         f"the template did not write the notices (exit {result.returncode})")
    return {name: (output / name).read_bytes() for name in GODOT_FILES}


def matched_engine(template, editor, scratch):
    private = build_map_worker.private_editor(editor, scratch / "editor")
    line = build_map_worker.engine_version(template, scratch)
    build_native.require(build_map_worker.engine_version(private, scratch) == line,
                         f"the editor and the template print different version lines ({line})")
    return private, line


def compact_notices(written, write):
    if write:
        COMPACT_NOTICES.mkdir(exist_ok=True)
        for name, data in written.items():
            (COMPACT_NOTICES / name).write_bytes(data)
    for name, data in written.items():
        path = COMPACT_NOTICES / name
        build_native.require(path.is_file() and path.read_bytes() == data,
                             f"{path} is not what the template writes; rerun with --write-notices and review the diff")
    return written


def uncommitted(paths):
    return subprocess.check_output(["git", "-C", REPO, "status", "--porcelain", "--", *paths], text=True).splitlines()


def stage_files(stage, template, worker_pack, notices):
    package = stage / build_native.PACKAGE
    worker = package / "runtime/godot"
    worker.mkdir(parents=True)
    shutil.copyfile(template, worker / "sg-content-worker.exe")
    shutil.copyfile(worker_pack, worker / "sg-content-worker.pck")
    for path in sorted(VENDOR.rglob("*")):
        if path.is_file() and "__pycache__" not in path.parts:
            target = package / "runtime/maps/vendor" / path.relative_to(VENDOR)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)
    licenses = package / "licenses"
    licenses.mkdir()
    for name in SHARED_NOTICES:
        shutil.copyfile(NOTICES / name, licenses / name)
    for name, data in notices.items():
        (licenses / name).write_bytes(data)


def file_rows(stage):
    rows = {}
    for path in sorted(stage.rglob("*")):
        if path.is_file():
            row = build_native.identity(path)
            rows[path.relative_to(stage).as_posix()] = {"bytes": row["size"], "sha256": row["sha256"]}
    return rows


def write_zip(target, name, stage, document):
    with zipfile.ZipFile(target, "x") as archive:
        entries = {build_native.REFERENCE_MANIFEST: build_native.json_bytes(document, sorted_keys=True)}
        for relative in sorted([*document["files"], *entries]):
            info = zipfile.ZipInfo(f"{name}/{relative}", STAMP)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            with archive.open(info, "w") as output:
                if relative in entries:
                    output.write(entries[relative])
                else:
                    with (stage / relative).open("rb") as source:
                        shutil.copyfileobj(source, output, 1024 * 1024)


def input_row(path):
    data = normalised_bytes(path.as_posix(), path.read_bytes())
    return {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def inputs_digest():
    """One hash over every file of this checkout that the ZIP is made from, apart from the two engine programs.

    Comments and blank lines that `normalised_bytes` drops (scripts, .cfg files, shaders) do not count: the pinned ZIP
    still behaves the same."""
    names = set(build_map_worker.code_closure(REPO)["files"])
    for name in (*SOURCE_PATHS, COMPACT_NOTICES.relative_to(REPO).as_posix()):
        path = REPO / name
        found = path.rglob("*") if path.is_dir() else [path]
        names |= {file.relative_to(REPO).as_posix() for file in found if file.is_file() and "__pycache__" not in file.parts}
    return build_native.package_digest({name: input_row(REPO / name) for name in names})


def pins_for(document, rows, archive_sha256, identity, linux_engine, inputs):
    kit = build_native.kit_rows(rows)
    return {
        "schema": build_native.PINS_SCHEMA,
        "reference": {"name": document["name"], "archive_sha256": archive_sha256},
        "engine": {**document["engine"], **rows[build_native.WORKER_EXE]},
        "linux_engine": linux_engine,
        "worker_pack": rows[build_native.WORKER_PCK],
        "kit": {
            "source_identity": document["maps_kit"]["kit_identity"],
            "identity": identity,
            "manifest": rows[build_native.KIT_META],
            "files": len(kit),
            "bytes": sum(row["size"] for row in kit),
        },
        "vendor_digest": build_native.vendor_digest(rows),
        "inputs_digest": inputs,
    }


def differences(pins, current):
    return sorted(key for key in pins if pins[key] != current.get(key))


def derived_pins(archive_path, scratch):
    with archive_path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    with zipfile.ZipFile(archive_path) as archive:
        name = archive.namelist()[0].split("/")[0]
        document, entries = build_native.reference_members(archive, name)
        package = scratch / "package"
        rows = build_native.stage_package(archive, document, entries, package)
    identity = kit_identity(package / build_native.KIT_DIR)
    return pins_for(document, rows, digest, identity, build_native.PINS["linux_engine"], inputs_digest())


def build(args):
    (REPO / "work").mkdir(exist_ok=True)
    out = build_native.output_path(args.out)
    template, editor = args.template.resolve(strict=True), args.editor.resolve(strict=True)
    out.mkdir()
    (out / ".gdignore").write_bytes(b"")
    scratch = Path(tempfile.mkdtemp(prefix="sg-reference-", dir=out))
    private, line = matched_engine(template, editor, scratch)
    notices = compact_notices(godot_notices(template, private, scratch, args.timeout), args.write_notices)
    engine = notice_engine(notices.values(), line)
    pack = build_worker_pack.build_pack(private, scratch / "worker", args.timeout)
    stage = scratch / "stage"
    stage_files(stage, template, pack["path"], notices)
    kit_dir = stage / build_native.PACKAGE / build_native.KIT_DIR
    kit = build_map_worker.build_kit(kit_dir, repo_root=REPO, godot_editor=editor, timeout=args.timeout)
    build_native.require(kit["engine_editor"] == line, f"the kit was built by {kit['engine_editor']}, not {line}")
    changed = [] if args.allow_dirty else uncommitted([*SOURCE_PATHS, *kit["code_files"]])
    build_native.require(not changed, f"the reference inputs have uncommitted changes: {changed}")
    document = {
        "schema": build_native.REFERENCE_SCHEMA,
        "name": args.name,
        "engine": engine,
        "maps_kit": {"engine_editor": line, "kit_identity": kit_identity(kit_dir)},
        "files": file_rows(stage),
    }
    archive = out / (args.name + ".zip")
    write_zip(archive, args.name, stage, document)
    pins = derived_pins(archive, scratch)
    shutil.rmtree(scratch)
    (out / "pins.json").write_bytes(build_native.json_bytes(pins))
    print(json.dumps({"archive": str(archive), "pins": pins, "differs": differences(pins, build_native.PINS)}, indent=2))
    if args.pin:
        build_native.PINS_PATH.write_bytes(build_native.json_bytes(pins))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    for name in ("template", "editor", "out"):
        parser.add_argument("--" + name, type=Path, required="--check" not in sys.argv)
    parser.add_argument("--check", action="store_true", help="only compare this checkout with reference_release.json")
    parser.add_argument("--name", default=build_native.PINS["reference"]["name"])
    parser.add_argument("--timeout", type=float, default=600.0)
    parser.add_argument("--write-notices", action="store_true")
    parser.add_argument("--allow-dirty", action="store_true")
    parser.add_argument("--pin", action="store_true", help="write the new pins to reference_release.json")
    args = parser.parse_args()
    if not args.check:
        return build(args)
    build_native.require(inputs_digest() == build_native.PINS["inputs_digest"],
                         "reference_release.json names a reference ZIP made from other files; build it again with --pin")
    print("reference_release.json matches this checkout")


if __name__ == "__main__":
    main()
