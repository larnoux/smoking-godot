# SPDX-License-Identifier: GPL-2.0-or-later
"""Build Windows Setup and the Linux installer from this checkout and pinned public downloads.

Run the stages in this order, or use "all". Each one can be repeated on its own.
See docs/BUILDING.md.
"""
import argparse
import ctypes
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import time
import urllib.request
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.dont_write_bytecode = True
for folder in ("release/avif", "installer_v2", "content_importer/workers/godot/map_worker"):
    sys.path.insert(0, str(ROOT / "tools" / folder))
import build_windows as msvc
import release_art
import release_repository
from build_map_worker import KitError, engine_version, private_editor, run_editor
from common import Pin, fetch, sha256

PYTHON = (3, 14)
RUST = "1.100.1"
MUSL = "x86_64-unknown-linux-musl"
RUSTUP = Pin("rustup-init.exe", 12839424, "38027d51d69a5d05493627a0634dbea52d6cd793c8f072d2373d3f4163eec7db",
             "https://static.rust-lang.org/rustup/archive/1.29.3/x86_64-pc-windows-msvc/rustup-init.exe")
FFMPEG = Pin("ffmpeg-9.0.1-essentials_build.zip", 111253802,
             "fec81ae03971d9dd4be3ebe02e263bd2ec1d789483f931bdba5f5715e65da2e9",
             "https://github.com/GyanD/codexffmpeg/releases/download/9.0.1/ffmpeg-9.0.1-essentials_build.zip")
TEMPLATES = ("https://github.com/godotengine/godot-builds/releases/download/4.8-stable/"
             "Godot_v4.8-stable_export_templates.tpz")
LINUX_TEMPLATE = "templates/linux_release.x86_64"
EDITOR = "godot.windows.editor.x86_64.exe"
TEMPLATE = "godot.windows.template_release.x86_64.exe"
CRATES = ("tools/installer", "tools/installer_v2/launcher", "tools/installer_v2/linux/native")
PINS = ROOT / "tools/installer/reference_release.json"
MARKER = "sg-build.txt"
MAX_WORK = 48
GIGABYTE = 1 << 30
# An exported game has no console, so errors need a log file.
LOGGING = '\n[debug]\n\nfile_logging/enable_file_logging=true\nfile_logging/log_path="user://logs/smokinguns.log"\n'
INSTALLED = "\n[installer]\n\nportable=true\n"
STAMP = (1980, 1, 1, 0, 0, 0)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(*command, **options):
    print("> " + subprocess.list2cmdline(map(str, command)), flush=True)
    return subprocess.run([str(part) for part in command], check=True, **options)


def output_of(*command, **options):
    return run(*command, stdout=subprocess.PIPE, text=True, **options).stdout.strip()


def work_folder(path):
    path = path.resolve()
    require(len(str(path)) <= MAX_WORK and " " not in str(path),
            f"--work needs a path without spaces of at most {MAX_WORK} characters: CMake fails in deeper folders")
    require(not path.is_relative_to(ROOT), "--work must lie outside the checkout")
    if not (path / MARKER).is_file():
        require(not path.exists() or not any(path.iterdir()), f"--work must be new or empty the first time: {path}")
        path.mkdir(parents=True, exist_ok=True)
        (path / MARKER).write_text("Made by build_installers.py, which deletes and rebuilds folders in here.\n")
    return path


def fresh(work, name):
    folder = work / name
    if folder.exists():
        shutil.rmtree(folder)
    return folder


