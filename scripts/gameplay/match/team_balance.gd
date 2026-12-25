# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Applies a tighter gap than g_teamForceBalance (g_cmds.c:721-762) and selects a bot
## to rebalance the sides. The match moves players and the lifecycle defers changes.
extends RefCounted

const ParticipantLifecycle = preload("res://scripts/gameplay/match/participant_lifecycle.gd")
const MatchModeRuntime = preload("res://scripts/gameplay/match/match_mode_runtime.gd")
const Match = preload("res://scripts/domain/match/match_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")

## The largest gap, in seated players, a team switch may leave. 1.1's `g_teamForceBalance` allows a
## spread of two (`g_cmds.c:739-740`), which would make this 2; the port refuses a gap of two as
## well. `replace_a_bot` levels by the same constant, so refusal and rule agree on "level".
const MAX_GAP: int = 1
## `bot_when` in the answer of `replace_a_bot`.
const BOT_WHEN_NOW := "now"
const BOT_WHEN_NEXT_ROUND := "next_round"
const BOT_WHEN_NEXT_RESPAWN := "next_respawn"
const BOT_WHEN_CANCELLED := "cancelled"

## Whether `MAX_GAP` binds at all. Off is the admin panel's "Team balance: Free": nobody is
## refused for the sides' sizes and no bot moves for them. No 1.1 counterpart.
var enforced: bool = true

var _lifecycle: ParticipantLifecycle
var _mode: MatchModeRuntime
var match_state: Match
var _ids: Array[String]
var vacant: Dictionary
var driven: Dictionary
var _is_human_call: Callable
var _bots_fixed_call: Callable
var _steps_off_call: Callable
var _steps_on_call: Callable

## Null when the mode has no teams.
var _team_state: TeamState:
	get:
		return _mode.team_state
## Null in every mode that has no rounds.
var _round_rules: RefCounted:
	get:
		return _mode.round_rules


func _init(lifecycle: ParticipantLifecycle, mode: MatchModeRuntime, state: Match, ids: Array[String], vacant_table: Dictionary,
		driven_table: Dictionary, is_human_call: Callable, bots_fixed_call: Callable, steps_off_call: Callable, steps_on_call: Callable) -> void:
	_lifecycle = lifecycle
	_mode = mode
	match_state = state
	_ids = ids
	vacant = vacant_table
	driven = driven_table
	_is_human_call = is_human_call
	_bots_fixed_call = bots_fixed_call
	_steps_off_call = steps_off_call
	_steps_on_call = steps_on_call


## The match replaces its state when a roster is configured and hands it over again here.
func bind_match_state(state: Match) -> void:
	match_state = state


func bind_ids(ids: Array[String]) -> void:
	_ids = ids


## Never refused for the admin (`forced`).
func refuses_move(id: String, to_side: int, plan: Dictionary, forced: bool) -> bool:
	return not forced and enforced and gap_after_move(id, to_side, plan) > MAX_GAP \
			and not can_level(id, to_side)


func refuses_join(side: int, kind: String) -> bool:
	return enforced and gap_after_join(side, kind) > MAX_GAP


## Only under `fixed`, only for a player, and only when the side they join has a bot to send. The
## refusal and `replace_a_bot` agree on it.
func can_level(id: String, to_side: int) -> bool:
	return bool(_is_human_call.call(id)) and bool(_bots_fixed_call.call()) and not pick_swap_bot(to_side).is_empty()


## What the pending moves add to `side`'s count in `TeamState`.
func pending_delta(side: int) -> int:
	var delta: int = 0
	var pending: Dictionary = _lifecycle.pending_sides()
	for id: String in pending:
		var here: int = ParticipantLifecycle.side_of_team(_team_state.team_of(_ids.find(id)))
		if int(pending[id]) == side and here != side:
			delta += 1
		elif here == side and int(pending[id]) != side:
			delta -= 1
	return delta


## The side a pending move goes to wins over the team byte.
func _effectively_on_side(id: String, index: int, side: int) -> bool:
	if _lifecycle.has_pending_side(id):
		return _lifecycle.pending_side_of(id) == side
	return TeamState.is_on_side(_team_state.team_of(index), side)


