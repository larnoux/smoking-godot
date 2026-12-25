"""The identity of a map-worker kit: one 64-digit hash that is the same for two builds of one tree and moves with anything that can change a bake.

`workers/godot/map_worker/build_map_worker.py` writes `sg_map_worker/kit.json`, and three of the kit's files are written by the editor, not copied
(`kit.json` `not_deterministic`: the class cache and the two `project*.binary` files). Hashing the whole folder is therefore a number that may change
at every build. The identity leaves those three out and puts in what they are made from, so it is a function of the source tree, the two derived
settings texts, the two export preset files and the editor's version line.

The text that is hashed (UTF-8, LF; each line is one JSON array, so no value can run into the next one):

    ["sg.maps.kit_identity/1"]
    ["engine_editor", <the editor's `--version` line>]
    ["settings", "default", <sha256 of the derived `project.godot` text for the default entry>]
    ["settings", "consumer", <the same for the consumer entry>]
    ["preset", "default", <sha256 of the bytes of `project_binary_preset.cfg`>]
    ["preset", "consumer", <the same for `project_binary_consumer_preset.cfg`>]
    ["entry", <entry point name>, <its wrapper's class name>]            one per entry point, sorted by name
    ["file", <path relative to the kit, POSIX>, <sha256>]                 one per kit file, sorted by path

The `file` rows are every file the manifest lists EXCEPT the paths in its `not_deterministic` list; `kit.json` itself is never a row (it lists the
others). The hashes are taken from the files on disk when the identity is asked for, never copied from `kit.json`, and the kit is first held to its
manifest: a file whose size or hash differs from its row, a listed file that is missing, and a file on disk that the manifest does not list are all
refused (`KitIdentityError`), as is a manifest that lacks the keys an identity needs (a kit built before they were written).

Standard library only.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
from pathlib import Path
from typing import Any

__all__ = ["IDENTITY_SCHEME", "KitIdentityError", "identity_text", "kit_identity"]

IDENTITY_SCHEME = "sg.maps.kit_identity/1"
KIT_SCHEMA = "sg.content.map_worker_kit/1"
MANIFEST_PATH = "sg_map_worker/kit.json"
SHA256 = re.compile(r"^[0-9a-f]{64}$")
SETTINGS_KEYS = ("default", "consumer")


class KitIdentityError(Exception):
    """The kit cannot be given an identity. `reason` is the stable name (`kit_unreadable`, `kit_schema`, `kit_manifest_without_identity_keys`,
    `kit_row_invalid`, `kit_file_missing`, `kit_file_size`, `kit_file_changed`, `kit_file_unlisted`), the message says which file or key."""

    def __init__(self, reason: str, message: str = "") -> None:
        super().__init__(f"{reason}: {message}" if message else reason)
        self.reason = reason


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _manifest(kit: Path) -> dict[str, Any]:
    path = kit / MANIFEST_PATH
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise KitIdentityError("kit_unreadable", f"{path}: {error}") from error
    if not isinstance(manifest, dict) or manifest.get("schema") != KIT_SCHEMA:
        raise KitIdentityError("kit_schema", str(manifest.get("schema") if isinstance(manifest, dict) else type(manifest).__name__))
    return manifest


def _hash_group(manifest: dict[str, Any], key: str) -> dict[str, str]:
    group = manifest.get(key)
    if not isinstance(group, dict) or set(group) != set(SETTINGS_KEYS) or not all(isinstance(group[name], str) and SHA256.match(group[name]) for name in SETTINGS_KEYS):
        raise KitIdentityError("kit_manifest_without_identity_keys", f"{key} must hold {' and '.join(SETTINGS_KEYS)} as 64 lower-case hex digits "
                                                                       "(a kit built before the identity was introduced lacks it)")
    return {name: group[name] for name in SETTINGS_KEYS}


def _rows(manifest: dict[str, Any]) -> list[dict[str, Any]]:
    rows = manifest.get("files")
    if not isinstance(rows, list) or not rows:
        raise KitIdentityError("kit_manifest_without_identity_keys", "files must be a non-empty list")
    seen: set[str] = set()
    for row in rows:
        path = row.get("path") if isinstance(row, dict) else None
        if (not isinstance(path, str) or not path or path.startswith("/") or "\\" in path or ".." in path.split("/") or path == MANIFEST_PATH
                or type(row.get("size")) is not int or not isinstance(row.get("sha256"), str) or not SHA256.match(row["sha256"])):
            raise KitIdentityError("kit_row_invalid", repr(row))
        if path in seen:
            raise KitIdentityError("kit_row_invalid", f"{path} is listed twice")
        seen.add(path)
    return sorted(rows, key=lambda row: row["path"])


def _on_disk(kit: Path) -> set[str]:
    found: set[str] = set()
    for folder, _names, files in os.walk(kit):
        for name in files:
            found.add((Path(folder) / name).relative_to(kit).as_posix())
    found.discard(MANIFEST_PATH)
    return found


def identity_text(kit_dir: str | os.PathLike[str]) -> str:
    """The text `kit_identity` hashes (see the module text), after the kit has been held to its manifest. Raises `KitIdentityError`."""
    kit = Path(kit_dir)
    manifest = _manifest(kit)
    engine = manifest.get("engine_editor")
    excluded = manifest.get("not_deterministic")
    entries = manifest.get("entry_points")
    if (not isinstance(engine, str) or not engine.strip() or not isinstance(excluded, list) or not all(isinstance(item, str) for item in excluded)
            or not isinstance(entries, dict) or not entries):
        raise KitIdentityError("kit_manifest_without_identity_keys", "engine_editor, not_deterministic and entry_points are needed")
    settings, presets = _hash_group(manifest, "settings_sha256"), _hash_group(manifest, "preset_sha256")
    rows = _rows(manifest)
    hashes: dict[str, str] = {}
    for row in rows:
        path = kit.joinpath(*row["path"].split("/"))
        if not path.is_file():
            raise KitIdentityError("kit_file_missing", row["path"])
        size = path.stat().st_size
        if size != row["size"]:
            raise KitIdentityError("kit_file_size", f"{row['path']}: {size} bytes on disk, {row['size']} in kit.json")
        hashes[row["path"]] = _sha256_file(path)
        if hashes[row["path"]] != row["sha256"]:
            raise KitIdentityError("kit_file_changed", row["path"])
    unlisted = sorted(_on_disk(kit) - set(hashes))
    if unlisted:
        raise KitIdentityError("kit_file_unlisted", ", ".join(unlisted[:5]) + (f" and {len(unlisted) - 5} more" if len(unlisted) > 5 else ""))
    lines: list[list[str]] = [[IDENTITY_SCHEME], ["engine_editor", engine]]
    lines += [["settings", name, settings[name]] for name in SETTINGS_KEYS]
    lines += [["preset", name, presets[name]] for name in SETTINGS_KEYS]
    for name in sorted(entries):
        class_name = entries[name].get("class_name") if isinstance(entries[name], dict) else None
        if not isinstance(class_name, str):
            raise KitIdentityError("kit_manifest_without_identity_keys", f"entry_points.{name} has no class_name")
        lines.append(["entry", name, class_name])
    skipped = set(excluded)
    lines += [["file", row["path"], hashes[row["path"]]] for row in rows if row["path"] not in skipped]
    return "".join(json.dumps(line, ensure_ascii=True, separators=(",", ":")) + "\n" for line in lines)


def kit_identity(kit_dir: str | os.PathLike[str]) -> str:
    """64 lower-case hex digits: the sha256 of `identity_text(kit_dir)`. Raises `KitIdentityError`."""
    return hashlib.sha256(identity_text(kit_dir).encode("ascii")).hexdigest()
