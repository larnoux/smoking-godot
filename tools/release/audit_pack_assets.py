"""Asset completeness audit for a staged release build.

The owner's requirement (2026-10-02): "make sure we never miss assets on release ... better to
fail than missing maps or textures or assets."  Every defect in this pipeline so far was
something ABSENT that nothing warned about -- a map with no bundle, no sound, bots with no
navgraph, a flat-colour sky -- and each passed every gate because every gate ran on the
machine that built the release, where the source lanes exist.  So this audit reads **only the
built artefact**: the union file table of the three packs (SmokinGuns.pck, MapData.pck,
Content.pck), the way the engine would mount them, and asks it by name whether the files the
game will ask for are there.

Two layers, one tool:

  static   Layer 1.  Reads the packs; needs no engine.  Checks, per map and per declared
           table, that every file the runtime asks for is in the union table.  It also asks
           the opposite question of the same table: does any file in the build name the
           machine that built it (a drive letter, a UNC share)?  It also asks WHICH pack carries
           the map list and the graphs (`check_pack_homes`: MapData.pck, once, and not the code
           pack), because the union cannot say which copy of a path the game reads.  The host-path
           sweep reads every file
           of every pack, decides from the bytes what each one is, and takes its patterns from
           release_surface.json `host_path_free`; see `check_host_paths`.  Offenders the
           owner has accepted for now are listed there with a reason under `known_offenders`
           and only ever shrink (a ratchet): see `settle_known_host_paths`.
  diff     Layer 2's verdict.  Compares the missing-asset events an exported build reported
           when it loaded every map (scripts/runtime/asset_audit.gd) with the same
           audit run in the checkout, which is the baseline of misses the ORIGINAL game's
           data makes inherent.  Fails on anything the build has and the checkout does not.
  installed  The gate of a build that ships NO original data (SmokinGuns.exe, a code-only
           SmokinGuns.pck, and the importer package SmokinGunsContent/).  It asks the opposite of
           `static`, of the finished files: the packs it lists are there, MapData.pck and
           Content.pck are not, no pack entry is in an asset lane, the code pack is under its
           ceiling, the host-path sweep and the runtime-hook check of `static` pass on it, and
           the package is exactly what its manifest says (every file listed, with its size and
           SHA-256), holds no game-data format, no .pck but the worker's, and its licences.
           Inputs: release_surface.json `installed_route`.  Reads files only; runs no engine.

What "present" means (this is the part that cannot be a single rule):

  raw       the file itself is in a pack.  Required by every reader that opens source bytes:
            Image.load_from_file, Image.load, FileAccess, AudioStream*.load_from_file, GLTF
            append_from_file, and any `FileAccess.file_exists` guard (which answers false in an
            export for a file that exists only as an imported resource).
  resource  raw, OR the `.import` sidecar AND an imported artefact it names are in a pack
            (or a `.remap` / `.gdc` for scripts and scenes).  Enough only for a reader that
            goes through ResourceLoader.

Which reader a path belongs to is DERIVED from the asking script (see `reader_kind`), not
hand-listed; `release_surface.json` -> `asset_audit` carries the few overrides with reasons.

Exit codes: 0 nothing missing and no host path, 1 something the game asks for is not in the
build or a file in it names the build machine, 2 the tool could not do its job (unreadable
pack, missing declaration, no host-path patterns).  A tool that cannot look must not look
like a tool that looked and found nothing.
"""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import mmap
import os
import re
import struct
import sys
import time
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any, Iterable

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
sys.path.insert(0, str(HERE))

PACK_MAGIC = 0x43504447  # "GDPC"
PACK_REL_FILEBASE = 2

# Order the engine mounts them in: the exe's own pack first, then release_data_pack.gd's
# PACK_NAMES with replace_files=false, so the earlier pack wins a duplicate path.
PACK_ORDER = ["SmokinGuns.pck", "MapData.pck", "Content.pck"]


class AuditError(Exception):
    """The tool could not look (exit 2). Never a finding."""


# --------------------------------------------------------------------------- packs


class Member:
    """One file's bytes inside a mapped pack: what `PackSet.read` reads, for a copy that the
    union table does not point at (a shadowed one)."""

    def __init__(self, blob: mmap.mmap, offset: int, size: int) -> None:
        self._blob, self._offset, self.size = blob, offset, size

    def read(self, start: int = 0, length: int | None = None) -> bytes:
        end = self.size if length is None else min(self.size, start + length)
        return self._blob[self._offset + start : self._offset + end]


class PackSet:
    """The union file table of a build's packs, with the bytes behind it.

    Opens with mmap, because the packs are a gigabyte each and the audit reads a handful of
    small files from them. Names are stored without the `res://` prefix.

    A path in two packs is one file to the engine (the earlier pack wins), so `has`, `read`,
    `size` and `names` answer for the union. The later copy is still in its pack and still
    ships, so it is kept as well, and `copies()` lists both for the checks that must see bytes.
    """

    def __init__(self) -> None:
        self._files: dict[str, tuple[int, int, int]] = {}
        self._maps: list[mmap.mmap] = []
        self._handles: list[Any] = []
        self._pack_names: list[str] = []
        self._shadows: list[tuple[str, int, int, int]] = []  # (name, pack index, offset, size)
        self.pack_counts: dict[str, int] = {}
        self.shadowed: list[str] = []

    @classmethod
    def from_build(cls, build_dir: Path) -> "PackSet":
        ps = cls()
        for name in PACK_ORDER:
            path = build_dir / name
            if path.exists():
                ps.add_pack(path)
        return ps

    def add_pack(self, path: Path) -> None:
        handle = open(path, "rb")
        try:
            mapped = mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ)
        except ValueError as exc:  # an empty file cannot be mapped
            handle.close()
            raise AuditError(f"{path}: cannot be read as a pack ({exc})") from exc
        index = len(self._maps)
        self._maps.append(mapped)
        self._handles.append(handle)
        self._pack_names.append(path.name)
        count = 0
        for name, offset, size in _read_table(mapped, str(path)):
            count += 1
            if name in self._files:
                self.shadowed.append(name)
                self._shadows.append((name, index, offset, size))
                continue
            self._files[name] = (index, offset, size)
        self.pack_counts[path.name] = count

    def close(self) -> None:
        for mapped in self._maps:
            mapped.close()
        for handle in self._handles:
            handle.close()
        self._maps, self._handles = [], []

    # --- queries

    def has(self, name: str) -> bool:
        return norm(name) in self._files

    def size(self, name: str) -> int:
        return self._files[norm(name)][2]

    def names(self) -> Iterable[str]:
        return self._files.keys()

    def read(self, name: str, start: int = 0, length: int | None = None) -> bytes:
        index, offset, size = self._files[norm(name)]
        end = size if length is None else min(size, start + length)
        return self._maps[index][offset + start : offset + end]

    def copies(self) -> list[tuple[str, str, bool, Member]]:
        """(name, pack file name, is_shadowed, bytes) for EVERY copy of every file, the one the
        union answers with and the ones it hides, ordered by name then by pack."""
        rows: list[tuple[str, int, bool, Member]] = [
            (name, index, False, Member(self._maps[index], offset, size))
            for name, (index, offset, size) in self._files.items()]
        rows += [(name, index, True, Member(self._maps[index], offset, size))
                 for name, index, offset, size in self._shadows]
        rows.sort(key=lambda row: (row[0], row[1]))
        return [(name, self._pack_names[index], shadowed, member) for name, index, shadowed, member in rows]

    def any_under(self, prefix: str) -> bool:
        prefix = norm(prefix).rstrip("/") + "/"
        return any(n.startswith(prefix) for n in self._files)


def norm(path: str) -> str:
    return path[6:] if path.startswith("res://") else path


def _read_table(blob: mmap.mmap, label: str) -> list[tuple[str, int, int]]:
    """(name, absolute_offset, size) for every file in one pack. Format reference:
    core/io/file_access_pack.cpp; the same header inspect_pck.read_pack reads, plus the offset."""
    if len(blob) < 8 or struct.unpack_from("<I", blob, 0)[0] != PACK_MAGIC:
        raise AuditError(f"{label}: not a Godot pack (no GDPC magic at offset 0)")
    pack_format = struct.unpack_from("<I", blob, 4)[0]
    flags = 0
    file_base = 0
    if pack_format >= 3:
        flags = struct.unpack_from("<I", blob, 20)[0]
        file_base = struct.unpack_from("<Q", blob, 24)[0]
        cursor = struct.unpack_from("<Q", blob, 32)[0]
    else:
        cursor = 4 + 16
        if pack_format >= 2:
            flags = struct.unpack_from("<I", blob, 20)[0]
            file_base = struct.unpack_from("<Q", blob, 24)[0]
            cursor += 12
        cursor += 16 * 4
    relative = bool(flags & PACK_REL_FILEBASE)
    (count,) = struct.unpack_from("<I", blob, cursor)
    cursor += 4
    rows: list[tuple[str, int, int]] = []
    for _ in range(count):
        (path_len,) = struct.unpack_from("<I", blob, cursor)
        cursor += 4
        raw = bytes(blob[cursor : cursor + path_len])
        cursor += path_len
        offset, size = struct.unpack_from("<QQ", blob, cursor)
        cursor += 16 + 16  # offset+size, md5
        if pack_format >= 2:
            cursor += 4
        rows.append((norm(raw.rstrip(b"\x00").decode("utf-8", "replace")),
                     offset + (file_base if relative else 0), size))
    return rows


# --------------------------------------------------------------------- findings

HOST_PATH = "host_path"  # Finding.category of a file that names the machine that built the release


@dataclass
class Finding:
    category: str
    path: str
    asker: str
    detail: str = ""
    inherent: bool = False  # absent from the checkout as well: the original's own data names it
    # Repo-relative paths any one of which satisfies the ask; the checkout baseline tests them.
    candidates: list[str] = field(default_factory=list)
    is_dir: bool = False
    # host_path only: how many machine paths the file holds (0 for a file that could not be read
    # and for a known_offenders row-level finding). The ratchet compares this, not the detail text.
    occurrences: int = 0
    # host_path only: the known_offenders row that lists this file, when one does.
    known_by: dict[str, Any] = field(default_factory=dict)

    def as_json(self) -> dict[str, Any]:
        return {"category": self.category, "path": self.path, "asker": self.asker,
                "detail": self.detail, "inherent": self.inherent, "occurrences": self.occurrences,
                "known": bool(self.known_by), "known_row": self.known_by.get("path", "")}

    def line(self) -> str:
        """`MISS     [hook] ...` is a format audit_build_assets.ps1 greps; keep it byte-identical.
        A host-path finding is not a missing file, so it gets its own tag and verb."""
        if self.category == HOST_PATH:
            extra = f"  ({self.detail})" if self.detail else ""
            return f"{'HOSTPATH':8} [{self.category}] {self.path}{extra}\n         forbidden by {self.asker}"
        tag = "INHERENT" if self.inherent else "MISS"
        extra = f"  ({self.detail})" if self.detail else ""
        return f"{tag:8} [{self.category}] {self.path}{extra}\n         asked by {self.asker}"


# ------------------------------------------------------------------ presence rules


def import_targets(ps: PackSet, path: str) -> list[str]:
    """Imported artefacts a `.import` sidecar names. Empty when there is no sidecar."""
    sidecar = norm(path) + ".import"
    if not ps.has(sidecar):
        return []
    text = ps.read(sidecar).decode("utf-8", "replace")
    targets: list[str] = []
    for line in text.splitlines():
        if re.match(r"^(path(\.[a-z0-9_]+)?|dest_files)\s*=", line):
            targets += [norm(t) for t in re.findall(r'"(res://[^"]+)"', line)]
    return targets


def has_imported(ps: PackSet, path: str) -> bool:
    """The `.import` sidecar is in a pack AND at least one artefact it names is.

    `any`, not `all`: a texture import lists a variant per GPU format and the exporter keeps
    only the one the preset selects, so requiring every dest_file would fail every texture.
    """
    return any(ps.has(t) for t in import_targets(ps, path))


