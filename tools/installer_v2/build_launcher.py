"""Offline Windows launcher build and unit checks. Submit through the shared server."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parent / "launcher"


def environment(sdk):
    env = os.environ.copy()
    if sdk:
        sdk = sdk.resolve(strict=True)
        env.update(CARGO_HOME=str(sdk / "cargo"), RUSTUP_HOME=str(sdk / "rustup"),
                   PATH=str(sdk / "cargo/bin") + os.pathsep + env["PATH"])
    env["CARGO_BUILD_JOBS"] = "3"
    env["CARGO_NET_OFFLINE"] = "true"
    env["RUSTFLAGS"] = "-C target-feature=+crt-static"
    env["CMAKE_TOOLCHAIN_FILE"] = str(ROOT.parents[1] / "installer/msvc.cmake")
    if not env.get("CMAKE") and not shutil.which("cmake", path=env["PATH"]):
        roots = (os.environ.get("ProgramFiles(x86)"), os.environ.get("ProgramFiles"))
        pattern = "Microsoft Visual Studio/*/*/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe"
        candidates = sorted(path for root in roots if root for path in Path(root).glob(pattern))
        if candidates:
            env["CMAKE"] = str(candidates[-1])
    return env


def cargo(env, *args):
    binary = shutil.which("cargo", path=env["PATH"])
    if not binary:
        raise FileNotFoundError("cargo.exe")
    subprocess.run([binary, *args], env=env, cwd=ROOT, check=True)


def build(sdk, manifest, resource, output, payload=None, *, version=None, previous=""):
    from pe_image import require_system32_imports

    env = environment(sdk)
    env.pop("SG_RELEASE_VERSION", None)
    env["SG_PREVIOUS_RELEASES"] = previous
    if version:
        env["SG_RELEASE_VERSION"] = version
    env["SG_MANIFEST_HASH"] = hashlib.sha256(manifest.read_bytes()).hexdigest()
    env["SG_SETUP_PAYLOAD"] = hashlib.sha256(payload).hexdigest() if payload else ""
    # A mutable install receipt alone must never authorize Setup to launch a program.
    game = manifest.parent.parent / "Smokin' Guns.exe"
    env["SG_GAME_HASH"] = hashlib.sha256(game.read_bytes()).hexdigest() if payload else ""
    env["SG_RESOURCE"] = str(resource.resolve(strict=True))
    cargo(env, "build", "--locked", "--release")
    source = ROOT / (env.get("CARGO_TARGET_DIR") or "target") / "release/sg-launch.exe"
    require_system32_imports(source)
    with source.open("rb") as src, output.open("xb") as dst:
        shutil.copyfileobj(src, dst)
        if payload:
            dst.write(payload)
            dst.write(len(payload).to_bytes(8, "little"))


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--sdk", type=Path)
    p.add_argument("--init-lock", action="store_true")
    p.add_argument("--fmt", action="store_true")
    p.add_argument("--check-store",action="store_true")
    args = p.parse_args()
    env = environment(args.sdk)
    if args.init_lock:
        cargo(env, "generate-lockfile", "--offline")
    cargo(env, "fmt", *([] if args.fmt else ["--check"]))
    cargo(env, "test", "--locked")
    cargo(env, "clippy", "--locked", "--all-targets", "--", "-D", "warnings")
    if args.check_store:
        store = ROOT.parents[2] / "assets/_restricted_derivatives/sva2"
        if store.resolve() != store:
            p.error("Redirected test store")
        env["SG_STORE_FIXTURE"] = str(store)
        cargo(env, "test", "--locked", "--release", "--bin", "sg-launch", "real_owned_store", "--", "--ignored", "--nocapture")
