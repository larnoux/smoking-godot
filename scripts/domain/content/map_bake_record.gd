# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## `sg.maps.bake_record/2` and `/1`: what the maps module baked into its one pack, and the
## comparison the game makes with its own constants before it trusts the pack. Validation
## reports the first defect in the same order as the Python `modules/maps/bake_record.py`, so
## the shared vectors agree. The record is closed: an unknown field anywhere is `unknown_field`.
##
## Checked for shape only: `pack.table_sha256`, `kit_identity`, `pipeline_sha256` and the
## navigation `builder_digest`, provenance a build cannot recompute. An integral float is
## accepted as an int, though the Python side refuses `2.0`; the vectors pin only fractions.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

## Adds the visibility sidecar `<id>.mapvis` as each map's seventh file.
const SCHEMA := "sg.maps.bake_record/2"
## A store imported before the visibility sidecars: still read, and plays without them.
const SCHEMA_V1 := "sg.maps.bake_record/1"

const MAP_FILE_SET_INVALID := "map_file_set_invalid"
const DIGEST_MISMATCH := "digest_mismatch"
const COUNT_MISMATCH := "count_mismatch"

const BUNDLE_LANE := "res://assets/_restricted_derivatives/map_bundles"
const NAVIGATION_LANE := "res://assets/_restricted_derivatives/map_navigation"
const MANIFEST_PATH := "res://assets/_restricted_derivatives/reference_maps/manifest.json"
const VISIBILITY_EXTENSION := "mapvis"
const FILES_PER_MAP := 7
const FILES_PER_MAP_V1 := 6

const FIELDS: Array[String] = [
	"schema", "bundle_schema", "godot", "physics", "tool_commit", "pipeline_sha256",
	"bake_sources", "bake_sources_sha256", "movement_cfg_sha256", "kit_identity", "lightgrid",
	"navgraph", "sharing", "store", "pack", "manifest", "code_dependencies", "maps",
]
const SOURCE_FIELDS: Array[String] = ["path", "sha256"]
const LIGHTGRID_FIELDS: Array[String] = ["magic", "version"]
const NAVGRAPH_FIELDS: Array[String] = ["schema", "builder_version", "builder_digest"]
const SHARING_FIELDS: Array[String] = ["enabled", "keys"]
const STORE_FIELDS: Array[String] = ["files", "bytes"]
const PACK_FIELDS: Array[String] = ["entries", "table_sha256"]
const MANIFEST_FIELDS: Array[String] = ["path", "size", "sha256"]
const MAP_FIELDS: Array[String] = ["id", "bsp_sha256", "tex_sha256", "profiles", "bundles", "spawns", "files"]
const PROFILES: Array[String] = ["collision", "play"]
const BUNDLE_FIELDS: Array[String] = [
	"payload_bytes", "payload_sha256", "shared_textures", "embedded_textures",
	"layered_uniforms_preserved",
]
const FILE_FIELDS: Array[String] = ["path", "size", "sha256"]

## `[key of expected, kind]`, in the order `compatibility` reports.
const COMPARED: Array[Array] = [
	["bundle_schema", "int"],
	["godot", "string"],
	["physics", "string"],
	["tool_commit", "string"],
	["movement_cfg_sha256", "string"],
	["lightgrid_magic", "string"],
	["lightgrid_version", "int"],
	["navgraph_schema", "int"],
	["navgraph_builder_versions", "int_list"],
]


## The value is the record with integral floats stored as ints.
static func from_dictionary(record: Variant) -> Dictionary:
	if typeof(record) != TYPE_DICTIONARY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "")
	var data: Dictionary = record
	if not data.has("schema"):
		return ContentAbi.fail(ContentAbi.MISSING_FIELD, "/schema")
	if typeof(data["schema"]) != TYPE_STRING:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/schema")
	if data["schema"] != SCHEMA and data["schema"] != SCHEMA_V1:
		return ContentAbi.fail(ContentAbi.UNSUPPORTED_SCHEMA, "/schema")
	var shape := ContentAbi.check_object(data, "", FIELDS, [], "")
	if not shape["ok"]:
		return shape
	var structure := _structure(data)
	if not structure["ok"]:
		return structure
	var ordered := _semantic(data)
	if not ordered["ok"]:
		return ordered
	return ContentAbi.ok(_as_ints(data))


