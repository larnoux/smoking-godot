# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Reads the phase, clock and mode tables. Bind in-place tables once and rebind immediately
## after replacing the roster, match state or mode objects. Share the three callbacks
## with round_state_view so both readers get the same answers.
extends RefCounted

const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const ModeViewFill = preload("res://scripts/domain/participants/mode_view_fill.gd")
const ModeViewSource = preload("res://scripts/gameplay/match/read_ports/mode_view_source.gd")

var _dormant: Dictionary
var _duel_prints: Dictionary
var _ids: Array[String] = []
var _match_state: RefCounted = null
var _spectators: RefCounted = null
var _team_state: TeamState = null
var _round_rules: RefCounted = null
var _duel_parts: RefCounted = null
var _duel_schedule: RefCounted = null
var _round_waiting: Callable
var _published_robber_side: Callable
var _bag_carrier_slot: Callable

# Plain values on the session, which cannot be bound by reference; read once per match
# record, never per participant. They belong to the mode runtime.
var _paused: Callable
var _duel_epoch: Callable
var _verdict_event: Callable
var _verdict_side: Callable
var _verdict_timeout: Callable
var _verdict_ms: Callable


## The three questions are the session's `_round_waiting() -> bool`,
## `_published_robber_side() -> int` and `bag_carrier_slot() -> int`; the last six each
## answer the session's value of that name.
func _init(dormant: Dictionary, duel_prints: Dictionary, ids: Array[String], match_state: RefCounted,
		round_waiting: Callable, published_robber_side: Callable, bag_carrier_slot: Callable,
		paused: Callable, duel_epoch: Callable, verdict_event: Callable, verdict_side: Callable,
		verdict_timeout: Callable, verdict_ms: Callable) -> void:
	_dormant = dormant
	_duel_prints = duel_prints
	_ids = ids
	_match_state = match_state
	_round_waiting = round_waiting
	_published_robber_side = published_robber_side
	_bag_carrier_slot = bag_carrier_slot
	_paused = paused
	_duel_epoch = duel_epoch
	_verdict_event = verdict_event
	_verdict_side = verdict_side
	_verdict_timeout = verdict_timeout
	_verdict_ms = verdict_ms


func bind_ids(ids: Array[String]) -> void:
	_ids = ids


func bind_match_state(match_state: RefCounted) -> void:
	_match_state = match_state


## All five at once, after every assignment to any of them, as `_install_mode_rules`
## replaces them together. Null means the mode has no such object.
func bind_mode_objects(spectators: RefCounted, team_state: TeamState, round_rules: RefCounted,
		duel_parts: RefCounted, duel_schedule: RefCounted) -> void:
	_spectators = spectators
	_team_state = team_state
	_round_rules = round_rules
	_duel_parts = duel_parts
	_duel_schedule = duel_schedule


## Tables are keyed by roster slot, so a wire record carries no names.
func fill_match(into: MatchReplica) -> void:
	var snapshot: Dictionary = _match_state.get_snapshot()
	into.phase = str(snapshot.get("phase", "idle"))
	into.elapsed_ms = int(snapshot.get("elapsed_ms", 0))
	into.overtime = bool(snapshot.get("overtime", false))
	into.paused = _paused.call()
	into.frag_limit = int(snapshot.get("frag_limit", 0))
	into.time_limit_ms = int(snapshot.get("time_limit_ms", 0))
	into.reason = str(snapshot.get("end_reason", ""))
	into.gametype = int(snapshot.get("gametype", 0))
	into.winner_slot = _ids.find(str(snapshot.get("winner_id", "")))
	var scores: Dictionary = snapshot.get("scores", {})
	var deaths: Dictionary = snapshot.get("deaths", {})
	var remaining: Dictionary = snapshot.get("respawn_remaining_ms", {})
	for index: int in _ids.size():
		var id: String = _ids[index]
		# A sleeping bot is on no scoreboard, which lists the slots that hold a score.
		if _dormant.has(id):
			continue
		into.scores[index] = int(scores.get(id, 0))
		into.deaths[index] = int(deaths.get(id, 0))
		into.respawn_remaining_ms[index] = int(remaining.get(id, 0))
	if _spectators != null:
		for index: int in _ids.size():
			var state: int = int(_spectators.state_of(index))
			if state != SpectatorState.NOT:
				into.spectating[index] = state


## Written by the same filler a network client uses, plus two facts only a local session has.
func fill_round(into: MatchReplica) -> void:
	if _team_state == null:
		return
	var view: Dictionary = ModeViewSource.round_view_of(_team_state, _round_rules, _ids.size(), _match_state,
			_round_waiting, _published_robber_side, _bag_carrier_slot, _verdict)
	ModeViewFill.fill_round(view, _ids.size(), into)
	if _round_rules == null:
		return
	# One player's answer is the match's: the flag says only that the window is open.
	into.round_frozen = bool(_round_rules.is_frozen(_match_state.elapsed_ms, true))
	# `SF_CANBUY` for every slot: a client is sent only its own, because the original's flag lives
	# in a playerState; a local session is its own server and has no such boundary to keep.
	if _round_rules.has_method(&"is_in_buy_zone"):
		for index: int in _ids.size():
			if _round_rules.is_in_buy_zone(index):
				into.buy_zone[index] = true


func _verdict() -> Array:
	return [_verdict_event.call(), _verdict_side.call(), _verdict_timeout.call(), _verdict_ms.call()]


## Written by the same filler a network client uses.
func fill_duel(into: MatchReplica) -> void:
	if _duel_schedule == null:
		return
	var view: Dictionary = ModeViewSource.duel_view_of(_duel_schedule, _print_of, _ids.size(), _match_state,
			_duel_epoch.call())
	var round_elapsed_ms: int = _duel_schedule.round_elapsed_ms(_match_state.elapsed_ms) if _duel_schedule.is_wave_running() else -1
	ModeViewFill.fill_duel(view, _placed_part_names(view), round_elapsed_ms, _ids.size(), into)


func _print_of(index: int) -> Dictionary:
	return _duel_prints.get(index, {})


## Up to the highest part a slot is placed in, so each placed slot reads its own part's name.
func _placed_part_names(view: Dictionary) -> PackedStringArray:
	var names := PackedStringArray()
	for slot: Dictionary in view.slots:
		if slot.placed:
			for part: int in range(names.size() + 1, int(slot.part) + 1):
				names.append(_duel_parts.part_name(part))
	return names
