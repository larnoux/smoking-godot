"""`sg.canonical/1` (V1 contract section 1): one serializer for every hashed or installed record.

A canonical value is a dict, list, str, int, bool or None. No floats; integers lie in
-(2**53 - 1) .. 2**53 - 1; object keys match `^[a-z][a-z0-9_]*$`; strings carry no lone
surrogate. The bytes are exactly
`json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")`
once those checks pass. Only exact `dict`, `list`, `str`, `int`, `bool` and `None` are
accepted, so a subclass, a tuple, bytes or a set is `unsupported_type`.
"""
from __future__ import annotations

import hashlib
import json
import re
from typing import Any

from ..coordinator.package import sha256_file  # noqa: F401  (re-export: (size, sha256) of a file, read in chunks)

INT_MAX = 2**53 - 1
INT_MIN = -INT_MAX
MAX_DEPTH = 200  # containers nested deeper than this are refused, so the result never depends on the interpreter's recursion limit
KEY_PATTERN = re.compile(r"[a-z][a-z0-9_]*")

DOMAINS: frozenset[str] = frozenset(
    {
        "sg.content.source_snapshot/1",
        "sg.content.module/1",
        "sg.content.recipe/1",
        "sg.content.build_key/1",
        "sg.content.generation/1",
    }
)


class CanonicalError(ValueError):
    """A value with no canonical form. `reason` is a stable code, `path` a JSON pointer to the offending value."""

    def __init__(self, reason: str, path: str = "") -> None:
        super().__init__(f"{reason} at {path or '(root)'}")
        self.reason = reason
        self.path = path


def _pointer(parent: str, key: Any) -> str:
    text = str(key).replace("~", "~0").replace("/", "~1")
    return f"{parent}/{text}"


def _has_lone_surrogate(text: str) -> bool:
    return any(0xD800 <= ord(char) <= 0xDFFF for char in text)


def _check(value: Any, path: str, depth: int) -> None:
    kind = type(value)
    if kind is str:
        if _has_lone_surrogate(value):
            raise CanonicalError("lone_surrogate", path)
    elif kind is bool or value is None:
        return
    elif kind is int:
        if value < INT_MIN or value > INT_MAX:
            raise CanonicalError("integer_out_of_range", path)
    elif kind is float:
        raise CanonicalError("float_not_allowed", path)
    elif kind is list:
        if depth >= MAX_DEPTH:
            raise CanonicalError("too_deep", path)
        for index, item in enumerate(value):
            _check(item, _pointer(path, index), depth + 1)
    elif kind is dict:
        if depth >= MAX_DEPTH:
            raise CanonicalError("too_deep", path)
        for key, item in value.items():
            where = _pointer(path, key)
            if type(key) is not str or KEY_PATTERN.fullmatch(key) is None:
                raise CanonicalError("bad_key", where)
            _check(item, where, depth + 1)
    else:
        raise CanonicalError("unsupported_type", path)


def canonical_bytes(value: Any) -> bytes:
    """The canonical UTF-8 bytes of `value`, or CanonicalError."""
    _check(value, "", 0)
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def digest(domain: str, value: Any) -> str:
    """sha256(domain NUL canonical_bytes(value)) as lowercase hex; a domain outside DOMAINS is `unknown_domain`."""
    if domain not in DOMAINS:
        raise CanonicalError("unknown_domain", "")
    return hashlib.sha256(domain.encode("utf-8") + b"\x00" + canonical_bytes(value)).hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()