class RemoteFile(io.RawIOBase):
    """Reads parts of one large download, so that the 1.35 GB template archive is not fetched for one member."""

    def __init__(self, url):
        self.url, self.position = url, 0
        with urllib.request.urlopen(urllib.request.Request(url, method="HEAD"), timeout=60) as response:
            self.size = int(response.headers["Content-Length"])

    def seekable(self):
        return True

    def readable(self):
        return True

    def tell(self):
        return self.position

    def seek(self, offset, whence=io.SEEK_SET):
        self.position = offset + {io.SEEK_SET: 0, io.SEEK_CUR: self.position, io.SEEK_END: self.size}[whence]
        return self.position

    def readinto(self, buffer):
        last = min(self.position + len(buffer), self.size) - 1
        if last < self.position:
            return 0
        request = urllib.request.Request(self.url, headers={"Range": f"bytes={self.position}-{last}"})
        with urllib.request.urlopen(request, timeout=60) as response:
            require(response.status == 206, "the server sends no parts of a file; put the whole archive in --downloads")
            data = response.read()
        require(len(data) == last + 1 - self.position, "the server sent a short part")
        buffer[:len(data)] = data
        self.position += len(data)
        return len(data)


def linux_template(args):
    pin = json.loads(PINS.read_bytes())["linux_engine"]
    target = args.work / "linux_release.x86_64"
    if not target.is_file() or sha256(target) != pin["sha256"]:
        local = args.downloads / TEMPLATES.rsplit("/", 1)[1]
        source = local.open("rb") if local.is_file() else io.BufferedReader(RemoteFile(TEMPLATES), 4 << 20)
        print(f"Reading {LINUX_TEMPLATE} from {local if local.is_file() else TEMPLATES}", flush=True)
        with source, zipfile.ZipFile(source) as archive:
            data = archive.read(LINUX_TEMPLATE)
        require((len(data), hashlib.sha256(data).hexdigest()) == (pin["size"], pin["sha256"]),
                f"{LINUX_TEMPLATE} is not the file pinned in {PINS.name}")
        target.write_bytes(data)
    return target


def sdk_environment(args):
    return {"CARGO_HOME": str(args.sdk / "cargo"), "RUSTUP_HOME": str(args.sdk / "rustup")}


def get_tools(args):
    for pin in (FFMPEG, msvc.CMAKE):
        with zipfile.ZipFile(fetch(pin, args.downloads)) as archive:
            archive.extractall(args.work / "tools")
    env = dict(os.environ, **sdk_environment(args), RUSTUP_INIT_SKIP_PATH_CHECK="yes")
    cargo = args.sdk / "cargo/bin/cargo.exe"
    if not cargo.is_file():
        run(fetch(RUSTUP, args.downloads), "-y", "--no-modify-path", "--profile", "minimal",
            "--default-host", "x86_64-pc-windows-msvc", "--default-toolchain", RUST, "--target", MUSL, env=env)
    for crate in CRATES:
        run(cargo, "fetch", "--locked", "--manifest-path", ROOT / crate / "Cargo.toml", env=env)
    linux_template(args)
    print("Tools are ready")


def problems(args):
    """Return what keeps this computer from building, one sentence each."""
    found = []

    def attempt(action):
        try:
            action()
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            found.append(str(error))

    if platform.system() != "Windows" or platform.machine() != "AMD64":
        found.append("Use Windows x64. The Linux installer is built on Windows too.")
        return found
    if sys.version_info[:2] != PYTHON and not args.other_toolchain:
        found.append(f"Run this with Python {PYTHON[0]}.{PYTHON[1]} x64, not {platform.python_version()}: "
                     "its zlib writes the compressed files.")
    if not shutil.which("git"):
        found.append("Install Git for Windows and open a new terminal.")
    else:
        attempt(lambda: release_repository.revision(ROOT, args.local_build))
    scratch = args.work / "tmp"
    scratch.mkdir(exist_ok=True)

    def compiler():
        env = {name.upper(): value for name, value in msvc.toolset_environment(args.other_toolchain, (), scratch).items()}
        cl = shutil.which("cl", path=env["PATH"])
        require(cl, "The Visual Studio Build Tools have no x64 cl.exe.")
        banner = subprocess.run([cl], env=env, capture_output=True, text=True, errors="replace").stderr
        msvc.check_compiler(banner, args.other_toolchain)

    attempt(compiler)
    free = shutil.disk_usage(args.work).free
    if free < 4 * GIGABYTE:
        found.append(f"{args.work} has {free / GIGABYTE:.1f} GB free. The installers need 4 GB, a new engine 9 GB more.")
    if not (args.decoders / "linux/MenuAVIF").is_file() and (
            not shutil.which("wsl") or subprocess.run(["wsl", "--status"], capture_output=True).returncode):
        found.append("Install WSL2 (wsl --install --no-distribution) for the Linux menu decoder.")
    return found