static func files_per_map(schema: String = SCHEMA) -> int:
	return FILES_PER_MAP_V1 if schema == SCHEMA_V1 else FILES_PER_MAP


## Sorted. A map's file list must be exactly this.
static func required_paths(map_id: String, schema: String = SCHEMA) -> PackedStringArray:
	var paths := PackedStringArray()
	for profile in PROFILES:
		paths.append("%s/%s.%s.mapbundle" % [BUNDLE_LANE, map_id, profile])
		paths.append("%s/%s.%s.scene.res" % [BUNDLE_LANE, map_id, profile])
	paths.append("%s/%s.lightgrid" % [BUNDLE_LANE, map_id])
	paths.append("%s/%s.navgraph" % [NAVIGATION_LANE, map_id])
	if schema != SCHEMA_V1:
		paths.append("%s/%s.%s" % [BUNDLE_LANE, map_id, VISIBILITY_EXTENSION])
	paths.sort()
	return paths


## The lines are sorted, not the rows (`res://a.b:..` sorts before `res://a:..`), and no
## newline ends the text.
static func bake_sources_digest(rows: Array) -> String:
	var lines := PackedStringArray()
	for row: Variant in rows:
		var entry: Dictionary = row
		lines.append("%s:%s" % [entry["path"], entry["sha256"]])
	lines.sort()
	return "\n".join(lines).sha256_text()


## One `{"field", "baked", "game"}` per difference between a valid record and this build's
## values. A key of `expected` that is absent or of the wrong type is a difference of its own,
## `field` "expected.<key>": a caller that forgot a constant never looks like agreement.
static func compatibility(record: Dictionary, expected: Dictionary) -> Array[Dictionary]:
	var differences: Array[Dictionary] = []
	for row in COMPARED:
		var key: String = row[0]
		var baked: Variant = _clean(_baked(record, key))
		if not expected.has(key):
			differences.append({"field": "expected." + key, "baked": baked, "game": null})
			continue
		var game := _typed(expected[key], row[1])
		if not game["ok"]:
			differences.append({"field": "expected." + key, "baked": baked, "game": expected[key]})
			continue
		var wanted: Variant = game["value"]
		var agrees := false
		if row[1] == "int_list":
			agrees = (wanted as Array).has(baked)
		else:
			agrees = typeof(baked) == typeof(wanted) and baked == wanted
		if not agrees:
			differences.append({"field": key, "baked": baked, "game": wanted})
	return differences


## Null when the record has none, so an invalid record shows as a difference and cannot
## crash the check.
static func _baked(record: Dictionary, key: String) -> Variant:
	match key:
		"lightgrid_magic":
			return _dig(record, "lightgrid", "magic")
		"lightgrid_version":
			return _dig(record, "lightgrid", "version")
		"navgraph_schema":
			return _dig(record, "navgraph", "schema")
		"navgraph_builder_versions":
			return _dig(record, "navgraph", "builder_version")
	return record.get(key)


static func _dig(record: Dictionary, group: String, key: String) -> Variant:
	var inner: Variant = record.get(group)
	if typeof(inner) != TYPE_DICTIONARY:
		return null
	return (inner as Dictionary).get(key)


## An int may arrive as an integral float.
static func _typed(value: Variant, kind: String) -> Dictionary:
	match kind:
		"string":
			if typeof(value) == TYPE_STRING:
				return {"ok": true, "value": value}
		"int":
			if _is_whole(value):
				return {"ok": true, "value": int(value)}
		"int_list":
			if typeof(value) == TYPE_ARRAY:
				var out: Array = []
				for item: Variant in value:
					if not _is_whole(item):
						return {"ok": false}
					out.append(int(item))
				return {"ok": true, "value": out}
	return {"ok": false}