## `PickTeam`'s sum (`g_client.c:1035-1036`): everybody seated on the side, playing or waiting
## in its spectators, less empty human slots and real spectators, who are on no side in the
## source but keep a byte here in Team Deathmatch. `left_out` is `TeamCount(ignoreClientNum)`.
func seated_side_count(side: int, left_out: String = "") -> int:
	var total: int = 0
	for index: int in _ids.size():
		var id: String = _ids[index]
		if id == left_out or vacant.has(id) or not _effectively_on_side(id, index, side):
			continue
		if _lifecycle.is_watching(id, index):
			continue
		total += 1
	return total


## By how many seated players the side `mover` joins would lead the other once the mover is on it;
## negative when the mover joins the smaller. The same count `replace_a_bot` reads after the move, so
## the refusal and the rule cannot disagree. Under `fill` and `make_room` the gap is counted
## after the seat trade `plan` describes: a bot sleeps in the seat the mover takes, and a filler wakes
## on the one the mover leaves.
func gap_after_move(mover: String, to_side: int, plan: Dictionary = {}) -> int:
	var to_count: int = seated_side_count(to_side, mover) + 1
	var other_side: int = TeamState.opposing_side(to_side)
	var other_count: int = seated_side_count(other_side, mover)
	if not bool(_bots_fixed_call.call()) and not plan.is_empty():
		var steps_off: int = int(_steps_off_call.call(plan, to_side))
		to_count -= steps_off
		var index: int = _ids.find(mover)
		if index >= 0 and ParticipantLifecycle.side_of_team(_team_state.team_of(index)) == other_side:
			other_count += int(_steps_on_call.call(plan, steps_off))
	return to_count - other_count


## The seat's own stand-in (a bot displaced, a filler under `fill`) is one fewer.
func gap_after_join(side: int, kind: String) -> int:
	var to_count: int = seated_side_count(side) + 1
	to_count -= int(_steps_off_call.call({"kind": kind}, side))
	return to_count - seated_side_count(TeamState.opposing_side(side))


## First a bot whose pending move is into `side` (undoing it costs nothing, and no bot is picked
## twice in one direction); then, in Team Deathmatch, one who is down, since it respawns
## soonest; then the lowest score, the highest roster index breaking a tie.
func pick_swap_bot(side: int) -> String:
	var best: String = ""
	var best_pending: bool = false
	var best_down: bool = false
	var best_score: int = 0
	for index: int in _ids.size():
		var id: String = _ids[index]
		# A driven bot would move at the next boundary under the player's hands; a dormant bot is
		# an empty seat, on no side.
		if bool(_is_human_call.call(id)) or driven.has(id) or vacant.has(id) or not _effectively_on_side(id, index, side):
			continue
		var pending: bool = _lifecycle.has_pending_side(id)
		var down: bool = _round_rules == null and not bool(match_state.alive.get(id, false))
		var score: int = int(match_state.scores.get(id, 0))
		var better: bool
		if best.is_empty():
			better = true
		elif pending != best_pending:
			better = pending
		elif down != best_down:
			better = down
		else:
			better = score <= best_score
		if better:
			best = id
			best_pending = pending
			best_down = down
			best_score = score
	return best


## Run after a human has moved. `{"bot", "when"}`, or `{}` when no bot was chosen.
func replace_a_bot(mover: String, to_side: int) -> Dictionary:
	# Under `fill` and `make_room` the seat rule keeps the heads level and no bot is sent across.
	if not enforced or not bool(_is_human_call.call(mover)) or not bool(_bots_fixed_call.call()):
		return {}
	var other: int = TeamState.opposing_side(to_side)
	if seated_side_count(to_side) - seated_side_count(other) <= MAX_GAP:
		return {}
	var bot: String = pick_swap_bot(to_side)
	if bot.is_empty():
		return {}
	return {"bot": bot, "when": _send_bot_across(bot, to_side, other)}


## Never by killing the bot. A bot whose own pending move was into `from_side` stays; in freeze time
## a bot on its feet goes at once; otherwise the move waits for the next round or respawn.
func _send_bot_across(bot: String, from_side: int, to_side: int) -> String:
	if _lifecycle.cancel_pending_side(bot):
		return BOT_WHEN_CANCELLED
	var index: int = _ids.find(bot)
	if _lifecycle.switches_at_once(bot, index):
		_lifecycle.switch_at_once(bot, index, to_side)
		_lifecycle.emit_team_switch(bot, from_side, to_side)
		return BOT_WHEN_NOW
	_lifecycle.file_pending_side(bot, to_side)
	return BOT_WHEN_NEXT_ROUND if _round_rules != null else BOT_WHEN_NEXT_RESPAWN
