# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## One player's unsent package. Its map and its mode always go together: choosing one the other
## cannot be played with brings a partner for it. `view` judges the whole.

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const ModeMaps = preload("res://scripts/domain/match/mode_maps.gd")
const VotePackage = preload("res://scripts/domain/vote/vote_package.gd")

## `{"change", "text", "brought"}` each; a brought one came with the other half of its pair.
var _entries: Array[Dictionary] = []
## The slot of each bot to remove, with the name it had when it was chosen.
var _bots: Dictionary = {}


## "" when the draft took it, also when it only undid an earlier change; else the draft is as it was.
func add(change: Dictionary, state: Dictionary) -> String:
	if not VotePackage.votable(change):
		return "not_votable"
	var next: Array[Dictionary] = _entries.duplicate()
	var reason: String = ""
	if change["op"] == "set_map" or _is_mode(change):
		var partner: Dictionary = _mode_beside(change, state) if change["op"] == "set_map" else _map_beside(change, state)
		if not str(partner["reason"]).is_empty():
			return partner["reason"]
		_put(next, change, state)
		var beside: Dictionary = partner["change"]
		if beside != change_for(beside["op"], beside.get("id", "")):
			_put(next, beside, state, true)
	else:
		_put(next, change, state)
		if not _changes_nothing(change, state):
			reason = str(VotePackage.check(VotePackage.live_changes(_changes_in(next)), state)["reason"])
	if next.size() > VotePackage.MAX_CHANGES:
		return "too_many_changes"
	if not reason.is_empty():
		return reason
	for entry: Dictionary in next:
		if str(entry["text"]).is_empty():
			entry["text"] = _text_of(entry["change"], state)
	_entries = next
	if change["op"] == "remove_bot":
		_bots[change["slot"]] = str(AdminCommand.seat_for(state, change["slot"]).get("name", ""))
	return ""


## A map or a mode the rest of the draft could not be played with, or would mean another mode
## without, goes with the one removed.
func remove_at(index: int, state: Dictionary) -> void:
	if index < 0 or index >= _entries.size():
		return
	var gone: Dictionary = _entries[index]["change"]
	_bots.erase(gone.get("slot"))
	_entries.remove_at(index)
	if gone["op"] != "set_map" and not _is_mode(gone):
		return
	var mode: String = str(change_for("set_option", VotePackage.OPTION_MODE).get("value", state["gametype"]))
	if not ModeChoice.offers(next_map(state), mode):
		_entries.assign(_entries.filter(func(entry: Dictionary) -> bool:
			return entry["change"]["op"] != "set_map" and not _is_mode(entry["change"])))


func clear() -> void:
	_entries.clear()
	_bots.clear()


func has_changes() -> bool:
	return not _entries.is_empty()


## `VotePackage.check`'s answer for the match as it is now.
func view(state: Dictionary) -> Dictionary:
	return VotePackage.check(_changes_in(_entries), state, _bots)


## One line per change, in `remove_at`'s order. They stay readable when the package is refused.
func texts() -> Array[String]:
	var lines: Array[String] = []
	for entry: Dictionary in _entries:
		lines.append(entry["text"])
	return lines


## The change drafted for a map (`set_map`) or an option (`set_option` and its id); {} for none.
func change_for(op: String, id: String = "") -> Dictionary:
	for entry: Dictionary in _entries:
		var change: Dictionary = entry["change"]
		if change["op"] == op and str(change.get("id", "")) == id:
			return change
	return {}


## The slot of each bot drafted to leave, with its index for `remove_at`.
func removals() -> Dictionary:
	var found: Dictionary = {}
	for index: int in _entries.size():
		var change: Dictionary = _entries[index]["change"]
		if change["op"] == "remove_bot":
			found[change["slot"]] = index
	return found


## The map of the match if the vote passed.
func next_map(state: Dictionary) -> String:
	return str(change_for("set_map").get("map", state["map_id"]))


## The mode of the match if the vote passed.
func next_mode(state: Dictionary) -> String:
	var drafted: Dictionary = change_for("set_option", VotePackage.OPTION_MODE)
	if not drafted.is_empty():
		return drafted["value"]
	var live_mode: String = str(state["gametype"])
	return live_mode if change_for("set_map").is_empty() else ModeChoice.effective_gametype(next_map(state), live_mode)


