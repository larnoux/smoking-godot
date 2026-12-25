# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Reserves a slot and side while a player loads, a port addition.
## Use the match entry points so pending bot decisions finish before seat changes.
extends RefCounted

const MatchModeRuntime = preload("res://scripts/gameplay/match/match_mode_runtime.gd")
const SeatPolicy = preload("res://scripts/gameplay/match/seat_policy.gd")
const TeamBalance = preload("res://scripts/gameplay/match/team_balance.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")

## `request_team_switch`'s answers, as strings a wire and a HUD can carry. `SWITCH_SAME_SIDE` is the
## source's silent return (`g_cmds.c:1122-1124`, `:1130-1132`); `SWITCH_UNBALANCED` is
## `g_teamForceBalance`'s "has too many players" (`:745-747`, `:755-757`).
const SWITCH_OK := "ok"
const SWITCH_NOT_SEATED := "not_seated"
const SWITCH_NO_TEAMS := SeatPolicy.SEAT_NO_TEAMS
const SWITCH_BAD_TEAM := "bad_team"
const SWITCH_SAME_SIDE := "same_side"
const SWITCH_TOO_SOON := "too_soon"
const SWITCH_PAUSED := "paused"
const SWITCH_UNBALANCED := "unbalanced"
## A bounded side with no open seat and no bot the player may take.
const SWITCH_FULL := "full"

var _mode: MatchModeRuntime
var _seats: SeatPolicy
var _balance: TeamBalance
var _ids: Array[String]
var vacant: Dictionary
var _is_initialized: Callable
var _human_ids_now: Callable
var _providers_now: Callable
var _pick_side: Callable
var _occupy_slot: Callable
var _vacate_slot: Callable
var _request_spectate: Callable
var _sleep_bot: Callable

## Null when the mode has no teams.
var _team_state: TeamState:
	get:
		return _mode.team_state


func _init(mode: MatchModeRuntime, seats: SeatPolicy, balance: TeamBalance, ids: Array[String], vacant_table: Dictionary,
		is_initialized: Callable, human_ids_now: Callable, providers_now: Callable, pick_side: Callable,
		occupy_slot: Callable, vacate_slot: Callable, request_spectate: Callable, sleep_bot: Callable) -> void:
	_mode = mode
	_seats = seats
	_balance = balance
	_ids = ids
	vacant = vacant_table
	_is_initialized = is_initialized
	_human_ids_now = human_ids_now
	_providers_now = providers_now
	_pick_side = pick_side
	_occupy_slot = occupy_slot
	_vacate_slot = vacate_slot
	_request_spectate = request_spectate
	_sleep_bot = sleep_bot


## The match replaces the roster when one is configured and hands it over again here.
func bind_ids(ids: Array[String]) -> void:
	_ids = ids


static func switch_answer(reason: String, from_side: int, to_side: int, bot_moved: String = "", bot_when: String = "") -> Dictionary:
	return {"accepted": reason == SWITCH_OK, "reason": reason, "from": from_side, "to": to_side,
			"bot_moved": bot_moved, "bot_when": bot_when}


## `TEAM_FREE` stands for "auto" because it is never a side. The source reads only the first letter
## (`g_cmds.c:1120`, `:1128`).
static func asked_side(token: String) -> int:
	match token.strip_edges().to_lower():
		"red", "r":
			return TeamState.TEAM_RED
		"blue", "b":
			return TeamState.TEAM_BLUE
		"auto":
			return TeamState.TEAM_FREE
	return TeamState.TEAM_NONE


## `{"id", "side"}` or `{"reason": "full" | "unbalanced" | "not_playing"}`, and changes nothing. `fixed` gives the first
## open slot on its dealt side, never refused for balance. Otherwise it prefers the side with fewer heads (a tie goes
## to the first open seat's side), on an open seat, a bot's (`make_room`, bounded) or the first open slot (unbounded).
func seat_for_join() -> Dictionary:
	if not bool(_is_initialized.call()):
		return {"reason": "not_playing"}
	var open: Array[String] = []
	var human_ids: Array[String] = _human_ids_now.call()
	for id: String in human_ids:
		if _seats.is_open_seat(id):
			open.append(id)
	if open.is_empty():
		return {"reason": SWITCH_FULL}
	if _team_state == null:
		return {"id": open[0], "side": "free"}
	if _seats.bots_option == SeatPolicy.BOTS_FIXED:
		return {"id": open[0], "side": _token_of_side(_seats.seat_side(open[0]), open[0])}
	var first_side: int = _seats.seat_side(open[0])
	var red: int = _balance.seated_side_count(TeamState.TEAM_RED)
	var blue: int = _balance.seated_side_count(TeamState.TEAM_BLUE)
	var order: Array[int] = [TeamState.TEAM_RED, TeamState.TEAM_BLUE]
	if blue < red or (blue == red and first_side == TeamState.TEAM_BLUE):
		order = [TeamState.TEAM_BLUE, TeamState.TEAM_RED]
	var unbalanced: bool = false
	for side: int in order:
		var slot: String = ""
		var kind: String = SeatPolicy.SEAT_FULL
		var on_side: Array[String] = _seats.open_seats_on(side)
		if not on_side.is_empty():
			slot = on_side[0]
			kind = SeatPolicy.SEAT_OPEN
		elif not _seats.seats_bounded:
			slot = open[0]
			kind = SeatPolicy.SEAT_PLAIN
		elif _seats.bots_option == SeatPolicy.BOTS_MAKE_ROOM and not _balance.pick_swap_bot(side).is_empty():
			slot = open[0]
			kind = SeatPolicy.SEAT_BOT
		if kind == SeatPolicy.SEAT_FULL:
			continue
		if _balance.refuses_join(side, kind):
			unbalanced = true
			continue
		return {"id": slot, "side": _token_of_side(side, slot)}
	return {"reason": SWITCH_UNBALANCED if unbalanced else SWITCH_FULL}


