extends RefCounted
## The seat plan the server-admin panel draws, as pure functions over the admin state:
## a seat is one roster slot with a kind (person, bot or closed), a side, a body and a skill.
## Balance is never enforced: an accepted move succeeds however lopsided it leaves the sides.

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")

const DEFAULT_RED_NAME := "Lawmen"
const DEFAULT_BLUE_NAME := "Outlaws"
const DEFAULT_SKILL := "normal"
## Used when the state carries no `bot_names` of its own.
const DEFAULT_BOT_NAMES: Array[String] = [
	"Curly", "Ringo", "Sundance", "Calamity", "Bart", "Dakota", "Sage", "Rooster",
	"Clementine", "Buck", "Wanda", "Tex", "Pearl", "Hollis", "Mavis", "Cass",
	"Jericho", "Willa", "Ace", "Bronco", "Delphine",
]
## Catalogue tokens of the gametypes in which an empty side stops the round.
const ROUND_GAMETYPES: Array[String] = ["round_deathmatch", "bank_robbery"]


static func team_name(state: Dictionary, side: String) -> String:
	var names: Dictionary = state.get("team_names", {})
	var fallback: String = DEFAULT_RED_NAME if side == "red" else DEFAULT_BLUE_NAME
	var named: String = str(names.get(side, ""))
	return fallback if named.is_empty() else named


## `{"red", "blue", "spectators"}` with teams, else `{"free", "spectators"}`. Rows are in slot
## order without closed seats, which are capacity, not seats. The free column's score is -1:
## a match without teams keeps no side score.
static func columns(state: Dictionary) -> Dictionary:
	var viewer: int = int(state.get("viewer_slot", -1))
	var by_side: Dictionary = {"red": [], "blue": [], "free": [], "spectator": []}
	var seats: Array = state.get("seats", [])
	for seat_value: Variant in seats:
		var seat: Dictionary = seat_value
		if str(seat.get("kind", "closed")) == "closed":
			continue
		var side: String = str(seat.get("side", "free"))
		if not by_side.has(side):
			continue
		var row: Dictionary = seat.duplicate(true)
		row["is_viewer"] = int(seat.get("slot", -1)) == viewer
		(by_side[side] as Array).append(row)
	var result: Dictionary = {}
	if bool(state.get("has_teams", false)):
		var scores: Dictionary = state.get("scores", {})
		for side: String in ["red", "blue"]:
			result[side] = _column(team_name(state, side), int(scores.get(side, 0)), by_side[side])
	else:
		result["free"] = _column("Players", -1, by_side["free"])
	result["spectators"] = by_side["spectator"]
	return result


static func _column(label: String, score: int, rows: Array) -> Dictionary:
	var people: int = 0
	var bots: int = 0
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		if bool(row.get("occupied", false)):
			if str(row.get("kind", "")) == "bot":
				bots += 1
			else:
				people += 1
	var occupied: int = people + bots
	return {
		"name": label, "score": score, "count": rows.size(), "occupied": occupied,
		"people": people, "bots": bots, "open": rows.size() - occupied, "rows": rows,
	}


static func occupied_on(state: Dictionary, side: String) -> int:
	var total: int = 0
	for seat_value: Variant in (state.get("seats", []) as Array):
		var seat: Dictionary = seat_value
		if str(seat.get("side", "")) == side and bool(seat.get("occupied", false)):
			total += 1
	return total


## Roster slots of `kind` in any state: in play, open, or closed and able to become one.
static func slot_total(state: Dictionary, kind: String) -> int:
	var total: int = 0
	for seat_value: Variant in (state.get("seats", []) as Array):
		var seat: Dictionary = seat_value
		var held: String = str(seat.get("kind", ""))
		if held == kind or AdminCommand.closed_kind(seat) == kind:
			total += 1
	return total