static func _is_whole(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) != TYPE_FLOAT:
		return false
	var f: float = value
	return not is_nan(f) and not is_inf(f) and f == floorf(f)


static func _clean(value: Variant) -> Variant:
	if typeof(value) == TYPE_FLOAT and _is_whole(value):
		return int(value)
	return value


static func _as_ints(value: Variant) -> Variant:
	match typeof(value):
		TYPE_DICTIONARY:
			var copy := {}
			for key: Variant in (value as Dictionary):
				copy[key] = _as_ints(value[key])
			return copy
		TYPE_ARRAY:
			var items := []
			for item: Variant in (value as Array):
				items.append(_as_ints(item))
			return items
	return _clean(value)


static func _structure(data: Dictionary) -> Dictionary:
	var checked := ContentAbi.int_field(data, "bundle_schema", "", 1, ContentAbi.MAX_INT)
	if not checked["ok"]:
		return checked
	for key in ["godot", "physics"]:
		checked = ContentAbi.text_field(data, key, "", _is_name)
		if not checked["ok"]:
			return checked
	checked = ContentAbi.text_field(data, "tool_commit", "", _is_hex40)
	if not checked["ok"]:
		return checked
	checked = ContentAbi.hex_field(data, "pipeline_sha256", "")
	if not checked["ok"]:
		return checked
	var sources: Variant = data["bake_sources"]
	if typeof(sources) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/bake_sources")
	if (sources as Array).is_empty():
		return ContentAbi.fail(ContentAbi.OUT_OF_RANGE, "/bake_sources")
	for i in (sources as Array).size():
		checked = _object_in(sources[i], SOURCE_FIELDS, ContentAbi.join("/bake_sources", i))
		if not checked["ok"]:
			return checked
		var row: Dictionary = sources[i]
		var at := ContentAbi.join("/bake_sources", i)
		checked = ContentAbi.text_field(row, "path", at, _is_res_path)
		if not checked["ok"]:
			return checked
		checked = ContentAbi.hex_field(row, "sha256", at)
		if not checked["ok"]:
			return checked
	for key in ["bake_sources_sha256", "movement_cfg_sha256", "kit_identity"]:
		checked = ContentAbi.hex_field(data, key, "")
		if not checked["ok"]:
			return checked

	checked = _group(data, "lightgrid", LIGHTGRID_FIELDS, [
		["magic", "magic"], ["version", "int1"],
	])
	if not checked["ok"]:
		return checked
	checked = _group(data, "navgraph", NAVGRAPH_FIELDS, [
		["schema", "int1"], ["builder_version", "int1"], ["builder_digest", "hex"],
	])
	if not checked["ok"]:
		return checked
	checked = _group(data, "sharing", SHARING_FIELDS, [["enabled", "bool"], ["keys", "int0"]])
	if not checked["ok"]:
		return checked
	checked = _group(data, "store", STORE_FIELDS, [["files", "int0"], ["bytes", "int0"]])
	if not checked["ok"]:
		return checked
	checked = _group(data, "pack", PACK_FIELDS, [["entries", "int1"], ["table_sha256", "hex"]])
	if not checked["ok"]:
		return checked
	checked = _group(data, "manifest", MANIFEST_FIELDS, [
		["path", "manifest_path"], ["size", "int1"], ["sha256", "hex"],
	])
	if not checked["ok"]:
		return checked

	var dependencies: Variant = data["code_dependencies"]
	if typeof(dependencies) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/code_dependencies")
	for i in (dependencies as Array).size():
		if typeof(dependencies[i]) != TYPE_STRING:
			return ContentAbi.fail(ContentAbi.WRONG_TYPE, ContentAbi.join("/code_dependencies", i))

	var maps: Variant = data["maps"]
	if typeof(maps) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/maps")
	if (maps as Array).is_empty():
		return ContentAbi.fail(ContentAbi.OUT_OF_RANGE, "/maps")
	for i in (maps as Array).size():
		checked = _map(maps[i], ContentAbi.join("/maps", i))
		if not checked["ok"]:
			return checked
	return ContentAbi.ok(null)


