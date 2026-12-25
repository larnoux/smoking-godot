# SPDX-License-Identifier: GPL-2.0-or-later
## What the admin panel says from the admin state's plain values: the summary line, the column
## heads, the add buttons' tooltips, the staged-change bar and the value a slider sends.
extends RefCounted

const SeatPlan = preload("res://scripts/domain/admin/seat_plan.gd")
const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")

const OPTION_MODE := "gametype"


static func summary(state: Dictionary, has_teams: bool) -> String:
	var gametype: String = str(state.get("gametype", ""))
	var map_id: String = str(state.get("map_id", ""))
	var map_row: Dictionary = AdminCommand.map_for(state, map_id)
	var watching: int = SeatPlan.occupied_on(state, "spectator")
	var line: String = "%s on %s" % [ModeChoice.label_for(gametype), str(map_row.get("label", map_id))]
	if has_teams:
		line += "  |  %s %d, %s %d" % [
			SeatPlan.team_name(state, "red"), SeatPlan.occupied_on(state, "red"),
			SeatPlan.team_name(state, "blue"), SeatPlan.occupied_on(state, "blue")]
	else:
		line += "  |  %d playing" % SeatPlan.occupied_on(state, "free")
	if watching > 0:
		line += ", %d watching" % watching
	return line


## "3 players, 2 bots, 1 open"; bots and open places only when there are some.
static func counts_text(data: Dictionary) -> String:
	var people: int = int(data["people"])
	var bots: int = int(data["bots"])
	var counts: String = "%d %s" % [people, "player" if people == 1 else "players"]
	if bots > 0:
		counts += ", %d %s" % [bots, "bot" if bots == 1 else "bots"]
	if int(data["open"]) > 0:
		counts += ", %d open" % int(data["open"])
	return counts


static func slots_text(total: int, noun: String) -> String:
	return "%d %s slot%s" % [total, noun, "" if total == 1 else "s"]


static func score_text(score: int) -> String:
	return "Score %d" % score if score >= 0 else ""


static func add_room(state: Dictionary) -> Dictionary:
	return {
		"bot": AdminCommand.first_closed_slot(state, "bot") >= 0,
		"seat": AdminCommand.first_closed_slot(state, "human") >= 0,
		"no_bot": "No bot slot left: this server has %s" % slots_text(SeatPlan.slot_total(state, "bot"), "bot"),
		"no_seat": "No player slot left: this server has %s" % slots_text(SeatPlan.slot_total(state, "human"), "player"),
	}


static func add_bot_tooltip(team_label: String, room: Dictionary) -> String:
	return "Add a bot to %s" % team_label if bool(room["bot"]) else str(room["no_bot"])


static func add_seat_tooltip(team_label: String, room: Dictionary) -> String:
	return "Open a seat for a person on %s" % team_label if bool(room["seat"]) else str(room["no_seat"])


static func spectators_title(count: int) -> String:
	return "Spectators" if count == 0 else "Spectators (%d)" % count


static func next_mark(option: Dictionary) -> String:
	return "next match" if not bool(option.get("live", false)) else ""


## A whole-numbered step sends an int.
static func slider_value(option: Dictionary, value: float) -> Variant:
	if is_equal_approx(float(option.get("step", 1)), roundf(float(option.get("step", 1)))):
		return int(roundf(value))
	return value


static func staged_map(state: Dictionary) -> String:
	return str(_staged(state, "set_map").get("map", ""))


## The mode the staged changes lead to: a map that plays only one mode brings its own.
static func next_mode(state: Dictionary) -> String:
	var mode: String = str(_staged(state, "set_option", OPTION_MODE).get("value", state.get("gametype", "")))
	var map_id: String = staged_map(state)
	return mode if map_id.is_empty() else ModeChoice.effective_gametype(map_id, mode)


static func mode_ids(state: Dictionary) -> Array[String]:
	var ids: Array[String] = []
	for choice: Dictionary in AdminCommand.option_for(state, OPTION_MODE).get("choices", []):
		ids.append(str(choice["id"]))
	return ids


static func match_options(state: Dictionary) -> Array[Dictionary]:
	var options: Array[Dictionary] = []
	for option: Dictionary in state.get("options", []):
		if str(option.get("id", "")) != OPTION_MODE:
			options.append(option)
	return options


static func _staged(state: Dictionary, op: String, id: String = "") -> Dictionary:
	var found: Dictionary = {}
	for entry: Dictionary in state.get("pending", []):
		var command: Dictionary = entry.get("command", {})
		if str(command.get("op", "")) == op and str(command.get("id", "")) == id:
			found = command
	return found


## The staged-change bar: whether it shows, its text, and which of its buttons show.
static func pending_bar(state: Dictionary) -> Dictionary:
	var pending: Array = state.get("pending", [])
	var countdown_ms: int = int(state.get("apply_countdown_ms", 0))
	var counting: bool = countdown_ms > 0
	var waits_for_end: bool = str(state.get("apply_when", "")) == "match_end"
	var parts: PackedStringArray = PackedStringArray()
	for entry_value: Variant in pending:
		var entry: Dictionary = entry_value
		parts.append("%s (%s)" % [str(entry.get("text", "")), str(entry.get("by", ""))])
	var heading: String = "%d %s waiting" % [pending.size(), "change" if pending.size() == 1 else "changes"]
	var text: String = heading + ":  " + "   |   ".join(parts)
	if counting:
		text = "Applying in %d s.  %s" % [int(ceil(float(countdown_ms) / 1000.0)), "   |   ".join(parts)]
	elif waits_for_end:
		text += "\nThey apply when this match ends."
	return {
		"visible": not pending.is_empty() or counting, "text": text,
		"apply_now": not counting, "after_match": not counting and not waits_for_end,
		"discard": not counting, "cancel": counting or waits_for_end,
	}


## Changes whenever a list of {"id", "label"} rows does.
static func signature(rows: Variant) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for row: Variant in (rows as Array):
		parts.append("%s=%s" % [str((row as Dictionary).get("id", "")), str((row as Dictionary).get("label", ""))])
	return "|".join(parts)