def has_converted(ps: PackSet, path: str) -> bool:
    """A script or scene the exporter wrote as `<file>.remap` / `.gdc` instead of the source."""
    p = norm(path)
    return ps.has(p + ".remap") or (p.endswith(".gd") and ps.has(p + "c"))


def present(ps: PackSet, path: str, kind: str) -> bool:
    """`kind` is 'raw' or 'resource'; see the module docstring."""
    if ps.has(path):
        return True
    if kind == "raw":
        return False
    return has_imported(ps, path) or has_converted(ps, path)


def explain_absence(ps: PackSet, path: str, kind: str) -> str:
    if kind == "raw" and not ps.has(path) and (has_imported(ps, path) or has_converted(ps, path)):
        return "only the imported copy is in the build; this reader opens the raw file"
    return ""


# ------------------------------------------------------------------ configuration

DEFAULT_CONFIG: dict[str, Any] = {
    "scan_roots": ["scripts", "scenes", "tools/maps"],
    # The one script that joins a lane root to a game-relative name on behalf of its callers
    # (`PRIVATE_ROOT + source_path`). A script that references it hands its relative names to it.
    "bank_script": "scripts/presentation/audio/private_sound_bank.gd",
    "relative_prefixes": ["sound", "gfx", "hud", "models", "textures", "env", "ui", "menu",
                          "particles", "wqfx", "sprites", "fonts", "levelshots", "music"],
    "file_extensions": ["wav", "ogg", "mp3", "tga", "jpg", "jpeg", "png", "pcx", "bmp", "dds",
                        "webp", "shader", "skin", "hit", "dat", "txt", "json", "cfg", "glb",
                        "gltf", "navgraph", "mapbundle", "lightgrid", "material", "gdshaderinc"],
    "audio_extensions": ["wav", "ogg", "mp3"],
    "data_extensions": ["json", "cfg", "navgraph", "material", "gdshaderinc", "txt", "lightgrid",
                        "mapbundle"],
    "raw_reader_patterns": [
        r"Image\.load_from_file", r"Image\.load\(", r"\.load_from_file\(", r"FileAccess\.",
        r"append_from_file", r"load_from_buffer", r"PrivateSoundBank", r"private_sound_bank",
        # The content resolver's readers hand back source bytes (`content_image.gd`,
        # `content_catalogue.gd`, `ContentServices.resolver().read_bytes`), whatever else the
        # asking script still loads as a resource.
        r"ContentImage", r"content_image", r"ContentCatalogue", r"content_catalogue",
        r"ContentServices", r"content_services",
    ],
    "resource_reader_patterns": [r"ResourceLoader\.(load|exists)", r"(^|[^\w.])load\("],
    "not_runtime_prefixes": ["work/", "tests/", "planning/", "experiments/", "releases/",
                             "tools/godot/", "assets/original/", "assets/_restricted_derivatives/spawn_review",
                             "assets/_restricted_derivatives/map_bundle/",
                             "assets/_restricted_derivatives/canyon_deathmatch/issue_reports"],
    "ignore_literals": [],
    "force_kind": [],
    "ignore_directories": [],
    "tables": [],
    # [{"file": "scripts/x.gd", "root": "res://assets/.../", "why": "..."}]: game-relative names in
    # `file` are joined to `root` by a consumer in another file, so they are audited under it.
    "name_files": [],
    "json_sweep_skip": ["releases/", ".godot/", "map_navigation/", "reference_maps/scenarios/",
                        "issue_reports/", "asset_catalogue/models/", "tools/godot/"],
    "json_sweep_max_bytes": 8 * 1024 * 1024,
    "runtime_ignore_events": [],
}


def load_config(surface_path: Path | None) -> dict[str, Any]:
    cfg = json.loads(json.dumps(DEFAULT_CONFIG))
    if surface_path and surface_path.exists():
        surface = json.loads(surface_path.read_text(encoding="utf-8-sig"))
        for key, value in (surface.get("asset_audit") or {}).items():
            if not key.startswith("_"):
                cfg[key] = value
    return cfg


# ------------------------------------------------------------------------ maps


def check_maps(ps: PackSet, maps: list[str], surface: dict[str, Any]) -> list[Finding]:
    """Per map: every per_map_required file by name, the bundle's own header against the pack,
    the scenes' dependencies, and a levelshot the catalogue's `FileAccess.file_exists` finds."""
    out: list[Finding] = []
    required = surface.get("per_map_required") or []
    if not required:
        raise AuditError("release_surface.json declares no per_map_required: the audit would check no map")
    for map_id in maps:
        for row in required:
            path = row["path"].replace("{map}", map_id)
            if not ps.has(path):
                out.append(Finding("map", path, f"release_surface.json per_map_required ({map_id})",
                                   row.get("why", "")[:120]))
        out += _check_bundle_headers(ps, map_id)
        out += _check_scene_dependencies(ps, map_id)
        out += _check_lightgrid(ps, map_id)
        out += _check_levelshot(ps, map_id)
    return out


PACK_HOME = "pack_home"  # Finding.category of a map-lane file that is in the wrong pack, or in two


def check_pack_homes(ps: PackSet, maps: list[str], surface: dict[str, Any]) -> list[Finding]:
    """Which PACK carries the map list and the graphs (release_surface.json `pack_homes`).

    The union table answers "is the file in the build"; it cannot answer "which copy will the
    game read". release_data_pack.gd mounts the data packs with replace_files=false and the
    engine mounts the executable's own pack first, so a path two packs carry is read from the
    earlier one, silently (planning/research/20261009-i06-pack-mount-experiments.md, E1). The map
    manifest and the graphs sat in the code pack, which made a pack built by the importer for the
    same lane unable to supply them. They are in the data pack now. This asks the finished packs:

      * the code pack holds nothing of the lanes (`code_pack_forbidden`, substrings of its table),
      * the manifest, and each audited map's graph, are in the data pack and ONLY there,
      * nothing but graphs is packed under map_navigation/ (`data_pack_only_under`): the
        `.engine.json`, `.build.json` and `.spacing.json` files a graph build leaves are no
        runtime input.

    A graph that is absent from every pack is reported by per_map_required already, and not twice."""
    homes = surface.get("pack_homes")
    if not isinstance(homes, dict) or not homes.get("code_pack") or not homes.get("data_pack"):
        raise AuditError("release_surface.json declares no pack_homes (code_pack, data_pack): the audit "
                         "would not know which pack the map list and the graphs belong in")
    code, data = str(homes["code_pack"]), str(homes["data_pack"])
    asker = "release_surface.json pack_homes"
    out: list[Finding] = []
    rows = ps.copies()
    packs_of: dict[str, list[str]] = {}
    for name, pack, _shadowed, _member in rows:
        packs_of.setdefault(name, []).append(pack)

    for needle in homes.get("code_pack_forbidden") or []:
        hits = sorted({name for name, pack, _s, _m in rows if pack == code and needle in name})
        for name in hits[:5]:
            out.append(Finding(PACK_HOME, name, f"{asker} code_pack_forbidden ({needle})",
                               f"{code} must not carry it; the map lanes are {data}'s"))
        if len(hits) > 5:
            out.append(Finding(PACK_HOME, f"{needle}  (and {len(hits) - 5} more)", f"{asker} code_pack_forbidden",
                               f"{len(hits)} path(s) in {code}"))

    already = {row["path"].replace("{map}", m) for row in surface.get("per_map_required") or [] for m in maps}
    wanted = [(path, False) for path in homes.get("data_pack_required") or []]
    wanted += [(template.replace("{map}", m), True) for template in homes.get("data_pack_required_per_map") or []
               for m in maps]
    for path, per_map in wanted:
        where = packs_of.get(norm(path), [])
        if not where:
            if not (per_map and path in already):
                out.append(Finding(PACK_HOME, path, f"{asker} data_pack_required", f"in no pack; it belongs in {data}"))
        elif where != [data]:
            out.append(Finding(PACK_HOME, path, f"{asker} data_pack_required",
                               f"in {', '.join(where)}; it must be in {data} and nowhere else"))

    for rule in homes.get("data_pack_only_under") or []:
        prefix, suffix = str(rule["prefix"]), str(rule["suffix"])
        stray = sorted(name for name in packs_of if name.startswith(prefix) and not name.endswith(suffix))
        for name in stray[:5]:
            out.append(Finding(PACK_HOME, name, f"{asker} data_pack_only_under ({prefix}*{suffix})",
                               "a build by-product nothing in the game reads"))
        if len(stray) > 5:
            out.append(Finding(PACK_HOME, f"{prefix}  (and {len(stray) - 5} more)", f"{asker} data_pack_only_under",
                               f"{len(stray)} files not ending in {suffix}"))
    out += _check_manifest_rows(ps, maps, homes)
    return out


def _check_manifest_rows(ps: PackSet, maps: list[str], homes: dict[str, Any]) -> list[Finding]:
    """The map list the game reads names every audited map as available: map_arena.gd refuses a
    map with no row (`map_arena_not_in_manifest_<id>`) or one that is not available, and the picker
    would not offer it. Read from the copy the engine reads, which is the union's."""
    out: list[Finding] = []
    for path in homes.get("data_pack_required") or []:
        if not path.endswith("reference_maps/manifest.json") or not ps.has(path):
            continue
        try:
            rows = json.loads(ps.read(path)).get("maps")
        except (ValueError, AttributeError):
            out.append(Finding("map", path, "map_arena.gd _load_manifest", "the map list is not a JSON object"))
            continue
        status = {str(r.get("id")): str(r.get("status")) for r in rows or [] if isinstance(r, dict)}
        for map_id in maps:
            if map_id not in status:
                out.append(Finding("map", path, f"map_arena.gd _load_manifest ({map_id})", "no row for this map"))
            elif status[map_id] != "available":
                out.append(Finding("map", path, f"map_arena.gd _load_manifest ({map_id})",
                                   f"status is {status[map_id]!r}, not 'available'"))
    return out


BUNDLE_LANE = "assets/_restricted_derivatives/map_bundles/"


def _check_bundle_headers(ps: PackSet, map_id: str) -> list[Finding]:
    out: list[Finding] = []
    for profile in ("play", "collision"):
        stem = f"{BUNDLE_LANE}{map_id}.{profile}"
        header_path = stem + ".mapbundle"
        if not ps.has(header_path):
            continue  # already reported by per_map_required
        raw = ps.read(header_path, 0, 12)
        if raw[:4] != b"SGMB" or len(raw) < 12:
            out.append(Finding("map", header_path, "map_bundle_format.gd header", "not an SGMB bundle"))
            continue
        length = struct.unpack_from("<I", raw, 8)[0]
        try:
            header = json.loads(ps.read(header_path, 12, length))
        except ValueError:
            out.append(Finding("map", header_path, "map_bundle_format.gd header", "header JSON unreadable"))
            continue
        asker = f"{map_id}.{profile}.mapbundle header"
        if str(header.get("map_id")) != map_id or str(header.get("profile")) != profile:
            out.append(Finding("map", header_path, asker,
                               f"header says {header.get('map_id')}/{header.get('profile')}"))
        payload = norm(str(header.get("payload_resource", "")))
        if not payload or not ps.has(payload):
            out.append(Finding("map", payload or "(no payload_resource)", asker, "the scene half the header names"))
        elif int(header.get("payload_bytes", -1)) != ps.size(payload):
            out.append(Finding("map", payload, asker,
                               f"header says {header.get('payload_bytes')} bytes, pack holds {ps.size(payload)}"))
        if int(header.get("shared_textures", 0)) > 0 and not ps.any_under(BUNDLE_LANE + "textures"):
            out.append(Finding("map", BUNDLE_LANE + "textures/", asker,
                               f"header counts {header.get('shared_textures')} shared texture(s); none are in the build"))
    return out


