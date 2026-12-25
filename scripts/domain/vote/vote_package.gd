extends RefCounted
## What one vote may change. The map and the mode are judged together, because either alone can
## be impossible while the pair is fine; every other change is tried in turn on a copy of the
## match, so three bots are not promised where two fit.

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const ModeMaps = preload("res://scripts/domain/match/mode_maps.gd")
const SeatPlan = preload("res://scripts/domain/admin/seat_plan.gd")

const MAX_CHANGES := 8
## The wire's `MAX_CONFIG_TEXT`, which this layer may not import.
const MAX_LINE := 96
const OPTION_MODE := "gametype"
const OPTION_BOTS := "bots"
const VOTABLE_OPS: Array[String] = ["set_map", "set_option", "restart_match", "add_bot", "remove_bot"]
const VOTABLE_OPTIONS: Array[String] = [
	OPTION_MODE, "frag_limit", "score_limit", "duel_limit", "time_limit",
	"friendly_fire", "team_balance", OPTION_BOTS,
]


static func votable(command: Dictionary) -> bool:
	var op: Variant = command.get("op")
	if typeof(op) != TYPE_STRING or not VOTABLE_OPS.has(op):
		return false
	if op != "set_option":
		return true
	var id: Variant = command.get("id")
	return typeof(id) == TYPE_STRING and VOTABLE_OPTIONS.has(id)


static func check(changes: Array, state: Dictionary, bots: Dictionary = {}) -> Dictionary:
	if changes.is_empty():
		return _refused("empty_package")
	if changes.size() > MAX_CHANGES:
		return _refused("too_many_changes")
	var trial: Dictionary = _trial_of(state)
	var asked: Dictionary = {}
	var live: Array[Dictionary] = []
	var removed: Dictionary = {}
	for held: Variant in changes:
		if not held is Dictionary:
			return _refused("bad_field")
		var change: Dictionary = (held as Dictionary).duplicate(true)
		if not votable(change):
			return _refused("not_votable")
		var reason: String = ""
		if _rebuilds(change):
			reason = _rebuild_refusal(change, state)
			asked[change["op"]] = change.get("map", change.get("value"))
		else:
			reason = _seat_refusal(change, state, removed, bots)
			if reason.is_empty():
				var outcome: Dictionary = SeatPlan.apply(trial, change, "")
				trial = outcome["state"]
				reason = str(outcome["result"]["reason"])
			if reason.is_empty():
				reason = _make_whole(change)
			live.append(change)
		if not reason.is_empty():
			return _refused(reason)
	var pair: Dictionary = _next_match(asked, state)
	if not str(pair["reason"]).is_empty():
		return _refused(pair["reason"])
	var kept: Array[Dictionary] = pair["changes"]
	kept.append_array(_settled(live, state, not kept.is_empty()))
	if kept.is_empty():
		return _refused("empty_package")
	# A map can bring a mode the caller did not name.
	if kept.size() > MAX_CHANGES:
		return _refused("too_many_changes")
	var clash: String = _clash(kept)
	if not clash.is_empty():
		return _refused(clash)
	var lines: Array[String] = []
	for change: Dictionary in kept:
		lines.append(_line(change, state).left(MAX_LINE))
	return {"reason": "", "changes": kept, "lines": lines, "bots": removed}


## Whether every bot added finds one of the `sleeping` or one the package sent to sleep before it.
static func bots_fit(changes: Array, sleeping: int) -> bool:
	var left: int = sleeping
	for change: Dictionary in changes:
		if change["op"] == "remove_bot":
			left += 1
		elif change["op"] == "add_bot":
			left -= 1
			if left < 0:
				return false
	return true


## Whether a match in `mode` has the votable option `id` at all.
static func mode_uses(mode: String, id: String) -> bool:
	var gametype: int = Gametype.gametype_for_catalogue_id(mode)
	match id:
		"duel_limit":
			return gametype == Gametype.GT_DUEL
		"score_limit":
			return gametype == Gametype.GT_RTP or gametype == Gametype.GT_BR
		"frag_limit":
			return gametype == Gametype.GT_FFA or gametype == Gametype.GT_TEAM
		"friendly_fire", "team_balance":
			return Gametype.is_team_gametype(gametype)
	return true


static func reconfigure_change(changes: Array) -> Dictionary:
	var map_id: String = ""
	var options: Dictionary = {}
	for change: Dictionary in changes:
		if str(change["op"]) == "set_map":
			map_id = str(change["map"])
		elif _rebuilds(change):
			options[OPTION_MODE] = change["value"]
	return {} if map_id.is_empty() and options.is_empty() else {"map": map_id, "options": options}


static func live_changes(changes: Array) -> Array[Dictionary]:
	var live: Array[Dictionary] = []
	for change: Dictionary in changes:
		if not _rebuilds(change):
			live.append(change)
	return live


static func _refused(reason: String) -> Dictionary:
	return {"reason": reason, "changes": [] as Array[Dictionary], "lines": [] as Array[String], "bots": {}}


## `SeatPlan` copies all it is given for every change, and these long lists matter to none tried here.
static func _trial_of(state: Dictionary) -> Dictionary:
	var trial: Dictionary = state.duplicate()
	trial["pending"] = []
	trial.erase("maps")
	trial.erase("models")
	return trial


