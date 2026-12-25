"""Records and schemas (V1 contract section 2): structural validation, then per-record semantic checks.

`schemas/<name>.v1.json` use a small subset of JSON Schema that this module interprets:
`type` (a name or a list of names: object, array, string, integer, boolean, null),
`required`, `properties`, `additionalProperties` (`false`, or a schema applied to every
undeclared key), `items`, `enum`, `const`, `pattern` (must match the whole string),
`minimum`, `maximum`, `minItems`, plus `format` (`rel_path`, `asset_id`, `segment`, `node_ref`)
and `description` (ignored). Any other keyword in a schema file is a loading error.

Reasons: `unsupported_schema`, `missing_field`, `unknown_field`, `wrong_type`,
`pattern_mismatch` (a `pattern` or `format` failed), `out_of_range` (a `minimum`,
`maximum`, `minItems`, `enum` or `const` failed), `not_sorted`, `duplicate_entry`,
`dangling_reference`, `generation_id_mismatch`, `source_digest_mismatch`,
`not_canonical` (wraps CanonicalError), and, in an artifact only, `contained_asset_invalid`
and `shared_output_not_container` (V1 contract section 13, "Contained assets"). Order of
checks: schema field, structure, canonical form, then the semantic checks of the record.
`path` is a JSON pointer.
"""
from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path
from typing import Any

from ..source_profiles import paths
from .canonical import CanonicalError, canonical_bytes, digest

SCHEMA_NAMES: tuple[str, ...] = ("source_profile", "source_snapshot", "artifact", "registration", "selection")
SCHEMA_DIR = Path(__file__).resolve().parent / "schemas"
MAJOR = 1
SNAPSHOT_DOMAIN = "sg.content.source_snapshot/1"
GENERATION_DOMAIN = "sg.content.generation/1"
# Contained assets (V1 contract section 13). The pattern lives here because `modules/lanes.py` imports this module, never the reverse.
MAP_ASSET_PREFIX = "map:"
MAP_ID = re.compile(r"[a-z0-9_]+")  # used with `fullmatch`: `$` would let a trailing newline through
MAP_KIND = "map"
MAP_PACK_KIND = "map_pack"

_KEYWORDS = frozenset(
    {"type", "required", "properties", "additionalProperties", "items", "enum", "const", "pattern", "minimum", "maximum", "minItems", "format", "description"}
)


class RecordError(ValueError):
    """A record that fails validation. `reason` is a stable code, `path` a JSON pointer."""

    def __init__(self, reason: str, path: str = "") -> None:
        super().__init__(f"{reason} at {path or '(root)'}")
        self.reason = reason
        self.path = path


def schema_id(name: str) -> str:
    if name not in SCHEMA_NAMES:
        raise RecordError("unsupported_schema", "")
    return f"sg.content.{name}/{MAJOR}"


@lru_cache(maxsize=None)
def _schema(name: str) -> dict[str, Any]:
    with open(SCHEMA_DIR / f"{name}.v{MAJOR}.json", "rb") as stream:
        schema = json.loads(stream.read().decode("utf-8"))
    _check_keywords(schema, name)
    return schema


def _check_keywords(schema: Any, where: str) -> None:
    if not isinstance(schema, dict):
        raise ValueError(f"schema {where}: a schema must be an object")
    unknown = set(schema) - _KEYWORDS
    if unknown:
        raise ValueError(f"schema {where}: unsupported keyword {sorted(unknown)}")
    for key, sub in schema.get("properties", {}).items():
        _check_keywords(sub, f"{where}/{key}")
    if "items" in schema:
        _check_keywords(schema["items"], f"{where}/items")
    if isinstance(schema.get("additionalProperties"), dict):
        _check_keywords(schema["additionalProperties"], f"{where}/additionalProperties")


def _pointer(parent: str, key: Any) -> str:
    return f"{parent}/{str(key).replace('~', '~0').replace('/', '~1')}"


def _is_type(value: Any, name: str) -> bool:
    kind = type(value)
    if name == "object":
        return kind is dict
    if name == "array":
        return kind is list
    if name == "string":
        return kind is str
    if name == "integer":
        return kind is int
    if name == "boolean":
        return kind is bool
    if name == "null":
        return value is None
    raise ValueError(f"unsupported schema type {name}")


def is_asset_id(text: str) -> bool:
    """A non-empty string with no control character (below 0x20, or 0x7f)."""
    return len(text) > 0 and not any(ord(char) < 0x20 or ord(char) == 0x7F for char in text)


def is_rel_path(text: str) -> bool:
    """A normalized relative path (V1 contract section 3); the one rule lives in `source_profiles.paths`."""
    return paths.is_normalized_rel_path(text)


def is_path_segment(text: str) -> bool:
    """A `module_id` or `node_id`: one valid rel_path segment, so it never needs quoting in a path."""
    return "/" not in text and is_rel_path(text)


def is_node_ref(text: str) -> bool:
    """`<module_id>/<node_id>`, split on the first `/`."""
    module_id, separator, node_id = text.partition("/")
    return separator == "/" and is_path_segment(module_id) and is_path_segment(node_id)


