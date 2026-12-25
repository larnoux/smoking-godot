"""A non-executing reader of a Godot pack's file table (I06 slice 3).

The importer checks the map pack it has just written against what it meant to write, and it must not mount the pack to do that (mounting runs nothing
here, but it also indexes a whole project and a pack is mounted only after its bytes are verified). This reads the header and the table with plain
file reads, standard library only. It follows `tools/release/audit_pack_assets.py` `_read_table` (lines 184-218: magic at 0, format version at 4, the
pack flags at 20, the file base at 24, the directory offset at 32 for format 3 and later, a count, then per file a padded path, an offset, a size,
an md5 and, from format 2, a flags word) and adds what the audit does not look at: the md5 and the flags of every entry, bounds, duplicates and the
refusals below. The importer package does not import from `tools/release`, which does not ship.

What is read: packs that `PCKPacker` of Godot 4.7.2 wrote, and nothing else. That is format 4 with pack flags EXACTLY `FLAG_RELATIVE_FILE_BASE` (2), the only
combination this reader was checked against on a real pack (a Python writer reproduces such a pack byte for byte). Anything else is refused, not guessed at:
format 3 was never read from a real pack, and what the engine does with the file base when the flag is absent is not established here (`audit_pack_assets.py`
adds no base without the flag; the engine may add it whatever the flag says), so a pack without the flag is `unsupported_pack_flags`, as is any other
flag (directory encryption has its own refusal, `encrypted_directory`).

Layout read here:

    header:  u32 magic "GDPC" | u32 format | u32 major | u32 minor | u32 patch | u32 pack flags | u64 file base | u64 directory offset | 16 x u32 reserved
    table:   at the directory offset: u32 count, then per entry
             u32 path length (padded to a multiple of 4, the padding being zero bytes) | path bytes | u64 offset | u64 size | 16 bytes md5 | u32 entry flags
    pack flags: 1 directory encrypted, 2 offsets are relative to the file base, 4 sparse bundle.   entry flags: 1 encrypted, 2 removal marker.

`PCKPacker` stores `res://assets/x` as `assets/x`; `PckEntry.path` puts the scheme back. Refusals are `PckError` with a stable `reason`:
`unreadable`, `bad_magic`, `unsupported_format_version`, `encrypted_directory`, `unsupported_pack_flags`, `table_truncated`, `encrypted_entry`,
`entry_out_of_range` and `duplicate_path`.
"""
from __future__ import annotations

import hashlib
import os
import struct
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping, Sequence

__all__ = ["PckEntry", "PckError", "PckHeader", "PckPack", "check_table", "read_pack", "read_table", "verify_contents"]

MAGIC = 0x43504447  # "GDPC"
SUPPORTED_FORMATS = (4,)
FLAG_DIRECTORY_ENCRYPTED = 1
FLAG_RELATIVE_FILE_BASE = 2
ENTRY_ENCRYPTED = 1
ENTRY_REMOVAL = 2
HEADER_SIZE = 40  # magic, format, major, minor, patch, flags (24 bytes), file base, directory offset (16 bytes)
MAX_PATH_LENGTH = 4096


class PckError(Exception):
    """A pack that cannot be read as one. `reason` is stable; the message names the pack."""

    def __init__(self, reason: str, message: str = "") -> None:
        super().__init__(f"{reason}: {message}" if message else reason)
        self.reason = reason


@dataclass(frozen=True)
class PckEntry:
    path: str  # `res://assets/...`: the stored path with the scheme put back (a stored path that has a scheme already is kept as it is)
    stored: str  # as the table holds it
    offset: int  # absolute offset of the file's bytes in the pack
    size: int
    md5: str  # hex
    flags: int


@dataclass(frozen=True)
class PckHeader:
    format_version: int
    engine_version: tuple[int, int, int]
    flags: int
    file_base: int
    directory_offset: int
    count: int
    file_size: int


@dataclass(frozen=True)
class PckPack:
    header: PckHeader
    entries: list[PckEntry]


def _scheme(stored: str) -> str:
    return stored if "://" in stored else f"res://{stored}"


