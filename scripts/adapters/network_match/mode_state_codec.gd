# SPDX-License-Identifier: GPL-2.0-or-later
## Send reliable Duel and round state only on change. Encode missing entries too,
## because clients replace each per-slot table in full.
extends RefCounted

const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_DUEL_STATE: int = WireCommon.MSG_DUEL_STATE
const MSG_ROUND_STATE: int = WireCommon.MSG_ROUND_STATE
const MAX_ACTORS: int = WireCommon.MAX_ACTORS

static func encode_duel_state(fields: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_DUEL_STATE, fields)


const NO_DUEL_ORDER: int = 255
## `match_replica.gd`'s highest `DUEL_PRINT_*` kind, the round's tie; restated, and checked
## by `net_protocol_test`.
const MAX_DUEL_PRINT_KIND: int = 4
## A print that names nobody ("Duel was tied!").
const NO_DUEL_PRINT_WINNER: int = 255


## `slots` is one `{placed, part, order, wins, medal, print}` per roster slot: `order` is -1
## when not in the part's list, `print` the session's `duel_print_of` ({} for none). Values are
## clamped to the wire's bytes here, so the far decoder never refuses what a server meant.
static func duel_state_fields(wave_start_ms: int, epoch: int, slots: Array[Dictionary]) -> Dictionary:
	var count: int = slots.size()
	var parts := PackedByteArray()
	var orders := PackedByteArray()
	var stars := PackedByteArray()
	var medals := PackedByteArray()
	var print_kinds := PackedByteArray()
	var print_winners := PackedByteArray()
	var print_ms := PackedInt32Array()
	parts.resize(count)
	orders.resize(count)
	stars.resize(count)
	medals.resize(count)
	print_kinds.resize(count)
	print_winners.resize(count)
	print_ms.resize(count)
	for index: int in count:
		var slot: Dictionary = slots[index]
		var part: int = int(slot["part"])
		var placed: bool = bool(slot["placed"])
		parts[index] = clampi(part, 0, 255) if placed else 0
		orders[index] = NO_DUEL_ORDER
		if placed:
			var order: int = int(slot["order"])
			if order >= 0:
				orders[index] = clampi(order, 0, 254)
		stars[index] = clampi(int(slot["wins"]), 0, 255)
		# `SF_DU_WON` (`g_main.c:3170-3173`): the winner's press is their way out (`g_active.c:1836-1845`).
		medals[index] = 1 if slot["medal"] else 0
		# `g_main.c:3349-3352`, `:3378-3380`, `:3419-3428`; nothing is 0, 255 and -1.
		var printed: Dictionary = slot["print"]
		var winner: int = int(printed.get("winner", -1))
		print_kinds[index] = clampi(int(printed.get("kind", 0)), 0, MAX_DUEL_PRINT_KIND)
		print_winners[index] = clampi(winner, 0, 254) if winner >= 0 else NO_DUEL_PRINT_WINNER
		print_ms[index] = int(printed.get("ms", -1)) if not printed.is_empty() else -1
	return {
		# Scheduled, not actual: `duel_intro` computes every phase boundary from it.
		"wave_start_ms": wave_start_ms,
		"parts": parts, "orders": orders, "stars": stars, "medals": medals,
		"print_kinds": print_kinds, "print_winners": print_winners, "print_ms": print_ms,
		# `g_session`, which purges every body stamped with another value (`g_client.c:674-679`).
		"epoch": epoch,
	}


## Refuses tables of unequal length: a short one would draw another player's stars.
static func decode_duel_state(bytes: PackedByteArray) -> Dictionary:
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty():
		return {}
	var required := {
		"wave_start_ms": TYPE_INT, "parts": TYPE_PACKED_BYTE_ARRAY,
		"orders": TYPE_PACKED_BYTE_ARRAY, "stars": TYPE_PACKED_BYTE_ARRAY,
		"medals": TYPE_PACKED_BYTE_ARRAY, "epoch": TYPE_INT,
		"print_kinds": TYPE_PACKED_BYTE_ARRAY, "print_winners": TYPE_PACKED_BYTE_ARRAY,
		"print_ms": TYPE_PACKED_INT32_ARRAY,
	}
	for key: String in required:
		if not data.has(key) or typeof(data[key]) != required[key]:
			return {}
	var parts: PackedByteArray = data.parts
	if parts.size() > MAX_ACTORS:
		return {}
	for table: String in ["orders", "stars", "medals", "print_kinds", "print_winners"]:
		if (data[table] as PackedByteArray).size() != parts.size():
			return {}
	if (data.print_ms as PackedInt32Array).size() != parts.size():
		return {}
	if int(data.epoch) < 0:
		return {}
	# A kind this build has words for, and a winner that is a slot or nobody.
	var kinds: PackedByteArray = data.print_kinds
	var winners: PackedByteArray = data.print_winners
	var times: PackedInt32Array = data.print_ms
	for index: int in parts.size():
		if int(kinds[index]) > MAX_DUEL_PRINT_KIND:
			return {}
		if int(kinds[index]) == 0:
			if int(winners[index]) != NO_DUEL_PRINT_WINNER or int(times[index]) != -1:
				return {}
		elif int(times[index]) < 0:
			return {}
		if int(winners[index]) != NO_DUEL_PRINT_WINNER and int(winners[index]) >= parts.size():
			return {}
	return data