_FORMATS = {"rel_path": is_rel_path, "asset_id": is_asset_id, "segment": is_path_segment, "node_ref": is_node_ref}


def _walk(schema: dict[str, Any], value: Any, path: str) -> None:
    types = schema.get("type")
    if types is not None:
        names = [types] if isinstance(types, str) else types
        if not any(_is_type(value, name) for name in names):
            raise RecordError("wrong_type", path)
    if "const" in schema and (type(value) is not type(schema["const"]) or value != schema["const"]):
        raise RecordError("out_of_range", path)
    if "enum" in schema and not any(type(value) is type(option) and value == option for option in schema["enum"]):
        raise RecordError("out_of_range", path)
    kind = type(value)
    if kind is str:
        if "pattern" in schema and re.fullmatch(schema["pattern"], value) is None:
            raise RecordError("pattern_mismatch", path)
        if "format" in schema and not _FORMATS[schema["format"]](value):
            raise RecordError("pattern_mismatch", path)
    elif kind is int:
        if "minimum" in schema and value < schema["minimum"]:
            raise RecordError("out_of_range", path)
        if "maximum" in schema and value > schema["maximum"]:
            raise RecordError("out_of_range", path)
    elif kind is list:
        if "minItems" in schema and len(value) < schema["minItems"]:
            raise RecordError("out_of_range", path)
        if "items" in schema:
            for index, item in enumerate(value):
                _walk(schema["items"], item, _pointer(path, index))
    elif kind is dict:
        properties = schema.get("properties", {})
        for key in schema.get("required", []):
            if key not in value:
                raise RecordError("missing_field", _pointer(path, key))
        extra = schema.get("additionalProperties")
        for key in sorted((k for k in value if k not in properties), key=str):
            if extra is False:
                raise RecordError("unknown_field", _pointer(path, key))
            if isinstance(extra, dict):
                _walk(extra, value[key], _pointer(path, key))
        for key, sub in properties.items():
            if key in value:
                _walk(sub, value[key], _pointer(path, key))


def _check_schema_field(name: str, document: Any) -> None:
    if type(document) is not dict:
        raise RecordError("wrong_type", "")
    if "schema" not in document:
        raise RecordError("missing_field", "/schema")
    field = document["schema"]
    if type(field) is not str:
        raise RecordError("wrong_type", "/schema")
    if field != schema_id(name):
        raise RecordError("unsupported_schema", "/schema")


def _check_sorted(items: list[Any], key: Any, path: str) -> None:
    """Strictly ascending by `key`; an equal neighbour is a duplicate, a descent is not sorted."""
    for index in range(1, len(items)):
        before, after = key(items[index - 1]), key(items[index])
        if after < before:
            raise RecordError("not_sorted", _pointer(path, index))
        if after == before:
            raise RecordError("duplicate_entry", _pointer(path, index))


def _check_unique(items: list[Any], key: Any, path: str) -> None:
    seen: set[Any] = set()
    for index, item in enumerate(items):
        marker = key(item)
        if marker in seen:
            raise RecordError("duplicate_entry", _pointer(path, index))
        seen.add(marker)


def _check_assets(assets: list[dict[str, Any]], assets_path: str, outputs: set[str], *, local_dependencies: bool) -> None:
    """Outputs must be listed. `depends_on` must name an asset of the same record only in a registration, which holds them all."""
    for index, asset in enumerate(assets):
        base = _pointer(assets_path, index)
        _check_sorted(asset["capabilities"], lambda item: item, _pointer(base, "capabilities"))
        for position, output in enumerate(asset["outputs"]):
            if output not in outputs:
                raise RecordError("dangling_reference", _pointer(_pointer(base, "outputs"), position))
        if not local_dependencies:
            _check_unique(asset["depends_on"], lambda item: item, _pointer(base, "depends_on"))
    if local_dependencies:
        ids = {asset["id"] for asset in assets}
        for index, asset in enumerate(assets):
            for position, dependency in enumerate(asset["depends_on"]):
                if dependency not in ids:
                    raise RecordError("dangling_reference", _pointer(_pointer(_pointer(assets_path, index), "depends_on"), position))


