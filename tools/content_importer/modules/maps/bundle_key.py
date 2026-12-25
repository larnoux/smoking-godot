"""The map bundle keys in Python, byte for byte the ones `scripts/adapters/maps/map_bundle_format.gd` computes (MAP-BUNDLE-KEY-002).

A bundle header carries two keys. `pipeline_sha256` is the STRUCTURE key: SHA-256 over the sorted `<path>:<sha256>` lines of the staged manifest's
five resources, every `dependencies[]` row and every `BAKE_SOURCES` entry that is not in `SPAWN_SOURCES`. `spawn_sha256` is the SPAWN key: the same
over the `SPAWN_SOURCES` entries alone, with no manifest line. A structure mismatch refuses the bundle; a spawn mismatch refuses only its baked spawn
pool (`map_bundle_format.gd` `read_header`).

A source's `<sha256>` is the SHA-256 of `normalised_bytes`. For a `.gd` file that is `normalise_gdscript` of its text: comments,
blank lines and trailing spaces and tabs taken out, CRLF read as LF, a leading byte-order mark dropped. So a comment edit, a blank line, trailing
whitespace or a checkout's line endings move no key, and anything a GDScript parser reads still does.

A `.cfg`, `.gdshader` or `.gdshaderinc` file goes through `normalise_line_comments`: whole-line comments (`;`, or `//` in a shader), blank lines,
trailing spaces and tabs, CRLF and the byte-order mark do not count; a comment after code on the same line does. It is not a lexer, so where a
comment line might not be one the file keeps its raw bytes: a `.cfg` with a backslash or an odd number of `"` on a line that is not a comment (a
string may span lines), a shader with `/*` anywhere or a line that ends in a backslash (a continued macro), and a file that is not UTF-8. `.tscn` and
every other source keep their raw bytes.

`normalise_gdscript` is a lexer, not a pattern: a `#` inside a string is not a comment. It knows `"..."`, `'...'`, the triple-quoted `\"\"\"...\"\"\"` and
`'''...'''` (whose contents, blank lines and trailing whitespace included, are kept exactly), and a backslash that escapes the next character. The
prefixes `&` (StringName), `^` (NodePath), `r` (raw), `$` and `%` need nothing of their own: what follows them is lexed as the same string. A raw
string treats a backslash before its quote as part of the string too (`gdscript_tokenizer.cpp`), so skipping the character after a backslash finds
the same end of string in both kinds.

`gdscript_normalise.json` and `line_comment_normalise.json` in `tests/content_importer/vectors/bundle_key/` are read by this module's tests, by
`tests/maps/map_bundle_key_test.gd` and by the installer's Rust tests (`bundle_key.rs`), so the three implementations cannot drift apart.

Pure apart from reading the files it is given: it imports nothing of the importer.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
from typing import Mapping

__all__ = [
    "MANIFEST_PREFIXES",
    "normalise_gdscript",
    "normalise_line_comments",
    "normalised_bytes",
    "source_digest",
    "source_paths",
    "sources_key",
    "spawn_key",
    "spawn_source_paths",
    "structure_key",
    "structure_source_paths",
]

FORMAT_FILE = "scripts/adapters/maps/map_bundle_format.gd"
MANIFEST_FILE = "assets/_restricted_derivatives/reference_maps/manifest.json"
MANIFEST_PREFIXES = ("reader", "material", "tool_reader", "tool_scene", "tool_math")
RES = "res://"
_TRAILING = " \t"
_LINE_COMMENT_MARKERS = {"cfg": ";", "gdshader": "//", "gdshaderinc": "//"}


def normalise_gdscript(text: str) -> str:
    """`MapBundleFormat.normalise_gdscript`: the text a `.gd` source contributes to a bundle key. Each kept line ends in one LF."""
    source = text[1:] if text.startswith("﻿") else text
    source = source.replace("\r\n", "\n")
    kept: list[str] = []
    open_quote = ""  # the quote character of a triple-quoted string still open at the end of the previous line, or ""
    for line in source.split("\n"):
        if not open_quote and '"' not in line and "'" not in line:
            hash_at = line.find("#")
            code = (line if hash_at < 0 else line[:hash_at]).rstrip(_TRAILING)
            if code:
                kept.append(code)
            continue
        started_open = bool(open_quote)
        protect = 0  # the end of the last string on this line: nothing before it is trailing whitespace
        cut = len(line)
        i = 0
        n = len(line)
        while i < n:
            c = line[i]
            if open_quote:
                if c == "\\":
                    i += 2
                elif c == open_quote and i + 2 < n and line[i + 1] == c and line[i + 2] == c:
                    i += 3
                    open_quote = ""
                    protect = i
                else:
                    i += 1
                continue
            if c == "#":
                cut = i
                break
            if c == '"' or c == "'":
                if i + 2 < n and line[i + 1] == c and line[i + 2] == c:
                    open_quote = c
                    i += 3
                    continue
                i += 1
                while i < n:
                    d = line[i]
                    if d == "\\":
                        i += 2
                        continue
                    i += 1
                    if d == c:
                        break
                protect = min(i, n)
                continue
            i += 1
        if open_quote:
            kept.append(line)  # the line ends inside a string: every character of it is the string's
            continue
        result = line[:protect] + line[protect:cut].rstrip(_TRAILING)
        if started_open or result:
            kept.append(result)
    return "".join(line + "\n" for line in kept)


def normalise_line_comments(text: str, path: str) -> str | None:
    """`MapBundleFormat.normalise_line_comments`: `text` without its whole-line comments, or None where the raw bytes count (module docstring)."""
    marker = _LINE_COMMENT_MARKERS.get(path.rpartition(".")[2])
    is_shader = marker == "//"
    source = text.removeprefix("\ufeff").replace("\r\n", "\n")
    if marker is None or (is_shader and "/*" in source):
        return None
    kept: list[str] = []
    for full_line in source.split("\n"):
        line = full_line.rstrip(_TRAILING)
        if is_shader and line.endswith("\\"):
            return None
        if not line or line.lstrip(_TRAILING).startswith(marker):
            continue
        if not is_shader and ("\\" in line or line.count('"') % 2 == 1):
            return None
        kept.append(line + "\n")
    return "".join(kept)


def normalised_bytes(path: str, data: bytes) -> bytes:
    """The bytes of the file `path` that a key hashes: `data` itself where no comment rule applies."""
    if path.endswith(".gd"):
        return normalise_gdscript(data.decode("utf-8")).encode("utf-8")
    try:
        text = normalise_line_comments(data.decode("utf-8"), path)
    except UnicodeDecodeError:
        return data
    return data if text is None else text.encode("utf-8")


def source_digest(path: str, data: bytes) -> str:
    """The `<sha256>` of one key line."""
    return hashlib.sha256(normalised_bytes(path, data)).hexdigest()


def _constant(text: str, name: str) -> list[str]:
    start = text.index(f"const {name}: Array[String] = [")
    block = text[start:text.index("\n]", start)]
    return [line.strip().strip(",").strip('"') for line in block.splitlines() if line.strip().startswith('"res://')]


def source_paths(root: Path) -> list[str]:
    """`BAKE_SOURCES` as `root`'s own `map_bundle_format.gd` lists it."""
    return _constant((Path(root) / FORMAT_FILE).read_text(encoding="utf-8"), "BAKE_SOURCES")