## Makes a connecting player's open slot a seat on `side_token`. It refuses with `unbalanced` only under
## `fill` and `make_room`. Nothing is occupied and no clock is stored.
func seat_join(id: String, side_token: String) -> Dictionary:
	var none: int = TeamState.TEAM_NONE
	if not bool(_is_initialized.call()) or not _seats.is_open_seat(id):
		return switch_answer(SeatPolicy.SEAT_NOT_OPEN, none, none)
	if _team_state == null:
		return switch_answer(SWITCH_OK, none, none)
	var index: int = _ids.find(id)
	var asked: int = asked_side(side_token)
	if asked == TeamState.TEAM_NONE:
		return switch_answer(SWITCH_BAD_TEAM, none, none)
	var to_side: int = int(_pick_side.call(index)) if asked == TeamState.TEAM_FREE else asked
	var from_side: int = _seats.seat_side(id)
	if from_side == to_side:
		return switch_answer(SWITCH_OK, from_side, to_side)
	var other: Array[String] = _seats.open_seats_on(to_side)
	other.erase(id)
	var kind: String = SeatPolicy.SEAT_PLAIN
	if _seats.seat_accounting():
		if not other.is_empty():
			kind = SeatPolicy.SEAT_OPEN
		elif _seats.seats_bounded:
			kind = SeatPolicy.SEAT_BOT if _seats.bots_option == SeatPolicy.BOTS_MAKE_ROOM and not _balance.pick_swap_bot(to_side).is_empty() else SeatPolicy.SEAT_FULL
	if kind == SeatPolicy.SEAT_FULL:
		return switch_answer(SWITCH_FULL, from_side, to_side)
	if _seats.bots_option != SeatPolicy.BOTS_FIXED and _balance.refuses_join(to_side, kind):
		return switch_answer(SWITCH_UNBALANCED, from_side, to_side)
	_seats.give_seat_a_side(id, to_side)
	if kind == SeatPolicy.SEAT_OPEN:
		_seats.give_seat_a_side(other[0], from_side)
	elif kind == SeatPolicy.SEAT_BOT:
		_seats.pay_debts()
		var bot: String = _balance.pick_swap_bot(to_side)
		if bool(_sleep_bot.call(bot)):
			_seats.record_join_debt(id, bot, to_side)
	return switch_answer(SWITCH_OK, from_side, to_side)


## For a slot on no side, the side `team auto` would give it.
func _token_of_side(side: int, slot: String) -> String:
	var named: int = side
	if not TeamState.is_side(named):
		named = int(_pick_side.call(_ids.find(slot)))
	return "red" if named == TeamState.TEAM_RED else "blue"


## Seats a player in a held seat, back in the stands if the plan had them there. False for a seat
## nobody holds, and when `occupy_slot` refuses.
func reseat_held(id: String) -> bool:
	var held: Variant = _seats.reserved_seats.get(id)
	if held == null or not bool(_occupy_slot.call(id)):
		return false
	if typeof(held) == TYPE_STRING:
		_request_spectate.call(id)
	return true


## Holds the seat `seat_for_join` names while a connected player loads, so nothing offers, closes or pays
## it back meanwhile. Returns `{"slot": id}` or `{"reason": word}`. Follow it with `activate_seat` or `release_seat`.
func reserve_join_seat() -> Dictionary:
	var seat: Dictionary = seat_for_join()
	if seat.has("reason"):
		return {"reason": str(seat["reason"])}
	var slot: String = str(seat["id"])
	var placed: Dictionary = seat_join(slot, str(seat["side"]))
	if not bool(placed.get("accepted", false)):
		return {"reason": str(placed.get("reason", "full"))}
	_seats.reserved_seats[slot] = true
	return {"slot": slot}


## Called once the joiner's world is built.
func activate_seat(slot: String, provider: RefCounted) -> void:
	var providers: Dictionary = _providers_now.call()
	providers[slot] = provider
	if _seats.reserved_seats.has(slot):
		reseat_held(slot)
	else:
		_occupy_slot.call(slot)


## The slot may be seated or still loading. A seat still held opens again, so a bot that slept for the joiner wakes.
func release_seat(slot: String) -> void:
	var providers: Dictionary = _providers_now.call()
	providers.erase(slot)
	_vacate_slot.call(slot)
	if _seats.reserved_seats.erase(slot):
		_seats.after_seat_change()


## Called after a rebuild for a connected player's seat that the plan did not hold.
func hold_seat(slot: String) -> void:
	if vacant.has(slot) and not _seats.reserved_seats.has(slot):
		_seats.reserved_seats[slot] = true