def check(args):
    found = problems(args)
    for text in found:
        print("MISSING  " + text)
    require(not found, "fix the lines above first")
    print("Everything needed is installed")


def check_sources():
    """A changed map kit script needs a new reference ZIP; say so before an hour of compiling."""
    found = subprocess.run([sys.executable, "-B", ROOT / "tools/installer/build_reference.py", "--check"],
                           capture_output=True, text=True)
    require(found.returncode == 0,
            f"{PINS.name} was made from other scripts than this checkout has. Run the engine stage with --pin, commit "
            f"the result and use --local-build. {(found.stderr.strip().splitlines() or [''])[-1]}")


def engine(args):
    folder = args.engine
    if not args.pin:
        check_sources()
    other = ["--other-toolchain"] if args.other_toolchain else []
    if not all((folder / name).is_file() for name in (TEMPLATE, EDITOR)):
        run(sys.executable, HERE / "compact_godot/build.py", "--source", fresh(args.work, "g"), "--out", folder,
            "--downloads", args.downloads, *other)
        shutil.rmtree(args.work / "g")
    # The map kit builder writes only inside the checkout's ignored work folder.
    output = ROOT / "work/engine-reference"
    if output.exists():
        shutil.rmtree(output)
    run(sys.executable, ROOT / "tools/installer/build_reference.py", "--template", folder / TEMPLATE,
        "--editor", folder / EDITOR, "--out", output, *(["--pin", "--write-notices"] if args.pin else []))
    archive, = output.glob("*.zip")
    shutil.copyfile(archive, args.reference_zip)
    if args.pin:
        print("Commit the changed pins and notices, then build with --local-build")
    else:
        check_reference(args)


def check_reference(args):
    check_sources()
    expected = json.loads(PINS.read_bytes())["reference"]["archive_sha256"]
    require(args.reference_zip.is_file(), f"Run the engine stage first, or give --reference-zip: {args.reference_zip}")
    require(sha256(args.reference_zip) == expected,
            f"{args.reference_zip} is not the engine reference that {PINS.name} names. Run the engine stage with --pin, "
            "commit the result and use --local-build.")


def decoders(args):
    for system, script, names in (("windows", "build_windows.py", release_art.WINDOWS_DECODER),
                                  ("linux", "build_linux.py", release_art.LINUX_DECODER)):
        folder = args.decoders / system
        if all((folder / name).is_file() for name in names):
            print(f"Keeping {folder}")
            continue
        options = ["--allow-other-toolset"] if args.other_toolchain and system == "windows" else []
        run(sys.executable, HERE / "avif" / script, folder, "--downloads", args.downloads, *options)


def rust_flags(args, *flags):
    # Panic messages carry source paths, which would name the builder's own folders.
    # The last match wins, and the toolchain usually lies inside the work folder.
    prefixes = {str(args.work): "/build", str(args.sdk): "/rust"}
    return "\x1f".join([*flags, *(f"--remap-path-prefix={path}={name}" for path, name in prefixes.items())])


