extends RefCounted
## Use the arena BSP hull when available, otherwise the installed .mapvis sidecar.
## Read the sidecar at most once per map and report a missing source only once.

const MapVisibility := preload("res://scripts/adapters/maps/map_visibility.gd")

const MAPVIS_DIRECTORY := "res://assets/_restricted_derivatives/map_bundles"
const MAPVIS_EXTENSION := "mapvis"

const SOURCE_BSP := "bsp"
const SOURCE_MAPVIS := "mapvis"
const SOURCE_NONE := "none"

const REASON_NO_MAP_ID := "no_map_id"
const REASON_ABSENT := "mapvis_absent"
const REASON_NO_VIS := "mapvis_has_no_vis"

var directory: String = MAPVIS_DIRECTORY
## Which source answered the last `hull_of`.
var last_source: String = SOURCE_NONE
## Why the last `hull_of` answered `none`; empty otherwise.
var last_reason: String = ""
## Sidecar files opened to parse; an absent file is not opened.
var parse_count: int = 0

## map id -> `{"hull": RefCounted or null, "reason": String}`.
var _by_map: Dictionary = {}


static func mapvis_path(map_id: String, in_directory: String = MAPVIS_DIRECTORY) -> String:
	return in_directory.path_join("%s.%s" % [map_id, MAPVIS_EXTENSION])


## `arena` needs `world_hull` and `map_metadata` (or `map_id`). An arena that names no map
## answers null and is not remembered, so it can be asked again after its load.
func hull_of(arena: RefCounted) -> RefCounted:
	var from_bsp: Variant = arena.get("world_hull") if arena != null else null
	if from_bsp is RefCounted:
		last_source = SOURCE_BSP
		last_reason = ""
		return from_bsp as RefCounted
	var map_id := _map_id_of(arena)
	if map_id.is_empty():
		last_source = SOURCE_NONE
		last_reason = REASON_NO_MAP_ID
		return null
	if not _by_map.has(map_id):
		_by_map[map_id] = _read(map_id)
		if _by_map[map_id]["hull"] == null:
			print("MAP_VIS missing map=%s reason=%s" % [map_id, _by_map[map_id]["reason"]])
	var known: Dictionary = _by_map[map_id]
	last_source = SOURCE_MAPVIS if known["hull"] != null else SOURCE_NONE
	last_reason = str(known["reason"])
	return known["hull"] as RefCounted


func _read(map_id: String) -> Dictionary:
	var path := mapvis_path(map_id, directory)
	if not FileAccess.file_exists(path):
		return {"hull": null, "reason": REASON_ABSENT}
	parse_count += 1
	var visibility: RefCounted = MapVisibility.new()
	var reason := str(visibility.call("parse", path))
	if not reason.is_empty():
		return {"hull": null, "reason": reason}
	if not bool(visibility.call("has_vis")):
		return {"hull": null, "reason": REASON_NO_VIS}
	return {"hull": visibility, "reason": ""}


static func _map_id_of(arena: RefCounted) -> String:
	if arena == null:
		return ""
	var metadata: Variant = arena.get("map_metadata")
	if metadata is Dictionary and not str((metadata as Dictionary).get("id", "")).is_empty():
		return str((metadata as Dictionary)["id"])
	var named: Variant = arena.get("map_id")
	return str(named) if named is String else ""
