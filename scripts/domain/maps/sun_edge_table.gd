extends RefCounted
## The per-map sun directions behind the "sharper sun edges" graphics option, from a generated file.
## Keyed by the BSP's SHA-256, not the map id, so a patched map misses and the option stays off;
## `ids` takes no part in the lookup.

const PATH := "res://scripts/domain/maps/data/sun_edges.json"
const SCHEMA := 1

## Elevation must be above 0, the horizon, where a sun casts no useful edge.
const DEGREES_MIN := -360.0
const DEGREES_MAX := 360.0
const ELEVATION_MAX := 90.0
const DEVIANCE_MAX := 10.0
const ROW_KEYS: Array[String] = ["bsp_sha256", "ids", "sun_index", "degrees", "elevation", "deviance"]


## `{"ok", "error", "records", "by_sha"}`. On any failure `ok` is false, `error` names the
## first problem and `records` and `by_sha` are empty: a half-valid table is never returned.
static func parse(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return _fail("malformed JSON: %s (line %d)" % [json.get_error_message(), json.get_error_line()])
	var root: Variant = json.data
	if typeof(root) != TYPE_DICTIONARY:
		return _fail("the top level must be an object")
	var table: Dictionary = root
	if not _is_number(table.get("schema", null)) or float(table["schema"]) != float(SCHEMA):
		return _fail("schema must be %d, found %s" % [SCHEMA, str(table.get("schema", "<missing>"))])
	var maps_value: Variant = table.get("maps", null)
	if typeof(maps_value) != TYPE_ARRAY:
		return _fail("maps must be an array")
	var rows: Array = maps_value
	var records: Array[Dictionary] = []
	var by_sha: Dictionary = {}
	var seen_ids: Dictionary = {}
	for index: int in rows.size():
		var checked: Dictionary = _check_row(rows[index], index, by_sha, seen_ids)
		if not str(checked.get("error", "")).is_empty():
			return _fail(str(checked["error"]))
		var record: Dictionary = checked["record"]
		records.append(record)
		by_sha[str(record["bsp_sha256"])] = record
		for map_id: Variant in record["ids"]:
			seen_ids[str(map_id)] = true
	return {"ok": true, "error": "", "records": records, "by_sha": by_sha}


## `{}` when the BSP is not admitted (the option stays off), else the sun of its first
## declared sun: `{"degrees", "elevation", "deviance", "sun_index", "ids"}`.
static func lookup(table: Dictionary, bsp_sha256: String) -> Dictionary:
	if not bool(table.get("ok", false)):
		return {}
	var by_sha: Dictionary = table.get("by_sha", {})
	var key: String = bsp_sha256.to_lower()
	if not by_sha.has(key):
		return {}
	var record: Dictionary = by_sha[key]
	return {
		"degrees": float(record["degrees"]),
		"elevation": float(record["elevation"]),
		"deviance": float(record["deviance"]),
		"sun_index": int(record["sun_index"]),
		"ids": (record["ids"] as Array).duplicate(),
	}


## Sorted; empty for a table that did not load.
static func admitted_ids(table: Dictionary) -> PackedStringArray:
	var ids := PackedStringArray()
	if not bool(table.get("ok", false)):
		return ids
	var records: Array = table.get("records", [])
	for record_value: Variant in records:
		var record: Dictionary = record_value
		for map_id: Variant in record["ids"]:
			ids.append(str(map_id))
	ids.sort()
	return ids


static func _fail(message: String) -> Dictionary:
	var records: Array[Dictionary] = []
	return {"ok": false, "error": message, "records": records, "by_sha": {}}


static func _is_number(value: Variant) -> bool:
	return typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT


static func _is_sha256(value: String) -> bool:
	if value.length() != 64:
		return false
	for index: int in value.length():
		var code: int = value.unicode_at(index)
		if not ((code >= 48 and code <= 57) or (code >= 97 and code <= 102)):
			return false
	return true


## Returns {"record": Dictionary} or {"error": String}.
static func _check_row(row_value: Variant, index: int, by_sha: Dictionary, seen_ids: Dictionary) -> Dictionary:
	var where := "maps[%d]" % index
	if typeof(row_value) != TYPE_DICTIONARY:
		return {"error": "%s must be an object" % where}
	var row: Dictionary = row_value
	# Numbers only: the original's shader text must not creep into the tracked file.
	for key: Variant in row.keys():
		if not ROW_KEYS.has(str(key)):
			return {"error": "%s: unknown key '%s'" % [where, str(key)]}
	if typeof(row.get("bsp_sha256", null)) != TYPE_STRING:
		return {"error": "%s: bsp_sha256 must be a string" % where}
	var sha: String = row["bsp_sha256"]
	if not _is_sha256(sha):
		return {"error": "%s: bsp_sha256 must be 64 lowercase hex characters, found %d characters" % [where, sha.length()]}
	if by_sha.has(sha):
		return {"error": "%s: duplicate bsp_sha256 %s" % [where, sha.substr(0, 12)]}
	if typeof(row.get("ids", null)) != TYPE_ARRAY or (row["ids"] as Array).is_empty():
		return {"error": "%s: ids must be a non-empty array" % where}
	var ids: Array[String] = []
	var in_row: Dictionary = {}
	for id_value: Variant in row["ids"]:
		if typeof(id_value) != TYPE_STRING or str(id_value).is_empty():
			return {"error": "%s: every id must be a non-empty string" % where}
		var map_id: String = id_value
		if seen_ids.has(map_id) or in_row.has(map_id):
			return {"error": "%s: duplicate id %s" % [where, map_id]}
		in_row[map_id] = true
		ids.append(map_id)
	if not _is_number(row.get("sun_index", null)) or float(row["sun_index"]) != floorf(float(row["sun_index"])) \
			or int(row["sun_index"]) < 0:
		return {"error": "%s: sun_index must be an integer >= 0" % where}
	if not _is_number(row.get("degrees", null)):
		return {"error": "%s: degrees must be a number" % where}
	var degrees: float = float(row["degrees"])
	if is_nan(degrees) or degrees < DEGREES_MIN or degrees > DEGREES_MAX:
		return {"error": "%s: degrees %s outside [%d, %d]" % [where, str(degrees), int(DEGREES_MIN), int(DEGREES_MAX)]}
	if not _is_number(row.get("elevation", null)):
		return {"error": "%s: elevation must be a number" % where}
	var elevation: float = float(row["elevation"])
	if is_nan(elevation) or elevation <= 0.0 or elevation > ELEVATION_MAX:
		return {"error": "%s: elevation %s outside (0, %d]" % [where, str(elevation), int(ELEVATION_MAX)]}
	if not _is_number(row.get("deviance", null)):
		return {"error": "%s: deviance must be a number" % where}
	var deviance: float = float(row["deviance"])
	if is_nan(deviance) or deviance < 0.0 or deviance > DEVIANCE_MAX:
		return {"error": "%s: deviance %s outside [0, %d]" % [where, str(deviance), int(DEVIANCE_MAX)]}
	return {"record": {
		"bsp_sha256": sha,
		"ids": ids,
		"sun_index": int(row["sun_index"]),
		"degrees": degrees,
		"elevation": elevation,
		"deviance": deviance,
	}}