## Lopsided teams are not a warning.
static func warnings(state: Dictionary) -> Array[String]:
	var notes: Array[String] = []
	var gametype: String = str(state.get("gametype", ""))
	if bool(state.get("has_teams", false)):
		if ROUND_GAMETYPES.has(gametype):
			for side: String in ["red", "blue"]:
				if occupied_on(state, side) == 0:
					notes.append("%s has nobody: the round waits for players." % team_name(state, side))
	elif gametype == "duel":
		if occupied_on(state, "free") < 2:
			notes.append("A duel needs two fighters: it waits for players.")
	return notes


## Never touches `state`; a refusal answers the copy unchanged. A map and a non-live option
## are staged in `pending` until `apply` "now" or `discard`; everything else lands at once.
static func apply(state: Dictionary, command: Dictionary, by: String) -> Dictionary:
	var next: Dictionary = state.duplicate(true)
	var reason: String = AdminCommand.refusal(command, state)
	if not reason.is_empty():
		return {"state": next, "result": {"accepted": false, "reason": reason}}
	match str(command["op"]):
		"move":
			var mover: Dictionary = AdminCommand.seat_for(next, int(command["slot"]))
			mover["side"] = str(command["side"])
		"add_bot":
			_wake(next, str(command["side"]), true)
		"open_seat":
			_wake(next, str(command["side"]), false)
		"remove_bot", "close_seat":
			_close(AdminCommand.seat_for(next, int(command["slot"])))
		"set_model":
			var dressed: Dictionary = AdminCommand.seat_for(next, int(command["slot"]))
			dressed["model"] = str(command["model"])
		"set_skill":
			var trained: Dictionary = AdminCommand.seat_for(next, int(command["slot"]))
			trained["skill"] = str(command["skill"])
		"set_option":
			_set_option(next, command, by)
		"set_map":
			_stage(next, "map", command, by)
		"restart_match":
			next["scores"] = {"red": 0, "blue": 0}
		"apply":
			if str(command["when"]) == "now":
				_land_pending(next)
			else:
				next["apply_when"] = "match_end"
		"cancel_apply":
			next["apply_countdown_ms"] = 0
			next["apply_when"] = ""
		"discard":
			next["pending"] = []
			next["apply_when"] = ""
	next["revision"] = int(next.get("revision", 0)) + 1
	return {"state": next, "result": {"accepted": true, "reason": ""}}


## A woken bot keeps its roster id; an open place carries none until somebody sits in it.
static func _wake(next: Dictionary, side: String, as_bot: bool) -> void:
	var slot: int = AdminCommand.first_closed_slot(next, "bot" if as_bot else "human")
	var seat: Dictionary = AdminCommand.seat_for(next, slot)
	var models: Array = next.get("models", [])
	var model: String = ""
	if not models.is_empty():
		model = str((models[slot % models.size()] as Dictionary).get("id", ""))
	seat["side"] = side
	seat["model"] = model
	if as_bot:
		seat["kind"] = "bot"
		seat["occupied"] = true
		seat["name"] = _fresh_bot_name(next, slot)
		seat["skill"] = _default_skill(next)
	else:
		seat["kind"] = "human"
		seat["occupied"] = false
		seat["id"] = ""
		seat["name"] = ""
		seat["skill"] = ""


## A closed seat keeps the roster id that says what it can become; an open place gets
## `player_NN` back, numbered from 1 in slot order.
static func _close(seat: Dictionary) -> void:
	var roster_id: String = str(seat.get("id", ""))
	if roster_id.is_empty():
		roster_id = "%s%02d" % [AdminCommand.HUMAN_PREFIX, int(seat.get("slot", 0)) + 1]
	seat["kind"] = "closed"
	seat["occupied"] = false
	seat["id"] = roster_id
	seat["name"] = ""
	seat["side"] = "free"
	seat["model"] = ""
	seat["skill"] = ""