def scene_dependencies(data_reader) -> list[tuple[str, str]]:
    """(type, path) for every external resource a binary .res/.scn names, or [] when the
    format is not one this reads. `data_reader(start, length)` returns raw file bytes.

    The bake writes RSCC: a header then independently zstd-compressed 4 KiB blocks, so the
    external-resource table (at the front of the decompressed stream) needs only the first
    few blocks. Python 3.14's compression.zstd does the decompression."""
    head = data_reader(0, 20)
    if head[:4] == b"RSRC":
        stream = data_reader(4, 1 << 20)
        return _parse_ext_resources(stream, 0)
    if head[:4] != b"RSCC":
        return []
    from compression import zstd  # Python 3.14+

    mode, block_size, total = struct.unpack_from("<3I", head, 4)
    if mode != 2:
        return []
    block_count = (total + block_size - 1) // block_size
    sizes = struct.unpack("<%dI" % block_count, data_reader(16, 4 * block_count))
    base = 16 + 4 * block_count
    decoded = bytearray()
    cursor = base
    for taken, size in enumerate(sizes):
        decoded += zstd.decompress(data_reader(cursor, size))
        cursor += size
        if taken >= 3:
            try:
                return _parse_ext_resources(bytes(decoded), 0)
            except struct.error:
                if taken > 256:
                    raise
    return _parse_ext_resources(bytes(decoded), 0)


def _parse_ext_resources(d: bytes, pos: int) -> list[tuple[str, str]]:
    cur = pos
    _big, _real, _major, _minor, fmt = struct.unpack_from("<5I", d, cur)
    cur += 20

    def ustr() -> str:
        nonlocal cur
        (n,) = struct.unpack_from("<I", d, cur)
        cur += 4
        if n > len(d):
            raise struct.error("string longer than the buffer read so far")
        text = d[cur : cur + n].rstrip(b"\x00").decode("utf-8", "replace")
        cur += n
        return text

    ustr()  # resource type
    _importmd, flags, _uid = struct.unpack_from("<QIQ", d, cur)
    cur += 20
    if flags & 8:  # HAS_SCRIPT_CLASS
        ustr()
    cur += 11 * 4
    (strings,) = struct.unpack_from("<I", d, cur)
    cur += 4
    for _ in range(strings):
        ustr()
    (count,) = struct.unpack_from("<I", d, cur)
    cur += 4
    out: list[tuple[str, str]] = []
    for _ in range(count):
        kind = ustr()
        path = ustr()
        if fmt >= 3:
            cur += 8
        out.append((kind, path))
    return out


def _check_scene_dependencies(ps: PackSet, map_id: str) -> list[Finding]:
    out: list[Finding] = []
    for profile in ("play", "collision"):
        scene = f"{BUNDLE_LANE}{map_id}.{profile}.scene.res"
        if not ps.has(scene):
            continue
        try:
            deps = scene_dependencies(lambda s, n, _p=scene: ps.read(_p, s, n))
        except (struct.error, ImportError, ValueError) as exc:
            out.append(Finding("map", scene, "scene_dependencies", f"cannot read the scene's dependency table: {exc}"))
            continue
        for kind, path in deps:
            if not path.startswith("res://"):
                continue
            if not present(ps, path, "resource"):
                out.append(Finding("map", norm(path), f"{map_id}.{profile}.scene.res ext_resource ({kind})"))
    return out


def _check_lightgrid(ps: PackSet, map_id: str) -> list[Finding]:
    path = f"{BUNDLE_LANE}{map_id}.lightgrid"
    if ps.has(path) and ps.read(path, 0, 4) != b"SGLG":
        return [Finding("map", path, "map_light_grid.gd load_sidecar", "not an SGLG sidecar")]
    return []


LEVELSHOT_LANES = [
    "assets/_restricted_upstream/sg_pak0/levelshots/",
    "assets/_restricted_upstream/included_fanpak0/levelshots/",
    "assets/_restricted_upstream/dm_xmas_source/levelshots/",
]


def _check_levelshot(ps: PackSet, map_id: str) -> list[Finding]:
    candidates = [f"{lane}{map_id}{ext}" for lane in LEVELSHOT_LANES for ext in (".jpg", ".tga", ".png")]
    if any(ps.has(c) for c in candidates):
        return []
    imported_only = [c for c in candidates if has_imported(ps, c)]
    detail = ("only the imported copy is in the build, and map_catalogue_source._levelshot_for "
              "uses FileAccess.file_exists" if imported_only else "no levelshot in any lane")
    return [Finding("map", candidates[0].rsplit(".", 1)[0] + ".{jpg,tga,png}",
                    "map_catalogue_source.gd:_levelshot_for", detail, candidates=candidates)]


# ------------------------------------------------------------------ runtime hook

HOOK_SCRIPTS = ["scripts/runtime/asset_audit.gd", "scripts/adapters/release/release_data_pack.gd"]


def check_runtime_hook(ps: PackSet) -> list[Finding]:
    """Layer 2 runs the build's own executable with `--asset-audit`; an executable whose main
    pack lacks asset_audit.gd would boot its menu and never answer. Refuse it up front, by name."""
    return [Finding("hook", path, "audit_build_assets.ps1 (Layer 2)",
                    "the build cannot be audited at run time: its executable does not carry the audit hook")
            for path in HOOK_SCRIPTS if not (ps.has(path) or has_converted(ps, path))]


# -------------------------------------------------------------------- catalogue


def check_catalogue(ps: PackSet, declaration: dict[str, Any]) -> list[Finding]:
    """Follow the catalogue the way pack_content_data.gd does, but through the PACK: the
    index's exported GLBs, and for each the manifest row's materials, runtime payload and
    textures and every skin's surface textures."""
    out: list[Finding] = []
    entries = [e for e in declaration.get("entries", []) if e.get("kind") == "catalogue"]
    if not entries:
        raise AuditError("demo_content.json declares no catalogue entry: the audit would check no model")
    for entry in entries:
        manifest_path = norm(str(entry.get("manifest", "")))
        index_path = norm(str(entry.get("index", "")))
        for path in (manifest_path, index_path):
            if not ps.has(path):
                out.append(Finding("catalogue", path, "demo_content.json catalogue entry", "the catalogue file itself"))
        if not (ps.has(manifest_path) and ps.has(index_path)):
            continue
        index = json.loads(ps.read(index_path))
        manifest = json.loads(ps.read(manifest_path))
        exported: set[str] = set()
        for row in index.get("entries", []):
            if str(row.get("status")) != "exported" or not row.get("path"):
                continue
            exported.add(str(row.get("source_id", "")))
            glb = norm(str(row["path"]))
            if not ps.has(glb):
                out.append(Finding("catalogue", glb, f"glb-index.json {row.get('source_id')}", "exported GLB"))
        for row in manifest.get("entries", []):
            ident = str(row.get("id", ""))
            if ident not in exported:
                continue
            asker = f"manifest.json {ident}"
            wanted: list[tuple[str, str]] = []
            for value in (row.get("materials") or {}).values():
                wanted.append((str(value), "material texture"))
            runtime = row.get("runtime") or {}
            wanted.append((str(runtime.get("path", "")), "model JSON payload"))
            for value in runtime.get("textures") or []:
                wanted.append((str(value), "runtime texture"))
            for skin in row.get("skins") or []:
                for value in (skin.get("surface_textures") or {}).values():
                    wanted.append((str(value), "skin texture"))
            for path, what in wanted:
                if path.startswith("res://") and not ps.has(path):
                    out.append(Finding("catalogue", norm(path), asker, what))
    return out


# --------------------------------------------------------------- source literals

STRING = re.compile(r"\"((?:[^\"\\\n]|\\.)*)\"|'((?:[^'\\\n]|\\.)*)'")
CONST_ROOT = re.compile(r"^\s*(?:static\s+)?const\s+([A-Z0-9_]+)\s*(?::\s*String)?\s*:?=\s*[\"']([^\"']+)[\"']")


def strip_comment(line: str) -> str:
    """GDScript comment cut that respects quotes (a `#` inside a string is not a comment:
    a Color("#ffaa00") once blinded another check in this repo)."""
    quote: str | None = None
    i = 0
    while i < len(line):
        c = line[i]
        if quote:
            if c == "\\":
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif c == "#":
            return line[:i]
        i += 1
    return line


@dataclass
class Literal:
    value: str
    file: str
    line: int
    # A dictionary key whose value is a complete `res://` path: a lookup name, not a file the
    # code opens. The value is what is opened, and it is its own literal.
    paired: bool = False


def is_lookup_key(code_lines: list[str], index: int, end: int) -> bool:
    """True when the string ending at column `end` of code_lines[index] is a dictionary key
    (`"name": ...`, but not `:=`) whose entry starts with a `res://assets/` string, on the
    same line or the next non-blank one (`[` allowed for the `[path, sha]` form)."""
    rest = code_lines[index][end:]
    match = re.match(r"\s*:(?!=)(.*)$", rest)
    if not match:
        return False
    after = match.group(1).strip()
    cursor = index
    while not after and cursor + 1 < len(code_lines):
        cursor += 1
        after = code_lines[cursor].strip()
    return re.match(r"""\[?\s*["']res://assets/""", after) is not None


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def scan_sources(repo: Path, cfg: dict[str, Any]) -> tuple[list[Literal], list[Literal], dict[str, str], set[str]]:
    """(literals, directory constants, per-file reader kind, files that use the sound bank)
    from the shipping source tree.

    This is the one input read from the source tree rather than from the build, and it is a
    *question*, not an answer: the source says what the game will ask for, the packs say
    whether it is there."""
    literals: list[Literal] = []
    directories: list[Literal] = []
    reader: dict[str, str] = {}
    bank_users: set[str] = set()
    bank_stem = Path(cfg["bank_script"]).stem if cfg.get("bank_script") else ""
    raw_re = [re.compile(p) for p in cfg["raw_reader_patterns"]]
    res_re = [re.compile(p, re.M) for p in cfg["resource_reader_patterns"]]
    for root in cfg["scan_roots"]:
        base = repo / root
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if path.suffix not in (".gd", ".tscn", ".tres") or not path.is_file():
                continue
            rel = path.relative_to(repo).as_posix()
            text = read_text(path)
            is_script = path.suffix == ".gd"
            lines = text.splitlines()
            code_lines = [strip_comment(l) if is_script else l for l in lines]
            code = "\n".join(code_lines)
            if is_script:
                is_raw = any(r.search(code) for r in raw_re)
                is_res = any(r.search(code) for r in res_re)
                reader[rel] = "resource" if (is_res and not is_raw) else "raw"
                if bank_stem and rel != cfg["bank_script"] and bank_stem in code:
                    bank_users.add(rel)
            else:
                reader[rel] = "resource"
            for number, line in enumerate(code_lines, 1):
                match = CONST_ROOT.match(line)
                if match and match.group(2).startswith("res://") and not re.search(r"\.[A-Za-z0-9]{1,12}$", match.group(2)) \
                        and "%" not in match.group(2) and "{" not in match.group(2):
                    directories.append(Literal(match.group(2), rel, number))
                for found in STRING.finditer(line):
                    literals.append(Literal(found.group(1) if found.group(1) is not None else found.group(2), rel, number,
                                            is_lookup_key(code_lines, number - 1, found.end())))
    return literals, directories, reader, bank_users


@dataclass
class LiteralResult:
    checked: int = 0
    skipped_dynamic: list[Literal] = field(default_factory=list)
    skipped_other: list[tuple[Literal, str]] = field(default_factory=list)
    findings: list[Finding] = field(default_factory=list)


