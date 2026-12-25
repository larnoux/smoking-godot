#!/usr/bin/env python3
"""Read-only MAP-006 inventory census for private Tech 3 / Smokin' Guns maps.

The tool deliberately parses only the v46 header and bounded entity, shader, brush,
brush-side, face, and model lumps. It is evidence collection, not a BSP converter or traversal prover.
Raw JSON may be written only below assets/_restricted_derivatives/map_audit.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import struct
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

IBSP_HEADER = struct.Struct("<4sI" + "II" * 17)
LUMP_ENTITIES, LUMP_SHADERS, LUMP_MODELS, LUMP_BRUSHES, LUMP_BRUSHSIDES, LUMP_FACES = 0, 1, 7, 8, 9, 13
SHADER_SIZE, MODEL_SIZE, BRUSH_SIZE, BRUSHSIDE_SIZE, FACE_SIZE = 72, 40, 12, 8, 104
GENERATED_SHADER = re.compile(r"^[0-9a-f]{32}$")
SURFACE_BITS = {"ladder": 0x8, "slick": 0x2, "no_steps": 0x2000, "non_solid": 0x4000, "metal_steps": 0x1000}
CONTENT_BITS = {"water": 0x20, "lava": 0x8, "slime": 0x10, "player_clip": 0x10000, "trigger": 0x40000000, "no_drop": 0x80000000}
SHOOT_THROUGH_BITS = {"metal": 0x1000, "wood": 0x80000, "cloth": 0x100000, "dirt": 0x200000, "glass": 0x400000, "plant": 0x800000, "sand": 0x1000000, "snow": 0x2000000, "stone": 0x4000000, "water": 0x8000000, "grass": 0x10000000}

ENTITY_FEATURES = {
    "func_door": "MAP-I01", "func_door_rotating": "MAP-I02", "func_breakable": "MAP-I03",
    "func_button": "MAP-I09", "trigger_multiple": "MAP-I10", "trigger_always": "MAP-I10",
    "func_timer": "MAP-I10", "func_plat": "MAP-I11", "func_train": "MAP-I11",
    "path_corner": "MAP-I11", "func_rotating": "MAP-I12", "func_bobbing": "MAP-I12",
    "func_pendulum": "MAP-I12", "trigger_hurt": "MAP-I13", "trigger_escape": "MAP-I18",
    "target_speaker": "MAP-I20", "func_smoke": "MAP-I20", "func_flare": "MAP-I20",
    "info_player_start": "MAP-I17", "info_player_deathmatch": "MAP-I17",
    "team_ctf_blueplayer": "MAP-I17", "team_ctf_redplayer": "MAP-I17",
    "team_ctf_bluespawn": "MAP-I17", "team_ctf_redspawn": "MAP-I17",
}
SURFACE_FEATURES = {"ladder": "MAP-I06", "slick": "MAP-I15", "no_steps": "MAP-I15", "metal_steps": "MAP-I15", "water": "MAP-I14", "lava": "MAP-I14", "slime": "MAP-I14", "player_clip": "MAP-I07", "trigger": "MAP-I10", "no_drop": "MAP-I16"}
GP24_CLASSES = {"target_give", "target_remove_powerups", "target_delay", "target_print", "target_laser", "target_score", "target_teleporter", "target_relay", "target_kill", "target_position", "target_location", "misc_teleporter_dest", "misc_portal_surface", "misc_portal_camera"}
GP25_CLASSES = {"shooter_grenade", "shooter_plasma", "shooter_dynamite", "shooter_molotov"}
BREAKABLE_TYPES = (("metal", 4), ("wood", 8), ("cloth", 16), ("dirt", 32), ("glass", 64), ("stone", 128))
FEATURE_NAMES = {"MAP-I01": "sliding doors", "MAP-I02": "rotating doors", "MAP-I03": "breakable barriers", "MAP-I04": "breakable windows", "MAP-I05": "stairs/steps/ramps", "MAP-I06": "ladders", "MAP-I07": "collision semantics", "MAP-I08": "shoot-through materials", "MAP-I09": "buttons", "MAP-I10": "target links and triggers", "MAP-I11": "movers", "MAP-I12": "rotating/bobbing movers", "MAP-I13": "damage zones", "MAP-I14": "liquids", "MAP-I15": "surface movement", "MAP-I16": "items/no-drop", "MAP-I17": "spawns", "MAP-I18": "mode objectives", "MAP-I19": "world reset", "MAP-I20": "map sound/effects", "MAP-I21": "weapon/world interactions", "MAP-I22": "dynamic bot navigation", "MAP-I23": "shared replay/network state", "MAP-I24": "conditional actions/portals", "MAP-I25": "source-triggered weapon shooters"}


class AuditError(ValueError):
    pass


def _bounded_lumps(data: bytes) -> list[tuple[int, int]]:
    if len(data) < IBSP_HEADER.size:
        raise AuditError("truncated IBSP v46 header")
    unpacked = IBSP_HEADER.unpack_from(data)
    if unpacked[0] != b"IBSP" or unpacked[1] != 46:
        raise AuditError("expected IBSP version 46")
    lumps: list[tuple[int, int]] = []
    for index in range(17):
        offset, length = unpacked[2 + index * 2:4 + index * 2]
        if offset < IBSP_HEADER.size or length < 0 or offset > len(data) or length > len(data) - offset:
            raise AuditError(f"lump {index} is outside file bounds")
        lumps.append((offset, length))
    return lumps


def _tokenize_entities(text: str) -> list[str]:
    tokens: list[str] = []
    index = 0
    while index < len(text):
        char = text[index]
        if char.isspace(): index += 1; continue
        if text.startswith("//", index):
            end = text.find("\n", index + 2); index = len(text) if end < 0 else end + 1; continue
        if text.startswith("/*", index):
            end = text.find("*/", index + 2)
            if end < 0: raise AuditError("unterminated entity block comment")
            index = end + 2; continue
        if char in "{}": tokens.append(char); index += 1; continue
        if char != '"': raise AuditError(f"unexpected entity character at offset {index}")
        index += 1; value: list[str] = []
        while index < len(text):
            char = text[index]; index += 1
            if char == '"': break
            # Q3's COM_ParseExt copies quoted bytes verbatim; it has no C escapes.
            value.append(char)
        else: raise AuditError("unterminated quoted entity value")
        tokens.append("".join(value))
    return tokens


def parse_entities(raw: bytes) -> list[dict[str, Any]]:
    text = raw.decode("latin-1").rstrip("\0")
    tokens = _tokenize_entities(text)
    entities: list[dict[str, Any]] = []; cursor = 0
    while cursor < len(tokens):
        if tokens[cursor] != "{": raise AuditError("entity must begin with {")
        cursor += 1; pairs: list[list[str]] = []; fields: dict[str, str] = {}
        while cursor < len(tokens) and tokens[cursor] != "}":
            if cursor + 1 >= len(tokens) or tokens[cursor + 1] in {"{", "}"}: raise AuditError("entity has incomplete key/value pair")
            key, value = tokens[cursor], tokens[cursor + 1]
            if key in {"{", "}"}: raise AuditError("entity key is a brace")
            pairs.append([key, value]); fields[key] = value; cursor += 2
        if cursor >= len(tokens): raise AuditError("unterminated entity")
        cursor += 1
        entities.append({"index": len(entities), "classname": fields.get("classname", ""), "fields": fields, "pairs": pairs})
    return entities


def parse_texfile(path: Path) -> list[int]:
    rows = path.read_text(encoding="utf-8-sig").splitlines()
    if len(rows) < 2 or rows[0].strip() != "TEXFILE": raise AuditError("missing TEXFILE header")
    try: count = int(rows[1].strip())
    except ValueError as error: raise AuditError("invalid TEXFILE row count") from error
    if count <= 0: raise AuditError("invalid TEXFILE row count")
    values: list[int] = []
    for row in rows[2:]:
        words = row.split()
        if not words: continue
        if len(words) != 4: raise AuditError("malformed TEXFILE row")
        try: values.append(int(words[0], 0)); [float(value) for value in words[1:]]
        except ValueError as error: raise AuditError("malformed TEXFILE value") from error
    if len(values) != count: raise AuditError("TEXFILE row count does not match data")
    return values


def _flag_names(value: int, names: dict[str, int]) -> list[str]:
    return [name for name, bit in names.items() if value & bit]


def parse_bsp(path: Path, tex_path: Path) -> dict[str, Any]:
    data = path.read_bytes(); lumps = _bounded_lumps(data)
    def lump(index: int) -> bytes:
        offset, length = lumps[index]; return data[offset:offset + length]
    entity_lump, shader_lump, model_lump = lump(LUMP_ENTITIES), lump(LUMP_SHADERS), lump(LUMP_MODELS)
    brush_lump, brushside_lump, face_lump = lump(LUMP_BRUSHES), lump(LUMP_BRUSHSIDES), lump(LUMP_FACES)
    if len(shader_lump) % SHADER_SIZE or len(model_lump) % MODEL_SIZE or len(brush_lump) % BRUSH_SIZE or len(brushside_lump) % BRUSHSIDE_SIZE or len(face_lump) % FACE_SIZE:
        raise AuditError("BSP lump has invalid record size")
    entities = parse_entities(entity_lump)
    flags = parse_texfile(tex_path)
    shaders: list[dict[str, Any]] = []
    face_references: Counter[int] = Counter(struct.unpack_from("<i", face_lump, offset)[0] for offset in range(0, len(face_lump), FACE_SIZE))
    brushside_references: Counter[int] = Counter(struct.unpack_from("<i", brushside_lump, offset + 4)[0] for offset in range(0, len(brushside_lump), BRUSHSIDE_SIZE))
    shader_count = len(shader_lump) // SHADER_SIZE
    for shader_index in list(face_references) + list(brushside_references):
        if shader_index < 0 or shader_index >= shader_count: raise AuditError(f"surface references invalid shader {shader_index}")
    for index in range(shader_count):
        name_bytes, raw_index, contents = struct.unpack_from("<64sII", shader_lump, index * SHADER_SIZE)
        name = name_bytes.split(b"\0", 1)[0].decode("latin-1").lower()
        generated = bool(GENERATED_SHADER.fullmatch(name.removeprefix("textures/").rsplit("/", 1)[-1]))
        # Q3Map2 appends generated lightmap shader records after the TEXFILE table.
        # The BSP field then contains raw bits (often zero), not a sidecar row index.
        if generated and index >= len(flags): effective, mode = raw_index, "appended_hashed_raw"
        elif raw_index >= len(flags): raise AuditError(f"shader {index} references TEXFILE row {raw_index}")
        else: effective, mode = flags[raw_index], "texfile"
        shaders.append({"index": index, "name": name, "raw_surface_flags": raw_index, "surface_flags": effective, "contents": contents, "sidecar_mode": mode, "face_references": face_references[index], "brushside_references": brushside_references[index], "surface_semantics": _flag_names(effective, SURFACE_BITS), "shoot_through_materials": _flag_names(effective, SHOOT_THROUGH_BITS), "content_semantics": _flag_names(contents, CONTENT_BITS)})
    models = []
    for index in range(len(model_lump) // MODEL_SIZE):
        values = struct.unpack_from("<6f4i", model_lump, index * MODEL_SIZE)
        models.append({"index": index, "mins": list(values[:3]), "maxs": list(values[3:6]), "surface_index": values[6], "surface_count": values[7], "brush_index": values[8], "brush_count": values[9]})
    return {"entities": entities, "shaders": shaders, "models": models, "bsp_sha256": hashlib.sha256(data).hexdigest(), "tex_sha256": hashlib.sha256(tex_path.read_bytes()).hexdigest()}


def _origin(fields: dict[str, str]) -> list[float] | None:
    try:
        values = [float(value) for value in fields.get("origin", "").split()]
        return values if len(values) == 3 else None
    except ValueError: return None


def _normalized_classname(value: str) -> str:
    return value.strip().lower()


def _breakable_type(fields: dict[str, str]) -> str:
    try: flags = int(fields.get("spawnflags", "0"), 0)
    except ValueError: return "unknown_invalid_spawnflags"
    if flags == 0: return "unknown_inferred_needed"
    for name, bit in BREAKABLE_TYPES:
        if flags & bit: return name
    return "unknown_inferred_needed"


def census_map(entry: dict[str, Any]) -> dict[str, Any]:
    map_id = str(entry["id"]); parsed = parse_bsp(Path(entry["input"]), Path(entry["tex_input"]))
    if parsed["bsp_sha256"] != entry.get("input_sha256"): raise AuditError(f"{map_id}: BSP SHA-256 does not match catalog")
    if parsed["tex_sha256"] != entry.get("tex_sha256"): raise AuditError(f"{map_id}: TEXFILE SHA-256 does not match catalog")
    entities = parsed["entities"]
    for item in entities: item["classname_normalized"] = _normalized_classname(item["classname"])
    class_counts = Counter(item["classname"] or "<missing>" for item in entities)
    normalized_class_counts = Counter(item["classname_normalized"] or "<missing>" for item in entities)
    names = defaultdict(list)
    for item in entities:
        if item["fields"].get("targetname"): names[item["fields"]["targetname"].lower()].append(item["index"])
    links = []
    for item in entities:
        target = item["fields"].get("target")
        if target: links.append({"source_index": item["index"], "source_classname": item["classname"], "target": target, "target_indices": names.get(target.lower(), []), "status": "resolved" if names.get(target.lower()) else "missing_target"})
    feature_sources: dict[str, list[dict[str, Any]]] = defaultdict(list)
    unknown_evidence: list[dict[str, Any]] = []
    for item in entities:
        normalized = item["classname_normalized"]
        feature = ENTITY_FEATURES.get(normalized)
        if normalized == "func_breakable":
            breakable_type = _breakable_type(item["fields"])
            feature = "MAP-I04" if breakable_type == "glass" else ("MAP-I03" if not breakable_type.startswith("unknown_") else None)
            if breakable_type.startswith("unknown_"):
                unknown_evidence.append({"kind": "breakable_material", "entity_index": item["index"], "classification": breakable_type, "spawnflags": item["fields"].get("spawnflags")})
        if feature: feature_sources[feature].append({"kind": "entity", "index": item["index"], "classname": item["classname"]})
        if normalized.startswith(("pickup_", "weapon_", "ammo_", "item_")):
            feature_sources["MAP-I16"].append({"kind": "item_entity", "index": item["index"], "classname": item["classname"]})
        if normalized in GP24_CLASSES:
            feature_sources["MAP-I24"].append({"kind": "entity", "index": item["index"], "classname": item["classname"]})
        if normalized in GP25_CLASSES:
            feature_sources["MAP-I25"].append({"kind": "entity", "index": item["index"], "classname": item["classname"]})
        if any(key in item["fields"] for key in ("part", "trio", "gametype")):
            feature_sources["MAP-I18"].append({"kind": "entity_metadata", "index": item["index"], "classname": item["classname"], "fields": {key: item["fields"][key] for key in ("part", "trio", "gametype") if key in item["fields"]}})
    for shader in parsed["shaders"]:
        if shader["face_references"] + shader["brushside_references"] == 0: continue
        for semantic in shader["surface_semantics"] + shader["content_semantics"]:
            feature = SURFACE_FEATURES.get(semantic)
            if feature: feature_sources[feature].append({"kind": "surface", "shader_index": shader["index"], "shader": shader["name"], "semantic": semantic})
        for material in shader["shoot_through_materials"]:
            feature_sources["MAP-I08"].append({"kind": "referenced_surface_material", "shader_index": shader["index"], "shader": shader["name"], "material": material, "face_references": shader["face_references"], "brushside_references": shader["brushside_references"]})
    known_classes = set(ENTITY_FEATURES) | GP24_CLASSES | GP25_CLASSES | {"worldspawn", "light", "misc_model", "func_static", "_skybox", "info_player_intermission", "info_null"}
    unknown_classes = sorted(name for name in normalized_class_counts if name not in known_classes and not name.startswith(("pickup_", "weapon_", "ammo_", "item_")))
    features = []
    for feature in sorted(set(FEATURE_NAMES) | set(feature_sources)):
        sources = feature_sources.get(feature, [])
        if feature in {"MAP-I05", "MAP-I19", "MAP-I21", "MAP-I22", "MAP-I23"} and not sources: status = "Unknown"
        elif feature in {"MAP-I03", "MAP-I04"} and not sources and unknown_evidence: status = "Unknown"
        elif not sources: status = "Not used"
        elif feature == "MAP-I20": status = "Decorative"
        elif feature in {"MAP-I07", "MAP-I17"}: status = "Partial"
        else: status = "Missing"
        features.append({"id": feature, "name": FEATURE_NAMES[feature], "status": status, "evidence": sources})
    if unknown_classes or unknown_evidence:
        features.append({"id": "Unknown", "name": "unmapped entity classes and unresolved classifications", "status": "Unknown", "evidence": [{"kind": "entity_class", "classname_normalized": name, "count": normalized_class_counts[name]} for name in unknown_classes] + unknown_evidence})
    model_ids = []
    for item in entities:
        value = item["fields"].get("model", "")
        if value.startswith("*") and value[1:].isdigit(): model_ids.append({"entity_index": item["index"], "model_index": int(value[1:])})
    candidate_route_blockers = [{"entity_index": item["index"], "classname": item["classname"], "reason": "authored interactive class requires unimplemented map interaction"} for item in entities if item["classname_normalized"] in ENTITY_FEATURES and ENTITY_FEATURES[item["classname_normalized"]] in {"MAP-I01", "MAP-I02", "MAP-I03", "MAP-I06", "MAP-I11", "MAP-I13"}]
    entity_records = [{"index": item["index"], "classname": item["classname"], "classname_normalized": item["classname_normalized"], "fields": item["fields"], "origin": _origin(item["fields"]), "target": item["fields"].get("target"), "targetname": item["fields"].get("targetname"), "model": item["fields"].get("model"), "spawnfields": {key: item["fields"][key] for key in ("part", "trio", "team", "gametype") if key in item["fields"]}, "breakable_type": _breakable_type(item["fields"]) if item["classname_normalized"] == "func_breakable" else None} for item in entities]
    return {"id": map_id, "archive": entry.get("archive"), "provenance": {"catalog_bsp_sha256": entry.get("input_sha256"), "observed_bsp_sha256": parsed["bsp_sha256"], "catalog_tex_sha256": entry.get("tex_sha256"), "observed_tex_sha256": parsed["tex_sha256"]}, "entity_count": len(entities), "class_counts": dict(sorted(class_counts.items())), "normalized_class_counts": dict(sorted(normalized_class_counts.items())), "entities": entity_records, "target_links": links, "missing_targets": [item for item in links if item["status"] == "missing_target"], "brush_model_ids": model_ids, "model_bounds": parsed["models"], "shaders": parsed["shaders"], "feature_mapping_gp0004": features, "unknown_classes": unknown_classes, "candidate_route_blockers": candidate_route_blockers, "evidence_limits": ["Entity and referenced-surface evidence only; no geometric stair inference.", "Unknown means entity/surface census cannot establish absence or support.", "Candidate blockers are not full-route traversal proof.", "Feature status is a current port-support inventory, not original-runtime parity."]}


def audit_catalog(catalog_path: Path) -> dict[str, Any]:
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    ids = [str(entry.get("id", "")) for entry in catalog.get("maps", [])]
    if len(ids) != 40 or len(set(ids)) != 40:
        raise AuditError("catalog must contain exactly 40 unique map IDs")
    maps = [census_map(entry) for entry in sorted(catalog["maps"], key=lambda row: row["id"])]
    canyon = next(item for item in maps if item["id"] == "dm_canyon")
    breakables = [item for item in canyon["entities"] if item["classname_normalized"] == "func_breakable"]
    focus = {"id": "dm_canyon", "authored_five_feature_counts": {"sliding_doors": sum(1 for item in canyon["entities"] if item["classname_normalized"] == "func_door"), "rotating_doors": sum(1 for item in canyon["entities"] if item["classname_normalized"] == "func_door_rotating"), "glass_breakables": sum(1 for item in breakables if item["breakable_type"] == "glass"), "confirmed_barrier_breakables": sum(1 for item in breakables if item["breakable_type"] not in {"glass", "unknown_inferred_needed", "unknown_invalid_spawnflags"}), "referenced_ladder_surfaces": sum(1 for shader in canyon["shaders"] if "ladder" in shader["surface_semantics"] and shader["face_references"] + shader["brushside_references"] > 0)}, "unknown_breakable_materials": sum(1 for item in breakables if item["breakable_type"].startswith("unknown_")), "ladder_surface_usage": [{"shader_index": shader["index"], "shader": shader["name"], "face_references": shader["face_references"], "brushside_references": shader["brushside_references"], "surface_flags": shader["surface_flags"], "surface_semantics": shader["surface_semantics"], "contents": shader["contents"], "content_semantics": shader["content_semantics"]} for shader in canyon["shaders"] if "ladder" in shader["surface_semantics"] and shader["face_references"] + shader["brushside_references"] > 0], "breakable_flags": dict(sorted(Counter(item["fields"].get("spawnflags", "<default>") for item in breakables).items())), "breakable_material_categories": dict(sorted(Counter(item["breakable_type"] for item in breakables).items())), "target_links": canyon["target_links"], "evidence_limit": "Counts and fields are authored BSP evidence; no missing fixture data or route proof is inferred."}
    return {"schema_version": 1, "tool": "MAP-006 read-only BSP v46 entity/surface census", "catalog_path": str(catalog_path), "map_count": len(maps), "maps": maps, "selected_map_focus": focus}


def _output_path(value: str, project: Path) -> Path:
    restricted = Path(os.path.abspath(project / "assets" / "_restricted_derivatives"))
    root = Path(os.path.abspath(restricted / "map_audit"))
    output = Path(os.path.abspath(value))
    # Establish lexical containment before creating anything or resolving a junction.
    if output != root and root not in output.parents: raise AuditError("--output must be inside assets/_restricted_derivatives/map_audit")
    for ancestor in (output, *output.parents):
        if ancestor.exists() and (ancestor.is_symlink() or ancestor.is_junction()):
            raise AuditError("--output traverses a reparse point")
        if ancestor == Path(os.path.abspath(project)):
            break
    resolved_restricted, resolved_root, resolved_output = restricted.resolve(), root.resolve(), output.resolve()
    if resolved_root != resolved_restricted and resolved_restricted not in resolved_root.parents:
        raise AuditError("map_audit resolves outside the restricted derivatives lane")
    if resolved_output != resolved_root and resolved_root not in resolved_output.parents:
        raise AuditError("--output resolves outside assets/_restricted_derivatives/map_audit")
    return output


def main(argv: list[str] | None = None) -> int:
    project = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", type=Path, default=project / "assets/_restricted_derivatives/map_tester/catalog.json")
    parser.add_argument("--output", help="write raw JSON only beneath the ignored map_audit lane")
    args = parser.parse_args(argv)
    try: report = audit_catalog(args.catalog.resolve())
    except (OSError, json.JSONDecodeError, AuditError) as error:
        print(f"audit failed: {error}", file=sys.stderr); return 2
    if args.output:
        output = _output_path(args.output, project); output.parent.mkdir(parents=True, exist_ok=True); output = _output_path(output, project); output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    else:
        print(json.dumps({"map_count": report["map_count"], "ids": [item["id"] for item in report["maps"]], "selected_map_focus": report["selected_map_focus"]}, sort_keys=True))
    return 0


if __name__ == "__main__": raise SystemExit(main())