static func _object_in(value: Variant, fields: Array[String], path: String) -> Dictionary:
	if typeof(value) != TYPE_DICTIONARY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, path)
	return ContentAbi.check_object(value, "", fields, [], path)


## `rules` is `[key, kind]` in table order.
static func _group(data: Dictionary, group: String, fields: Array[String], rules: Array) -> Dictionary:
	var path := ContentAbi.join("", group)
	var shape := _object_in(data[group], fields, path)
	if not shape["ok"]:
		return shape
	for rule: Array in rules:
		var checked := _field(data[group], rule[0], path, rule[1])
		if not checked["ok"]:
			return checked
	return ContentAbi.ok(null)


static func _field(data: Dictionary, key: String, path: String, kind: String) -> Dictionary:
	match kind:
		"int1":
			return ContentAbi.int_field(data, key, path, 1, ContentAbi.MAX_INT)
		"int0":
			return ContentAbi.int_field(data, key, path, 0, ContentAbi.MAX_INT)
		"hex":
			return ContentAbi.hex_field(data, key, path)
		"magic":
			return ContentAbi.text_field(data, key, path, _is_magic)
		"manifest_path":
			var text := ContentAbi.text_field(data, key, path)
			if text["ok"] and text["value"] != MANIFEST_PATH:
				return ContentAbi.fail(ContentAbi.OUT_OF_RANGE, ContentAbi.join(path, key))
			return text
		"bool":
			if typeof(data[key]) != TYPE_BOOL:
				return ContentAbi.fail(ContentAbi.WRONG_TYPE, ContentAbi.join(path, key))
			return ContentAbi.ok(data[key])
	return ContentAbi.fail(ContentAbi.WRONG_TYPE, ContentAbi.join(path, key))


static func _map(value: Variant, path: String) -> Dictionary:
	var shape := _object_in(value, MAP_FIELDS, path)
	if not shape["ok"]:
		return shape
	var entry: Dictionary = value
	var checked := ContentAbi.text_field(entry, "id", path, _is_map_id)
	if not checked["ok"]:
		return checked
	checked = ContentAbi.hex_field(entry, "bsp_sha256", path)
	if not checked["ok"]:
		return checked
	checked = ContentAbi.hex_field(entry, "tex_sha256", path)
	if not checked["ok"]:
		return checked

	var profiles_at := ContentAbi.join(path, "profiles")
	var profiles: Variant = entry["profiles"]
	if typeof(profiles) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, profiles_at)
	for i in (profiles as Array).size():
		if typeof(profiles[i]) != TYPE_STRING:
			return ContentAbi.fail(ContentAbi.WRONG_TYPE, ContentAbi.join(profiles_at, i))
	if (profiles as Array).size() != PROFILES.size() or profiles[0] != PROFILES[0] \
			or profiles[1] != PROFILES[1]:
		return ContentAbi.fail(ContentAbi.OUT_OF_RANGE, profiles_at)

	var bundles_at := ContentAbi.join(path, "bundles")
	shape = _object_in(entry["bundles"], PROFILES, bundles_at)
	if not shape["ok"]:
		return shape
	for profile in PROFILES:
		var at := ContentAbi.join(bundles_at, profile)
		shape = _object_in(entry["bundles"][profile], BUNDLE_FIELDS, at)
		if not shape["ok"]:
			return shape
		var bundle: Dictionary = entry["bundles"][profile]
		checked = ContentAbi.int_field(bundle, "payload_bytes", at, 1, ContentAbi.MAX_INT)
		if not checked["ok"]:
			return checked
		checked = ContentAbi.hex_field(bundle, "payload_sha256", at)
		if not checked["ok"]:
			return checked
		for key in ["shared_textures", "embedded_textures", "layered_uniforms_preserved"]:
			checked = ContentAbi.int_field(bundle, key, at, 0, ContentAbi.MAX_INT)
			if not checked["ok"]:
				return checked

	checked = ContentAbi.int_field(entry, "spawns", path, 0, ContentAbi.MAX_INT)
	if not checked["ok"]:
		return checked
	var files_at := ContentAbi.join(path, "files")
	var files: Variant = entry["files"]
	if typeof(files) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, files_at)
	for i in (files as Array).size():
		var at := ContentAbi.join(files_at, i)
		shape = _object_in(files[i], FILE_FIELDS, at)
		if not shape["ok"]:
			return shape
		var row: Dictionary = files[i]
		checked = ContentAbi.text_field(row, "path", at, _is_res_path)
		if not checked["ok"]:
			return checked
		checked = ContentAbi.int_field(row, "size", at, 1, ContentAbi.MAX_INT)
		if not checked["ok"]:
			return checked
		checked = ContentAbi.hex_field(row, "sha256", at)
		if not checked["ok"]:
			return checked
	return ContentAbi.ok(null)


