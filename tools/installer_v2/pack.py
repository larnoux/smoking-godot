"""Assemble the installed files and pack them into Setup."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import sys

HERE = Path(__file__).resolve().parent
NAME = "Smokin' Guns"
WORKER = "SmokinGunsContent/runtime/godot/sg-content-worker.exe"
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import build_launcher
import windows_setup


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def relative(path):
    require(not PurePosixPath(path).is_absolute() and "\\" not in path and ":" not in path
            and all(p and not p.endswith((" ", ".")) for p in path.split("/")), path)
    return path


def describe(path):
    return {"bytes": path.stat().st_size, "sha256": digest(path)}


def finish(stage, sdk, rc, version, previous):
    data = stage / "app/GameData"
    manifest = data / "package.json"
    inventory = {f.relative_to(data).as_posix(): describe(f) for f in sorted(data.rglob("*")) if f.is_file()}
    inventory[WORKER] = inventory["SmokinGuns.exe"]
    manifest.write_text(json.dumps({"version": version, "files": inventory}, sort_keys=True, indent=2),
                        encoding="utf8")
    exe = data.parent / (NAME + ".exe")
    build_launcher.build(sdk, manifest, rc / "app.res", exe, version=version)
    setup = stage / (NAME + " Setup.exe")
    windows_setup.bundle(sdk, rc, manifest, setup, version=version, previous=previous)
    return {"package": describe(setup), "launcher": describe(exe), "inventory": describe(manifest),
            "prepared_files": len(inventory), "version": version}
