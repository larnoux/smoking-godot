# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Plans admin seat trades and tracks filler debts, a port addition. Vacant seats are open
## unless dormant. Route events through the match's sleep_bot and wake_bot.
extends RefCounted

const ParticipantLifecycle = preload("res://scripts/gameplay/match/participant_lifecycle.gd")
const MatchModeRuntime = preload("res://scripts/gameplay/match/match_mode_runtime.gd")
const TeamBalance = preload("res://scripts/gameplay/match/team_balance.gd")
const SeatEffects = preload("res://scripts/gameplay/match/seat_effects.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")

## Set once the admin first opens or closes a seat. From then on each side holds only as many players
## as it has seats, and a player's switch needs a seat on the side they ask for.
var seats_bounded: bool = false
## The admin's "Bots" option: what an empty human seat means.
var bots_option: String = "fixed"
const BOTS_FIXED := "fixed"
const BOTS_FILL := "fill"
const BOTS_MAKE_ROOM := "make_room"
const BOTS_OPTIONS: Array[String] = [BOTS_FIXED, BOTS_FILL, BOTS_MAKE_ROOM]
## player id -> `{"bot": the bot who slept for them, "side": the side they took the seat on}`. Paid
## by `pay_debts` the moment they are no longer on that side.
var borrowed: Dictionary = {}
## bot id -> true for the bots `BOTS_FILL` stood on open seats; only these go back to sleep when
## a player takes the seat.
var filler: Dictionary = {}
## side (`TEAM_NONE` in a mode without sides) -> how many of its open seats the admin took the
## filler off; those stay empty. Cleared when the option changes.
var filler_off: Dictionary = {}
## human slot id -> a slot a host holds for a peer still loading. It stays `vacant` until
## `occupy_slot` erases it, and it is nobody's open seat. The value is `true`, or "watching" when
## an imported plan holds the seat for a player who was in the stands.
var reserved_seats: Dictionary = {}
## Keeps the wakes and sleeps `after_seat_change` makes from starting it again.
var syncing_seats: bool = false
## The kinds `plan_seat` answers. The design document describes each.
const SEAT_PLAIN := "plain"
const SEAT_OPEN := "open"
const SEAT_BOT := "bot"
const SEAT_CLOSED := "closed"
const SEAT_FULL := "full"
## The admin calls' own refusals beside `AdminCommand`'s. The match's `SWITCH_NO_TEAMS` is the
## same word as `SEAT_NO_TEAMS`.
const SEAT_NO_TEAMS := "no_teams"
const SEAT_NO_SEATS := "no_seats"
const SEAT_NO_BOT_SLOT := "no_bot_slot"
const SEAT_NO_HUMAN_SLOT := "no_human_slot"
const SEAT_NOT_OPEN := "not_open"

var _effects: SeatEffects
var _mode: MatchModeRuntime
var _balance: TeamBalance
var _ids: Array[String]
var vacant: Dictionary
var dormant: Dictionary
var driven: Dictionary

## Null when the mode has no teams.
var _team_state: TeamState:
	get:
		return _mode.team_state
## Null in every mode that has no rounds.
var _round_rules: RefCounted:
	get:
		return _mode.round_rules
var initialized: bool:
	get:
		return _effects.is_initialized()
var human_id: String:
	get:
		return _effects.human_id()
var human_ids: Array[String]:
	get:
		return _effects.human_ids_now()
var brains: Dictionary:
	get:
		return _effects.brains_now()


func _init(effects: SeatEffects, mode: MatchModeRuntime, balance: TeamBalance, ids: Array[String], vacant_table: Dictionary,
		dormant_table: Dictionary, driven_table: Dictionary) -> void:
	_effects = effects
	_mode = mode
	_balance = balance
	_ids = ids
	vacant = vacant_table
	dormant = dormant_table
	driven = driven_table


## The match replaces the roster when one is configured and hands it over again here.
func bind_ids(ids: Array[String]) -> void:
	_ids = ids


