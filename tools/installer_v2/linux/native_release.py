# SPDX-License-Identifier: GPL-2.0-or-later
import argparse
import ctypes as ct
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE.parent))
import notices
import release_art
from branding import art
from release_repository import REPOSITORY

TARGET = "x86_64-unknown-linux-musl"
INSTALLER = ROOT / "tools/installer"
RUNTIME = json.loads((INSTALLER / "reference_release.json").read_bytes())["linux_engine"]
ENGINE = RUNTIME["sha256"]
NAME = "Smokin-Guns-Setup-Linux-x86_64.run"
WORKER = "runtime/godot/sg-content-worker"
WORKER_PATH = "SmokinGunsContent/" + WORKER
FOOTER = b"SGSETUP2"
DECODER = "MenuAVIF/MenuAVIF"
RUNTIME_NOTICES = ("MUSL-COPYRIGHT.txt", "LIBUNWIND-LICENSE.txt", "GCC-EXCEPTION.txt")
EXECUTABLES = {"smokin-guns", "SmokinGuns", "SmokinGunsContent/SmokinGunsContent",
               WORKER_PATH, DECODER}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def safe(name):
    return (name.isprintable() and "\\" not in name and ":" not in name
            and not any(part in ("", ".", "..") or part.startswith("_restricted_")
                        for part in name.split("/")))


def windows_data(exe, pin):
    raw = exe.read_bytes()
    require(sha(raw) == pin, "Windows Setup differs from the reviewed release")
    size = int.from_bytes(raw[-8:], "little")
    require(8 < size < len(raw) - 8, "Bad payload length")
    data = raw[-8-size:-8]
    length = int.from_bytes(data[:8], "little")
    require(0 < length <= 512_000_000, "Invalid unpacked size")
    dll = ct.WinDLL("cabinet", use_last_error=True)
    handle = ct.c_void_p()
    require(dll.CreateDecompressor(5, None, ct.byref(handle)), "Cannot open LZMS")
    try:
        output = ct.create_string_buffer(length)
        count = ct.c_size_t()
        require(dll.Decompress(handle, data[8:], ct.c_size_t(size-8), output, ct.c_size_t(length),
                               ct.byref(count)) and count.value == length, "Invalid LZMS stream")
    finally:
        dll.CloseDecompressor(handle)
    cursor = 4 + int.from_bytes(output[:4], "little")
    files = {}
    for name, length in json.loads(output[4:cursor]):
        require(safe(name) and 0 <= length <= count.value - cursor, "Bad release inventory")
        if name.startswith("GameData/"):
            key = name[9:]
            require(key not in files, "Repeated release path")
            files[key] = output[cursor:cursor+length]
        cursor += length
    require(cursor == count.value, "Unexpected Windows payload tail")
    return files


def check_receipt(version, receipt, commit):
    source = version["source_archive"]
    official = receipt.get("official")
    require(version["commit"] == receipt["commit"] == commit[:12]
            and version["build"] == receipt["build"] and not version["dirty"]
            and source["commit"] == commit and not source["dirty"], "Wrong game revision")
    require(type(official) is bool and version.get("official") is official
            and source["repository"] == (REPOSITORY if official else None),
            "The Windows folder does not say whether it is an official or a local build")
    return official


def source_files(data):
    facts = json.loads(data["version.json"])["source_archive"]
    source = data[facts["path"]]
    require(sha(source) == facts["sha256"], "Wrong source archive")
    files = {}
    with zipfile.ZipFile(io.BytesIO(source)) as archive:
        for item in archive.infolist():
            if item.is_dir():
                continue
            require(item.filename.startswith(facts["prefix"]) and safe(item.filename), "Bad source path")
            files[item.filename.removeprefix(facts["prefix"])] = archive.read(item)
    return files


def menu_files(data, decoder, sources):
    artwork = json.loads(data["version.json"])["artwork"]
    note = "hd_menu/BOOK_PHOTO_SOURCE.txt"
    menu = {name for name in data if name.startswith("hd_menu/")}
    require(artwork and all(sha(data.get(name, b"")) == digest for name, digest in artwork.items())
            and menu <= artwork.keys() | {note} and note in menu, "Incomplete or changed menu artwork")
    reader = sources[release_art.READER].decode("utf8")
    return ({name: data[name] for name in artwork} | {note: data[note]}
            | release_art.decoder(decoder, release_art.LINUX_DECODER, release_art.LINUX_NOTICES, reader))


