# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Validates the version and limits of the admin seat plan carried into the next match.
## The match applies this port-specific plan.
extends RefCounted

const SeatPolicy = preload("res://scripts/gameplay/match/seat_policy.gd")
const Roster = preload("res://scripts/domain/match/participant_roster.gd")
const Difficulty = preload("res://scripts/domain/ai/bot_difficulty.gd")
const RoundRules = preload("res://scripts/domain/modes/round_rules.gd")
const CharacterRoster = preload("res://scripts/domain/characters/character_roster.gd")

## The import refuses a wrong version and any malformed shape alike with `bad_plan`. The caps
## keep a hostile plan small.
const SEAT_PLAN_VERSION: int = 1
const PLAN_BAD := "bad_plan"
const PLAN_MAX_ENTRIES: int = 64
const PLAN_MAX_ID_LENGTH: int = 32
const PLAN_TIME_LIMIT_MAX: int = 1800
const PLAN_LIMIT_KEYS: Array[String] = ["frag_limit", "score_limit", "duel_limit", "time_limit"]


## The plan as the match's `_seat_plan` keeps it, or null for any plan it refuses.
static func parse_seat_plan(plan: Dictionary) -> Variant:
	if _plan_whole(plan.get("version")) != SEAT_PLAN_VERSION:
		return null
	var raw_seats: Variant = plan.get("seats")
	if typeof(raw_seats) != TYPE_ARRAY or (raw_seats as Array).size() > PLAN_MAX_ENTRIES:
		return null
	var clean: Dictionary = {"seats": {}, "limits": {}, "filler_off": {}, "debts": []}
	var seats: Dictionary = clean["seats"]
	var seat_list: Array = raw_seats
	for raw: Variant in seat_list:
		var seat: Variant = _parse_plan_seat(raw)
		if seat == null or seats.has((seat as Dictionary)["id"]):
			return null
		seats[(seat as Dictionary)["id"]] = seat
	for key: String in ["seats_bounded", "friendly_fire", "has_sides"]:
		if plan.has(key):
			if typeof(plan[key]) != TYPE_BOOL:
				return null
			clean[key] = plan[key]
	if plan.has("gametype") and typeof(plan["gametype"]) != TYPE_STRING:
		return null
	if plan.has("bots"):
		if typeof(plan["bots"]) != TYPE_STRING or not SeatPolicy.BOTS_OPTIONS.has(plan["bots"]):
			return null
		clean["bots"] = plan["bots"]
	if plan.has("team_balance"):
		if typeof(plan["team_balance"]) != TYPE_STRING or not ["enforced", "free"].has(plan["team_balance"]):
			return null
		clean["team_balance"] = plan["team_balance"]
	if plan.has("limits"):
		if typeof(plan["limits"]) != TYPE_DICTIONARY:
			return null
		var limits: Dictionary = plan["limits"]
		for key: Variant in limits:
			var number: Variant = _plan_whole(limits[key])
			if typeof(key) != TYPE_STRING or not PLAN_LIMIT_KEYS.has(key) or number == null:
				return null
			if int(number) < 0 or int(number) > (PLAN_TIME_LIMIT_MAX if key == "time_limit" else RoundRules.MAX_SCORE_LIMIT):
				return null
			(clean["limits"] as Dictionary)[key] = int(number)
	if plan.has("filler_off"):
		if typeof(plan["filler_off"]) != TYPE_DICTIONARY:
			return null
		var off: Dictionary = plan["filler_off"]
		for key: Variant in off:
			var count: Variant = _plan_whole(off[key])
			if typeof(key) != TYPE_STRING or not ["red", "blue", "free"].has(key) or count == null or int(count) < 0 or int(count) > Roster.MAX_PARTICIPANTS:
				return null
			(clean["filler_off"] as Dictionary)[key] = int(count)
	if plan.has("debts"):
		if typeof(plan["debts"]) != TYPE_ARRAY or (plan["debts"] as Array).size() > PLAN_MAX_ENTRIES:
			return null
		var debt_list: Array = plan["debts"]
		for raw_debt: Variant in debt_list:
			if typeof(raw_debt) != TYPE_DICTIONARY:
				return null
			var debt: Dictionary = raw_debt
			for field: String in ["man", "bot", "side"]:
				if typeof(debt.get(field)) != TYPE_STRING:
					return null
			if not ["red", "blue"].has(debt["side"]):
				return null
			(clean["debts"] as Array).append({"man": str(debt["man"]), "bot": str(debt["bot"]), "side": str(debt["side"])})
	return clean


static func _parse_plan_seat(raw: Variant) -> Variant:
	if typeof(raw) != TYPE_DICTIONARY:
		return null
	var seat: Dictionary = raw
	var id: Variant = seat.get("id")
	var kind: Variant = seat.get("kind")
	var state: Variant = seat.get("state")
	if typeof(id) != TYPE_STRING or str(id).is_empty() or str(id).length() > PLAN_MAX_ID_LENGTH:
		return null
	if typeof(kind) != TYPE_STRING or not ["human", "bot"].has(kind) or str(id).begins_with("bot_") != (kind == "bot"):
		return null
	var states: Array = ["awake", "asleep"] if kind == "bot" else ["taken", "open", "closed"]
	if typeof(state) != TYPE_STRING or not states.has(state):
		return null
	var clean: Dictionary = {"id": str(id), "kind": str(kind), "state": str(state)}
	if seat.has("side"):
		var allowed: Array = ["red", "blue", "free"] if kind == "bot" else ["red", "blue", "free", "spectator"]
		if typeof(seat["side"]) != TYPE_STRING or not allowed.has(seat["side"]):
			return null
		clean["side"] = str(seat["side"])
	if seat.has("model"):
		if typeof(seat["model"]) != TYPE_STRING or not CharacterRoster.CHARACTER_IDS.has(seat["model"]):
			return null
		clean["model"] = str(seat["model"])
	if seat.has("skill"):
		if kind != "bot" or typeof(seat["skill"]) != TYPE_STRING or not Difficulty.IDS.has(seat["skill"]):
			return null
		clean["skill"] = str(seat["skill"])
	if seat.has("filler"):
		if kind != "bot" or typeof(seat["filler"]) != TYPE_BOOL:
			return null
		clean["filler"] = bool(seat["filler"])
	return clean


## Null for anything not whole: a plan that went through JSON holds its ints as floats.
static func _plan_whole(value: Variant) -> Variant:
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT and is_finite(float(value)) and float(value) == floorf(float(value)) and absf(float(value)) < 1.0e9:
		return int(value)
	return null