## Whether a player's move is also a seat trade.
func seat_accounting() -> bool:
	return seats_bounded or bots_option == BOTS_FILL


func is_open_seat(id: String) -> bool:
	return _effects.is_human(id) and vacant.has(id) and not dormant.has(id) and not reserved_seats.has(id)


## A player waiting in a side's spectators is on it. `TEAM_NONE` for a real spectator's slot and in
## every mode without sides.
func seat_side(id: String) -> int:
	var index: int = _ids.find(id)
	if _team_state == null or index < 0:
		return TeamState.TEAM_NONE
	return ParticipantLifecycle.side_of_team(_team_state.team_of(index))


## In roster order. `TEAM_NONE` in a mode with sides is the open seats that sit on no side.
func open_seats_on(side: int) -> Array[String]:
	var seats: Array[String] = []
	for id: String in human_ids:
		if is_open_seat(id) and seat_side(id) == side:
			seats.append(id)
	return seats


func _first_closed_human_seat() -> String:
	for id: String in human_ids:
		if dormant.has(id):
			return id
	return ""


## The bots held asleep for a player, which `add_bot`, a filler or a returning bot may not take.
func _owed_bots() -> Dictionary:
	var owed: Dictionary = {}
	for man: String in borrowed:
		owed[str((borrowed[man] as Dictionary)["bot"])] = true
	return owed


func free_dormant_bots() -> Array[String]:
	var owed: Dictionary = _owed_bots()
	var spare: Array[String] = []
	for id: String in _ids:
		if brains.has(id) and dormant.has(id) and not owed.has(id):
			spare.append(id)
	return spare


func fillers_on(side: int) -> Array[String]:
	var fillers: Array[String] = []
	for id: String in _ids:
		if filler.has(id) and not vacant.has(id) and seat_side(id) == side:
			fillers.append(id)
	return fillers


## Under `fill` only. A mode with sides stands no filler on a seat that sits on no side.
func _filler_target(side: int, open_count: int) -> int:
	if bots_option != BOTS_FILL or (_team_state != null and not TeamState.is_side(side)):
		return 0
	return maxi(0, open_count - mini(int(filler_off.get(side, 0)), open_count))


## The seat a player's move takes, before anything moves, as `{"kind": SEAT_*, ...}`. The cases
## are in the design document.
func plan_seat(id: String, to_side: int, forced: bool) -> Dictionary:
	if not _effects.is_human(id) or not seat_accounting():
		return {"kind": SEAT_PLAIN}
	var open: Array[String] = open_seats_on(to_side)
	if not open.is_empty():
		return {"kind": SEAT_OPEN, "other": open[0]}
	if not seats_bounded:
		return {"kind": SEAT_PLAIN}
	if forced or bots_option == BOTS_MAKE_ROOM:
		var bot: String = _balance.pick_swap_bot(to_side)
		if not bot.is_empty():
			return {"kind": SEAT_BOT, "bot": bot}
	if forced:
		var closed: String = _first_closed_human_seat()
		if not closed.is_empty():
			return {"kind": SEAT_CLOSED, "other": closed}
		return {"kind": SEAT_PLAIN}
	return {"kind": SEAT_FULL}


## 1 when a bot stops standing in the seat the plan takes, so the side the player joins gains one head
## and not two.
func stand_in_steps_off(plan: Dictionary, to_side: int) -> int:
	match str(plan["kind"]):
		SEAT_BOT:
			return 1
		SEAT_OPEN:
			if bots_option != BOTS_FILL:
				return 0
			var open_after: int = open_seats_on(to_side).size() - 1
			return 1 if fillers_on(to_side).size() > _filler_target(to_side, open_after) else 0
	return 0