def classify_literal(value: str, cfg: dict[str, Any], file_roots: list[str]) -> tuple[str, list[str]]:
    """('full'|'relative'|'unbuilt'|'dynamic'|'skip', candidate pack paths).

    A path is only a candidate when it is a COMPLETE file path: the format strings
    (`%d`, `{}`), directories and prose are skipped and listed, never guessed at.

    A game-relative name (`sound/x.wav`, `hud/y.tga`) is a file the game opens only where the
    code joins a lane root to it, so it is a candidate under exactly the roots `file_roots`
    names (the asking file's own directory constants, plus the sound bank's root when the file
    hands names to the bank) and nowhere else. With no root to join, the code does not turn it
    into a path - it is data a consumer elsewhere resolves - and it is 'unbuilt', not guessed
    against some lane."""
    exts = {e.lower() for e in cfg["file_extensions"]}
    if value.startswith("res://"):
        path = norm(value)
        if any(path.startswith(p) for p in cfg["not_runtime_prefixes"]):
            return "skip", []
        base = path.rsplit("/", 1)[-1]
        if base.startswith(".") or "." not in base:
            return "skip", []
        ext = base.rsplit(".", 1)[-1].lower()
        if not path.startswith("assets/") and ext not in {e.lower() for e in cfg["data_extensions"]}:
            return "skip", []
        if ext not in exts:
            return "skip", []
        if re.search(r"[%{}$]", path):
            return "dynamic", []
        return "full", [path]
    first = value.split("/", 1)[0]
    last = value.rsplit("/", 1)[-1]
    if "." not in last or value.endswith("/") or last.startswith("."):
        return "skip", []
    ext = last.rsplit(".", 1)[-1].lower()
    if ext not in exts or re.search(r"\s", value):
        return "skip", []
    named_like_a_game_path = "/" in value and first in cfg["relative_prefixes"]
    bare_asset_name = "/" not in value and ext in {e.lower() for e in cfg["audio_extensions"]} | {"png", "jpg", "tga"}
    if named_like_a_game_path or bare_asset_name:
        if re.search(r"[%{}$]", value):
            return "dynamic", []
        if not file_roots:
            return ("unbuilt" if named_like_a_game_path else "skip"), []
        return "relative", [norm(root).rstrip("/") + "/" + value for root in file_roots]
    return "skip", []


def is_pack_root(root: str) -> bool:
    """`assets/<lane>/<pack>`, e.g. `assets/_restricted_upstream/sg_pak0/`: the directory a
    game-relative name such as `sound/x.wav` is relative to."""
    parts = [p for p in norm(root).split("/") if p]
    return len(parts) == 3 and parts[0] == "assets"


def check_literals(ps: PackSet, repo: Path, cfg: dict[str, Any]) -> tuple[LiteralResult, list[Literal]]:
    literals, directories, reader, bank_users = scan_sources(repo, cfg)
    result = LiteralResult()
    ignore = {row["path"] for row in cfg.get("ignore_literals", [])}
    forced = {row["file"]: row["kind"] for row in cfg.get("force_kind", [])}
    roots_by_file: dict[str, list[str]] = {}
    for d in directories:
        if not any(norm(d.value).startswith(p) for p in cfg["not_runtime_prefixes"]):
            roots_by_file.setdefault(d.file, []).append(d.value)
    declared_roots: dict[str, list[str]] = {}
    for row in cfg.get("name_files", []):
        declared_roots.setdefault(row["file"], []).append(row["root"])
    # What a script that hands names to the sound bank gets joined to: the bank's own root.
    bank_roots = roots_by_file.get(cfg.get("bank_script", ""), [])
    seen: set[tuple[str, str]] = set()
    for lit in literals:
        joinable = list(roots_by_file.get(lit.file, []))
        if lit.file in bank_users:
            joinable += [r for r in bank_roots if r not in joinable]
        # A file whose names are handed to a consumer elsewhere can be declared in
        # release_surface.json `asset_audit.name_files`, with the root the consumer joins.
        for root in declared_roots.get(lit.file, []):
            if root not in joinable:
                joinable.append(root)
        if "/" in lit.value:
            # `sound/x.wav` is relative to a PACK, so only a pack-level root can be joined to it.
            # A deeper constant (`.../sg_pak0/hud/`, `.../asset_catalogue/glb/`) roots bare file
            # names; joining a `models/...` name to it would invent a path nothing opens.
            joinable = [r for r in joinable if is_pack_root(r)]
        kind_class, candidates = classify_literal(lit.value, cfg, joinable)
        if kind_class == "dynamic":
            result.skipped_dynamic.append(lit)
            continue
        if kind_class == "skip":
            continue
        if kind_class in ("relative", "unbuilt") and lit.paired:
            # `"sound/donut/gate_squeak.wav": ["res://.../Gate_Squeak.wav", sha]`: the key is
            # the lower-cased name a map entity uses to look the row up, the value is the file.
            result.skipped_other.append((lit, "lookup key; its res:// value is checked as its own literal"))
            continue
        if kind_class == "unbuilt":
            result.skipped_other.append((lit, "no lane root is joined to it in this file"))
            continue
        if any(norm(c) in ignore for c in candidates) or norm(lit.value) in ignore:
            continue
        ext = candidates[0].rsplit(".", 1)[-1].lower()
        need = forced.get(lit.file) or reader.get(lit.file, "raw")
        if ext in {e.lower() for e in cfg["audio_extensions"]}:
            need = "raw"  # no consumer here loads a source .wav/.ogg through ResourceLoader
        if lit.file.endswith((".tscn", ".tres")):
            need = "resource"
        key = (lit.file, lit.value)
        if key in seen:
            continue
        seen.add(key)
        result.checked += 1
        if any(present(ps, c, need) for c in candidates):
            continue
        detail = explain_absence(ps, candidates[0], need) or f"needs {need}"
        shown = candidates[0] if kind_class == "full" else f"{lit.value}  (under {', '.join(norm(r).rstrip('/').rsplit('/',1)[-1] for r in joinable)})"
        result.findings.append(Finding("literal", shown, f"{lit.file}:{lit.line}", detail,
                                       candidates=list(candidates)))
    return result, [d for d in directories]


def check_directories(ps: PackSet, directories: list[Literal], cfg: dict[str, Any]) -> list[Finding]:
    """Every directory constant a shipping script names must hold at least one file in the
    build: a whole lane that fell out of a pack leaves no per-file literal to notice."""
    ignore = {norm(row["path"]).rstrip("/") for row in cfg.get("ignore_directories", [])}
    out: list[Finding] = []
    seen: set[str] = set()
    for d in directories:
        path = norm(d.value).rstrip("/")
        if path in seen or path in ignore or any(path.startswith(p.rstrip("/")) for p in cfg["not_runtime_prefixes"]):
            continue
        seen.add(path)
        if not ps.any_under(path):
            out.append(Finding("directory", path + "/", f"{d.file}:{d.line}", "no file in any pack lives here",
                               candidates=[path], is_dir=True))
    return out


# -------------------------------------------------------------- JSON tables


def check_json_sweep(ps: PackSet, cfg: dict[str, Any]) -> tuple[list[Finding], int]:
    """Every shipped JSON that names a `res://assets/...` file by complete path: the data
    tables (menu skins, catalogue sidecars...). Reads the pack."""
    out: list[Finding] = []
    swept = 0
    exts = {e.lower() for e in cfg["file_extensions"]}
    ignore = {row["path"] for row in cfg.get("ignore_literals", [])}
    for name in sorted(ps.names()):
        if not name.endswith(".json") or any(s in name for s in cfg["json_sweep_skip"]):
            continue
        if ps.size(name) > cfg["json_sweep_max_bytes"]:
            continue
        try:
            doc = json.loads(ps.read(name))
        except ValueError:
            continue
        swept += 1
        seen: set[str] = set()
        for value in _strings(doc):
            if not value.startswith("res://assets/") or re.search(r"[%{}$*]", value):
                continue
            path = norm(value)
            ext = path.rsplit(".", 1)[-1].lower() if "." in path.rsplit("/", 1)[-1] else ""
            if ext not in exts or path in seen or path in ignore:
                continue
            seen.add(path)
            if not present(ps, path, "resource") or (ext in {"wav", "ogg", "tga", "jpg", "png"} and not ps.has(path)):
                out.append(Finding("json", path, name, "named by a shipped data table"))
    return out, swept


def _strings(node: Any) -> Iterable[str]:
    if isinstance(node, str):
        yield node
    elif isinstance(node, list):
        for item in node:
            yield from _strings(item)
    elif isinstance(node, dict):
        for item in node.values():
            yield from _strings(item)


# ---------------------------------------------------------------- host paths

HOST_PATH_ASKER = "release_surface.json host_path_free.forbidden_patterns"
GLB_JSON_CHUNK = 0x4E4F534A  # "JSON"
NUL_SCAN_SLICE = 64 * 1024
SAMPLE_WIDTH = 160


def _host_patterns(surface: dict[str, Any]) -> list[re.Pattern[str]]:
    """The patterns of release_surface.json `host_path_free.forbidden_patterns`, compiled.

    They are read from there and from nowhere else, so the preflight and this sweep cannot
    drift apart. A missing or empty list, or one that does not compile, is a tool that cannot
    look (exit 2), never a sweep that found nothing: with no patterns every file passes."""
    block = surface.get("host_path_free")
    raw = block.get("forbidden_patterns") if isinstance(block, dict) else None
    if not isinstance(raw, list) or not raw:
        raise AuditError("release_surface.json declares no host_path_free.forbidden_patterns: "
                         "the host-path sweep would pass anything")
    out: list[re.Pattern[str]] = []
    for pattern in raw:
        try:
            out.append(re.compile(pattern))
        except (re.error, TypeError) as exc:
            raise AuditError(f"host_path_free.forbidden_patterns {pattern!r} does not compile ({exc}): "
                             "the host-path sweep would pass anything") from exc
    return out


def _walk_keys_and_values(node: Any) -> Iterable[str]:
    """Every string in a decoded JSON document, dictionary KEYS included, in document order.

    `_strings` yields values only and check_json_sweep depends on that; a machine path used as
    a key is a leak all the same. Iterative: a document is allowed to be deeper than the stack."""
    stack = [node]
    while stack:
        item = stack.pop()
        if isinstance(item, str):
            yield item
        elif isinstance(item, list):
            stack.extend(reversed(item))
        elif isinstance(item, dict):
            for key, value in reversed(list(item.items())):
                stack.append(value)
                stack.append(key)  # popped first


