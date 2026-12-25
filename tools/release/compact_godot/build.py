"""Build the compact Godot 4.8 Windows template and its matching editor from public downloads."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.request
import zipfile


HERE = Path(__file__).resolve().parent
PINS = HERE.parents[1] / "installer/reference_release.json"
PROFILE = HERE / "small.py"
TREE = "godot-4.8-stable"
COMMIT = "6b1d9928daae3867beddb1110a99468b4b09cf34"
DOWNLOADS = {
    "godot": {
        "url": "https://github.com/godotengine/godot/releases/download/4.8-stable/godot-4.8-stable.tar.xz",
        "size": 56962816,
        "sha256": "c2686fa37cee39830d25424722d9d17a2c942e062efab5792cc0faeae43303d4",
    },
    "angle": {
        "url": "https://github.com/godotengine/godot-angle-static/releases/download/chromium/7219/"
               "godot-angle-static-x86_64-msvc-release.zip",
        "size": 31123250,
        "sha256": "ccca7ac3d989858f853ad1a84d1a791f10ae5ced0b3b88cadc27204ffe34147b",
    },
    "accesskit": {
        "url": "https://github.com/godotengine/godot-accesskit-c-static/releases/download/0.23.1/accesskit-c-0.23.1.zip",
        "size": 116296830,
        "sha256": "b9b42ccf2443c880afdb69057347c0d359e10865e29c35bff92ef7a4981ec3f7",
    },
    "scons": {
        "url": "https://files.pythonhosted.org/packages/8e/43/d6285848e893c19682c06e92679dc1a07d37ff7ea148747b1df681ec496c/"
               "scons-4.11.1-py3-none-any.whl",
        "size": 4123659,
        "sha256": "454cef364348053422696e3d2ecb4fa593c96a624f955842eaaea64f95c8d11d",
    },
}
ACCESSKIT_MEMBERS = ("include/", "lib/windows/x86_64/msvc/static/", "LICENSE")
PYTHON = (3, 14)
MSVC = "14.50.35717"
COMPILER = "19.50.35729"
SDK = "10.0.26100.0"
EDITOR = {"size": 101208576, "sha256": "5840ce1bc253011df1e5bde3cd3a56bae462adc4a6b51d8a6d2fc3fd89e63c32"}
EXECUTABLES = {
    "template": "godot.windows.template_release.x86_64.exe",
    "editor": "godot.windows.editor.x86_64.exe",
}
COMMON = ["d3d12=no", "vulkan=no", "opengl3=yes", "use_mingw=no", "angle=yes"]
OPTIONS = {
    "template": ["platform=windows", "arch=x86_64", "target=template_release", "profile=small.py", "lto=full",
                 "optimize=size_extra", "module_astcenc_enabled=yes", *COMMON],
    "editor": ["platform=windows", "arch=x86_64", "target=editor", "module_text_server_adv_enabled=no",
               "module_text_server_fb_enabled=yes", "module_openxr_enabled=no", "module_fbx_enabled=no",
               "module_lightmapper_rd_enabled=no", "module_theora_enabled=no", "module_raycast_enabled=no",
               "debug_symbols=no", "lto=none", "optimize=size", "scu_build=yes", "scu_limit=6", *COMMON],
}
DOC_GLOB = b'Glob("#doc/translations/*")'
KOREAN_DOC_GLOB = b'Glob("#doc/translations/ko.po")'
MAX_SOURCE_PATH = 100
# Resolves the compiler exactly as Godot's own SConstruct will.
PROBE = """import json, os, subprocess, sys
from SCons.Environment import Environment
env = Environment(tools=["msvc", "mslink"], TARGET_ARCH="x86_64", MSVC_SDK_VERSION=sys.argv[1])
run = env["ENV"]
cl = env.WhereIs("cl")
banner = subprocess.run([cl], env={**os.environ, **run}, capture_output=True).stderr if cl else b""
print(json.dumps({"cl": cl or "", "include": run.get("INCLUDE", ""), "banner": banner.decode("ascii", "replace")}))
"""


def require(condition, message):
    if not condition:
        raise ValueError(message)


def identity(path):
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {"size": path.stat().st_size, "sha256": digest}


def verified(name, folder):
    pin = DOWNLOADS[name]
    path = folder / pin["url"].rsplit("/", 1)[1]
    if not path.exists():
        print(f"Downloading {pin['url']}", flush=True)
        partial = path.with_name(path.name + ".part")
        with urllib.request.urlopen(pin["url"], timeout=60) as source, partial.open("wb") as target:
            shutil.copyfileobj(source, target, 1024 * 1024)
        partial.replace(path)
    found = identity(path)
    require(found == {"size": pin["size"], "sha256": pin["sha256"]},
            f"{path} is not the pinned file: {found}; delete it and run again")
    return path


def extract_zip(archive, target, prefix="", members=("",)):
    with zipfile.ZipFile(archive) as source:
        for entry in source.infolist():
            relative = entry.filename.removeprefix(prefix)
            if entry.filename.startswith(prefix) and relative.startswith(tuple(members)) and not entry.is_dir():
                path = target / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(source.read(entry))


def prepare(source, downloads):
    archives = {name: verified(name, downloads) for name in DOWNLOADS}
    source.mkdir(parents=True)
    with tarfile.open(archives["godot"]) as archive:
        archive.extractall(source, filter="data")
    tree = source / TREE
    # Godot reads the commit of its version line from this file, which the official archive carries.
    head = (tree / ".git/HEAD").read_text(encoding="ascii").strip()
    require(head == COMMIT, f"the source archive names commit {head}, not {COMMIT}")
    shutil.copyfile(PROFILE, tree / PROFILE.name)
    extract_zip(archives["angle"], source / "angle")
    extract_zip(archives["accesskit"], source / "accesskit", "accesskit-c-0.23.1/", ACCESSKIT_MEMBERS)
    extract_zip(archives["scons"], source / "scons")
    return tree


def build_environment(source):
    removed = {"SCONSFLAGS", "MSYSTEM", "PYTHONHOME", "CL", "_CL_", "LINK", "_LINK_"}
    env = {key: value for key, value in os.environ.items() if key.upper() not in removed}
    # The editor contains a Python string hash, which is random unless the seed is fixed.
    env.update(PYTHONHASHSEED="0", PYTHONPATH=str(source / "scons"), PYTHONNOUSERSITE="1", PYTHONUNBUFFERED="1",
               GIT_CEILING_DIRECTORIES=str(source))
    return env


def check_python(version=sys.version_info):
    require(tuple(version[:2]) == PYTHON,
            f"this is Python {version[0]}.{version[1]}; the recipe needs {PYTHON[0]}.{PYTHON[1]}, "
            "whose zlib compresses data that is built into the engine")


def toolchain_problems(found):
    problems = []
    if f"\\msvc\\{MSVC}\\" not in found["cl"].lower():
        problems.append(f"MSVC toolset {MSVC} is required; SCons picks {found['cl'] or 'no compiler'}")
    if COMPILER not in found["banner"]:
        first = (found["banner"].splitlines() or ["nothing"])[0]
        problems.append(f"compiler {COMPILER} is required; cl.exe reports {first}")
    if f"\\include\\{SDK}\\" not in found["include"].lower():
        problems.append(f"Windows SDK {SDK} is required; it is not on the compiler's include path")
    return problems


def check_toolchain(source, env, accept_other):
    output = subprocess.check_output([sys.executable, "-c", PROBE, SDK], cwd=source, env=env, text=True)
    problems = toolchain_problems(json.loads(output.splitlines()[-1]))
    if problems and accept_other:
        print("Warning: the result will not match the pins. " + "; ".join(problems), flush=True)
        return
    require(not problems, "; ".join(problems) + ". Pass --other-toolchain to build anyway and pin your own files")


def command(target, source, jobs):
    # Without these two flags the build folder and the link time end up inside the executable.
    folder_free = [f"ccflags=/d1trimfile:{source / TREE}\\", "linkflags=/Brepro"]
    return [sys.executable, "-m", "SCons", f"-j{jobs}", *OPTIONS[target], *folder_free, f"mssdk_version={SDK}",
            f"angle_libs={source / 'angle'}", f"accesskit_sdk_path={source / 'accesskit'}"]


def limit_editor_help(tree):
    # All translations of the class reference together need many gigabytes of compiler memory.
    script = tree / "editor/SCsub"
    text = script.read_bytes()
    require(text.count(DOC_GLOB) + text.count(KOREAN_DOC_GLOB) == 1, "unexpected documentation glob in editor/SCsub")
    script.write_bytes(text.replace(DOC_GLOB, KOREAN_DOC_GLOB))


def pinned(target):
    if target == "editor":
        return EDITOR
    engine = json.loads(PINS.read_bytes())["engine"]
    return {key: engine[key] for key in ("size", "sha256")}


def compile_target(target, source, tree, out, env, jobs):
    if target == "editor":
        limit_editor_help(tree)
    log = out / f"build-{target}.log"
    line = command(target, source, jobs)
    print(subprocess.list2cmdline(line), flush=True)
    started = time.monotonic()
    with log.open("wb") as output:
        code = subprocess.run(line, cwd=tree, env=env, stdin=subprocess.DEVNULL, stdout=output, stderr=output).returncode
    require(code == 0, f"the {target} build failed ({code}); see {log}")
    built = out / EXECUTABLES[target]
    shutil.copyfile(tree / "bin" / built.name, built)
    found = identity(built)
    return {"file": str(built), **found, "equals_pin": found == pinned(target),
            "minutes": round((time.monotonic() - started) / 60, 1)}


def parser():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--source", type=Path, required=True, help="new folder for the engine source and its objects")
    cli.add_argument("--out", type=Path, required=True, help="new folder for the executables and logs")
    cli.add_argument("--downloads", type=Path, required=True, help="folder that holds or receives the archives")
    cli.add_argument("--target", choices=("both", *OPTIONS), default="both")
    cli.add_argument("--jobs", type=int, default=6, help="compilers at once; each can need 2 GB")
    cli.add_argument("--other-toolchain", action="store_true", help="accept a compiler or SDK the recipe does not pin")
    return cli


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        require(os.name == "nt", "this recipe requires Windows and MSVC")
        require(args.jobs > 0, "--jobs must be positive")
        check_python()
        source, out, downloads = (path.absolute() for path in (args.source, args.out, args.downloads))
        require(not source.exists() and not out.exists(), "--source and --out must be new folders")
        require(len(str(source)) <= MAX_SOURCE_PATH, f"--source must have at most {MAX_SOURCE_PATH} characters")
        require(" " not in str(source), "--source must not contain a space")
        downloads.mkdir(parents=True, exist_ok=True)
        tree = prepare(source, downloads)
        env = build_environment(source)
        check_toolchain(source, env, args.other_toolchain)
        out.mkdir(parents=True)
        targets = list(OPTIONS) if args.target == "both" else [args.target]
        report = {target: compile_target(target, source, tree, out, env, args.jobs) for target in targets}
        print(json.dumps(report, indent=2))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Compact Godot build failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
