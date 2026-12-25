# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The one seam between map selection and the generic map host: every host asks this
## for the arena a catalogue entry names, and every staged map gets the same arena,
## set to prove its spawn pool as it loads unless the match builder defers that.

const MapArena = preload("res://scripts/adapters/maps/map_arena.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const MapSupply = preload("res://scripts/adapters/maps/map_supply.gd")

const NOT_PLAYABLE_PREFIX := "map_not_playable_yet:"

## Ids the staged manifest calls available, read once. Empty until the first question.
static var _available: Dictionary


## Whether the map is staged, without loading it. In a checkout that means playable;
## in a package it does not: see [method packaged].
static func serves(map_id: String) -> bool:
	return _available_ids().has(map_id)


## A client loads `play` and a dedicated server `collision`; a build carrying only one
## can do half a game.
const PACKAGED_PROFILES: Array[StringName] = [MapLoadProfile.PLAY, MapLoadProfile.COLLISION]


## Whether this package carries the baked map or can fetch it. A package can load a map only
## from its bundle, while the staging manifest ships whole and names every map. An empty
## `root` means the lane a map load reads.
static func packaged(map_id: String, root: String = "") -> bool:
	if root.is_empty() and MapSupply.offers(map_id):
		return true
	var lane: String = root if not root.is_empty() else MapArena.BUNDLE_ROOT
	for profile: StringName in PACKAGED_PROFILES:
		if not FileAccess.file_exists("%s/%s.%s.mapbundle" % [lane, map_id, profile]):
			return false
	return true


## Null when no arena serves it. `entry` is a `map_catalogue.gd` Entry; only its `id` is read.
static func for_map(entry: RefCounted) -> RefCounted:
	if entry == null:
		return null
	return for_id(str(entry.get("id")))


## On the `play` profile; a host that draws nothing passes `true` as `load_into`'s
## second argument for the collision profile.
static func for_id(map_id: String) -> RefCounted:
	if not serves(map_id):
		return null
	var arena: RefCounted = MapArena.new()
	arena.set("map_id", map_id)
	arena.set("prepare_spawns_on_load", true)
	return arena


static func not_playable_error(map_id: String) -> String:
	return NOT_PLAYABLE_PREFIX + map_id


## For a tool or suite that stages the lane mid-process.
static func refresh() -> void:
	_available = {}


static func _available_ids() -> Dictionary:
	if not _available.is_empty():
		return _available
	var ids := {}
	if FileAccess.file_exists(MapArena.MANIFEST_PATH):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(MapArena.MANIFEST_PATH))
		if parsed is Dictionary:
			for raw: Variant in (parsed as Dictionary).get("maps", []):
				var entry := raw as Dictionary
				if entry != null and str(entry.get("status", "")) == "available":
					ids[str(entry.get("id", ""))] = true
	_available = ids
	return _available
