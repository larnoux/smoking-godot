# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The wire ID doubles as the levelshot key. UI_LoadArenas (code/ui/ui_gameinfo.c:274-286)
## uses du_ for Duel, br_ for robbery and other prefixes for FFA, Team and RTP.

const MapModeCensus = preload("res://scripts/domain/maps/map_mode_census.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## Built from boxes by `diagnostic_fixtures.gd`: no BSP, no levelshot, always playable.
const KIND_BOX := "box"
## A staged reference map read from its own BSP.
const KIND_MAP := "map"

const GAMETYPE_DEATHMATCH := Gametype.CATALOGUE_DEATHMATCH
const GAMETYPE_TEAM_DEATHMATCH := Gametype.CATALOGUE_TEAM_DEATHMATCH
const GAMETYPE_ROUND := Gametype.CATALOGUE_ROUND
const GAMETYPE_DUEL := Gametype.CATALOGUE_DUEL
const GAMETYPE_BANK_ROBBERY := Gametype.CATALOGUE_BANK_ROBBERY

## The `dm_` / no-prefix set, `GT_FFA | GT_TEAM | GT_RTP` in the source.
const DEATHMATCH_GAMETYPES: Array[String] = [GAMETYPE_DEATHMATCH, GAMETYPE_TEAM_DEATHMATCH, GAMETYPE_ROUND]

## The modes this build has, as opposed to those a map's prefix allows or its entities
## support. All three must agree before a row may be started; a picker that trusted the
## prefix alone would offer a mode the session silently replaces.
const IMPLEMENTED_GAMETYPES: Array[String] = [GAMETYPE_DEATHMATCH, GAMETYPE_TEAM_DEATHMATCH, GAMETYPE_DUEL, GAMETYPE_ROUND, GAMETYPE_BANK_ROBBERY]

const AVAILABILITY_AVAILABLE := "available"
## No manifest entry: the private lane has never been imported on this machine.
const AVAILABILITY_NOT_STAGED := "not_staged"
## Staged, but the staging tool recorded a problem with it.
const AVAILABILITY_BLOCKED := "blocked"
## Only a package can be in this state: a checkout falls back to the map's own sources.
const AVAILABILITY_NOT_IN_BUILD := "not_in_build"

## `reason` is a stable token; `reason_text` is the sentence the picker shows.
const REASON_NOT_STAGED := "not_staged"
const REASON_BLOCKED := "blocked"
## A demo ships a subset of the maps; the rest say so rather than be refused by a server.
const REASON_NOT_IN_BUILD := "not_in_build"
const REASON_NOT_PLAYABLE_YET := "map_not_playable_yet"
## A map authored for a mode the game lacks is listed as "not yet", never as deathmatch.
const REASON_MODE_UNAVAILABLE := "mode_not_available"


class Entry:
	extends RefCounted

	## The string on the wire (`welcome.fixture`) and the levelshot key.
	var id: String = ""
	var kind: String = "box"
	## The `.cfg` `longname`, or the id when the map ships no block.
	var display_name: String = ""
	var author: String = ""
	## `desc_line1`…`desc_line6`, in order, blanks dropped.
	var description: PackedStringArray = PackedStringArray()
	## From the map's prefix.
	var gametypes: PackedStringArray = PackedStringArray()
	var archive: String = ""
	## One of the `AVAILABILITY_*` values.
	var availability: String = "available"
	## The staging tool's own words when `availability` is not "available".
	var availability_detail: String = ""
	## Empty when the map ships no levelshot.
	var levelshot_path: String = ""
	## The manifest's `material_roots`.
	var roots: PackedStringArray = PackedStringArray()
	var loader_resource: String = ""
	var playable: bool = false
	## A `REASON_*` token; empty when `playable`.
	var reason: String = ""
	## `info_player_deathmatch` starts the map authors; -1 is not measured.
	var deathmatch_starts: int = -1

	func is_map() -> bool:
		return kind == "map"

	func is_box() -> bool:
		return kind == "box"

	func label() -> String:
		return display_name if not display_name.is_empty() else id

	func reason_text() -> String:
		match reason:
			"":
				return ""
			"not_staged":
				return "Not staged on this machine"
			"blocked":
				if availability_detail.is_empty():
					return "Staged, but unusable"
				return "Staged, but unusable: %s" % availability_detail
			"not_in_build":
				return "Not included in this build"
			"map_not_playable_yet":
				return "Generic map host not yet available"
			"mode_not_available":
				return "%s - not yet playable" % _mode_name()
		return reason

	func _mode_name() -> String:
		if gametypes.has("bank_robbery"):
			return "Bank Robbery"
		if gametypes.has("duel"):
			return "Duel"
		return "That mode"


var _entries: Array[Entry] = []
var _by_id: Dictionary = {}
## Old spellings that still resolve, such as `canyon` for `dm_canyon`. An alias is never
## listed: the picker shows one row per world.
var _aliases: Dictionary = {}


static func gametypes_for_id(map_id: String) -> PackedStringArray:
	var lowered: String = map_id.to_lower()
	if lowered.begins_with("du_"):
		return PackedStringArray([GAMETYPE_DUEL])
	if lowered.begins_with("br_"):
		return PackedStringArray([GAMETYPE_BANK_ROBBERY])
	return PackedStringArray(DEATHMATCH_GAMETYPES)


## The staging tool's own id rule (`tools/maps/prepare_reference_maps.ps1`).
## A world whose id fails this can never travel on the wire or name a levelshot.
static func is_valid_id(map_id: String) -> bool:
	if map_id.is_empty():
		return false
	for index: int in map_id.length():
		var code: int = map_id.unicode_at(index)
		var lower: bool = code >= 97 and code <= 122
		var digit: bool = code >= 48 and code <= 57
		var underscore: bool = code == 95
		if not (lower or digit or underscore):
			return false
	return true


## `UI_LoadArenas` also falls back to the load name when `longname` is absent.
static func display_name_for(map_id: String, long_name: String) -> String:
	var trimmed: String = long_name.strip_edges()
	return trimmed if not trimmed.is_empty() else map_id


## Whether this build has any mode the prefix allows. The prefix decides the mode:
## `BG_MapPrefix` makes a `du_` map `GT_DUEL` whatever was requested.
static func mode_available(gametypes: PackedStringArray) -> bool:
	for gametype: String in gametypes:
		if IMPLEMENTED_GAMETYPES.has(gametype):
			return true
	return false


static func gametype_is_implemented(gametype: String) -> bool:
	return IMPLEMENTED_GAMETYPES.has(gametype)


## Whether the map's own entities support the mode, by `map_mode_census.gd`. False for a
## map the census never measured.
static func mode_available_for_map(map_id: String, gametype: String) -> bool:
	match gametype:
		GAMETYPE_DEATHMATCH:
			return MapModeCensus.deathmatch_available(map_id)
		GAMETYPE_TEAM_DEATHMATCH:
			return MapModeCensus.team_deathmatch_available(map_id)
		GAMETYPE_ROUND:
			return MapModeCensus.round_teamplay_available(map_id)
		GAMETYPE_BANK_ROBBERY:
			return MapModeCensus.bank_robbery_available(map_id)
		GAMETYPE_DUEL:
			return MapModeCensus.duel_available(map_id)
	return false


## Measured by the census and found wanting. Not `not mode_available_for_map(...)`: an
## unmeasured map (a custom map, a test fixture) is allowed, not refused.
static func mode_refused_by_map(map_id: String, gametype: String) -> bool:
	return MapModeCensus.has(map_id) and not mode_available_for_map(map_id, gametype)


## Prefix allows it, this build has it, and the map's entities support it. In prefix
## order, so the first entry is the map's primary mode.
static func playable_gametypes_for_id(map_id: String) -> PackedStringArray:
	var result := PackedStringArray()
	for gametype: String in gametypes_for_id(map_id):
		if gametype_is_implemented(gametype) and mode_available_for_map(map_id, gametype):
			result.append(gametype)
	return result


## A box world needs no private asset, so it is always playable.
static func box_entry(box_id: String, box_name: String) -> Entry:
	var built := Entry.new()
	built.id = box_id
	built.kind = KIND_BOX
	built.display_name = box_name
	built.gametypes = PackedStringArray(DEATHMATCH_GAMETYPES)
	built.availability = AVAILABILITY_AVAILABLE
	built.playable = true
	return built


## Replaces an entry with the same id. False for an id `is_valid_id` refuses.
func add(item: Entry) -> bool:
	if item == null or not is_valid_id(item.id):
		return false
	if _by_id.has(item.id):
		var existing: Entry = _by_id[item.id]
		_entries[_entries.find(existing)] = item
		_by_id[item.id] = item
		return true
	_entries.append(item)
	_by_id[item.id] = item
	return true


## False when the target is not in the catalogue, so an alias never names nothing.
func add_alias(alias: String, target_id: String) -> bool:
	if alias.is_empty() or alias == target_id or not _by_id.has(target_id):
		return false
	_aliases[alias] = target_id
	return true


func has(map_id: String) -> bool:
	return _by_id.has(map_id) or _aliases.has(map_id)


## The entry, or null. An alias resolves to the world it names.
func entry(map_id: String) -> Entry:
	if _by_id.has(map_id):
		return _by_id[map_id] as Entry
	if _aliases.has(map_id):
		return _by_id.get(_aliases[map_id]) as Entry
	return null


func size() -> int:
	return _entries.size()


func ids() -> PackedStringArray:
	var result := PackedStringArray()
	for item: Entry in ordered():
		result.append(item.id)
	return result


func boxes() -> Array[Entry]:
	var result: Array[Entry] = []
	for item: Entry in _entries:
		if item.is_box():
			result.append(item)
	return result


func maps() -> Array[Entry]:
	var result: Array[Entry] = []
	for item: Entry in _entries:
		if item.is_map():
			result.append(item)
	return result


## Boxes in contributed order, then maps by id as `UI_SortMapInfos` sorts them
## (`ui_gameinfo.c:162`), which puts `br_lago` beside `dm_lago`.
func ordered() -> Array[Entry]:
	var sorted_maps: Array[Entry] = maps()
	sorted_maps.sort_custom(func(a: Entry, b: Entry) -> bool: return a.id < b.id)
	var result: Array[Entry] = boxes()
	result.append_array(sorted_maps)
	return result


## For a list people see: without a playable map the boxes stay, so a match can still start.
func offered(with_boxes: bool) -> Array[Entry]:
	var real_maps: Array[Entry] = maps()
	if with_boxes or not real_maps.any(func(item: Entry) -> bool: return item.playable):
		return ordered()
	return ordered().filter(func(item: Entry) -> bool: return item.is_map())


func playable_ids() -> PackedStringArray:
	var result := PackedStringArray()
	for item: Entry in ordered():
		if item.playable:
			result.append(item.id)
	return result


func default_id() -> String:
	if has("dm_canyon") and entry("dm_canyon").playable:
		return "dm_canyon"
	var playable: PackedStringArray = playable_ids()
	if not playable.is_empty():
		return playable[0]
	var everything: PackedStringArray = ids()
	return everything[0] if not everything.is_empty() else ""