## In the Python order. `data` has passed `_structure`.
static func _semantic(data: Dictionary) -> Dictionary:
	var sources: Array = data["bake_sources"]
	var ordering := ContentAbi.check_ascending(sources, _path_of, "/bake_sources")
	if not ordering["ok"]:
		return ordering
	ordering = ContentAbi.check_ascending(data["code_dependencies"], _same, "/code_dependencies")
	if not ordering["ok"]:
		return ordering
	var maps: Array = data["maps"]
	ordering = ContentAbi.check_ascending(maps, _id_of, "/maps")
	if not ordering["ok"]:
		return ordering
	for i in maps.size():
		var entry: Dictionary = maps[i]
		var base := ContentAbi.join("/maps", i)
		var files_at := ContentAbi.join(base, "files")
		var files: Array = entry["files"]
		ordering = ContentAbi.check_ascending(files, _path_of, files_at)
		if not ordering["ok"]:
			return ordering
		var wanted := required_paths(entry["id"], data["schema"])
		var matches := files.size() == wanted.size()
		var rows := {}
		for j in files.size():
			rows[files[j]["path"]] = files[j]
			if matches and files[j]["path"] != wanted[j]:
				matches = false
		if not matches:
			return ContentAbi.fail(MAP_FILE_SET_INVALID, files_at)
		for profile in PROFILES:
			var bundle: Dictionary = entry["bundles"][profile]
			var scene: Dictionary = rows["%s/%s.%s.scene.res" % [BUNDLE_LANE, entry["id"], profile]]
			var at := ContentAbi.join(ContentAbi.join(base, "bundles"), profile)
			if int(bundle["payload_bytes"]) != int(scene["size"]):
				return ContentAbi.fail(COUNT_MISMATCH, ContentAbi.join(at, "payload_bytes"))
			if bundle["payload_sha256"] != scene["sha256"]:
				return ContentAbi.fail(DIGEST_MISMATCH, ContentAbi.join(at, "payload_sha256"))
	if data["bake_sources_sha256"] != bake_sources_digest(sources):
		return ContentAbi.fail(DIGEST_MISMATCH, "/bake_sources_sha256")
	var entries := files_per_map(data["schema"]) * maps.size() + int(data["store"]["files"]) + 1
	if int(data["pack"]["entries"]) != entries:
		return ContentAbi.fail(COUNT_MISMATCH, "/pack/entries")
	return ContentAbi.ok(null)


static func _same(item: Variant) -> Variant:
	return item


static func _path_of(row: Dictionary) -> String:
	return row["path"]


static func _id_of(entry: Dictionary) -> String:
	return entry["id"]


static func _is_name(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and not (value as String).is_empty()


static func _is_res_path(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and (value as String).begins_with("res://")


## A Git commit, lower case.
static func _is_hex40(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.length() != 40:
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if not ((c >= 48 and c <= 57) or (c >= 97 and c <= 102)):
			return false
	return true


## Four ASCII upper-case letters.
static func _is_magic(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.length() != 4:
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if c < 65 or c > 90:
			return false
	return true


## `^[a-z0-9_]+$`; a trailing newline does not match.
static func _is_map_id(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.is_empty():
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95):
			return false
	return true