def enter_environment(args):
    """Give every later program one fixed toolset, and settings folders inside the work folder."""
    git = Path(shutil.which("git")).parent
    system = Path(os.environ["SystemRoot"]) / "System32"
    tools = (Path(sys.executable).parent, args.work / "tools" / FFMPEG.name.removesuffix(".zip") / "bin",
             args.work / "tools" / msvc.CMAKE.name.removesuffix(".zip") / "bin", args.sdk / "cargo/bin", git,
             system / "WindowsPowerShell/v1.0")
    for folder in tools:
        require(folder.is_dir(), f"Run the tools stage first: {folder} is missing")
    fresh(args.work, "tmp").mkdir()
    env = msvc.toolset_environment(args.other_toolchain, tools, args.work / "tmp")
    profile = fresh(args.work, "profile")
    # MSBuild crashes when Windows finds no such folders below USERPROFILE.
    roaming, local = profile / "AppData/Roaming", profile / "AppData/Local"
    for folder in (roaming, local):
        folder.mkdir(parents=True)
    env.update(sdk_environment(args), APPDATA=str(roaming), LOCALAPPDATA=str(local), USERPROFILE=str(profile),
               HOME=str(profile),
               CMAKE=str(tools[2] / "cmake.exe"), CARGO_NET_OFFLINE="true", CARGO_TARGET_DIR=str(args.work / "target"),
               PYTHONDONTWRITEBYTECODE="1", GIT_CONFIG_NOSYSTEM="1",
               CFLAGS="-DNDEBUG")  # assert() stores the path of its source file in the program.
    os.environ.clear()
    os.environ.update(env)
    version = output_of(args.sdk / "cargo/bin/rustc.exe", "--version")
    require(version.startswith(f"rustc {RUST} ") or args.other_toolchain, f"Rust {RUST} is required, not {version}")


def source_copy(args):
    """The committed files alone: nothing uncommitted or generated can reach an installer."""
    source = fresh(args.work, "src")
    return source, release_repository.prepare(ROOT, source, args.local_build)


def export_packs(args, source):
    folder = fresh(args.work, "game")
    folder.mkdir()
    editor = private_editor(args.engine / EDITOR, folder / "editor")
    line = engine_version(editor, folder)
    expected = json.loads(PINS.read_bytes())["engine"]["line"]
    require(line == expected, f"The editor is {line}; the game needs the matching {expected}")
    project = shutil.copytree(source, folder / "project")

    def godot_run(name, *arguments):
        log = folder / f"{name}.log"
        run_editor(editor, project, list(arguments), log=log, timeout=900)
        text = log.read_text(encoding="utf-8", errors="replace")
        lines = [line for line in text.splitlines() if "ERROR:" in line]
        require(not lines, f"Godot reported errors, see {log}: {lines[:3]}")

    godot_run("import", "--import")
    packs = []
    for name, settings in (("game", LOGGING), ("setup", INSTALLED)):
        with (project / "project.godot").open("a", encoding="utf-8", newline="\n") as stream:
            stream.write(settings)
        packs.append(folder / f"{name}.pck")
        godot_run(name, "--export-pack", "Windows Source", str(packs[-1]))
    return line, *packs


def write_source_archive(commit, stage):
    prefix = f"smoking-source-{commit[:12]}/"
    path = stage / "source" / (prefix[:-1] + ".zip")
    path.parent.mkdir()
    run("git", "-C", ROOT, "archive", "--format=zip", "--prefix=" + prefix, "-o", path, commit)
    with zipfile.ZipFile(path) as archive:
        entries = len(archive.infolist())
    return dict(path="source/" + path.name, commit=commit, tree="the committed tree at that commit", dirty=False,
                prefix=prefix, entries=entries, bytes=path.stat().st_size, sha256=sha256(path))


def version_record(commit, date, line, package, source_archive):
    """Every value comes from the commit or the built files, so a second build writes the same record."""
    manifest = json.loads((package / "manifest.json").read_bytes())
    worker = manifest["godot_worker"]
    return dict(
        build=f"smoking-installed-{date.replace('-', '')}-{commit[:12]}", commit=commit[:12], dirty=False,
        commit_date=date, preset="Windows Source", engine=line, content_route="installed",
        importer_package=dict(
            digest=manifest["digest"], files=manifest["file_count"], bytes=manifest["total_bytes"],
            kit_identity=manifest["maps_kit"]["kit_identity"], engine_line=worker["engine_line"],
            worker_copy_bytes=(package / worker["exe"]).stat().st_size),
        store_smoke=dict(status="not run", reason="The build did not import a game or play this copy."),
        source_archive=source_archive)