def _excerpt(text: str, match: re.Match[str]) -> str:
    """The line holding `match`, cut to a width a log line can carry, with non-ASCII escaped so
    printing it can never raise on a console that is not UTF-8."""
    start = text.rfind("\n", 0, match.start()) + 1
    end = text.find("\n", match.end())
    end = len(text) if end < 0 else end
    if end - start > SAMPLE_WIDTH:
        start = max(start, match.start() - SAMPLE_WIDTH // 4)
        end = min(end, start + SAMPLE_WIDTH)
    return text[start:end].strip().encode("ascii", "backslashreplace").decode("ascii")


def _count_matches(patterns: list[re.Pattern[str]], text: str) -> tuple[int, str]:
    """(occurrences summed over every pattern, an excerpt at the earliest one). Occurrences, not
    distinct values: the preflight once reported one machine path for a manifest holding eighty."""
    total = 0
    first: re.Match[str] | None = None
    for pattern in patterns:
        for match in pattern.finditer(text):
            total += 1
            if first is None or match.start() < first.start():
                first = match
    return total, (_excerpt(text, first) if first is not None else "")


def _read_glb_json(member: Member) -> Any:
    """The decoded JSON chunk of a binary glTF. Raises ValueError, saying why, when it cannot.

    Header: magic `glTF`, version, total length; chunk 0: length, type (`JSON`), data. Only the
    JSON chunk is read: a catalogue GLB is mostly a binary buffer, and the paths are in the JSON."""
    size = member.size
    head = member.read(0, 20)
    if len(head) < 20:
        raise ValueError(f"only {len(head)} bytes, shorter than a GLB header")
    magic, _version, total, chunk_length, chunk_type = struct.unpack("<4sIIII", head)
    if magic != b"glTF":
        raise ValueError("no glTF magic at offset 0")
    if total > size:
        raise ValueError(f"header says {total} bytes, the file holds {size}")
    if chunk_type != GLB_JSON_CHUNK:
        raise ValueError(f"first chunk is type {chunk_type:#x}, not JSON")
    if 20 + chunk_length > size:
        raise ValueError(f"JSON chunk says {chunk_length} bytes, the file holds {size - 20} after its header")
    # Writers pad with spaces; a NUL pad is tolerated, since it is not a path.
    return json.loads(member.read(20, chunk_length).rstrip(b"\x00").decode("utf-8"))


def _read_text(member: Member) -> str | None:
    """The file as text, or None when it is binary.

    Binary = a NUL byte (looked for in bounded slices and stopped at the first, so a gigabyte
    of audio costs one slice) or not UTF-8. A UTF-16 BOM is the one exception to the NUL rule."""
    if member.read(0, 2) in (b"\xff\xfe", b"\xfe\xff"):
        try:
            return member.read().decode("utf-16")
        except UnicodeDecodeError:
            return None
    for start in range(0, member.size, NUL_SCAN_SLICE):
        if b"\x00" in member.read(start, NUL_SCAN_SLICE):
            return None
    try:
        return member.read().decode("utf-8-sig")
    except UnicodeDecodeError:
        return None


def _decoded_json(text: str) -> Any | None:
    """The document when `text` is a JSON object or array, whatever the file is called; None
    when it is not (a broken `.json` included: it is then tested as the raw text it is)."""
    if not text.lstrip().startswith(("{", "[")):
        return None
    try:
        return json.loads(text)
    except (ValueError, RecursionError):
        return None


def check_host_paths(ps: PackSet, surface: dict[str, Any]) -> tuple[list[Finding], dict[str, int]]:
    """Does any file in the build name the machine that built it?  Sweeps EVERY file of the
    packs, with no skip list, no size cap and no extension allow-list: the file that leaked is
    by definition one nobody listed. (`json_sweep_skip` excludes `reference_maps/scenarios/`,
    which holds 129 absolute paths.)  Dot-files are files.

    Every COPY is swept, not just the one the union table answers with. A path in two packs is
    one file to the engine, but the hidden copy's bytes ship all the same; its finding keeps the
    plain path and says which pack it is in, and a ratchet row counts it as a file of its own.

    What a file is comes from its bytes:
      GLB     `.glb` name or `glTF` magic: the JSON chunk, decoded, keys and values.
      JSON    text that parses as JSON, any extension: the DECODED strings, keys and values. In
              JSON a backslash is written `\\\\`, so a relative Windows path (`models\\\\items\\\\x.jpg`)
              matches the UNC pattern in the raw text and is no machine path once decoded.
      text    anything else without a NUL that decodes: tested raw. A `.json` that does not
              parse is here, not skipped.
      binary  the rest: counted as not swept, never called clean.

    Returns every offender (one Finding per file, with the occurrence count and one sample) and
    the counts: swept = text + json + glb, binary, glb_unreadable, shadowed (copies hidden by an
    earlier pack, all of them swept or counted like any other). It filters nothing: whether a
    known offender may be listed is `settle_known_host_paths`'s business, after this."""
    patterns = _host_patterns(surface)
    findings: list[Finding] = []
    counts = {"swept": 0, "text": 0, "json": 0, "glb": 0, "glb_unreadable": 0, "binary": 0, "shadowed": 0}
    for name, pack, shadowed, member in ps.copies():
        where = f"in {pack}, a copy the earlier pack's one shadows: " if shadowed else ""
        counts["shadowed"] += shadowed
        if name.lower().endswith(".glb") or member.read(0, 4) == b"glTF":
            try:
                doc = _read_glb_json(member)
            except ValueError as exc:  # json.JSONDecodeError and UnicodeDecodeError are ValueErrors
                counts["glb_unreadable"] += 1
                findings.append(Finding(HOST_PATH, name, HOST_PATH_ASKER,
                                        f"{where}could not be read, so it was not swept: {exc}"))
                continue
            counts["glb"] += 1
            strings: Iterable[str] = _walk_keys_and_values(doc)
        else:
            text = _read_text(member)
            if text is None:
                counts["binary"] += 1
                continue
            doc = _decoded_json(text)
            counts["text" if doc is None else "json"] += 1
            strings = (text,) if doc is None else _walk_keys_and_values(doc)
        counts["swept"] += 1
        total, sample = 0, ""
        for string in strings:
            hits, excerpt = _count_matches(patterns, string)
            if hits and not sample:
                sample = excerpt
            total += hits
        if total:
            findings.append(Finding(HOST_PATH, name, HOST_PATH_ASKER,
                                    f"{where}{total} machine path(s), e.g. {sample}", occurrences=total))
    return findings, counts


# ------------------------------------------------------------ the host-path ratchet

KNOWN_ASKER = "release_surface.json host_path_free.known_offenders"


def _is_count(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 1


def known_host_path_rows(surface: dict[str, Any]) -> list[dict[str, Any]]:
    """The validated rows of release_surface.json `host_path_free.known_offenders`.

    A row lists offenders that are known and not yet fixed:
        {"path": glob, "files": N, "per_file": P, "owner": who fixes it, "why": reason}
    The key is optional; absent or `[]` means no row. A row that is malformed is an AuditError,
    never ignored: a typo that silently dropped a row would turn a listed offender back into a
    failure, and one that silently widened it would excuse a file nobody listed. Keys starting
    with `_` are comments."""
    block = surface.get("host_path_free")
    raw = block.get("known_offenders") if isinstance(block, dict) else None
    if raw is None:
        return []
    if not isinstance(raw, list):
        raise AuditError("host_path_free.known_offenders must be a list of rows")
    rows: list[dict[str, Any]] = []
    for number, row in enumerate(raw, 1):
        label = f"host_path_free.known_offenders[{number}]"
        if not isinstance(row, dict):
            raise AuditError(f"{label} is not an object")
        clean = {k: v for k, v in row.items() if not str(k).startswith("_")}
        for key in ("path", "owner", "why"):
            if not isinstance(clean.get(key), str) or not clean[key].strip():
                raise AuditError(f"{label} needs a non-empty string `{key}`")
        for key in ("files", "per_file"):
            if not _is_count(clean.get(key)):
                raise AuditError(f"{label} needs an integer `{key}` of at least 1")
        rows.append(clean)
    return rows


def settle_known_host_paths(findings: list[Finding], surface: dict[str, Any]) -> tuple[list[Finding], list[Finding]]:
    """(failing, known): `findings` split by the known_offenders rows of the surface.

    A ratchet, as tests/release/export_safety_test.gd's ALLOWED is: a listed offender does not
    fail, and the list can only shrink.
      * a row can cover only a file whose finding is a COUNT of machine paths; one that could
        not be read is never covered;
      * a matched file holding more than `per_file` fails (it grew), with what the row allows;
      * a row matching more files than `files` fails once (a new file carries a machine path);
      * a row matching fewer, none included, fails once as stale: lower it or delete it;
      * the rest are known.
    `path` is an fnmatch glob, case-sensitive, `*` crossing folders (as the exporter's filter
    does). A file two rows claim is an AuditError. Findings of other categories pass through as
    failing. A shadowed copy is a file of its own, under its plain path."""
    rows = known_host_path_rows(surface)
    failing: list[Finding] = []
    known: list[Finding] = []
    claimed: dict[int, list[Finding]] = {i: [] for i in range(len(rows))}
    for finding in findings:
        if finding.category != HOST_PATH or finding.occurrences < 1:
            failing.append(finding)
            continue
        hits = [i for i, row in enumerate(rows) if fnmatch.fnmatchcase(finding.path, row["path"])]
        if len(hits) > 1:
            raise AuditError(f"{finding.path} is claimed by {len(hits)} host_path_free.known_offenders rows "
                             f"({', '.join(rows[i]['path'] for i in hits)}): one row per file")
        if hits:
            claimed[hits[0]].append(finding)
        else:
            failing.append(finding)
    for i, row in enumerate(rows):
        matched = claimed[i]
        for finding in matched:
            if finding.occurrences > row["per_file"]:
                failing.append(replace(finding, detail=f"{finding.detail}; known_offenders row {row['path']!r} "
                                                       f"allows at most {row['per_file']} per file"))
            else:
                finding.known_by = row
                known.append(finding)
        if len(matched) > row["files"]:
            failing.append(Finding(HOST_PATH, row["path"], KNOWN_ASKER,
                                   f"the row lists {row['files']} file(s) and {len(matched)} were found: "
                                   "a new file carries a machine path"))
        elif len(matched) < row["files"]:
            failing.append(Finding(HOST_PATH, row["path"], KNOWN_ASKER,
                                   f"the row is stale: it lists {row['files']} file(s) and only {len(matched)} "
                                   f"are left; lower `files` to {len(matched)} or delete the row"))
    return failing, known


def check_tables(ps: PackSet, cfg: dict[str, Any]) -> list[Finding]:
    """Hand-declared tables (release_surface.json asset_audit.tables): a JSON file, the list
    inside it, and which fields name files under which root. Hand-listed because nothing in the
    JSON says a field is a path; each row carries its reason."""
    out: list[Finding] = []
    for table in cfg.get("tables", []):
        source = norm(table["file"])
        if not ps.has(source):
            out.append(Finding("table", source, "release_surface.json asset_audit.tables", table.get("why", "")[:100]))
            continue
        doc = json.loads(ps.read(source))
        rows = doc.get(table.get("list_key", "entries"), [])
        for row in rows:
            for fld in table["fields"]:
                value = row.get(fld["name"])
                if not value:
                    continue
                path = norm(fld["root"]) .rstrip("/") + "/" + str(value)
                if not ps.has(path):
                    out.append(Finding("table", path, f"{source} {fld['name']}", table.get("why", "")[:100]))
    return out


# ----------------------------------------------------------------------- driver


def inherent_in_checkout(repo: Path, finding: Finding) -> bool:
    """Absent from the checkout too (no candidate, no import sidecar, and for a directory no
    file under it): what the original game's own data names that never existed. It only ever
    turns a miss into a listed non-failure; it cannot excuse a file the checkout has."""
    for candidate in finding.candidates or [finding.path]:
        target = repo / candidate
        if finding.is_dir:
            if target.is_dir() and any(target.rglob("*")):
                return False
        elif target.exists() or Path(str(target) + ".import").exists():
            return False
    return True


def drop_duplicate_literals(findings: list[Finding]) -> list[Finding]:
    """A table that lists a sound twice - `sound/x.wav` and the full `res://...` path beside its
    hash - asks for one file. Keep the full-path finding and drop the relative twin."""
    full = {f.path.lower() for f in findings if f.category == "literal" and "  (under " not in f.path}
    kept = []
    for f in findings:
        if f.category == "literal" and "  (under " in f.path and any(c.lower() in full for c in f.candidates):
            continue
        kept.append(f)
    return kept


@dataclass
class StaticReport:
    findings: list[Finding]
    checked: dict[str, int]
    skipped_dynamic: list[Literal]
    shadowed: list[str]
    pack_counts: dict[str, int]
    skipped_names: list[tuple[Literal, str]] = field(default_factory=list)
    host_path_counts: dict[str, int] = field(default_factory=dict)  # check_host_paths' second result
    # Offenders a known_offenders row lists. NOT in `findings`: that list is what fails.
    known_host_paths: list[Finding] = field(default_factory=list)


def run_static(build_dir: Path, repo: Path, maps: list[str] | None, surface_path: Path,
               declaration_path: Path, checkout_baseline: bool) -> StaticReport:
    if not surface_path.exists():
        raise AuditError(f"{surface_path} is missing: nothing declares what a map needs")
    surface = json.loads(surface_path.read_text(encoding="utf-8-sig"))
    cfg = load_config(surface_path)
    if not declaration_path.exists():
        raise AuditError(f"{declaration_path} is missing: nothing declares the catalogue")
    declaration = json.loads(declaration_path.read_text(encoding="utf-8-sig"))
    if maps is None:
        version = build_dir / "version.json"
        if version.exists():
            maps = list(json.loads(version.read_text(encoding="utf-8-sig")).get("maps") or [])
        if not maps:
            maps = list(surface.get("maps") or [])
    if not maps:
        raise AuditError("no maps to audit: version.json and release_surface.json declare none")
    findings: list[Finding] = []
    for name in surface.get("packs", {"SmokinGuns.pck": ""}):
        if not (build_dir / name).exists():
            findings.append(Finding("pack", name, "release_surface.json packs", "a pack the release is made of is missing"))
    if not (build_dir / "SmokinGuns.exe").exists():
        findings.append(Finding("pack", "SmokinGuns.exe", "build folder", "no executable"))
    ps = PackSet.from_build(build_dir)
    try:
        if not ps.pack_counts:
            raise AuditError(f"{build_dir}: no pack could be read")
        findings += check_runtime_hook(ps)
        findings += check_maps(ps, maps, surface)
        findings += check_pack_homes(ps, maps, surface)
        findings += check_catalogue(ps, declaration)
        lit_result, directories = check_literals(ps, repo, cfg)
        findings += lit_result.findings
        findings += check_directories(ps, directories, cfg)
        # The catalogue's own index and manifest are followed with their status rules above
        # (a `superseded` row names a GLB nothing ships); sweeping them blindly would call it a miss.
        cfg["json_sweep_skip"] = list(cfg["json_sweep_skip"]) + [
            norm(str(e.get(k, ""))) for e in declaration.get("entries", []) if e.get("kind") == "catalogue"
            for k in ("manifest", "index")]
        json_findings, swept = check_json_sweep(ps, cfg)
        findings += json_findings
        findings += check_tables(ps, cfg)
        host_findings, host_counts = check_host_paths(ps, surface)
        host_failing, known_host = settle_known_host_paths(host_findings, surface)
        findings += host_failing
        checked = {"maps": len(maps), "literals": lit_result.checked, "json_files": swept,
                   "directories": len(directories), "host_path_files": host_counts["swept"]}
        shadowed, counts = ps.shadowed, ps.pack_counts
    finally:
        ps.close()
    findings = drop_duplicate_literals(findings)
    if checkout_baseline:
        for f in findings:
            # A pack that is missing is never inherent, and neither is a machine path: the
            # checkout lacking the file says nothing about whether the build may name its host.
            if f.category in ("pack", HOST_PATH, PACK_HOME):
                continue
            f.inherent = inherent_in_checkout(repo, f)
    return StaticReport(findings, checked, lit_result.skipped_dynamic, shadowed, counts, lit_result.skipped_other,
                        host_counts, known_host)


# ------------------------------------------------------- the installed route

INSTALLED_ASKER = "release_surface.json installed_route"

# Finding.category of this route, one per kind of defect (the tests pin each). `hook` and
# `host_path` are the categories `static` uses, for the two checks reused unchanged.
INSTALLED_KINDS = (
    "pack", "executable", "absent_file", "extra_pack", "pack_size", "forbidden_entry",
    "package_folder", "package_launcher", "package_manifest", "package_unlisted", "package_missing",
    "package_size", "package_hash", "package_extension", "package_pck", "package_license", "package_python")

HASH_BLOCK = 1 << 20


@dataclass
class InstalledReport:
    findings: list[Finding]
    pack_counts: dict[str, int] = field(default_factory=dict)
    pack_bytes: dict[str, int] = field(default_factory=dict)
    host_path_counts: dict[str, int] = field(default_factory=dict)
    ceiling: int = 0
    package: dict[str, Any] = field(default_factory=dict)  # folder, listed, hashed_bytes, seconds


def _string_list(owner: dict[str, Any], key: str, where: str, allow_empty: bool = False) -> list[str]:
    value = owner.get(key)
    if (not isinstance(value, list) or not all(isinstance(v, str) and v for v in value)
            or (not value and not allow_empty)):
        raise AuditError(f"release_surface.json {where}.{key} must be a list of non-empty strings"
                         + ("" if allow_empty else ", and not an empty one"))
    return value


def installed_config(surface: dict[str, Any]) -> dict[str, Any]:
    """The `installed_route` block, checked. A block that is missing or malformed is a tool that
    cannot look (exit 2): with no packs, no lanes and no extensions listed, every build passes."""
    block = surface.get("installed_route")
    if not isinstance(block, dict):
        raise AuditError("release_surface.json has no installed_route: nothing declares what an installed build may hold")
    package = block.get("package")
    if not isinstance(package, dict):
        raise AuditError("release_surface.json installed_route.package is missing: nothing declares the importer package")
    ceiling = block.get("max_code_pack_bytes")
    if not isinstance(ceiling, int) or isinstance(ceiling, bool) or ceiling < 1:
        raise AuditError("release_surface.json installed_route.max_code_pack_bytes must be a positive integer")
    for key in ("executable",):
        if not isinstance(block.get(key), str) or not block[key]:
            raise AuditError(f"release_surface.json installed_route.{key} must be a non-empty string")
    for key in ("folder", "launcher"):
        if not isinstance(package.get(key), str) or not package[key]:
            raise AuditError(f"release_surface.json installed_route.package.{key} must be a non-empty string")
    if package.get("launcher_kind") != "rust-native":
        raise AuditError("release_surface.json installed_route.package.launcher_kind must be rust-native")
    for_files = package.get("licenses_for_files", {})
    if not isinstance(for_files, dict) or not all(
            isinstance(k, str) and isinstance(v, list) and all(isinstance(n, str) and n for n in v)
            for k, v in for_files.items()):
        raise AuditError("release_surface.json installed_route.package.licenses_for_files must map a file to a list of licence names")
    extensions = _string_list(package, "forbidden_extensions", "installed_route.package")
    if not all(e.startswith(".") and e == e.lower() for e in extensions):
        raise AuditError("release_surface.json installed_route.package.forbidden_extensions must be lower-case and start with a dot")
    return {
        "packs": _string_list(block, "packs", "installed_route"),
        "executable": block["executable"],
        "absent_files": _string_list(block, "absent_files", "installed_route", allow_empty=True),
        "forbidden_in_every_pack": _string_list(block, "forbidden_in_every_pack", "installed_route"),
        "max_code_pack_bytes": ceiling,
        "folder": package["folder"],
        "launcher": package["launcher"],
        "launcher_kind": package["launcher_kind"],
        "forbidden_extensions": extensions,
        "allowed_pck": _string_list(package, "allowed_pck", "installed_route.package", allow_empty=True),
        "required_licenses": _string_list(package, "required_licenses", "installed_route.package"),
        "licenses_for_files": for_files,
    }


def _forbidden_entry_findings(ps: PackSet, needles: list[str], source_of: dict[str, str]) -> list[Finding]:
    """One finding per forbidden string that any entry of any listed pack contains (a pack that
    swallowed a lane has tens of thousands of entries; each would be one line of the same fault).
    Shadowed copies count: they ship too."""
    names = [(name, pack) for name, pack, _shadowed, _member in ps.copies()]
    found: list[Finding] = []
    for needle in needles:
        hits = [(name, pack) for name, pack in names if needle in name]
        if hits:
            examples = ", ".join(name for name, _pack in hits[:3])
            packs = ", ".join(sorted({pack for _name, pack in hits}))
            found.append(Finding("forbidden_entry", hits[0][0], source_of[needle],
                                 f"{len(hits)} entry(ies) in {packs} contain {needle!r}, e.g. {examples}"))
    return found


def _package_files_on_disk(folder: Path) -> dict[str, int]:
    """Every file under the package folder except its own manifest.json, as {posix path: size}."""
    out: dict[str, int] = {}
    for current, _dirs, files in os.walk(folder):
        for name in files:
            full = Path(current) / name
            rel = full.relative_to(folder).as_posix()
            if rel == "manifest.json":
                continue
            out[rel] = full.stat().st_size
    return out


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            block = handle.read(HASH_BLOCK)
            if not block:
                return digest.hexdigest()
            digest.update(block)


def _manifest_rows(manifest: Any) -> tuple[dict[str, dict[str, Any]] | None, list[str]]:
    """({path: row} or None, problems) of a package manifest's `files`. A row is a dict with a
    string path, an integer size and a 64-hex sha256; a path must stay inside the package. None
    when there is no usable list at all: every file of the package would then be 'unlisted', one
    fault told a thousand times."""
    rows: dict[str, dict[str, Any]] = {}
    problems: list[str] = []
    files = manifest.get("files") if isinstance(manifest, dict) else None
    if not isinstance(files, list) or not files:
        return None, ["manifest.json has no `files` list, or an empty one"]
    for index, row in enumerate(files):
        path = row.get("path") if isinstance(row, dict) else None
        if not isinstance(path, str) or not path:
            problems.append(f"files[{index}] has no path")
            continue
        parts = path.replace("\\", "/").split("/")
        if path.startswith(("/", "\\")) or ":" in path or ".." in parts or "" in parts:
            problems.append(f"files[{index}] path {path!r} does not stay inside the package")
            continue
        size, digest = row.get("size"), row.get("sha256")
        if not isinstance(size, int) or isinstance(size, bool) or not isinstance(digest, str) \
                or not re.fullmatch(r"[0-9a-f]{64}", digest):
            problems.append(f"files[{index}] ({path}) has no integer size or no 64-hex sha256")
            continue
        path = path.replace("\\", "/")
        if path in rows:
            problems.append(f"{path} is listed twice")
        rows[path] = row
    return rows, problems


def _python_package_file(path: str, extension: str) -> bool:
    name = path.rsplit("/", 1)[-1]
    return (path.startswith(("app/", "runtime/python/"))
            or extension in {".py", ".pyc", ".pyd", ".pyo", ".pyw"}
            or name in {"py.exe", "pyw.exe"}
            or re.fullmatch(r"python[0-9]*w?(?:_d)?\.(?:exe|dll|zip|_pth)", name) is not None)


def check_package(build_dir: Path, cfg: dict[str, Any]) -> tuple[list[Finding], dict[str, Any]]:
    """The importer package against its own manifest and the route's rules. Reads the files and
    hashes the listed ones; starts no process (not even the launcher's `identity`)."""
    asker = f"{INSTALLED_ASKER}.package"
    folder = build_dir / cfg["folder"]
    stats: dict[str, Any] = {"folder": cfg["folder"], "listed": 0, "hashed_bytes": 0, "seconds": 0.0}
    if not folder.is_dir():
        return [Finding("package_folder", cfg["folder"], asker,
                        "the importer package is not in the build folder: a player would have no way to import his own game")], stats
    findings: list[Finding] = []
    if not (folder / cfg["launcher"]).is_file():
        findings.append(Finding("package_launcher", f"{cfg['folder']}/{cfg['launcher']}", asker, "the package has no launcher"))
    disk = _package_files_on_disk(folder)

    rows: dict[str, dict[str, Any]] | None = None
    manifest_path = folder / "manifest.json"
    manifest_rel = f"{cfg['folder']}/manifest.json"
    if not manifest_path.is_file():
        findings.append(Finding("package_manifest", manifest_rel, asker,
                                "the package has no manifest, so nothing says which files are the package's own"))
    else:
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8-sig"))
        except (OSError, ValueError) as exc:
            findings.append(Finding("package_manifest", manifest_rel, asker, f"unreadable: {exc}"))
        else:
            rows, problems = _manifest_rows(manifest)
            for problem in problems:
                findings.append(Finding("package_manifest", manifest_rel, asker, problem))
            if isinstance(manifest, dict):
                launcher = manifest.get("launcher")
                kind = launcher.get("kind") if isinstance(launcher, dict) else None
                if kind != cfg["launcher_kind"]:
                    findings.append(Finding("package_launcher", manifest_rel, asker,
                                            f"expected launcher kind {cfg['launcher_kind']!r}, found {kind!r}"))
                if (manifest.get("schema") != "sg.content.package_manifest/1"
                        or manifest.get("package") != cfg["folder"] or manifest.get("fixture_modules") is not False):
                    findings.append(Finding("package_manifest", manifest_rel, asker,
                                            "expected a production SmokinGunsContent package manifest"))
    if rows is not None:
        stats["listed"] = len(rows)
        began = time.monotonic()
        for path in sorted(set(disk) - set(rows)):
            findings.append(Finding("package_unlisted", f"{cfg['folder']}/{path}", asker,
                                    "a file in the package that the manifest does not list"))
        for path, row in sorted(rows.items()):
            if path not in disk:
                findings.append(Finding("package_missing", f"{cfg['folder']}/{path}", asker,
                                        "listed in the manifest, absent from the package"))
            elif disk[path] != row["size"]:
                findings.append(Finding("package_size", f"{cfg['folder']}/{path}", asker,
                                        f"{disk[path]:,} bytes on disk, {row['size']:,} in the manifest"))
            else:
                stats["hashed_bytes"] += disk[path]
                if _sha256(folder / path) != row["sha256"]:
                    findings.append(Finding("package_hash", f"{cfg['folder']}/{path}", asker,
                                            "same size as the manifest says, different SHA-256"))
        stats["seconds"] = round(time.monotonic() - began, 2)

    # What the package holds, whether or not the manifest says so: a game-data format or a pack
    # is a fault in a listed file and in an unlisted one alike.
    present = set(disk) | set(rows or {})
    forbidden = set(cfg["forbidden_extensions"])
    allowed = {p.lower() for p in cfg["allowed_pck"]}
    for path in sorted(present):
        lower = path.lower()
        extension = os.path.splitext(lower)[1]
        if _python_package_file(lower, extension):
            findings.append(Finding("package_python", f"{cfg['folder']}/{path}", asker,
                                    "the native importer package must not carry the Python importer or runtime"))
        if extension in forbidden:
            findings.append(Finding("package_extension", f"{cfg['folder']}/{path}", asker,
                                    f"a {extension} file: the importer package must not carry original or derived game data"))
        if extension == ".pck" and lower not in allowed:
            findings.append(Finding("package_pck", f"{cfg['folder']}/{path}", asker,
                                    "a .pck in the package other than the worker's: " + ", ".join(cfg["allowed_pck"])))
    needed = list(cfg["required_licenses"])
    for path, names in cfg["licenses_for_files"].items():
        if path in present:
            needed += names
    for name in sorted(set(needed)):
        rel = f"licenses/{name}"
        if disk.get(rel, 0) == 0:
            findings.append(Finding("package_license", f"{cfg['folder']}/{rel}", asker,
                                    "a required licence is empty" if rel in disk else "a required licence is missing"))
    return findings, stats


def run_installed(build_dir: Path, surface_path: Path) -> InstalledReport:
    if not build_dir.is_dir():
        raise AuditError(f"{build_dir} is not a folder")
    if not surface_path.exists():
        raise AuditError(f"{surface_path} is missing: nothing declares the installed route")
    surface = json.loads(surface_path.read_text(encoding="utf-8-sig"))
    cfg = installed_config(surface)
    in_packages = surface.get("forbidden_in_packages")
    if not isinstance(in_packages, list) or not in_packages or not all(isinstance(s, str) and s for s in in_packages):
        raise AuditError("release_surface.json forbidden_in_packages is missing or empty: "
                         "the code pack would be checked against nothing")
    asker = INSTALLED_ASKER
    findings: list[Finding] = []
    report = InstalledReport(findings, ceiling=cfg["max_code_pack_bytes"])

    # The build folder's top level.
    top = {p.name.lower(): p for p in build_dir.iterdir()}
    absent = {n.lower() for n in cfg["absent_files"]}
    listed = {n.lower() for n in cfg["packs"]}
    for name in cfg["packs"]:
        if not (build_dir / name).is_file():
            findings.append(Finding("pack", name, asker, "a pack the installed release is made of is missing"))
    if not (build_dir / cfg["executable"]).is_file():
        findings.append(Finding("executable", cfg["executable"], asker, "no executable"))
    for name in cfg["absent_files"]:
        if name.lower() in top:
            findings.append(Finding("absent_file", name, asker,
                                    "the installed release ships no original data, and this file is beside the executable"))
    for low, path in sorted(top.items()):
        if path.is_file() and low.endswith(".pck") and low not in listed and low not in absent:
            findings.append(Finding("extra_pack", path.name, asker,
                                    "a pack the installed release does not list: the game would mount it"))

    # The code pack(s): size, entries, hook, host paths.
    ps = PackSet()
    try:
        for name in cfg["packs"]:
            path = build_dir / name
            if not path.is_file():
                continue
            size = path.stat().st_size
            report.pack_bytes[name] = size
            if size > cfg["max_code_pack_bytes"]:
                findings.append(Finding("pack_size", name, asker,
                                        f"{size:,} bytes, over the ceiling of {cfg['max_code_pack_bytes']:,} "
                                        "(installed_route.max_code_pack_bytes): a code pack that big carries something besides code"))
            ps.add_pack(path)
        report.pack_counts = dict(ps.pack_counts)
        if ps.pack_counts:
            source_of = {n: "release_surface.json forbidden_in_packages" for n in in_packages}
            source_of.update({n: f"{asker}.forbidden_in_every_pack" for n in cfg["forbidden_in_every_pack"]})
            needles = list(cfg["forbidden_in_every_pack"]) + [n for n in in_packages if n not in cfg["forbidden_in_every_pack"]]
            findings += _forbidden_entry_findings(ps, needles, source_of)
            # Reused unchanged. The ratchet (`settle_known_host_paths`) is not: its rows list the
            # legacy packs' catalogue files, and a code pack has no known offender.
            findings += check_runtime_hook(ps)
            host_findings, report.host_path_counts = check_host_paths(ps, surface)
            findings += host_findings
    finally:
        ps.close()

    package_findings, report.package = check_package(build_dir, cfg)
    findings += package_findings
    return report


def _installed_line(f: Finding) -> str:
    if f.category in ("hook", HOST_PATH):
        return f.line()
    extra = f"  ({f.detail})" if f.detail else ""
    return f"{'FOUND':8} [{f.category}] {f.path}{extra}\n         required by {f.asker}"


def _print_installed(report: InstalledReport, build_dir: Path) -> int:
    print(f"ASSET_AUDIT installed build {build_dir.name}")
    for name, count in report.pack_counts.items():
        size = report.pack_bytes.get(name, 0)
        print(f"ASSET_AUDIT installed pack {name}: {count} entry(ies), {size:,} byte(s), ceiling {report.ceiling:,}")
    for name, size in report.pack_bytes.items():
        if name not in report.pack_counts:
            print(f"ASSET_AUDIT installed pack {name}: {size:,} byte(s), not read")
    hc = report.host_path_counts
    if hc:
        offending = sum(1 for f in report.findings if f.category == HOST_PATH)
        print(f"ASSET_AUDIT installed host paths: swept {hc.get('swept', 0)} file(s) ({hc.get('json', 0)} as JSON, "
              f"{hc.get('glb', 0)} GLB), {hc.get('binary', 0)} binary not swept, {offending} offending")
    pk = report.package
    print(f"ASSET_AUDIT installed package {pk.get('folder', '')}: {pk.get('listed', 0)} file(s) listed, "
          f"{pk.get('hashed_bytes', 0):,} byte(s) hashed in {pk.get('seconds', 0.0)} s")
    for f in report.findings:
        print(_installed_line(f))
    if report.findings:
        kinds: dict[str, int] = {}
        for f in report.findings:
            kinds[f.category] = kinds.get(f.category, 0) + 1
        print(f"ASSET_AUDIT FAILED installed route: {len(report.findings)} finding(s) ("
              + ", ".join(f"{k}={v}" for k, v in sorted(kinds.items())) + ")")
        return 1
    print("ASSET_AUDIT OK installed route")
    return 0


# ------------------------------------------------------------ Layer 2: the diff

_NUMBER = re.compile(r"-?\d+(\.\d+)?")
_HASH = re.compile(r"\b[0-9a-f]{16,}\b")
_BACKTRACE = re.compile(r"^\s*(at:|GDScript backtrace).*$", re.M)


def normalise_event(text: str) -> str:
    """The same event, spelled the same in the checkout and in the build: numbers and hashes
    folded, backtrace lines and spacing dropped. Paths are kept -- they are the point."""
    text = _BACKTRACE.sub("", text)
    text = _HASH.sub("<hash>", text)
    text = _NUMBER.sub("#", text)
    return " ".join(text.split())


@dataclass
class RunDiff:
    failures: list[str] = field(default_factory=list)
    inherent: list[tuple[str, str]] = field(default_factory=list)  # (map, event text)
    notes: list[str] = field(default_factory=list)
    # The audit itself is broken (not the build): the exit is 2, which is not a pass.
    broken: list[str] = field(default_factory=list)


STRING_STATUS = ("sky", "light_grid", "navigation")
COUNT_STATUS = ("item_drops", "item_models_loaded", "surfaces", "speaker_sounds_verified", "spawn_points",
                "speakers_authored")
# What the load left standing, written by `asset_audit.gd` `witnesses`. The string and count
# statuses above are blind to a part the audit never built: the sky and light-grid statuses are
# empty on success, and the speaker keys exist only when a bank was built.
WITNESSES = ("sky_built", "light_grid_built", "speakers_built")
# How many speakers the map authors, written by `asset_audit.gd` `speakers_authored` with the
# rule the arena uses to decide whether to build a bank. A map that authors some and built no
# bank in the checkout was not asked for one.
SPEAKERS_AUTHORED = "speakers_authored"


def diff_runs(build: dict[str, Any], baseline: dict[str, Any], expected_maps: list[str] | None = None,
              ignore_events: list[str] | None = None) -> RunDiff:
    """Fail on every miss in the build that the checkout baseline does not share.

    * a load error is fatal unless the baseline has the same one (a build cannot fall back to
      the BSP: map_arena returns bundle_required_in_build_*),
    * an event (warning, error, or a print that names a missing/refused thing) is fatal when its
      normalised text is not among the baseline's events for that map,
    * a status string the build reports and the baseline does not,
    * a counter (items built, speakers, ...) lower in the build than in the baseline: the
      silent kind, because MapItems.load_payload and the sound bank both skip what they cannot
      find without saying so,
    * a witness (sky, light grid, speakers built) true in the baseline and false or absent in
      the build; and, in `broken`, a sky or light grid no baseline map shows, or a baseline map
      that authors speakers and built no bank (the audit never asked)."""
    diff = RunDiff()
    ignored = [re.compile(p) for p in (ignore_events or [])]

    def kept(events: list[dict[str, Any]]) -> list[dict[str, Any]]:
        return [e for e in events if not any(r.search(e["text"]) for r in ignored)]

    b_maps = build.get("maps", {})
    c_maps = baseline.get("maps", {})
    wanted = expected_maps if expected_maps is not None else sorted(c_maps)
    for map_id in wanted:
        b = b_maps.get(map_id)
        c = c_maps.get(map_id)
        if b is None:
            diff.failures.append(f"{map_id}: the build's audit has no result for this map (not run, or the process died first)")
            continue
        if c is None:
            diff.notes.append(f"{map_id}: no baseline row; only the build's own load errors are judged")
            c = {"events": [], "status": {}, "load_error": ""}
        b_err, c_err = str(b.get("load_error", "")), str(c.get("load_error", ""))
        if b_err and b_err != c_err:
            diff.failures.append(f"{map_id}: failed to load in the build: {b_err}")
        elif b_err:
            diff.inherent.append((map_id, f"load error also in the baseline: {b_err}"))
        # Counted, not just listed: a sky that lost two more faces raises the same message two
        # more times, and a set would call that the baseline.
        base_counts: dict[str, int] = {}
        for e in kept(c.get("events", [])):
            key = normalise_event(e["text"])
            base_counts[key] = base_counts.get(key, 0) + 1
        build_counts: dict[str, int] = {}
        first_text: dict[str, dict[str, Any]] = {}
        for e in kept(b.get("events", [])):
            key = normalise_event(e["text"])
            build_counts[key] = build_counts.get(key, 0) + 1
            first_text.setdefault(key, e)
        for key, count in build_counts.items():
            event = first_text[key]
            allowed = base_counts.get(key, 0)
            if count <= allowed:
                diff.inherent.append((map_id, event["text"][:160]))
            elif allowed == 0:
                diff.failures.append(f"{map_id}: {event['kind']} not in the baseline: {event['text'][:200]}"
                                     + (f" (x{count})" if count > 1 else ""))
            else:
                diff.failures.append(f"{map_id}: {event['kind']} {count} times in the build, {allowed} in the baseline: "
                                     f"{event['text'][:160]}")
        for key in sorted(set(base_counts) - set(build_counts)):
            diff.notes.append(f"{map_id}: baseline-only event (the build did not repeat it): {key[:120]}")
        b_status, c_status = b.get("status", {}), c.get("status", {})
        for name in STRING_STATUS:
            bv, cv = str(b_status.get(name, "")), str(c_status.get(name, ""))
            if bv and bv != cv:
                diff.failures.append(f"{map_id}: status {name} = {bv!r} in the build, {cv!r} in the baseline")
        for name in COUNT_STATUS:
            if name in b_status and name in c_status and int(b_status[name]) < int(c_status[name]):
                diff.failures.append(f"{map_id}: {name} = {b_status[name]} in the build but {c_status[name]} in the baseline")
        if b_err:
            continue  # already named above; a map that did not load witnesses nothing
        for name in WITNESSES:
            if c_status.get(name) is True and b_status.get(name) is not True:
                said = "absent from the build's row" if name not in b_status else "false in the build"
                diff.failures.append(f"{map_id}: {name} is {said} but true in the baseline")
            elif b_status.get(name) is True and c_status.get(name) is False:
                # A build that built a part the checkout did not is not a missing asset.
                diff.notes.append(f"{map_id}: {name} is true in the build and false in the baseline")
    _check_witnesses_exist(diff, wanted, c_maps)
    return diff


def _check_witnesses_exist(diff: RunDiff, wanted: list[str], c_maps: dict[str, Any]) -> None:
    """The baseline is the checkout, where the lanes are complete: an audit whose baseline shows
    no sky anywhere never built one, and a build compared with it would pass on nothing. The
    speakers are judged per map: a map the baseline authors speakers on must have built a bank
    there, because nothing in the checkout can have kept it from doing so."""
    compared = [m for m in wanted if c_maps.get(m) is not None and not str(c_maps[m].get("load_error", ""))]
    for name in ("sky_built", "light_grid_built"):
        if compared and not any(c_maps[m].get("status", {}).get(name) is True for m in compared):
            diff.broken.append(
                f"no map in the baseline shows {name} (none of {len(compared)} audited map(s) built it): the audit "
                "that wrote it did not ask for it or is older than the witnesses, so a build compared with it would "
                "pass on nothing. Run the baseline again with this tree's audit")
    old: list[str] = []
    for map_id in compared:
        status = c_maps[map_id].get("status", {})
        authored = status.get(SPEAKERS_AUTHORED)
        if not isinstance(authored, int) or isinstance(authored, bool):
            old.append(map_id)
        elif authored > 0 and status.get("speakers_built") is not True:
            diff.broken.append(
                f"{map_id}: the baseline authors {authored} speaker(s) and built no bank (speakers_built is "
                f"{'absent' if 'speakers_built' not in status else 'false'}): the audit that wrote it did not ask for "
                "one, so a build compared with it would pass on nothing. Run the baseline again with this tree's audit")
    if old:
        diff.broken.append(
            f"{len(old)} map(s) in the baseline carry no {SPEAKERS_AUTHORED} (first: {old[0]}): the audit that wrote "
            "it predates that key, so what its maps should have built is unknown. Run the baseline again "
            "with this tree's audit")


# --------------------------------------------------------------------------- CLI


def _trim(text: str, width: int = 160) -> str:
    text = " ".join(text.split())
    return text if len(text) <= width else text[: width - 3].rstrip() + "..."


def _print_static(report: StaticReport, show_skipped: bool, show_inherent: bool = False) -> int:
    misses = [f for f in report.findings if not f.inherent]
    host_paths = [f for f in misses if f.category == HOST_PATH]
    absent = len(misses) - len(host_paths)
    inherent = [f for f in report.findings if f.inherent]
    print("ASSET_AUDIT packs " + ", ".join(f"{n}={c}" for n, c in report.pack_counts.items()))
    print("ASSET_AUDIT checked " + ", ".join(f"{k}={v}" for k, v in report.checked.items()))
    hc = report.host_path_counts
    known = report.known_host_paths
    # A row-level finding (the ratchet's own) is not a file; every other host-path finding is.
    offending = sum(1 for f in host_paths if f.asker == HOST_PATH_ASKER) + len(known)
    if hc:
        print(f"ASSET_AUDIT host paths: swept {hc.get('swept', 0)} file(s) ({hc.get('json', 0)} as JSON, "
              f"{hc.get('glb', 0)} GLB), {hc.get('binary', 0)} binary not swept, {offending} offending"
              + (f", {len(known)} of them known and listed" if known else "")
              + (f", {hc['glb_unreadable']} GLB unreadable" if hc.get("glb_unreadable") else "")
              + (f", {hc['shadowed']} shadowed cop(ies) swept too" if hc.get("shadowed") else ""))
    rows: dict[str, list[Finding]] = {}
    for f in known:
        rows.setdefault(f.known_by["path"], []).append(f)
    for pattern, covered in rows.items():
        row = covered[0].known_by
        print(f"{'KNOWN':8} [{HOST_PATH}] {pattern}: {len(covered)} file(s), at most {row['per_file']} each - "
              f"{row['owner']}: {_trim(row['why'])}")
    if report.shadowed:
        print(f"ASSET_AUDIT NOTE {len(report.shadowed)} path(s) are in more than one pack; the earlier pack wins")
    print(f"ASSET_AUDIT skipped {len(report.skipped_dynamic)} literal(s) that are format strings "
          f"(%d, {{}}): not complete paths, not checked" + ("" if show_skipped else " (--list-skipped shows them)"))
    keys = sum(1 for _, why in report.skipped_names if why.startswith("lookup key"))
    print(f"ASSET_AUDIT skipped {len(report.skipped_names)} game-relative name(s) the code never joins to a lane "
          f"({keys} lookup keys whose res:// value is checked, {len(report.skipped_names) - keys} with no root in their file)"
          + ("" if show_skipped else " (--list-skipped shows them)"))
    if show_skipped:
        for lit in report.skipped_dynamic:
            print(f"  skipped  {lit.value}   {lit.file}:{lit.line}")
        for lit, why in report.skipped_names:
            print(f"  skipped  {lit.value}   {lit.file}:{lit.line}  ({why})")
    if show_inherent:
        for f in inherent:
            print(f.line())
    if inherent:
        print(f"ASSET_AUDIT {len(inherent)} inherent miss(es): absent from the checkout too, so the original's own data names them"
              + ("" if show_inherent else " (--show-inherent lists them)"))
    for f in misses:
        print(f.line())
    if misses:
        reasons = []
        if absent:
            reasons.append(f"{absent} file(s) the game asks for are not in this build")
        files = sum(1 for f in host_paths if f.asker == HOST_PATH_ASKER)
        if files:
            reasons.append(f"{files} file(s) in this build name the machine that built it")
        if len(host_paths) - files:
            reasons.append(f"{len(host_paths) - files} known_offenders row(s) no longer match the build")
        print("ASSET_AUDIT FAILED " + "; ".join(reasons))
        return 1
    print("ASSET_AUDIT OK every file the audit knows to ask for is in the build"
          + (f"; {len(known)} file(s) in it DO name the machine that built it and are listed in "
             "host_path_free.known_offenders, not fixed" if known else ""))
    return 0


def _print_inherent_runtime(rows: list[tuple[str, str]], show_all: bool) -> None:
    """The events the checkout reports too, grouped so a forty-map log is not forty copies of
    the same engine message. Listed in full with --show-inherent."""
    if show_all:
        for map_id, text in rows:
            print(f"INHERENT {map_id}: {text}")
        return
    groups: dict[str, list[str]] = {}
    for map_id, text in rows:
        groups.setdefault(normalise_event(text), []).append(map_id)
    for key, maps in sorted(groups.items(), key=lambda kv: -len(kv[1])):
        print(f"INHERENT x{len(maps)} on {len(set(maps))} map(s): {key[:150]}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    st = sub.add_parser("static", help="Layer 1: audit the packs of a staged build")
    st.add_argument("--build", required=True, type=Path)
    st.add_argument("--repo", type=Path, default=REPO)
    st.add_argument("--maps", default="", help="comma list; default version.json then release_surface.json")
    st.add_argument("--surface", type=Path)
    st.add_argument("--declaration", type=Path)
    st.add_argument("--checkout-baseline", action="store_true",
                    help="a miss that is absent from --repo too is listed as inherent and does not fail")
    st.add_argument("--json", type=Path, help="write the findings here")
    st.add_argument("--list-skipped", action="store_true")
    st.add_argument("--show-inherent", action="store_true", help="list every inherent miss, not just their count")
    ins = sub.add_parser("installed", help="the gate of a build that ships no original data: code pack, importer package")
    ins.add_argument("--build", required=True, type=Path)
    ins.add_argument("--surface", type=Path, help="default: tools/release/release_surface.json of this checkout")
    ins.add_argument("--json", type=Path, help="write the findings here")
    df = sub.add_parser("diff", help="Layer 2: compare a build run's events with the checkout baseline")
    df.add_argument("--build-json", required=True, type=Path)
    df.add_argument("--baseline-json", required=True, type=Path)
    df.add_argument("--maps", default="")
    df.add_argument("--surface", type=Path)
    df.add_argument("--show-inherent", action="store_true", help="list every inherent event, not a grouped count")
    args = parser.parse_args(argv)
    try:
        if args.command == "installed":
            installed = run_installed(args.build, args.surface or REPO / "tools/release/release_surface.json")
            code = _print_installed(installed, args.build)
            if args.json:
                args.json.write_text(json.dumps({
                    "route": "installed", "pack_counts": installed.pack_counts, "pack_bytes": installed.pack_bytes,
                    "ceiling": installed.ceiling, "host_paths": installed.host_path_counts,
                    "package": installed.package, "findings": [f.as_json() for f in installed.findings],
                }, indent=2), encoding="utf-8")
            return code
        if args.command == "static":
            surface = args.surface or args.repo / "tools/release/release_surface.json"
            declaration = args.declaration or args.repo / "tools/release/demo_content.json"
            maps = [m.strip() for m in args.maps.split(",") if m.strip()] or None
            report = run_static(args.build, args.repo, maps, surface, declaration, args.checkout_baseline)
            code = _print_static(report, args.list_skipped, args.show_inherent)
            if args.json:
                args.json.write_text(json.dumps({
                    "checked": report.checked, "pack_counts": report.pack_counts,
                    "host_paths": report.host_path_counts,
                    "findings": [f.as_json() for f in report.findings],
                    "known_host_paths": [f.as_json() for f in report.known_host_paths],
                    "skipped_dynamic": [l.__dict__ for l in report.skipped_dynamic],
                }, indent=2), encoding="utf-8")
            return code
        build = json.loads(args.build_json.read_text(encoding="utf-8-sig"))
        baseline = json.loads(args.baseline_json.read_text(encoding="utf-8-sig"))
        maps = [m.strip() for m in args.maps.split(",") if m.strip()] or None
        surface_file = args.surface or REPO / "tools/release/release_surface.json"
        diff = diff_runs(build, baseline, maps, load_config(surface_file).get("runtime_ignore_events", []))
        _print_inherent_runtime(diff.inherent, args.show_inherent)
        for line in diff.notes:
            print(f"NOTE     {line}")
        for line in diff.failures:
            print(f"MISS     {line}")
        print(f"ASSET_AUDIT runtime maps={len(build.get('maps', {}))} inherent={len(diff.inherent)} "
              f"misses={len(diff.failures)}")
        if diff.broken:
            for line in diff.broken:
                print(f"ASSET_AUDIT ERROR {line}")
            return 2
        if diff.failures:
            print("ASSET_AUDIT FAILED the build lacks something its checkout counterpart has")
            return 1
        print("ASSET_AUDIT OK every event the build reported, the checkout reported too")
        return 0
    except AuditError as exc:
        print(f"ASSET_AUDIT ERROR {exc}")
        return 2


if __name__ == "__main__":
    sys.exit(main())