def artwork_notices(data):
    names = ("licenses/HD-ARTWORK.txt", "licenses/FILIPPOV-WEAPONS.txt")
    for name in names:
        expected = ROOT / "tools/release/notices" / Path(name).name
        require(data.get(name) == expected.read_bytes(), f"Missing or changed artwork notice: {name}")
    return {name: data[name] for name in names}


def runtime_notices():
    return {"licenses/" + name: (ROOT / "tools/release/notices/linux" / name).read_bytes() for name in RUNTIME_NOTICES}


def readme(official, overlay):
    return (("" if official else notices.LOCAL) + notices.LINUX_TERMS + "\n"
            "See SmokinGunsContent/licenses for the game, Godot, Tech3BSP and importer notices.\n"
            "RUST-NOTICES.zip there also holds the Rust standard library notices, in its rust folder,\n"
            "with the text of the GNU GPL version 3.\n"
            "MUSL-COPYRIGHT.txt, LIBUNWIND-LICENSE.txt and GCC-EXCEPTION.txt here cover the system\n"
            "libraries inside the importer and Setup. GCC-EXCEPTION.txt also covers MenuAVIF.\n"
            "The archive named in version.json contains the matching game source.\n"
            + ("Extract source/linux.zip over that tree for the differing Linux sources.\n" if overlay else "")
            + "See tools/installer_v2/linux/NATIVE.md in the source tree for build instructions.\n"
            "See hd_menu for the photo credit and the font licenses.\n"
            "LIBAVIF-LICENSE.txt, DAV1D-COPYING.txt and GLIBC-LICENSES.txt here cover MenuAVIF.\n").encode()


def sidebar(menu, scratch):
    pixels = scratch / "table.bgrx"
    art.sidebar(menu, pixels)
    require(pixels.stat().st_size == 112 * 460 * 4, "Invalid Setup sidebar")
    return pixels


def importer_files(data, engine, program, crate_notices):
    require(sha(engine) == ENGINE, "Unexpected Linux Godot template")
    files = {name.removeprefix("SmokinGunsContent/"): contents for name, contents in data.items()
             if name.startswith("SmokinGunsContent/runtime/")}
    require(not any(name.lower().endswith((".exe", ".dll", ".pk3", ".bsp")) for name in files),
            "Unexpected worker data")
    files[WORKER] = engine
    files["SmokinGunsContent"] = program
    for name in ("GODOT-LICENSE.txt", "GODOT-COPYRIGHT.txt"):
        files["licenses/" + name] = (ROOT / "tools/release/notices" / name).read_bytes()
    for name in ("SMOKINGUNS-LICENSE.txt", "SMOKINGUNS-NOTICE.txt", "TECH3BSP-LICENSE.txt"):
        files["licenses/" + name] = data["SmokinGunsContent/licenses/" + name]
    files["licenses/RUST-NOTICES.zip"] = crate_notices
    manifest = json.loads(data["SmokinGunsContent/manifest.json"])
    manifest["godot_worker"]["exe"] = WORKER
    manifest["maps_kit"]["template"] = WORKER
    manifest["runtime"]["architecture"] = "linux-x86_64"
    manifest["runtime"].update(engine_sha256=ENGINE, engine=RUNTIME["version"])
    manifest["kit_reference"] = manifest.pop("reference_release")
    rows = [dict(path=name, size=len(value), sha256=sha(value)) for name, value in sorted(files.items())]
    index = "".join(f"{row['path']}\t{row['size']}\t{row['sha256']}\n" for row in rows)
    manifest.update(files=rows, digest="sha256:" + sha(index.encode()),
                    file_count=len(rows), total_bytes=sum(row["size"] for row in rows))
    files["manifest.json"] = json.dumps(manifest, indent=2).encode()
    return {"SmokinGunsContent/" + name: value for name, value in files.items()}


