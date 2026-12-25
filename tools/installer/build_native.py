"""Assemble SmokinGunsContent from the pinned engine reference ZIP and the native Rust installer."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import zipfile

REPO = Path(__file__).resolve().parents[2]
PINS_PATH = Path(__file__).with_name("reference_release.json")
PINS_SCHEMA = "smoking.installer.reference_release/1"
REFERENCE_SCHEMA = "smoking.installer.reference/1"
REFERENCE_MANIFEST = "REFERENCE.json"
PACKAGE = "SmokinGunsContent/"
WORKER_EXE = "runtime/godot/sg-content-worker.exe"
WORKER_PCK = "runtime/godot/sg-content-worker.pck"
KIT_DIR = "runtime/maps/kit"
KIT_META = KIT_DIR + "/sg_map_worker/kit.json"
NAV_CHECKER = KIT_DIR + "/tools/maps/navgraph_engine_check.gd"
VENDOR_DIR = "runtime/maps/vendor/"
GODOT_NOTICES = ("licenses/GODOT-LICENSE.txt", "licenses/GODOT-COPYRIGHT.txt")
INSTALLER_EXE = "SmokinGunsContent.exe"
INSTALLER_MANIFEST = "manifest.json"
RUST_NOTICES = "licenses/RUST-NOTICES.zip"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_pins(path=PINS_PATH):
    pins = json.loads(Path(path).read_bytes())
    require(pins.get("schema") == PINS_SCHEMA, f"{path} is not a {PINS_SCHEMA} document")
    return pins


PINS = load_pins()


def identity(path):
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
        return {"size": os.fstat(stream.fileno()).st_size, "sha256": digest}


def json_bytes(document, *, sorted_keys=False):
    return (json.dumps(document, indent=2, sort_keys=sorted_keys, ensure_ascii=True) + "\n").encode("ascii")


def write_new(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("xb") as stream:
        stream.write(data)
    return {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def copy_file(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    with destination.open("xb") as output:
        shutil.copyfileobj(source, output, 1024 * 1024)
    return identity(destination)


def reparse(path):
    entry = path.lstat()
    return stat.S_ISLNK(entry.st_mode) or bool(getattr(entry, "st_file_attributes", 0) & 0x400)


def output_path(path):
    lane = REPO / "work"
    real_lane = lane.resolve(strict=True)
    parent = path.absolute().parent
    resolved_parent = parent.resolve(strict=True)
    require(parent == resolved_parent, "the output parent must resolve without following a link")
    require(not reparse(lane) and real_lane == lane, "the checkout work directory cannot be linked")
    require(resolved_parent.is_dir() and resolved_parent.is_relative_to(real_lane),
            f"the output must be a fresh directory inside {real_lane}")
    target = resolved_parent / path.name
    require(path.name not in {"", ".", ".."} and not os.path.lexists(target), "the output directory must be new")
    return target


def verify_executable(path):
    with path.open("rb") as stream:
        header = stream.read(64)
        require(len(header) == 64 and header[:2] == b"MZ", "the installer must be a Windows PE executable")
        pe = struct.unpack_from("<I", header, 60)[0]
        stream.seek(pe)
        require(stream.read(6) == b"PE\0\0\x64\x86", "the installer must target Windows x86_64")
    dump = shutil.which("dumpbin")
    if not dump:
        pattern = "Microsoft Visual Studio/*/*/VC/Tools/MSVC/*/bin/Hostx64/x64/dumpbin.exe"
        candidates = sorted(file for key in ("ProgramFiles", "ProgramFiles(x86)")
                            for file in Path(os.environ[key]).glob(pattern))
        require(candidates, "the MSVC import checker dumpbin.exe is required")
        dump = candidates[-1]
    listing = subprocess.check_output([dump, "/dependents", path])
    imports = {line.strip().lower().decode("ascii") for line in listing.splitlines()
               if line.strip().lower().endswith(b".dll")}
    allowed = {"kernel32.dll", "bcryptprimitives.dll", "oleaut32.dll", "ntdll.dll",
               "advapi32.dll", "user32.dll", "api-ms-win-core-synch-l1-2-0.dll"}
    require("kernel32.dll" in imports and imports <= allowed,
            f"missing or unexpected native dependencies: {sorted(imports - allowed)}")
    return sorted(imports)


def dependency_notices():
    root = Path(__file__).resolve().parent
    metadata = json.loads(subprocess.check_output([
        "cargo", "metadata", "--locked", "--offline", "--format-version", "1",
        "--filter-platform", "x86_64-pc-windows-msvc"], cwd=root))
    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    pending = [metadata["resolve"]["root"]]
    seen = set()
    files = {}
    index = []
    while pending:
        key = pending.pop()
        if key in seen:
            continue
        seen.add(key)
        pending.extend(dep["pkg"] for dep in nodes[key]["deps"]
                       if any(kind["kind"] != "dev" for kind in dep["dep_kinds"]))
        package = packages[key]
        if package["source"] is None:
            require(key in metadata["workspace_members"], "unrecognized path dependency")
            continue
        base = Path(package["manifest_path"]).parent
        label = package["name"] + "-" + package["version"]
        index.append(f"{label}  {package['license']}")
        notices = [path for path in base.iterdir() if path.is_file()
                   and path.name.lower().startswith(("license", "copying", "notice"))]
        require(notices, f"no license files for {label}")
        if package["name"] == "libz-ng-sys":
            notices.append(base / "src/zlib-ng/LICENSE.md")
        for notice in notices:
            files[label + "/" + notice.relative_to(base).as_posix()] = notice.read_bytes()
    sysroot = Path(subprocess.check_output(["rustc", "--print", "sysroot"], cwd=root, text=True).strip())
    rust = sysroot / "share/doc/rust"
    for notice in [rust / "COPYRIGHT-library.html", *sorted((rust / "licenses").glob("*.txt"))]:
        files["rust/" + notice.relative_to(rust).as_posix()] = notice.read_bytes()
    version = subprocess.check_output(["rustc", "--version"], cwd=root, text=True).strip()
    files["INDEX.txt"] = ("\n".join([version, *sorted(index)]) + "\n").encode()
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as archive:
        for path, contents in sorted(files.items()):
            require(contents, f"empty notice {path}")
            archive.writestr(zipfile.ZipInfo(path), contents, compress_type=zipfile.ZIP_DEFLATED)
    return data.getvalue()


def package_digest(rows):
    lines = [f"{path}\t{row['size']}\t{row['sha256']}\n" for path, row in sorted(rows.items())]
    return "sha256:" + hashlib.sha256("".join(lines).encode("utf-8")).hexdigest()


def navigation_scripts(source):
    base = b'res://scripts/adapters/maps/navgraph_navigation.gd'
    installed = "sg_map_worker/install_navigation.gd"
    first_pass = b"var one: Dictionary = conditional.pass_one(navigation)"
    require(source.count(base) == source.count(first_pass) == 1, "unexpected navigation entry point")
    checker = source.replace(base, b"res://" + installed.encode("ascii"))
    checker = checker.replace(first_pass, first_pass + b"\n\tnavigation.finish_static_pass()")
    script = Path(__file__).with_name("install_navigation.gd").read_bytes().replace(b"\r\n", b"\n")
    return {"tools/maps/navgraph_engine_check.gd": checker, installed: script}


def reduce_kit(meta_bytes, checker):
    meta = json.loads(meta_bytes)
    navtools = meta.pop("navtools_dir") + "/"
    original = meta["files"]
    meta["files"] = [row for row in original if not row["path"].startswith(navtools)]
    require(len(original) - len(meta["files"]) == 5, "the reference navtool list differs")
    scripts = navigation_scripts(checker)
    members = {KIT_DIR + "/" + row["path"] for row in meta["files"] if row["path"] not in scripts}
    meta["files"] = [row for row in meta["files"] if row["path"] not in scripts]
    for name, content in scripts.items():
        meta["files"].append({"path": name, "size": len(content), "sha256": hashlib.sha256(content).hexdigest()})
    meta["files"].sort(key=lambda row: row["path"])
    meta["code_files"] = sorted(set(meta["code_files"]) | scripts.keys())
    return json_bytes(meta, sorted_keys=True), members, scripts, KIT_DIR + "/" + navtools


def checked_relative(relative, label):
    parts = relative.split("/")
    require(all(part not in {"", ".", ".."} and not set(part) & {'\\', ':'} for part in parts),
            f"invalid {label} path {relative}")
    return relative


def reference_members(archive, name):
    prefix = name + "/"
    found = {}
    folded = set()
    for entry in archive.infolist():
        if entry.is_dir():
            continue
        require(entry.filename.startswith(prefix), f"unexpected reference entry {entry.filename}")
        relative = checked_relative(entry.filename.removeprefix(prefix), "reference")
        require(relative.casefold() not in folded, f"duplicate reference path {relative}")
        require(not stat.S_ISLNK(entry.external_attr >> 16), f"linked reference path {relative}")
        found[relative] = entry
        folded.add(relative.casefold())
    require(REFERENCE_MANIFEST in found, f"the reference archive has no {REFERENCE_MANIFEST}")
    document = json.loads(archive.read(found[REFERENCE_MANIFEST]))
    require(document.get("schema") == REFERENCE_SCHEMA and document.get("name") == name,
            f"{REFERENCE_MANIFEST} is not the {REFERENCE_SCHEMA} document of {name}")
    require(found.keys() == document["files"].keys() | {REFERENCE_MANIFEST},
            "the reference archive and its file manifest disagree")
    require(all(path.startswith(PACKAGE) for path in document["files"]), "a reference file lies outside the package")
    return document, found


def kept_member(relative, kit_members):
    if relative in {WORKER_EXE, WORKER_PCK} or relative in kit_members:
        return True
    return relative.startswith(("licenses/", VENDOR_DIR))


def stage_package(archive, document, entries, target):
    metadata, members, scripts, navtools = reduce_kit(archive.read(entries[PACKAGE + KIT_META]),
                                                      archive.read(entries[PACKAGE + NAV_CHECKER]))
    replaced = {KIT_META} | {KIT_DIR + "/" + name for name in scripts}
    target.mkdir()
    copied = {}
    for path, row in sorted(document["files"].items()):
        relative = path.removeprefix(PACKAGE)
        if not kept_member(relative, members):
            require(relative in replaced or relative.startswith(navtools), f"unexpected reference file {path}")
            continue
        with archive.open(entries[path]) as source:
            result = copy_file(source, target.joinpath(*relative.split("/")))
        require(result == {"size": row["bytes"], "sha256": row["sha256"]}, f"reference file differs: {path}")
        copied[relative] = result
    for name, content in scripts.items():
        relative = KIT_DIR + "/" + name
        copied[relative] = write_new(target.joinpath(*relative.split("/")), content)
    copied[KIT_META] = write_new(target.joinpath(*KIT_META.split("/")), metadata)
    return copied


def kit_rows(rows):
    return [row for name, row in rows.items() if name.startswith(KIT_DIR + "/")]


def vendor_digest(rows):
    return package_digest({path: row for path, row in rows.items() if path.startswith(VENDOR_DIR)})


def check_pins(document, rows, pins):
    engine = pins["engine"]
    require(document["engine"] == {key: engine[key] for key in ("line", "version", "commit")},
            "the reference engine is not the one reference_release.json pins")
    require(document["maps_kit"]["kit_identity"] == pins["kit"]["source_identity"], "the reference map kit differs")
    require(rows[WORKER_EXE] == {"size": engine["size"], "sha256": engine["sha256"]},
            "the worker engine does not match the reference pin")
    require(rows[WORKER_PCK] == pins["worker_pack"], "the worker pack does not match the reference pin")
    require(rows[KIT_META] == pins["kit"]["manifest"], "the reduced map kit manifest differs")
    kit = kit_rows(rows)
    require((len(kit), sum(row["size"] for row in kit)) == (pins["kit"]["files"], pins["kit"]["bytes"]),
            "the map kit file count or size differs from the pin")
    require(vendor_digest(rows) == pins["vendor_digest"], "the BSP reader inputs differ from the pin")
    require(all(path in rows for path in GODOT_NOTICES), "the reference carries no Godot notices")


def installer_manifest(document, rows, pins):
    kit = kit_rows(rows)
    line = pins["engine"]["line"]
    return {
        "schema": "sg.content.package_manifest/1",
        "package": "SmokinGunsContent",
        "launcher": {"kind": "rust-native"},
        "runtime": {"implementation": "rust", "architecture": "windows-x86_64"},
        "godot_worker": {"included": True, "exe": WORKER_EXE, "pck": WORKER_PCK, "engine_line": line,
                         "notices": list(GODOT_NOTICES)},
        "maps_kit": {
            "included": True, "dir": KIT_DIR, "template": WORKER_EXE, "engine_editor": line,
            "kit_identity": pins["kit"]["identity"], "files": len(kit), "bytes": sum(row["size"] for row in kit),
        },
        "reference_release": {
            "name": document["name"],
            "archive_sha256": pins["reference"]["archive_sha256"],
            "maps_kit_identity": document["maps_kit"]["kit_identity"],
        },
        "fixture_modules": False,
        "file_count": len(rows),
        "total_bytes": sum(row["size"] for row in rows.values()),
        "digest": package_digest(rows),
        "files": [{"path": path, **row} for path, row in sorted(rows.items())],
    }


def open_reference(stream, pins):
    require(hashlib.file_digest(stream, "sha256").hexdigest() == pins["reference"]["archive_sha256"],
            "the reference ZIP digest does not match reference_release.json")
    stream.seek(0)
    return zipfile.ZipFile(stream)


def assemble(reference_zip, executable, target, pins=PINS):
    imports = verify_executable(executable)
    require(identity(executable)["sha256"] != pins["engine"]["sha256"], "supply the native Rust executable")
    notices = dependency_notices()
    with reference_zip.open("rb") as stream, open_reference(stream, pins) as archive:
        document, entries = reference_members(archive, pins["reference"]["name"])
        rows = stage_package(archive, document, entries, target)
    check_pins(document, rows, pins)
    rows[RUST_NOTICES] = write_new(target / RUST_NOTICES, notices)
    with executable.open("rb") as source:
        rows[INSTALLER_EXE] = copy_file(source, target / INSTALLER_EXE)
    manifest = installer_manifest(document, rows, pins)
    write_new(target / INSTALLER_MANIFEST, json_bytes(manifest))
    return {"out": str(target), "digest": manifest["digest"], "files": len(rows) + 1, "imports": imports}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference-zip", type=Path, required=True)
    parser.add_argument("--installer-exe", "--exe", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    stage = args.out.absolute()
    require(stage.name.startswith(".sg-importer-stage-") and stage.parent.resolve(strict=True) == stage.parent,
            "expected an unlinked sibling staging path")
    stage.mkdir()
    print(json.dumps(assemble(args.reference_zip, args.installer_exe, stage / PACKAGE.rstrip("/"))))


if __name__ == "__main__":
    main()