def stage_licenses(source, stage):
    notices = source / "tools/release/notices"
    target = stage / "licenses"
    target.mkdir()
    for folder in (notices, notices / "compact"):
        for path in folder.glob("*.txt"):
            shutil.copyfile(path, target / path.name)


def write_zip(stage, target):
    with zipfile.ZipFile(target, "x", zipfile.ZIP_DEFLATED, compresslevel=1) as archive:
        for path in sorted(p for p in stage.rglob("*") if p.is_file()):
            info = zipfile.ZipInfo(path.relative_to(stage).as_posix(), STAMP)
            info.compress_type = zipfile.ZIP_DEFLATED
            with path.open("rb") as source, archive.open(info, "w") as output:
                shutil.copyfileobj(source, output, 1 << 20)


def refuse_paths(files, folders):
    """No program or pack may name a folder of the computer that built it."""
    needles = {}
    for folder in map(str, folders):
        for text in {folder, folder.replace("\\", "/"), folder.replace("\\", "\\\\")}:
            needles[text.lower().encode()] = text
            needles[text.lower().encode("utf-16-le")] = text
    for path in files:
        data = path.read_bytes().lower()
        leaks = sorted({text for needle, text in needles.items() if needle in data})
        require(not leaks, f"{path} contains the build folder {leaks[0] if leaks else ''}")


def windows(args):
    check_reference(args)
    require((args.engine / EDITOR).is_file(), f"Run the engine stage first, or give --engine: {args.engine / EDITOR}")
    personal = (args.work, args.sdk, ROOT, Path.home())
    enter_environment(args)
    os.environ["CARGO_ENCODED_RUSTFLAGS"] = rust_flags(args, "-Ctarget-feature=+crt-static", "-Clink-arg=/Brepro")
    # Cargo does not rebuild C code after a change of CFLAGS.
    for folder in (args.work / "target", args.work / "rust/static"):
        if folder.exists():
            shutil.rmtree(folder)
    source, commit = source_copy(args)
    release = [sys.executable, "-I", source / "tools/installer_v2/release.py", "--repository", ROOT,
               "--release-commit", commit, "--decoder", args.decoders / "windows", "--sdk", args.sdk,
               *(["--local-build"] if args.local_build else [])]
    run(*release, "--preflight")
    stage = fresh(args.work, "stage")
    stage.mkdir()
    package = stage / "SmokinGunsContent"
    run("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
        source / "tools/release/build_importer_package.ps1", "-RepoRoot", source, "-ReferenceZip", args.reference_zip,
        "-RustSdk", args.sdk, "-OutDir", package, "-WorkDir", fresh(args.work, "importer-logs"))
    line, game, setup = export_packs(args, source)
    shutil.copyfile(package / "runtime/godot/sg-content-worker.exe", stage / "SmokinGuns.exe")
    shutil.copyfile(game, stage / "SmokinGuns.pck")
    stage_licenses(source, stage)
    date = output_of("git", "-C", ROOT, "show", "-s", "--format=%cs", commit)
    record = version_record(commit, date, line, package, write_source_archive(commit, stage))
    (stage / "version.json").write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    run(sys.executable, "-I", source / "tools/release/audit_pack_assets.py", "installed", "--build", stage)
    archive = args.work / "installed.zip"
    archive.unlink(missing_ok=True)
    write_zip(stage, archive)
    target = fresh(args.work, "windows")
    run(*release, "--zip", archive, "--sha256", sha256(archive), "--pack", setup, "--out", target)
    refuse_paths((package / "SmokinGunsContent.exe", setup, target / "Smokin' Guns Setup.exe"), personal)
    show(target)