def bundle(path, files, version):
    require(re.fullmatch(r"[0-9]+(\.[0-9]+){3}", version), "Bad version")
    require(EXECUTABLES <= files.keys() and "SmokinGuns.pck" in files, "Missing binaries")
    require(files["SmokinGuns"] == files[WORKER_PATH], "Worker engine mismatch")
    entries = {}
    for name, data in sorted(files.items()):
        require(safe(name) and not name.lower().endswith((".pk3", ".bsp", ".dll", ".exe"))
                and not name.lower().startswith(("assets/", "content/")), f"Forbidden entry {name}")
        if name in EXECUTABLES:
            require(data.startswith(b"\x7fELF\x02\x01") and data[18:20] == b"\x3e\x00", name)
        entries[name] = dict(bytes=len(data), sha256=sha(data), executable=name in EXECUTABLES)
    header = json.dumps(dict(schema="sg.linux.install/1", version=version, files=entries),
                        sort_keys=True, separators=(",", ":")).encode()
    stream = io.BytesIO()
    with gzip.GzipFile(fileobj=stream, mode="wb", mtime=0, compresslevel=6) as compressed:
        compressed.write(struct.pack("<Q", len(header)))
        compressed.write(header)
        for name in entries:
            if name != WORKER_PATH:
                compressed.write(files[name])
    payload = stream.getbuffer()
    with path.open("xb") as out:
        out.write(files["smokin-guns"])
        out.write(payload)
        out.write(hashlib.sha256(payload).digest())
        out.write(struct.pack("<Q", len(payload)))
        out.write(FOOTER)
    path.chmod(0o755)
    with path.with_suffix(".run.sha256").open("x", encoding="utf8", newline="\n") as sidecar:
        sidecar.write(f"{sha(path.read_bytes())}  {path.name}\n")