static func _fresh_bot_name(state: Dictionary, slot: int) -> String:
	var pool: Array = state.get("bot_names", DEFAULT_BOT_NAMES)
	var used: Dictionary = {}
	for seat_value: Variant in (state.get("seats", []) as Array):
		used[str((seat_value as Dictionary).get("name", ""))] = true
	for candidate: Variant in pool:
		if not used.has(str(candidate)):
			return str(candidate)
	return "Bot %d" % slot


static func _default_skill(state: Dictionary) -> String:
	var skills: Array = state.get("skills", [])
	for skill: Variant in skills:
		if str((skill as Dictionary).get("id", "")) == DEFAULT_SKILL:
			return DEFAULT_SKILL
	return "" if skills.is_empty() else str((skills[0] as Dictionary).get("id", ""))


static func _set_option(next: Dictionary, command: Dictionary, by: String) -> void:
	var option: Dictionary = AdminCommand.option_for(next, str(command["id"]))
	if bool(option.get("live", false)):
		option["value"] = command["value"]
		return
	_stage(next, "option:" + str(command["id"]), command, by)


## Replaces an earlier entry for the same thing in place; a change back to the live value
## drops it.
static func _stage(next: Dictionary, key: String, command: Dictionary, by: String) -> void:
	var pending: Array = next.get("pending", [])
	var kept: Array = []
	var slot_index: int = -1
	var highest: int = 0
	for entry_value: Variant in pending:
		var entry: Dictionary = entry_value
		highest = maxi(highest, int(entry.get("id", 0)))
		if _pending_key(entry.get("command", {})) == key:
			slot_index = kept.size()
			continue
		kept.append(entry)
	if not _is_noop(next, key, command):
		var staged: Dictionary = {
			"id": highest + 1, "command": command.duplicate(true),
			"text": _pending_text(next, command), "by": by,
		}
		if slot_index >= 0:
			kept.insert(slot_index, staged)
		else:
			kept.append(staged)
	next["pending"] = kept


static func _pending_key(command: Variant) -> String:
	var held: Dictionary = command
	if str(held.get("op", "")) == "set_map":
		return "map"
	return "option:" + str(held.get("id", ""))


static func _is_noop(next: Dictionary, key: String, command: Dictionary) -> bool:
	if key == "map":
		return str(next.get("map_id", "")) == str(command["map"])
	var option: Dictionary = AdminCommand.option_for(next, str(command["id"]))
	return option.get("value") == command["value"]


## "Map: Dust Bowl", "Time limit: 15".
static func _pending_text(next: Dictionary, command: Dictionary) -> String:
	if str(command["op"]) == "set_map":
		var map_row: Dictionary = AdminCommand.map_for(next, str(command["map"]))
		return "Map: %s" % str(map_row.get("label", command["map"]))
	var option: Dictionary = AdminCommand.option_for(next, str(command["id"]))
	return "%s: %s" % [str(option.get("label", command["id"])), value_text(option, command["value"])]


static func value_text(option: Dictionary, value: Variant) -> String:
	match str(option.get("kind", "")):
		"choice":
			for choice: Variant in (option.get("choices", []) as Array):
				if str((choice as Dictionary).get("id", "")) == str(value):
					return str((choice as Dictionary).get("label", value))
		"toggle":
			return "On" if bool(value) else "Off"
		"range":
			if typeof(value) == TYPE_FLOAT and not is_equal_approx(float(value), roundf(float(value))):
				return "%.1f" % float(value)
			return "%d" % int(value)
	return str(value)


static func _land_pending(next: Dictionary) -> void:
	for entry_value: Variant in (next.get("pending", []) as Array):
		var command: Dictionary = (entry_value as Dictionary).get("command", {})
		if str(command.get("op", "")) == "set_map":
			next["map_id"] = command["map"]
		elif str(command.get("op", "")) == "set_option":
			var option: Dictionary = AdminCommand.option_for(next, str(command["id"]))
			if not option.is_empty():
				option["value"] = command["value"]
	next["pending"] = []
	next["apply_countdown_ms"] = 0
	next["apply_when"] = ""