## Takes the place of an earlier change to the same thing; what changes nothing only removes it.
static func _put(entries: Array[Dictionary], change: Dictionary, state: Dictionary, brought: bool = false) -> void:
	if change["op"] != "add_bot":
		for index: int in entries.size():
			var held: Dictionary = entries[index]["change"]
			if held["op"] == change["op"] and held.get("id") == change.get("id") and held.get("slot") == change.get("slot"):
				entries.remove_at(index)
				break
	if not _changes_nothing(change, state):
		entries.append({"change": change.duplicate(true), "text": "", "brought": brought})


static func _changes_nothing(change: Dictionary, state: Dictionary) -> bool:
	if change["op"] == "set_map":
		return change.get("map") == state["map_id"]
	if _is_mode(change):
		return change.get("value") == state["gametype"]
	if change["op"] == "set_option":
		var option: Dictionary = AdminCommand.option_for(state, change["id"])
		return not option.is_empty() and option.get("value") == change.get("value")
	return false


## `{"reason", "change"}`: the mode to draft with a map. The one the player chose, else the one
## being played, else the first the map plays.
func _mode_beside(change: Dictionary, state: Dictionary) -> Dictionary:
	if typeof(change.get("map")) != TYPE_STRING:
		return _refused("bad_field")
	var map_id: String = change["map"]
	var live_mode: String = str(state["gametype"])
	var wanted: Array[String] = [live_mode]
	wanted.append_array(ModeChoice.GAMETYPES)
	for entry: Dictionary in _entries:
		if _is_mode(entry["change"]) and not entry["brought"]:
			wanted.push_front(entry["change"]["value"])
	var fitting: Array[String] = wanted.filter(func(mode: String) -> bool: return ModeChoice.offers(map_id, mode))
	var mode: String = live_mode if fitting.is_empty() else fitting[0]
	var beside: Dictionary = {"op": "set_option", "id": VotePackage.OPTION_MODE, "value": mode}
	if map_id == state["map_id"]:
		return {"reason": "", "change": beside}
	var package: Array[Dictionary] = [change]
	if mode != live_mode:
		package.append(beside)
	return {"reason": VotePackage.check(package, state)["reason"], "change": beside}


## `{"reason", "change"}`: the map to draft with a mode. The drafted one, else the one being
## played, else the first that plays it.
func _map_beside(change: Dictionary, state: Dictionary) -> Dictionary:
	var mode: Variant = change.get("value")
	if typeof(mode) != TYPE_STRING or AdminCommand.option_for(state, VotePackage.OPTION_MODE).is_empty():
		return _refused("bad_value")
	var is_live_mode: bool = mode == state["gametype"]
	if not is_live_mode and not ModeChoice.GAMETYPES.has(mode):
		return _refused("bad_value")
	var map_id: String = next_map(state)
	if not ModeChoice.offers(map_id, mode):
		map_id = str(state["map_id"])
		if not is_live_mode and not ModeChoice.offers(map_id, mode):
			map_id = ModeMaps.map_for(state["maps"], mode)
			if map_id.is_empty():
				return _refused("bad_value")
	return {"reason": "", "change": {"op": "set_map", "map": map_id}}


static func _refused(reason: String) -> Dictionary:
	return {"reason": reason, "change": {}}


static func _changes_in(entries: Array[Dictionary]) -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	for entry: Dictionary in entries:
		changes.append(entry["change"])
	return changes


static func _text_of(change: Dictionary, state: Dictionary) -> String:
	var lines: Array[String] = VotePackage.check([change], state)["lines"]
	if not lines.is_empty():
		return lines[0]
	# Refused on its own: a map or a mode that needs the other one.
	if change["op"] == "set_map":
		return "Map: %s" % str(AdminCommand.map_for(state, change["map"]).get("label", change["map"]))
	return "Mode: %s" % ModeChoice.label_for(change["value"])


static func _is_mode(change: Dictionary) -> bool:
	return change["op"] == "set_option" and change["id"] == VotePackage.OPTION_MODE