## `team_state.gd`'s `TEAM_BLUE_SPECTATOR`. The wire takes no domain dependency; this and the
## other restated constants below are checked by `net_protocol_test`.
const MAX_TEAM_SIDE: int = 5

## The only values `robber_side` may hold besides 0.
const TEAM_SIDE_RED: int = 1
const TEAM_SIDE_BLUE: int = 2

## 255 rather than -1 so the field stays a byte.
const NO_BAG_SLOT: int = 255

## `match_replica.gd`'s `VERDICT_*`.
const VERDICT_EVENT_NONE: int = 0
const VERDICT_EVENT_DECIDED: int = 1
const VERDICT_EVENT_ROBBED: int = 2

## `wave_respawns.gd`'s `RESPAWNS_*`, for the wave variant's optional `br_respawns`.
const BR_RESPAWNS_NONE: String = "none"
const BR_RESPAWNS_WAVES: String = "waves"


## Field meanings are in the design document. The wave variant's four keys are optional and
## absent from every standard message, so the standard wire format is unchanged.
static func encode_round_state(fields: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_ROUND_STATE, fields)


## From the session's non-empty `round_state_view()`, changed in place: sides clamped to the
## wire's bound, the -1 bag slot turned into `NO_BAG_SLOT`, missing announcements filled.
static func round_state_fields(view: Dictionary) -> Dictionary:
	var teams: PackedByteArray = view["teams"]
	for index: int in teams.size():
		teams[index] = clampi(int(teams[index]), 0, MAX_TEAM_SIDE)
	if int(view.get("bag_slot", -1)) < 0:
		view["bag_slot"] = NO_BAG_SLOT
	complete_round_announcements(view)
	return view


## Fills each announcement key the session leaves out with its "not carried" value, so the
## decoder stays strict. The session's own keys win.
static func complete_round_announcements(view: Dictionary) -> void:
	if not view.has("waiting"):
		view["waiting"] = false
	if not view.has("verdict_event"):
		view["verdict_event"] = VERDICT_EVENT_NONE
		view["verdict_side"] = 0
		view["verdict_timeout"] = false
		view["verdict_ms"] = -1


static func decode_round_state(bytes: PackedByteArray) -> Dictionary:
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty():
		return {}
	var required := {
		"teams": TYPE_PACKED_BYTE_ARRAY, "red_score": TYPE_INT, "blue_score": TYPE_INT,
		"round_index": TYPE_INT, "round_start_ms": TYPE_INT, "round_end_ms": TYPE_INT,
		"robber_side": TYPE_INT, "bag_slot": TYPE_INT,
		"waiting": TYPE_BOOL,
		"verdict_event": TYPE_INT, "verdict_side": TYPE_INT,
		"verdict_timeout": TYPE_BOOL, "verdict_ms": TYPE_INT,
	}
	for key: String in required:
		if not data.has(key) or typeof(data[key]) != required[key]:
			return {}
	var teams: PackedByteArray = data.teams
	if teams.is_empty() or teams.size() > MAX_ACTORS:
		return {}
	for side: int in teams:
		if side > MAX_TEAM_SIDE:
			return {}
	if int(data.round_index) < 0:
		return {}
	if int(data.round_start_ms) < 0:
		return {}
	# 0 is "no round clock" and is the only end that may precede its start.
	if int(data.round_end_ms) != 0 and int(data.round_end_ms) < int(data.round_start_ms):
		return {}
	# Refused, not clamped: side 3 would colour the spectators as the robbers.
	var robber_side: int = int(data.robber_side)
	if robber_side != 0 and robber_side != TEAM_SIDE_RED and robber_side != TEAM_SIDE_BLUE:
		return {}
	var bag_slot: int = int(data.bag_slot)
	if bag_slot != NO_BAG_SLOT and (bag_slot < 0 or bag_slot >= teams.size()):
		return {}
	var verdict_event: int = int(data.verdict_event)
	if verdict_event < VERDICT_EVENT_NONE or verdict_event > VERDICT_EVENT_ROBBED:
		return {}
	var verdict_side: int = int(data.verdict_side)
	if verdict_side != 0 and verdict_side != TEAM_SIDE_RED and verdict_side != TEAM_SIDE_BLUE:
		return {}
	# A robbery is always by somebody; a decided round with side 0 is the tie.
	if verdict_event == VERDICT_EVENT_ROBBED and verdict_side == 0:
		return {}
	if verdict_event == VERDICT_EVENT_NONE:
		if int(data.verdict_ms) != -1 or verdict_side != 0 or bool(data.verdict_timeout):
			return {}
	elif int(data.verdict_ms) < 0:
		return {}
	# The wave variant's keys: absent is the standard rules, present is checked strictly.
	# -1 is "unlimited" or "none".
	var optional := {
		"br_respawns": TYPE_STRING, "tickets_red": TYPE_INT, "tickets_blue": TYPE_INT, "next_wave_ms": TYPE_INT,
	}
	for key: String in optional:
		if data.has(key) and typeof(data[key]) != optional[key]:
			return {}
	if data.has("br_respawns") and data.br_respawns != BR_RESPAWNS_NONE and data.br_respawns != BR_RESPAWNS_WAVES:
		return {}
	for key: String in ["tickets_red", "tickets_blue", "next_wave_ms"]:
		if data.has(key) and int(data[key]) < -1:
			return {}
	return data
