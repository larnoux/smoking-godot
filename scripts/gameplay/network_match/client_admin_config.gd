# SPDX-License-Identifier: GPL-2.0-or-later
## The last `MSG_SERVER_CONFIG` a client heard, as the wire carries it, and the admin
## state it is read back as. The caller owns the catalogue and the match fields.
extends RefCounted

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MatchAdmin = preload("res://scripts/gameplay/admin/match_admin.gd")

var config: Dictionary = {}
## The server's word that this client is the host. It lasts the connection, so `forget` keeps it.
var granted: bool = false


## An equal revision replaces the held one: a seat filling or emptying keeps the number.
func adopt(next: Dictionary) -> bool:
	if next.is_empty():
		return false
	if not config.is_empty() and int(next["revision"]) < int(config["revision"]):
		return false
	config = next
	return true


func forget() -> void:
	config = {}


## `MatchAdmin.state`'s shape: the config plus what the wire leaves out, with map
## labels from `catalogue`. `{}` until the first config. A copy.
func state(viewer_slot: int, catalogue: MapCatalogue) -> Dictionary:
	if config.is_empty():
		return {}
	var held: Dictionary = config.duplicate(true)
	held["viewer_slot"] = viewer_slot
	held["bot_names"] = []
	for row: Dictionary in (held["maps"] as Array):
		var entry: MapCatalogue.Entry = catalogue.entry(str(row["id"]))
		row["label"] = str(row["id"]) if entry == null else entry.label()
		row["levelshot_path"] = "" if entry == null else entry.levelshot_path
	return held


func rematch_held() -> bool:
	for row: Dictionary in (config.get("options", []) as Array):
		if str(row["id"]) == MatchAdmin.OPTION_AUTO_REMATCH:
			return not bool(row["value"])
	return false


## Calls `frag_limit(int)` or `time_limit_ms(int)` for each limit row, in row order.
## A limit the mode does not offer is absent and leaves the field as it was.
static func adopt_limits(from: Dictionary, frag_limit: Callable, time_limit_ms: Callable) -> void:
	for row: Dictionary in (from["options"] as Array):
		var id: String = str(row["id"])
		if MatchAdmin.LIMIT_OPTION_IDS.has(id):
			frag_limit.call(int(row["value"]))
		elif id == MatchAdmin.OPTION_TIME_LIMIT:
			time_limit_ms.call(int(row["value"]) * 1000)