## 1 when a filler wakes on the seat the player leaves, counting the bot slot a filler just freed.
func stand_in_steps_on(plan: Dictionary, steps_off: int) -> int:
	if bots_option != BOTS_FILL or not [SEAT_OPEN, SEAT_CLOSED].has(str(plan["kind"])):
		return 0
	return 1 if free_dormant_bots().size() + steps_off > 0 else 0


## Runs once the player has moved. The side they gave up goes to the slot that carried their new seat,
## or a bot sleeps in the seat they took and is owed to them. A debt they already held is paid first.
func apply_seat_plan(id: String, plan: Dictionary, to_side: int, from_side: int) -> void:
	var carried: int = from_side if TeamState.is_side(from_side) else TeamState.TEAM_NONE
	match str(plan["kind"]):
		SEAT_OPEN:
			give_seat_a_side(str(plan["other"]), carried)
		SEAT_CLOSED:
			var closed: String = str(plan["other"])
			dormant.erase(closed)
			give_seat_a_side(closed, carried)
		SEAT_BOT:
			pay_debts()
			var bot: String = str(plan["bot"])
			if _effects.sleep_bot(bot):
				borrowed[id] = {"bot": bot, "side": to_side}


## Writes the team the way a vacated slot holds it: the side in Team Deathmatch, the side's
## spectators in a round mode, and `TEAM_SPECTATOR` for a seat on no side.
func give_seat_a_side(id: String, side: int) -> void:
	var index: int = _ids.find(id)
	if _team_state == null or index < 0:
		return
	var team: int = TeamState.TEAM_SPECTATOR
	if TeamState.is_side(side):
		team = TeamState.spectator_of(side) if _round_rules != null else side
	_team_state.set_team(index, team)


## After any seat is taken or given up. Under `fixed` with no debt nothing happens, so a match
## that never touches a seat is unchanged.
func after_seat_change() -> void:
	if syncing_seats or not initialized:
		return
	if borrowed.is_empty() and filler.is_empty() and bots_option != BOTS_FILL:
		return
	syncing_seats = true
	pay_debts()
	_sync_fillers()
	syncing_seats = false


## The same bot wakes when its slot is still asleep and unowed, else any sleeping bot slot, else
## the debt lapses. A joiner's debt waits while a host holds the joiner's slot.
func pay_debts() -> void:
	for man: String in borrowed.keys():
		var debt: Dictionary = borrowed[man]
		var due: bool
		if vacant.has(man):
			due = not (bool(debt.get("joining", false)) and reserved_seats.has(man))
		else:
			due = seat_side(man) != int(debt["side"])
		if not due:
			continue
		borrowed.erase(man)
		var bot: String = str(debt["bot"])
		var spare: Array[String] = free_dormant_bots()
		var wake: String = bot if spare.has(bot) else ("" if spare.is_empty() else spare[0])
		if not wake.is_empty():
			_effects.wake_bot(wake, int(debt["side"]))


func _seat_groups() -> Array[int]:
	var groups: Array[int] = []
	if _team_state != null:
		groups.append(TeamState.TEAM_RED)
		groups.append(TeamState.TEAM_BLUE)
	else:
		groups.append(TeamState.TEAM_NONE)
	return groups


## A filler a dead player is driving is the last to go (`sleep_bot` ends the takeover if it must).
func _sync_fillers() -> void:
	var groups: Array[int] = _seat_groups()
	for side: int in groups:
		var target: int = _filler_target(side, open_seats_on(side).size())
		var present: Array[String] = fillers_on(side)
		while present.size() > target:
			var leaving: String = present[present.size() - 1]
			for candidate: String in present:
				if not driven.has(candidate):
					leaving = candidate
			present.erase(leaving)
			filler.erase(leaving)
			_effects.sleep_bot(leaving)
		while present.size() < target:
			var spare: Array[String] = free_dormant_bots()
			if spare.is_empty() or not _effects.wake_bot(spare[0], side):
				break
			filler[spare[0]] = true
			present.append(spare[0])
	for id: String in filler.keys():
		if vacant.has(id):
			filler.erase(id)