## Changes that are fine one by one and not together.
static func _clash(kept: Array[Dictionary]) -> String:
	var mode: String = str((reconfigure_change(kept).get("options", {}) as Dictionary).get(OPTION_MODE, ""))
	var has_bots_option: bool = false
	var has_bot_seat: bool = false
	for change: Dictionary in kept:
		if change["op"] == "set_option":
			has_bots_option = has_bots_option or change["id"] == OPTION_BOTS
			if not mode.is_empty() and not mode_uses(mode, change["id"]):
				return "option_unused"
		elif change["op"] == "add_bot" or change["op"] == "remove_bot":
			has_bot_seat = true
	# The match seats and unseats bots of its own accord when the option changes.
	return "bots_clash" if has_bots_option and has_bot_seat else ""


## A map or a mode needs a new match; anything else changes the running one.
static func _rebuilds(change: Dictionary) -> bool:
	return change["op"] == "set_map" or (change["op"] == "set_option" and change["id"] == OPTION_MODE)


## Everything but whether the map and the mode go together, which `_next_match` answers.
static func _rebuild_refusal(change: Dictionary, state: Dictionary) -> String:
	var reason: String = AdminCommand.refusal(change, state)
	if change["op"] == "set_option":
		# The row lists only the modes of the map now planned, not of the map voted for.
		var mode: Variant = change.get("value")
		var is_mode: bool = typeof(mode) == TYPE_STRING and ModeChoice.GAMETYPES.has(mode)
		return "" if reason == "bad_value" and is_mode else reason
	if not reason.is_empty() and reason != "map_unplayable":
		return reason
	var row: Dictionary = AdminCommand.map_for(state, change["map"])
	if reason == "map_unplayable" and not str(row.get("reason", "")).begins_with(ModeMaps.MODE_BLOCK_PREFIX):
		return reason
	var missing: Variant = row.get("missing_for")
	if missing is Array and not (missing as Array).is_empty() and change["map"] != state.get("map_id"):
		return "map_missing"
	return ""


## `asked` holds the last map under `set_map` and the last mode under `set_option`.
static func _next_match(asked: Dictionary, state: Dictionary) -> Dictionary:
	var live_map: String = str(state.get("map_id", ""))
	var live_mode: String = str(state.get("gametype", ""))
	var map_id: String = asked.get("set_map", live_map)
	var mode: String = asked.get("set_option", live_mode)
	var changes: Array[Dictionary] = []
	var reason: String = ""
	if map_id != live_map:
		changes.append({"op": "set_map", "map": map_id})
		if not asked.has("set_option"):
			mode = ModeChoice.effective_gametype(map_id, live_mode)
			if not ModeChoice.error(map_id, mode).is_empty():
				reason = "map_unplayable"
	if mode != live_mode:
		changes.append({"op": "set_option", "id": OPTION_MODE, "value": mode})
	if reason.is_empty() and not changes.is_empty() and not ModeChoice.offers(map_id, mode):
		reason = "bad_value"
	return {"reason": reason, "changes": changes}


## A removal names a bot the voters can see now, never one the same package seats. Records the
## name it finds in `removed`.
static func _seat_refusal(change: Dictionary, state: Dictionary, removed: Dictionary, bots: Dictionary) -> String:
	if change["op"] != "remove_bot":
		return ""
	var slot: Variant = change.get("slot")
	if typeof(slot) != TYPE_INT:
		return "bad_field"
	var seated: String = str(AdminCommand.seat_for(state, slot).get("name", ""))
	if bots.has(slot) and str(bots[slot]) != seated:
		return "seat_changed"
	if removed.has(slot):
		return "not_a_bot"
	removed[slot] = seated
	return AdminCommand.refusal(change, state)


## The wire can turn a whole number into a float; every votable range is whole.
static func _make_whole(change: Dictionary) -> String:
	var value: Variant = change.get("value")
	if typeof(value) != TYPE_FLOAT:
		return ""
	if not is_finite(value) or floorf(value) != value:
		return "bad_value"
	change["value"] = int(value)
	return ""


## The last word on each option, in the place it was first named, without what changes nothing.
static func _settled(live: Array[Dictionary], state: Dictionary, is_rebuilt: bool) -> Array[Dictionary]:
	var by_key: Dictionary = {}
	for change: Dictionary in live:
		var key: Variant = by_key.size()
		if change["op"] == "set_option":
			key = change["id"]
		elif change["op"] == "restart_match":
			key = "restart_match"
		by_key[key] = change
	var kept: Array[Dictionary] = []
	for change: Dictionary in by_key.values():
		if change["op"] == "restart_match" and is_rebuilt:
			continue
		if change["op"] == "set_option" and AdminCommand.option_for(state, change["id"]).get("value") == change["value"]:
			continue
		kept.append(change)
	return kept


static func _line(change: Dictionary, state: Dictionary) -> String:
	match change["op"]:
		"set_map":
			return "Map: %s" % str(AdminCommand.map_for(state, change["map"]).get("label", change["map"]))
		"add_bot":
			if not bool(state.get("has_teams", false)):
				return "Add a bot"
			return "Add a bot (%s)" % SeatPlan.team_name(state, change["side"])
		"remove_bot":
			return "Remove bot %s" % str(AdminCommand.seat_for(state, change["slot"]).get("name", ""))
		"restart_match":
			return "Restart the match"
	if change["id"] == OPTION_MODE:
		return "Mode: %s" % ModeChoice.label_for(change["value"])
	var option: Dictionary = AdminCommand.option_for(state, change["id"])
	return "%s: %s" % [str(option.get("label", change["id"])), SeatPlan.value_text(option, change["value"])]