def export_game(data, scratch, editor, sources):
    sys.path.insert(0, str(ROOT / "tools"))
    from content_importer.modules.maps.pck_table import read_pack

    project = scratch / "project"
    project.mkdir()
    for name, content in sources.items():
        path = project / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("xb") as stream:
            stream.write(content)
    preset = project / "export_presets.cfg"
    text = preset.read_text(encoding="utf8")
    require(text.count('platform="Windows Desktop"') == 1, "Unknown export presets")
    preset.write_text(text.replace('platform="Windows Desktop"', 'platform="Linux"')
                      .replace('name="Windows Source"', 'name="Linux Source"'), encoding="utf8")
    pack = scratch / "SmokinGuns.pck"
    for args in (["--import"], ["--export-pack", "Linux Source", str(pack.resolve())]):
        result = subprocess.run([editor, "--headless", "--audio-driver", "Dummy", "--path", project, *args],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
        if result.returncode or b"SCRIPT ERROR" in result.stdout or b"ERROR:" in result.stdout:
            errors = [line for line in result.stdout.splitlines() if b"ERROR" in line]
            raise ValueError((errors[:6], result.stdout[-600:]))
    previous = scratch / "windows.pck"
    previous.write_bytes(data["SmokinGuns.pck"])

    def hashes(path):
        raw = path.read_bytes()
        return {entry.path: resource_hash(entry.path, raw[entry.offset:entry.offset + entry.size])
                for entry in read_pack(path).entries if entry.path != "res://project.binary"}

    a, b = hashes(previous), hashes(pack)
    changed = sorted(name for name in a.keys() | b.keys() if a.get(name) != b.get(name))
    require(not changed,
            f"Unexpected Linux game differences in {len(changed)} resources: {changed[:8]}")
    return pack.read_bytes()


def resource_hash(name, raw):
    if name.endswith(".scn") and raw.startswith(b"RSRC"):
        # Godot assigns a fresh ID when the only node in a scene has no explicit ID.
        marker = b"node_ids\0" + struct.pack("<II", 32, 1)
        head, found, tail = raw.partition(marker)
        if found and tail[4:].startswith(struct.pack("<II", 5, 11) + b"conn_count\0"):
            raw = head + found + bytes(4) + tail[4:]
    return sha(raw)


def linux_sources(shared):
    paths = [HERE / "native_release.py", HERE / "NATIVE.md"]
    paths.extend(HERE.parent / name for name in (
        "notices.py", "build_launcher.py", "release_art.py", "release_repository.py", "source_archive.py",
        "branding/build.py", "branding/art.py"))
    paths.extend(path for path in (ROOT / "tools/release/avif").iterdir() if path.suffix in (".py", ".c", ".md"))
    for crate in (INSTALLER, HERE / "native", INSTALLER / "windows-names"):
        paths.append(crate / "Cargo.toml")
        paths.extend((crate / "src").rglob("*.rs"))
    paths.extend([INSTALLER / "build.rs", INSTALLER / "reference_release.json",
                  INSTALLER / "Cargo.lock", HERE / "native/Cargo.lock"])
    surface = ROOT / "tools/public_release/surface.json"
    if surface.exists():
        approved = {row["target"] for row in json.loads(surface.read_bytes())["files"]}
        for path in paths:
            require(path.relative_to(ROOT).as_posix() in approved, f"Unreviewed source {path}")
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(paths):
            name = path.relative_to(ROOT).as_posix()
            require(safe(name) and path.resolve(strict=True) == path, name)
            content = path.read_bytes()
            if path == INSTALLER / "Cargo.toml":
                content = re.sub(rb"(?ms)^\[\[bench\]\].*?(?=^\[)", b"", content)
            if shared.get(name) != content:
                archive.writestr(name, content)
        if not archive.namelist():
            return None
    return output.getvalue()


def build(args):
    receipt = json.loads((args.windows / "build.json").read_bytes())
    require(not receipt["dirty"] and Path(receipt["file"]).name == receipt["file"]
            and receipt["package"]["sha256"] == args.sha256, "Wrong Windows receipt")
    data = windows_data(args.windows / receipt["file"], args.sha256)
    version = json.loads(data["version.json"])
    source = version["source_archive"]
    official = check_receipt(version, receipt, args.commit)
    sources = source_files(data)
    path = args.output.resolve()
    path.mkdir(parents=True, exist_ok=False)
    scratch = args.scratch.resolve()
    scratch.mkdir(parents=True, exist_ok=False)
    engine = args.engine.read_bytes()
    require(sha(engine) == ENGINE, "Wrong Linux release template")
    menu = menu_files(data, args.decoder, sources)
    require(release_art.HOME in menu, "Setup takes its picture from the menu artwork")
    table = sidebar(menu[release_art.HOME], scratch)
    home = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo"))
    target = Path(os.environ.get("CARGO_TARGET_DIR", scratch / "target")).resolve()
    crate_notices = []
    for crate in (INSTALLER, HERE / "native"):
        manifest = crate / "Cargo.toml"
        flags = [] if crate == INSTALLER else ["--features", "tabletop"]
        subprocess.run(["cargo", "build", "--locked", "--release", "--target", TARGET,
                        "--target-dir", target, "--manifest-path", manifest, *flags],
                       env=dict(os.environ, SG_SETUP_TABLE=str(table)), check=True)
        crate_notices.append(notices.rust_notices("cargo", home, manifest, TARGET, os.environ,
                                                  library=notices.rust_library_notices(os.environ) if crate == INSTALLER else ()))
    binaries = target / TARGET / "release"
    pack = export_game(data, scratch, args.editor.resolve(strict=True), sources)
    files = importer_files(data, engine, (binaries / "sg-installer").read_bytes(), crate_notices[0])
    overlay = linux_sources(sources)
    if overlay is not None:
        files["source/linux.zip"] = overlay
    files.update(menu)
    files.update(artwork_notices(data))
    files.update(runtime_notices())
    files.update({
        "smokin-guns": (binaries / "sg-linux-setup").read_bytes(),
        "SmokinGuns": engine, "SmokinGuns.pck": pack,
        "licenses/LAUNCHER-RUST-NOTICES.zip": crate_notices[1],
        source["path"]: data[source["path"]],
        "licenses/README.txt": readme(official, overlay),
    })
    files["version.json"] = json.dumps(dict(
        version=receipt["version"], official=official, commit=args.commit, source_archive=source,
        linux_sources_sha256=sha(overlay) if overlay else None, engine=RUNTIME,
        windows_setup_sha256=args.sha256, game_pack_sha256=sha(pack),
        artwork=version["artwork"], content_route="installed", platform="linux-x86_64"), indent=2).encode()
    bundle(path / NAME, files, receipt["version"])
    print((path / (NAME + ".sha256")).read_text(), flush=True)


def main():
    parser = argparse.ArgumentParser(description="Build Linux Setup from the finished Windows folder of the same version.")
    for option in ("windows", "engine", "decoder", "editor", "scratch", "output"):
        parser.add_argument("--" + option, type=Path, required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--commit", required=True)
    build(parser.parse_args())


if __name__ == "__main__":
    main()