def spawn_source_paths(root: Path) -> list[str]:
    """`SPAWN_SOURCES` as `root`'s own `map_bundle_format.gd` lists it."""
    return _constant((Path(root) / FORMAT_FILE).read_text(encoding="utf-8"), "SPAWN_SOURCES")


def structure_source_paths(root: Path) -> list[str]:
    """`MapBundleFormat.structure_sources()`: `BAKE_SOURCES` without `SPAWN_SOURCES`, in `BAKE_SOURCES` order."""
    spawn = set(spawn_source_paths(root))
    return [path for path in source_paths(root) if path not in spawn]


def _lines(root: Path, paths: list[str], overrides: Mapping[str, bytes] | None) -> list[str]:
    lines = []
    for path in paths:
        data = (overrides or {}).get(path)
        if data is None:
            file = Path(root) / path[len(RES):]
            if not file.is_file():
                lines.append(f"{path}:")  # `FileAccess.get_sha256` of a missing file is the empty string
                continue
            data = file.read_bytes()
        lines.append(f"{path}:{source_digest(path, data)}")
    return lines


def _digest(lines: list[str]) -> str:
    return hashlib.sha256("\n".join(sorted(lines)).encode("utf-8")).hexdigest()


def sources_key(root: Path, paths: list[str], overrides: Mapping[str, bytes] | None = None) -> str:
    """`MapBundleFormat.sources_key`: the sorted `<path>:<digest>` lines of `paths` under `root`, hashed. `overrides` maps a path to bytes to use instead."""
    return _digest(_lines(root, paths, overrides))


def structure_key(root: Path, overrides: Mapping[str, bytes] | None = None, manifest: Mapping | None = None) -> str:
    """`MapBundleFormat.structure_key`, the header's `pipeline_sha256`: the manifest's five resources and `dependencies[]`, and the structure sources."""
    import json

    if manifest is None:
        manifest = json.loads((Path(root) / MANIFEST_FILE).read_text(encoding="utf-8"))
    lines = [f"{manifest.get(prefix + '_resource', '')}:{manifest.get(prefix + '_sha256', '')}" for prefix in MANIFEST_PREFIXES]
    lines += [f"{row.get('resource', '')}:{row.get('sha256', '')}" for row in manifest.get("dependencies", []) if isinstance(row, dict)]
    lines += _lines(root, structure_source_paths(root), overrides)
    return _digest(lines)


def spawn_key(root: Path, overrides: Mapping[str, bytes] | None = None) -> str:
    """`MapBundleFormat.spawn_key`, the header's `spawn_sha256`: the spawn sources alone."""
    return sources_key(root, spawn_source_paths(root), overrides)