def _check_contained_assets(assets: list[dict[str, Any]], outputs: list[dict[str, Any]]) -> None:
    """The contained-asset rules of V1 contract section 13, for an artifact (outputs already known to be listed).

    Per asset, in order: an id starting `map:` is of kind `map`; a `map` asset has the id `map:<[a-z0-9_]+>`, exactly one output of
    kind `map_pack`, no `depends_on`, and the capabilities of the one non-`map` asset naming that output (`contained_asset_invalid`
    at the asset). Then per output named by more than one asset: it is of kind `map_pack` and exactly one of its assets is not of
    kind `map` (`shared_output_not_container` at the second asset naming it).
    """
    output_kinds = {output["path"]: output["kind"] for output in outputs}
    namers: dict[str, list[int]] = {}
    for index, asset in enumerate(assets):
        for output in dict.fromkeys(asset["outputs"]):
            namers.setdefault(output, []).append(index)
    for index, asset in enumerate(assets):
        base = _pointer("/assets", index)
        contained = asset["kind"] == MAP_KIND
        if asset["id"].startswith(MAP_ASSET_PREFIX) and not contained:
            raise RecordError("contained_asset_invalid", base)
        if not contained:
            continue
        if not asset["id"].startswith(MAP_ASSET_PREFIX) or MAP_ID.fullmatch(asset["id"][len(MAP_ASSET_PREFIX):]) is None:
            raise RecordError("contained_asset_invalid", base)
        if len(asset["outputs"]) != 1 or output_kinds[asset["outputs"][0]] != MAP_PACK_KIND or asset["depends_on"]:
            raise RecordError("contained_asset_invalid", base)
        owners = [assets[other] for other in namers[asset["outputs"][0]] if assets[other]["kind"] != MAP_KIND]
        if not owners or (len(owners) == 1 and owners[0]["capabilities"] != asset["capabilities"]):  # two owners: `shared_output_not_container` below
            raise RecordError("contained_asset_invalid", base)
    for output, indexes in namers.items():
        if len(indexes) < 2:
            continue
        owners = [index for index in indexes if assets[index]["kind"] != MAP_KIND]
        # The pack-kind clause cannot be reached alone: a `map` asset on any other kind of file is already `contained_asset_invalid`
        # above, and a file shared by non-`map` assets alone has two owners. It stays so that the rule reads as the contract states it.
        if output_kinds[output] != MAP_PACK_KIND or len(owners) != 1:
            raise RecordError("shared_output_not_container", _pointer("/assets", indexes[1]))


def compute_source_digest(profile_id: str, profile_version: int, archives: list[dict[str, Any]]) -> str:
    """`source_digest` of a snapshot: only each archive's path, size and sha256 take part."""
    body = {
        "profile_id": profile_id,
        "profile_version": profile_version,
        "archives": [{"path": a["path"], "size": a["size"], "sha256": a["sha256"]} for a in archives],
    }
    return digest(SNAPSHOT_DOMAIN, body)


def registration_body(document: dict[str, Any]) -> dict[str, Any]:
    """The registration record without `generation_id` (a shallow copy; the argument is untouched)."""
    return {key: value for key, value in document.items() if key != "generation_id"}


def compute_generation_id(document: dict[str, Any]) -> str:
    return digest(GENERATION_DOMAIN, registration_body(document))


def _semantic_source_profile(document: dict[str, Any]) -> None:
    _check_unique(document["archives"], lambda a: a["path"], "/archives")


def _semantic_source_snapshot(document: dict[str, Any]) -> None:
    _check_unique(document["archives"], lambda a: a["path"], "/archives")
    expected = compute_source_digest(document["profile_id"], document["profile_version"], document["archives"])
    if document["source_digest"] != expected:
        raise RecordError("source_digest_mismatch", "/source_digest")


def _semantic_artifact(document: dict[str, Any]) -> None:
    _check_sorted(document["outputs"], lambda o: o["path"], "/outputs")
    _check_sorted(document["assets"], lambda a: a["id"], "/assets")
    _check_sorted(document["reads"], lambda item: item, "/reads")
    _check_sorted(document["dependencies"], lambda d: d["node"], "/dependencies")
    _check_assets(document["assets"], "/assets", {o["path"] for o in document["outputs"]}, local_dependencies=False)
    _check_contained_assets(document["assets"], document["outputs"])


def _semantic_registration(document: dict[str, Any]) -> None:
    _check_sorted(document["capabilities"], lambda item: item, "/capabilities")
    _check_sorted(document["builds"], lambda b: (b["module_id"], b["node_id"]), "/builds")
    _check_sorted(document["files"], lambda f: f["path"], "/files")
    _check_sorted(document["assets"], lambda a: a["id"], "/assets")
    _check_sorted(document["unavailable"], lambda u: u["id"], "/unavailable")
    asset_ids = {a["id"] for a in document["assets"]}
    for index, entry in enumerate(document["unavailable"]):
        if entry["id"] in asset_ids:
            raise RecordError("duplicate_entry", _pointer("/unavailable", index))
    _check_assets(document["assets"], "/assets", {f["path"] for f in document["files"]}, local_dependencies=True)
    if document["generation_id"] != compute_generation_id(document):
        raise RecordError("generation_id_mismatch", "/generation_id")


_SEMANTIC = {
    "source_profile": _semantic_source_profile,
    "source_snapshot": _semantic_source_snapshot,
    "artifact": _semantic_artifact,
    "registration": _semantic_registration,
}


def validate(name: str, document: Any) -> None:
    """Raise RecordError unless `document` is a valid `sg.content.<name>/1` record. Never mutates it."""
    if name not in SCHEMA_NAMES:
        raise RecordError("unsupported_schema", "")
    _check_schema_field(name, document)
    _walk(_schema(name), document, "")
    try:
        canonical_bytes(document)
    except CanonicalError as error:
        raise RecordError("not_canonical", error.path) from error
    semantic = _SEMANTIC.get(name)
    if semantic is not None:
        semantic(document)
