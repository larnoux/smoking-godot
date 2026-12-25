import argparse
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tokenize

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
import reference


def cargo(*args):
    subprocess.run(["cargo", args[0], "--locked", *args[1:]], cwd=ROOT, check=True)


def has_comment(data):
    return any(tok.type == tokenize.COMMENT for tok in tokenize.tokenize(io.BytesIO(data).readline))


def lint():
    if not has_comment(b"x = 1 # trailing") or has_comment(b"x = '#'"):
        raise RuntimeError("comment checker regression")
    for directory, children, files in os.walk(ROOT):
        if Path(directory) == ROOT:
            children[:] = [name for name in children if name != "target"]
        for name in files:
            path = Path(directory) / name
            if path.suffix in {".gd", ".cmake"} and b"#" in path.read_bytes():
                raise ValueError(f"comments prohibited in {path}")
            if path.suffix == ".py" and has_comment(path.read_bytes()):
                raise ValueError(f"comments prohibited in {path}")
    cargo("clippy", "--workspace", "--all-targets", "--all-features", "--", "-D", "warnings")
    os.environ["RUSTDOCFLAGS"] = "-Dwarnings"
    cargo("doc", "--workspace", "--no-deps", "--document-private-items")
    subprocess.run(["cargo", "fmt", "--all", "--check"], cwd=ROOT, check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["importer", "preflight", "unit"])
    parser.add_argument("--sdk", type=Path, default=os.environ.get("SG_RUST_SDK"))
    parser.add_argument("--reference-zip", type=Path, default=os.environ.get("SG_REFERENCE_ZIP"))
    parser.add_argument("--scratch", type=Path)
    args = parser.parse_args()
    reference.verify()
    if args.sdk:
        sdk = args.sdk.resolve(strict=True)
        os.environ["RUSTUP_HOME"] = str(sdk / "rustup")
        os.environ["CARGO_HOME"] = str(sdk / "cargo")
        os.environ["PATH"] = str(sdk / "cargo/bin") + os.pathsep + os.environ["PATH"]
    os.environ["CARGO_BUILD_JOBS"] = "3"
    if os.name == "nt" and "CMAKE" not in os.environ and not shutil.which("cmake"):
        vs = Path(os.environ["ProgramFiles(x86)"]) / "Microsoft Visual Studio"
        candidates = sorted(vs.glob("*/*/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe"))
        if candidates:
            os.environ["CMAKE"] = str(candidates[-1])
    if args.mode in {"importer", "preflight"}:
        import build_native
        pinned = build_native.PINS["reference"]
        engine_zip = args.reference_zip or ROOT.parents[1] / "work" / (pinned["name"] + ".zip")
        if not engine_zip.is_file() or build_native.identity(engine_zip)["sha256"] != pinned["archive_sha256"]:
            parser.error(f"set SG_REFERENCE_ZIP to the {pinned['name']} archive (invalid or absent: {engine_zip})")
        if args.mode == "preflight":
            print(pinned["name"], build_native.PINS["engine"]["line"])
            for program in ("rustc", "cargo", os.environ.get("CMAKE", "cmake")):
                subprocess.run([program, "--version"], check=True)
            return
        target = "x86_64-pc-windows-msvc"
        artifacts = sdk / "static" if args.sdk else ROOT.parents[1] / "work/sg"
        os.environ["CMAKE_TOOLCHAIN_FILE"] = str(ROOT / "msvc.cmake")
        os.environ["CARGO_TARGET_DIR"] = str(artifacts)
        os.environ["CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS"] = "-Ctarget-feature=+crt-static"
        cargo("build", "--release", "--target", target, "--bin", "sg-installer")
        subprocess.run([sys.executable, "-I", "-B", ROOT / "build_native.py",
                        "--reference-zip", engine_zip.resolve(strict=True),
                        "--exe", artifacts / target / "release/sg-installer.exe",
                        "--out", args.scratch.absolute()], check=True)
        return
    if args.mode == "unit":
        lint()
        subprocess.run([sys.executable, "-I", "-B", "-m", "unittest", "discover",
                        "-s", str(ROOT), "-p", "*_test.py"], cwd=ROOT, check=True)
        cargo("test", "--workspace", "--all-targets")


if __name__ == "__main__":
    main()
