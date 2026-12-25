#!/usr/bin/env python3
"""Build worker.pck, the pack the release export template runs as the content worker.

    python build_worker_pack.py --out <dir> [--godot-editor <exe>]

The pack is made with PCKPacker from a copy of this folder's runtime files, using the
editor binary headless. It prints the pack's path, size and SHA-256.

The engine is never taken from PATH. Resolution order: --godot-editor, the environment
variable SMOKING_GODOT (a file, or a folder holding Godot_v*_win64.exe), tools/godot/ in
this checkout, then tools/godot/ in the main checkout found through
`git rev-parse --git-common-dir`.

Standard library only. The helpers below are reused by the tests.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PACK_NAME = "worker.pck"
RUNTIME_SUFFIXES = {".gd", ".tscn", ".godot", ".cfg"}
BUILD_ONLY = {"build_pack.gd"}
CREATE_NO_WINDOW = 0x08000000


class EngineNotFound(RuntimeError):
    pass


def repo_root() -> Path:
    for parent in HERE.parents:
        if (parent / "project.godot").is_file() and (parent / "tools").is_dir():
            return parent
    return HERE.parents[3]


def _editor_in_folder(folder: Path) -> Path | None:
    if not folder.is_dir():
        return None
    candidates = sorted(
        p for p in folder.glob("Godot_v*_win64.exe") if "console" not in p.name.lower()
    )
    return candidates[-1] if candidates else None


def _main_checkout(root: Path) -> Path | None:
    try:
        out = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--git-common-dir"],
            capture_output=True, text=True, timeout=30, creationflags=CREATE_NO_WINDOW,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0 or not out.stdout.strip():
        return None
    common = Path(out.stdout.strip())
    if not common.is_absolute():
        common = root / common
    return common.resolve().parent


def find_godot_editor(explicit: str | os.PathLike | None = None) -> Path | None:
    """Return the editor binary, or None. Never looks at PATH."""
    if explicit:
        p = Path(explicit)
        if p.is_dir():
            return _editor_in_folder(p)
        return p if p.is_file() else None
    env = os.environ.get("SMOKING_GODOT")
    if env:
        p = Path(env)
        found = _editor_in_folder(p) if p.is_dir() else (p if p.is_file() else None)
        if found:
            return found
    root = repo_root()
    found = _editor_in_folder(root / "tools" / "godot")
    if found:
        return found
    main = _main_checkout(root)
    if main:
        return _editor_in_folder(main / "tools" / "godot")
    return None


def find_export_template(editor: Path, kind: str = "release") -> Path | None:
    """Return windows_<kind>_x86_64.exe from the editor's own export_templates folder."""
    name = f"windows_{kind}_x86_64.exe"
    roots = [editor.parent / "editor_data" / "export_templates"]
    appdata = os.environ.get("APPDATA")
    if appdata:
        roots.append(Path(appdata) / "Godot" / "export_templates")
    for base in roots:
        if base.is_dir():
            for version_dir in sorted(base.iterdir(), reverse=True):
                candidate = version_dir / name
                if candidate.is_file():
                    return candidate
    return None


def kill_tree(pid: int) -> None:
    subprocess.run(
        ["taskkill", "/PID", str(pid), "/T", "/F"],
        capture_output=True, creationflags=CREATE_NO_WINDOW, timeout=30,
    )


def run_process(cmd, timeout: float, cwd=None, env=None, hold=None):
    """Run cmd with a hard timeout. Kills the whole process tree on expiry.

    Returns (returncode, timed_out, stdout_bytes, stderr_bytes, wall_seconds).
    `hold` is an optional callable(proc) run while the process is alive, for tests that
    must act during the run; it receives the Popen object.
    """
    started = time.monotonic()
    proc = subprocess.Popen(
        [str(c) for c in cmd], cwd=cwd, env=env,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        creationflags=CREATE_NO_WINDOW,
    )
    timed_out = False
    try:
        if hold is not None:
            hold(proc)
        out, err = proc.communicate(timeout=max(0.1, timeout - (time.monotonic() - started)))
    except subprocess.TimeoutExpired:
        timed_out = True
        kill_tree(proc.pid)
        out, err = proc.communicate()
    except BaseException:
        kill_tree(proc.pid)
        proc.communicate()
        raise
    return proc.returncode, timed_out, out, err, time.monotonic() - started


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _stage(stage: Path) -> list[str]:
    copied = []
    for src in sorted(HERE.iterdir()):
        if src.is_file() and (src.suffix in RUNTIME_SUFFIXES or src.name in BUILD_ONLY):
            shutil.copyfile(src, stage / src.name)
            copied.append(src.name)
    return copied


def build_pack(editor: Path, out_dir: Path, timeout: float = 180.0) -> dict:
    """Build out_dir/worker.pck. Raises RuntimeError with the engine log on failure."""
    out_dir = Path(out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    pack = out_dir / PACK_NAME
    if pack.exists():
        pack.unlink()
    stage = Path(tempfile.mkdtemp(prefix="sg_worker_stage_"))
    log = stage / "build.log"
    try:
        _stage(stage)
        cmd = [
            editor, "--headless", "--path", stage, "--log-file", log,
            "--script", "build_pack.gd", "--", "--out", pack,
        ]
        code, timed_out, out, err, wall = run_process(cmd, timeout, cwd=stage)
        log_text = log.read_text(encoding="utf-8", errors="replace") if log.exists() else ""
        if timed_out:
            raise RuntimeError(f"editor timed out after {timeout:.0f}s while building the pack\n{log_text}")
        if code != 0 or not pack.is_file():
            raise RuntimeError(f"pack build failed (exit {code})\n{log_text}")
        if "SCRIPT ERROR" in log_text:
            raise RuntimeError(f"pack build logged a script error\n{log_text}")
    finally:
        shutil.rmtree(stage, ignore_errors=True)
    return {"path": pack, "size": pack.stat().st_size, "sha256": sha256_file(pack), "seconds": wall}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True, help="directory that receives worker.pck")
    ap.add_argument("--godot-editor", help="Godot editor binary (file or folder)")
    ap.add_argument("--timeout", type=float, default=180.0)
    args = ap.parse_args(argv)
    editor = find_godot_editor(args.godot_editor)
    if editor is None:
        print("error: no Godot editor found (use --godot-editor or SMOKING_GODOT)", file=sys.stderr)
        return 3
    try:
        info = build_pack(editor, Path(args.out), args.timeout)
    except RuntimeError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 4
    print(f"path: {info['path']}")
    print(f"size: {info['size']}")
    print(f"sha256: {info['sha256']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
