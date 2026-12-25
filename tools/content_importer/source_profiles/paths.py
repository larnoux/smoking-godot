"""Member path normalization (V1 contract section 3).

One function turns the spelling stored in an archive into the identity the rest of
the importer uses: backslashes become `/` and ASCII letters are lower-cased. A path
holds only the characters 0x20 to 0x7e; anything else is rejected, so no Unicode
table (case folding, normalization) takes part and the result cannot depend on the
running Python or on how NTFS folds case. Anything that could leave the workspace,
name a device or confuse a Windows path is rejected with a stable reason code. The original spelling is kept beside the normalized one by the
caller, never instead of it.
"""
from __future__ import annotations

import re

MAX_PATH_BYTES = 240  # ASCII only, so bytes and characters are the same
FORBIDDEN_CHARACTERS = frozenset(':*?"<>|')
DEVICE_NAMES = frozenset({"con", "prn", "aux", "nul", "conin$", "conout$"} | {f"com{n}" for n in range(1, 10)} | {f"lpt{n}" for n in range(1, 10)})

_ASCII_LOWER = {code: code + 32 for code in range(ord("A"), ord("Z") + 1)}
_DRIVE = re.compile(r"^[A-Za-z]:")

REASONS = (
    "empty_path",
    "absolute_path",
    "traversal",
    "control_character",
    "non_ascii",
    "forbidden_character",
    "trailing_dot_or_space",
    "device_name",
    "path_too_long",
)


class PathRejected(ValueError):
    """A member path that cannot be accepted; `.reason` is the stable code."""

    def __init__(self, reason: str, message: str = "") -> None:
        super().__init__(message or reason)
        self.reason = reason


def normalize_member_path(raw: str) -> str:
    """The normalized form of `raw`, or `PathRejected` naming the first rule it breaks.

    Rules are applied in the order of the reason list in `REASONS`; a path that
    breaks several reports the first.
    """
    if not isinstance(raw, str):
        raise TypeError("a member path is a str")
    text = raw.replace("\\", "/").translate(_ASCII_LOWER)
    if text == "":
        raise PathRejected("empty_path")
    if text.startswith("/") or _DRIVE.match(text):
        raise PathRejected("absolute_path", f"absolute path {raw!r}")
    segments = text.split("/")
    for segment in segments:
        if segment in ("", ".", ".."):
            raise PathRejected("traversal", f"traversal in {raw!r}")
    for character in text:
        code = ord(character)
        if code < 0x20 or code == 0x7F:
            raise PathRejected("control_character", f"control character U+{code:04X} in {raw!r}")
    for character in text:
        if ord(character) > 0x7E:
            raise PathRejected("non_ascii", f"non-ASCII character U+{ord(character):04X} in {raw!r}")
    for character in text:
        if character in FORBIDDEN_CHARACTERS:
            raise PathRejected("forbidden_character", f"forbidden character {character!r} in {raw!r}")
    for segment in segments:
        if segment.endswith(".") or segment.endswith(" "):
            raise PathRejected("trailing_dot_or_space", f"trailing dot or space in segment {segment!r} of {raw!r}")
    for segment in segments:
        if segment.split(".", 1)[0].rstrip(" ") in DEVICE_NAMES:
            raise PathRejected("device_name", f"device name {segment!r} in {raw!r}")
    if len(text) > MAX_PATH_BYTES:
        raise PathRejected("path_too_long", f"path over {MAX_PATH_BYTES} bytes")
    return text


def is_normalized_rel_path(text: str) -> bool:
    """True when `text` is already exactly what `normalize_member_path` would return for it."""
    if not isinstance(text, str):
        return False
    try:
        return normalize_member_path(text) == text
    except PathRejected:
        return False
