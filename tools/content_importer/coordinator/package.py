"""The packaged layout, its manifest, and verification of the files on disk against it."""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

from content_importer.coordinator.events import CommandError, ExitCode

MANIFEST_NAME = "manifest.json"
MANIFEST_SCHEMA = "sg.content.package_manifest/1"
CHUNK = 1 << 20


def sha256_file(path: Path) -> tuple[int, str]:
    """(size, sha256 hex) of a file, read in chunks."""
    digest = hashlib.sha256()
    size = 0
    with open(path, "rb") as stream:
        while True:
            block = stream.read(CHUNK)
            if not block:
                break
            size += len(block)
            digest.update(block)
    return size, digest.hexdigest()


def package_digest(files: Iterable[dict[str, Any]]) -> str:
    """One digest over the sorted file list: `path<TAB>size<TAB>sha256` per line."""
    lines = [f"{entry['path']}\t{entry['size']}\t{entry['sha256']}\n" for entry in sorted(files, key=lambda item: item["path"])]
    return "sha256:" + hashlib.sha256("".join(lines).encode("utf-8")).hexdigest()


def inventory(root: Path) -> list[dict[str, Any]]:
    """Every file under `root` except the manifest itself, hashed, sorted by relative path."""
    entries = []
    for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
        if not path.is_file():
            continue
        relative = path.relative_to(root).as_posix()
        if relative == MANIFEST_NAME:
            continue
        size, digest = sha256_file(path)
        entries.append({"path": relative, "size": size, "sha256": digest})
    return entries


@dataclass
class PackageInfo:
    root: Path | None

    @property
    def packaged(self) -> bool:
        return self.root is not None

    @property
    def app_dir(self) -> Path:
        assert self.root is not None
        return self.root / "app"

    @property
    def interpreter(self) -> Path:
        assert self.root is not None
        return self.root / "runtime" / "python" / "python.exe"

    @property
    def godot_dir(self) -> Path:
        assert self.root is not None
        return self.root / "runtime" / "godot"

    def load_manifest(self) -> dict[str, Any]:
        assert self.root is not None
        return json.loads((self.root / MANIFEST_NAME).read_text(encoding="utf-8"))


def locate_package(module_file: str) -> PackageInfo:
    """The package root is two levels above `app/`, which holds this module's top-level package."""
    candidate = Path(module_file).resolve().parents[3]
    if (candidate / MANIFEST_NAME).is_file() and (candidate / "runtime" / "python" / "python.exe").is_file() and candidate.joinpath("app").is_dir():
        return PackageInfo(candidate)
    return PackageInfo(None)


def verify_files(root: Path, manifest: dict[str, Any]) -> dict[str, Any]:
    """Re-hash every file the manifest lists. Returns mismatches (first is the file to name), missing files, extras and the digest recomputed from disk."""
    mismatches: list[dict[str, Any]] = []
    missing: list[str] = []
    actual: list[dict[str, Any]] = []
    for entry in manifest["files"]:
        path = root / entry["path"]
        if not path.is_file():
            missing.append(entry["path"])
            continue
        size, digest = sha256_file(path)
        actual.append({"path": entry["path"], "size": size, "sha256": digest})
        if size != entry["size"] or digest != entry["sha256"]:
            mismatches.append({"path": entry["path"], "expected_size": entry["size"], "actual_size": size, "expected_sha256": entry["sha256"], "actual_sha256": digest})
    listed = {entry["path"] for entry in manifest["files"]}
    extras = sorted(
        path.relative_to(root).as_posix()
        for path in root.rglob("*")
        if path.is_file() and path.relative_to(root).as_posix() not in listed and path.relative_to(root).as_posix() != MANIFEST_NAME
    )
    return {"mismatches": mismatches, "missing": missing, "extras": extras, "digest": package_digest(actual)}


# Where an unlisted file is an integrity failure; a stray file at the package root or under licenses/ is not.
CHECKED_TREES = ("app/", "runtime/")


def require_intact(info: PackageInfo) -> dict[str, Any]:
    """Re-hash every file the manifest lists and refuse a package that differs from it (V1 contract section 11).

    A listed file that is missing or changed, or any file under `app/` or `runtime/` that the manifest does not
    list (`__pycache__` included), is `package_modified` with exit 5, naming the first such path: changed files
    first, then missing ones, then unlisted ones. Returns `{"digest", "files", "bytes"}` of the intact package.
    """
    assert info.root is not None
    try:
        manifest = info.load_manifest()
        listed = manifest["files"]
        declared = manifest["digest"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise CommandError(ExitCode.INTEGRITY, "package_modified", f"{MANIFEST_NAME} cannot be read: {error}", path=MANIFEST_NAME, mismatches=[], missing=[MANIFEST_NAME], extras=[]) from error
    verdict = verify_files(info.root, manifest)
    mismatches = [item["path"] for item in verdict["mismatches"]]
    missing = list(verdict["missing"])
    extras = [path for path in verdict["extras"] if path.startswith(CHECKED_TREES)]
    offenders = mismatches + missing + extras
    if offenders:
        first = offenders[0]
        what = "differs from" if mismatches else "is listed in but absent from" if missing else "is not listed in"
        raise CommandError(ExitCode.INTEGRITY, "package_modified", f"{first} {what} {MANIFEST_NAME}", path=first, mismatches=mismatches, missing=missing, extras=extras)
    if verdict["digest"] != declared:
        raise CommandError(ExitCode.INTEGRITY, "package_modified", f"the digest of the files differs from the one {MANIFEST_NAME} declares", path=MANIFEST_NAME, mismatches=[MANIFEST_NAME], missing=[], extras=[])
    return {"digest": declared, "files": len(listed), "bytes": sum(item["size"] for item in listed)}