def read_pack(path: str | os.PathLike[str]) -> PckPack:
    """The header and every table entry of the pack at `path`, in table order. Raises `PckError`."""
    label = os.fspath(path)
    try:
        with open(path, "rb") as stream:
            stream.seek(0, os.SEEK_END)
            file_size = stream.tell()
            stream.seek(0)
            head = stream.read(HEADER_SIZE)
            if len(head) < 8 or struct.unpack_from("<I", head, 0)[0] != MAGIC:
                raise PckError("bad_magic", f"{label}: not a Godot pack (no GDPC magic at offset 0)")
            (format_version,) = struct.unpack_from("<I", head, 4)
            if format_version not in SUPPORTED_FORMATS:
                raise PckError("unsupported_format_version", f"{label}: pack format {format_version}, this reader knows {list(SUPPORTED_FORMATS)}")
            if len(head) < HEADER_SIZE:
                raise PckError("table_truncated", f"{label}: the header ends at {len(head)} bytes")
            major, minor, patch, flags, file_base, directory_offset = struct.unpack_from("<IIIIQQ", head, 8)
            if flags & FLAG_DIRECTORY_ENCRYPTED:
                raise PckError("encrypted_directory", f"{label}: the directory is encrypted")
            if flags != FLAG_RELATIVE_FILE_BASE:
                raise PckError("unsupported_pack_flags", f"{label}: pack flags {flags:#x}")
            if directory_offset < HEADER_SIZE or directory_offset > file_size:
                raise PckError("table_truncated", f"{label}: the directory offset {directory_offset} is outside the {file_size}-byte file")
            stream.seek(directory_offset)
            table = stream.read()
    except OSError as error:
        raise PckError("unreadable", f"{label}: {error}") from error
    if len(table) < 4:
        raise PckError("table_truncated", f"{label}: no entry count")
    (count,) = struct.unpack_from("<I", table, 0)
    cursor = 4
    base = file_base  # the flags are exactly FLAG_RELATIVE_FILE_BASE (checked above): offsets are relative to the file base
    entries: list[PckEntry] = []
    seen: set[str] = set()
    for index in range(count):
        if cursor + 4 > len(table):
            raise PckError("table_truncated", f"{label}: entry {index} of {count} has no path length")
        (length,) = struct.unpack_from("<I", table, cursor)
        cursor += 4
        if length > MAX_PATH_LENGTH or cursor + length + 16 + 16 + 4 > len(table):
            raise PckError("table_truncated", f"{label}: entry {index} of {count} runs past the end of the file")
        stored = table[cursor:cursor + length].rstrip(b"\x00").decode("utf-8", "replace")
        cursor += length
        offset, size = struct.unpack_from("<QQ", table, cursor)
        cursor += 16
        md5 = table[cursor:cursor + 16].hex()
        cursor += 16
        (entry_flags,) = struct.unpack_from("<I", table, cursor)
        cursor += 4
        if entry_flags & ENTRY_ENCRYPTED:
            raise PckError("encrypted_entry", f"{label}: {stored} is encrypted")
        entry = PckEntry(_scheme(stored), stored, offset + base, size, md5, entry_flags)
        if entry.path in seen:
            raise PckError("duplicate_path", f"{label}: {entry.path} appears twice")
        seen.add(entry.path)
        if not entry_flags & ENTRY_REMOVAL and entry.offset + size > file_size:
            raise PckError("entry_out_of_range", f"{label}: {entry.path} ends at {entry.offset + size}, the file has {file_size} bytes")
        entries.append(entry)
    return PckPack(PckHeader(format_version, (major, minor, patch), flags, file_base, directory_offset, count, file_size), entries)


def read_table(path: str | os.PathLike[str]) -> list[PckEntry]:
    """Every entry of the pack at `path` (path, offset, size, md5, flags) in table order. Raises `PckError`."""
    return read_pack(path).entries


def check_table(entries: Sequence[PckEntry], expected: Mapping[str, int]) -> list[str]:
    """What a table holds against what was meant to be written: `expected` maps a `res://` path to its size. Returns reasons, empty when the table is
    exactly the expectation: `missing:<path>`, `unexpected:<path>`, `size:<path>:<found>/<expected>`, `duplicate:<path>`, `removal_entry:<path>`."""
    reasons: list[str] = []
    found: dict[str, PckEntry] = {}
    for entry in entries:
        if entry.path in found:
            reasons.append(f"duplicate:{entry.path}")
        found[entry.path] = entry
        if entry.flags & ENTRY_REMOVAL:
            reasons.append(f"removal_entry:{entry.path}")
    for path in sorted(expected):
        if path not in found:
            reasons.append(f"missing:{path}")
        elif found[path].size != expected[path]:
            reasons.append(f"size:{path}:{found[path].size}/{expected[path]}")
    reasons.extend(f"unexpected:{path}" for path in sorted(found) if path not in expected)
    return reasons


def verify_contents(path: str | os.PathLike[str], entries: Sequence[PckEntry], expected_sha256: Mapping[str, str]) -> list[str]:
    """Reads the bytes of every entry named in `expected_sha256` (a `res://` path to a SHA-256) from the pack and compares: `content:<path>` for a
    difference. It also checks the md5 the table stores against the bytes (`md5:<path>`), which is how a pack damaged after it was written, or
    written wrong, shows. Missing entries are `missing:<path>`."""
    reasons: list[str] = []
    by_path = {entry.path: entry for entry in entries}
    with open(path, "rb") as stream:
        for name in sorted(expected_sha256):
            entry = by_path.get(name)
            if entry is None:
                reasons.append(f"missing:{name}")
                continue
            sha, md5, left = hashlib.sha256(), hashlib.md5(), entry.size
            stream.seek(entry.offset)
            while left > 0:
                chunk = stream.read(min(left, 1 << 20))
                if not chunk:
                    break
                sha.update(chunk)
                md5.update(chunk)
                left -= len(chunk)
            if left or sha.hexdigest() != expected_sha256[name]:
                reasons.append(f"content:{name}")
            elif md5.hexdigest() != entry.md5:
                reasons.append(f"md5:{name}")
    return reasons