## Open seats that want a filler and have none because no sleeping bot slot is left.
func admin_fill_short() -> int:
	if bots_option != BOTS_FILL:
		return 0
	var groups: Array[int] = _seat_groups()
	var short: int = 0
	for side: int in groups:
		short += maxi(0, _filler_target(side, open_seats_on(side).size()) - fillers_on(side).size())
	return short


## `{"side": int}` or `{"reason": ...}`: "red" and "blue" in a mode with sides, "free" without.
func _admin_side_for(token: String) -> Dictionary:
	var has_teams: bool = _team_state != null
	match token:
		"red":
			return {"side": TeamState.TEAM_RED} if has_teams else {"reason": SEAT_NO_TEAMS}
		"blue":
			return {"side": TeamState.TEAM_BLUE} if has_teams else {"reason": SEAT_NO_TEAMS}
		"free":
			return {"reason": "bad_side"} if has_teams else {"side": TeamState.TEAM_NONE}
	return {"reason": "bad_side"}


func _admin_refused(reason: String) -> Dictionary:
	return {"accepted": false, "reason": reason}


## Wakes the first sleeping bot slot nobody is owed; in a round mode the bot waits as a team
## spectator for the next round. Works while paused.
func admin_add_bot(side: String) -> Dictionary:
	if not initialized:
		return _admin_refused("not_playing")
	var named: Dictionary = _admin_side_for(side)
	if named.has("reason"):
		return _admin_refused(str(named["reason"]))
	var spare: Array[String] = free_dormant_bots()
	if spare.is_empty():
		return _admin_refused(SEAT_NO_BOT_SLOT)
	if not _effects.wake_bot(spare[0], int(named["side"])):
		return _admin_refused("bad_side")
	after_seat_change()
	return {"accepted": true, "reason": ""}


## A removed filler's seat stays open and empty until the Bots option changes. Works while paused.
func admin_remove_bot(id: String) -> Dictionary:
	if not initialized:
		return _admin_refused("not_playing")
	if _ids.find(id) < 0:
		return _admin_refused("bad_slot")
	if _effects.is_human(id):
		return _admin_refused("not_a_bot")
	var side: int = seat_side(id)
	var was_filler: bool = filler.has(id)
	if not _effects.sleep_bot(id):
		return _admin_refused("bad_slot")
	filler.erase(id)
	if was_filler:
		filler_off[side] = int(filler_off.get(side, 0)) + 1
	after_seat_change()
	return {"accepted": true, "reason": ""}


## Opens the first closed player slot on `side`, and bounds the sides from now on.
func admin_open_seat(side: String) -> Dictionary:
	if not initialized:
		return _admin_refused("not_playing")
	if not human_id.is_empty():
		return _admin_refused(SEAT_NO_SEATS)
	var named: Dictionary = _admin_side_for(side)
	if named.has("reason"):
		return _admin_refused(str(named["reason"]))
	var closed: String = _first_closed_human_seat()
	if closed.is_empty():
		return _admin_refused(SEAT_NO_HUMAN_SLOT)
	dormant.erase(closed)
	give_seat_a_side(closed, int(named["side"]))
	seats_bounded = true
	after_seat_change()
	return {"accepted": true, "reason": ""}


## Takes a slot id (`player_03`) because an open seat has no player to name it by. A filler on it
## goes with it, and the sides are bounded from now on.
func admin_close_seat(id: String) -> Dictionary:
	if not initialized:
		return _admin_refused("not_playing")
	if not human_id.is_empty():
		return _admin_refused(SEAT_NO_SEATS)
	if _ids.find(id) < 0:
		return _admin_refused("bad_slot")
	if not is_open_seat(id):
		return _admin_refused(SEAT_NOT_OPEN)
	dormant[id] = true
	seats_bounded = true
	after_seat_change()
	return {"accepted": true, "reason": ""}


func admin_bots_option() -> String:
	return bots_option