def linux(args):
    record = args.work / "windows/build.json"
    require(record.is_file(), "Run the windows stage first")
    personal = (args.work, args.sdk, ROOT, Path.home())
    enter_environment(args)
    # Cargo prefers this variable to the target's own flags, so it holds all of them.
    os.environ["CARGO_ENCODED_RUSTFLAGS"] = rust_flags(args, "-Clink-self-contained=yes")
    os.environ["CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER"] = str(
        next((args.sdk / "rustup/toolchains").glob("*/lib/rustlib/x86_64-pc-windows-msvc/bin/rust-lld.exe")))
    source, commit = source_copy(args)
    built = json.loads(record.read_bytes())
    require(built["source_archive"]["commit"] == commit, "The checkout changed. Repeat the windows stage first.")
    editor = private_editor(args.engine / EDITOR, fresh(args.work, "linux-editor"))
    target = fresh(args.work, "linux")
    run(sys.executable, "-I", source / "tools/installer_v2/linux/native_release.py", "--windows", record.parent,
        "--commit", commit, "--sha256", built["package"]["sha256"], "--engine", linux_template(args),
        "--decoder", args.decoders / "linux", "--editor", editor, "--scratch", fresh(args.work, "linux-build"),
        "--output", target)
    programs = args.work / "target" / MUSL / "release"
    refuse_paths((programs / "sg-installer", programs / "sg-linux-setup"), personal)
    show(target)


def show(folder):
    for path in sorted(folder.iterdir()):
        if path.suffix in (".exe", ".run"):
            print(f"{sha256(path)}  {path.stat().st_size} bytes  {path}", flush=True)


STAGES = {"check": check, "tools": get_tools, "engine": engine, "decoders": decoders, "windows": windows, "linux": linux}


def parse(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("stage", choices=(*STAGES, "all"))
    parser.add_argument("--work", type=Path, required=True, help="short folder outside the checkout, such as C:\\sg-build")
    parser.add_argument("--local-build", action="store_true",
                        help="build a commit of your own; both installers then say that they are unofficial")
    parser.add_argument("--other-toolchain", action="store_true", help="accept another Python, MSVC or Rust version")
    parser.add_argument("--pin", action="store_true", help="engine stage: write the new engine pins into this checkout")
    parser.add_argument("--downloads", type=Path, help="folder that keeps the downloads (default: in --work)")
    parser.add_argument("--sdk", type=Path, help="folder with cargo and rustup inside (default: in --work)")
    parser.add_argument("--engine", type=Path, help=f"folder with {TEMPLATE} and {EDITOR} (default: in --work)")
    parser.add_argument("--reference-zip", type=Path, help="engine reference ZIP (default: in --work)")
    parser.add_argument("--decoders", type=Path, help="folder with windows and linux decoder folders (default: in --work)")
    args = parser.parse_args(argv)
    args.work = work_folder(args.work)
    for name, default in (("downloads", "downloads"), ("sdk", "rust"), ("engine", "engine"),
                          ("reference_zip", "engine-reference.zip"), ("decoders", "decoders")):
        setattr(args, name, (getattr(args, name) or args.work / default).resolve())
    return args


def main(argv=None):
    args = parse(argv)
    # GIT_DIR and its relatives would point git at another repository.
    environment = {name: value for name, value in os.environ.items() if not name.startswith(("GIT_", "SG_"))}
    for name in STAGES if args.stage == "all" else [args.stage]:
        started = time.monotonic()
        os.environ.clear()
        os.environ.update(environment)
        print(f"== {name}", flush=True)
        STAGES[name](args)
        print(f"== {name} finished in {(time.monotonic() - started) / 60:.1f} minutes", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, zipfile.BadZipFile, KitError) as error:
        sys.exit(f"error: {error}")
