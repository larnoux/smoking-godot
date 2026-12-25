# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a start checks about a generation's map pack before it trusts it: a start fails loudly
## rather than proceed on unverified content. The checks look at what the mount made readable,
## against the bake record beside the pack. Refusals have the shape `ContentServices.refuse`
## takes. Preloads stay within the two content directories, so a pack child can carry this file.

const MapBakeRecord := preload("res://scripts/domain/content/map_bake_record.gd")

const MAP_RECORD_UNREADABLE := "map_record_unreadable"
const MAP_RECORD_INVALID := "map_record_invalid"
const MAP_RECORD_MISMATCH := "map_record_mismatch"
const MAP_PACK_INCOMPLETE := "map_pack_incomplete"
const MAP_PACK_SHADOWED := "map_pack_shadowed"
const MAP_FORMAT_MISMATCH := "map_format_mismatch"
## The start's own refusal when the map checks ended without an answer.
const MAP_CHECKS_INCOMPLETE := "map_checks_incomplete"

const NAVGRAPH_EXTENSION := "navgraph"


## `{"ok": true, "record"}` or a refusal.
static func read_record(record_path: String) -> Dictionary:
	var file := FileAccess.open(record_path, FileAccess.READ)
	if file == null:
		return _refusal(MAP_RECORD_UNREADABLE, "%s: %s" % [record_path, error_string(FileAccess.get_open_error())])
	var text := file.get_as_text()
	file.close()
	var json := JSON.new()
	var parsed := json.parse(text)
	if parsed != OK:
		return _refusal(MAP_RECORD_UNREADABLE, "%s: not JSON (%s at line %d)" % [record_path, json.get_error_message(), json.get_error_line()])
	if typeof(json.data) != TYPE_DICTIONARY:
		return _refusal(MAP_RECORD_UNREADABLE, "%s: not a JSON object" % record_path)
	var valid := MapBakeRecord.from_dictionary(json.data)
	if not valid["ok"]:
		return _refusal(MAP_RECORD_INVALID, "%s at %s" % [valid["reason"], valid["path"]])
	return {"ok": true, "record": valid["value"]}


## On the mounted pack. `{"ok": true, "files", "hashed_bytes", "msec"}` or a refusal.
## `map_ids` are the maps the registration lists.
static func probe(record: Dictionary, map_ids: Array) -> Dictionary:
	var began := Time.get_ticks_msec()
	var by_id := {}
	for entry: Dictionary in record["maps"]:
		by_id[entry["id"]] = entry
	var missing_ids := PackedStringArray()
	for id: Variant in map_ids:
		if not by_id.has(String(id)):
			missing_ids.append(String(id))
	if not missing_ids.is_empty():
		return _refusal(MAP_RECORD_MISMATCH, "the bake record has no map '%s' (%d of the %d registered maps are missing from it)" % [
			missing_ids[0], missing_ids.size(), map_ids.size()])

	# Only the manifest and the navigation graphs can be shadowed by a pack that exists, and
	# hashing the bundles at every start costs too much: the rest compare sizes.
	var rows: Array[Dictionary] = [{"path": record["manifest"]["path"], "size": record["manifest"]["size"],
		"sha256": record["manifest"]["sha256"], "hash": true}]
	for id: Variant in map_ids:
		for row: Dictionary in by_id[String(id)]["files"]:
			rows.append({"path": row["path"], "size": row["size"], "sha256": row["sha256"],
				"hash": String(row["path"]).get_extension() == NAVGRAPH_EXTENSION})

	var absent := PackedStringArray()
	for row in rows:
		if not FileAccess.file_exists(row["path"]):
			absent.append(row["path"])
	if not absent.is_empty():
		return _refusal(MAP_PACK_INCOMPLETE, "%s is not in the mounted pack (%d of %d files missing)" % [absent[0], absent.size(), rows.size()])

	var hashed_bytes := 0
	for row in rows:
		var found := _size_of(row["path"])
		if found != int(row["size"]):
			return _refusal(MAP_PACK_SHADOWED, "%s size recorded=%d found=%d" % [row["path"], int(row["size"]), found])
		if row["hash"]:
			var digest := FileAccess.get_sha256(row["path"])
			hashed_bytes += found
			if digest != row["sha256"]:
				return _refusal(MAP_PACK_SHADOWED, "%s sha256 recorded=%s found=%s" % [row["path"], row["sha256"], digest])
	return {"ok": true, "files": rows.size(), "hashed_bytes": hashed_bytes, "msec": Time.get_ticks_msec() - began}


## The refusal's detail lists every difference.
static func compatible(record: Dictionary, expected: Dictionary) -> Dictionary:
	var differences := MapBakeRecord.compatibility(record, expected)
	if differences.is_empty():
		return {"ok": true}
	var parts := PackedStringArray()
	for each in differences:
		parts.append("field=%s baked=%s game=%s" % [each["field"], each["baked"], each["game"]])
	return _refusal(MAP_FORMAT_MISMATCH, "; ".join(parts))


static func _size_of(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return -1
	var size := file.get_length()
	file.close()
	return size


static func _refusal(reason: String, detail: String) -> Dictionary:
	return {"ok": false, "reason": reason, "detail": detail}