## Leaving `fill` sends every filler to sleep; entering it stands one on each open seat while
## sleeping bot slots last. A player's make-room debt outlives a change of option.
func admin_set_bots_option(value: String) -> Dictionary:
	if not initialized:
		return _admin_refused("not_playing")
	if not human_id.is_empty():
		return _admin_refused(SEAT_NO_SEATS)
	if not BOTS_OPTIONS.has(value):
		return _admin_refused("bad_value")
	if value != bots_option:
		bots_option = value
		filler_off.clear()
		after_seat_change()
	return {"accepted": true, "reason": ""}


## A joiner's seat taken from a bot under `make_room`. The debt waits while a host holds the joiner's
## seat, until `joiner_is_seated`.
func record_join_debt(man: String, bot: String, side: int) -> void:
	borrowed[man] = {"bot": bot, "side": side, "joining": true}

## "free" is the seat plan's word for no side.
static func side_token(side: int) -> String:
	match side:
		TeamState.TEAM_RED:
			return "red"
		TeamState.TEAM_BLUE:
			return "blue"
	return "free"


static func side_of_token(token: String) -> int:
	match token:
		"red":
			return TeamState.TEAM_RED
		"blue":
			return TeamState.TEAM_BLUE
	return TeamState.TEAM_NONE


func plan_filler_off() -> Dictionary:
	var off: Dictionary = {}
	for side: Variant in filler_off:
		if int(filler_off[side]) > 0:
			off[side_token(int(side))] = int(filler_off[side])
	return off


## Only the debts of players on a side.
func plan_debts() -> Array:
	var debts: Array = []
	for man: String in borrowed:
		var debt: Dictionary = borrowed[man]
		if TeamState.is_side(int(debt["side"])):
			debts.append({"man": man, "bot": str(debt["bot"]), "side": side_token(int(debt["side"]))})
	return debts


func apply_plan_options(plan: Dictionary) -> void:
	if plan.has("bots"):
		bots_option = str(plan["bots"])
	if plan.has("seats_bounded"):
		seats_bounded = bool(plan["seats_bounded"])


## Runs once the sides are dealt. It holds the seats of the players who were there, the stands
## included, and puts back the fillers, filler-off counts and debts. The match then runs
## `after_seat_change`.
func apply_plan_seats(plan: Dictionary, seats: Dictionary) -> void:
	for id: String in human_ids:
		if seats.has(id) and str((seats[id] as Dictionary)["state"]) == "taken" and vacant.has(id) and not dormant.has(id):
			reserved_seats[id] = "watching" if str((seats[id] as Dictionary).get("side", "")) == "spectator" else true
	var sided: bool = _team_state != null
	if bots_option == BOTS_FILL:
		for id: String in _ids:
			if brains.has(id) and not vacant.has(id) and seats.has(id) and bool((seats[id] as Dictionary).get("filler", false)):
				filler[id] = true
	# What is keyed by side means something only in the same kind of mode.
	if sided == bool(plan.get("has_sides", sided)):
		if bots_option == BOTS_FILL:
			var off: Dictionary = plan["filler_off"]
			for token: String in off:
				var side: int = side_of_token(token)
				if (sided and TeamState.is_side(side)) or (not sided and token == "free"):
					filler_off[side] = int(off[token])
		var debts: Array = plan["debts"]
		for debt: Dictionary in debts:
			var man: String = str(debt["man"])
			var bot: String = str(debt["bot"])
			if sided and human_ids.has(man) and reserved_seats.has(man) and not borrowed.has(man) \
					and brains.has(bot) and dormant.has(bot) and not _owed_bots().has(bot):
				borrowed[man] = {"bot": bot, "side": side_of_token(str(debt["side"])), "joining": true}


## From now on the joiner's make-room debt is owed to a player who sits there.
func joiner_is_seated(id: String) -> void:
	if borrowed.has(id):
		(borrowed[id] as Dictionary).erase("joining")
