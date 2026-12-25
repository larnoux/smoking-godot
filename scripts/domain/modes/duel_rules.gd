# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c CheckDuel
# (:3154-3443) and CheckExitRules (:1892-1978, the duellimit block at :1959-1978);
# code/game/g_combat.c player_die/AddScore (:56-72, :728-782);
# code/game/g_active.c ClientEvents' dead-body branch (:1793-1824) and
# Cmd_BuyItem_f's gates via code/game/g_cmds.c:2534-2601;
# code/game/g_main.c:243-251 cvar registrations; code/game/bg_public.h:199-222
# gametype_t.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends "res://scripts/domain/modes/match_rules.gd"
## Compare round wins in sess.losses (g_main.c:3424) with duellimit. Only is_tied reads
## kills. The part scheduler owns session survival and the five stars.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## `duellimit`'s registration default (`g_main.c:249`).
const DEFAULT_DUEL_LIMIT := 3
## `g_main.c:251-252`, both off.
const DEFAULT_DU_ENABLETRIO := 0
const DEFAULT_DU_FORCETRIO := 0

## `sess.wins == 5` (`g_main.c:3404`): an exact comparison, not `>=`. The counter and
## the test are the part scheduler's.
const WINS_PER_ROUND := 5

## Port-local: `g_duellimit` has no ceiling in the original. 0 is no limit
## (`&& g_duellimit.integer`, `g_main.c:1959`).
const MAX_DUEL_LIMIT := 20

## `PERS_SCORE` by roster index; no entry is 0.
var _frags: Dictionary = {}
## `sess.losses` by roster index. Empty until handed in, and then nothing is ever tied.
var _round_wins := PackedInt32Array()
## Unbound, everybody plays and nobody holds a star.
var _eligible: Callable = Callable()
var _stars: Callable = Callable()


func _init() -> void:
	score_limit = DEFAULT_DUEL_LIMIT


func gametype() -> int:
	return Gametype.GT_DUEL


## A death does not move round wins; its kill tally goes to `apply_frag_for_death`.
func score_target_for_death(_victim: int, _killer: int) -> int:
	return SCORE_NONE


func score_subject_for_death(_victim: int, _killer: int) -> int:
	return -1


func score_amount_for_death(_victim: int, _killer: int) -> int:
	return 0


## `AddScore` is not gametype-gated (`g_combat.c:728-744`, `:781`): +1 to the killer,
## -1 to the victim of a suicide or world death (`killer` -1). No teamkills in Duel.
func apply_frag_for_death(victim: int, killer: int) -> void:
	if killer < 0 or killer == victim:
		_add_frag(victim, -1)
	else:
		_add_frag(killer, 1)


## A team change credits +1 before its own `player_die` takes it back
## (`g_cmds.c:826-831`, "switching team is not suicide").
func refund_frag(index: int) -> void:
	_add_frag(index, 1)


func frags_of(index: int) -> int:
	return int(_frags.get(index, 0))


## `ClientBegin` for a slot a new player sits in.
func clear_frags_of(index: int) -> void:
	_frags.erase(index)


## `g_main.c:1637`, and a new match.
func reset_frags() -> void:
	_frags.clear()


func _add_frag(index: int, amount: int) -> void:
	if index < 0:
		return
	_frags[index] = int(_frags.get(index, 0)) + amount


## The bookkeeping owns the round-wins table and hands it in before every end check.
func note_round_wins(round_wins: PackedInt32Array) -> void:
	_round_wins = round_wins


## `eligible(index) -> bool` is connected and not `realspec` (`g_main.c:1284-1292`);
## `stars(index) -> int` is `sess.wins`. The session owns both.
func bind_standings(eligible: Callable, stars: Callable) -> void:
	_eligible = eligible
	_stars = stars


func has_standings() -> bool:
	return not _round_wins.is_empty()


## `level.numPlayingClients` (`g_main.c:1284-1292`).
func playing_count() -> int:
	return _top_two()[2]


## `ScoreIsTied` (`g_main.c:1866-1881`): whether the top two in `SortRanks`' order have
## equal kills. False with fewer than two playing (`:1869-1871`) or no standings.
func is_tied() -> bool:
	if not has_standings():
		return false
	var top: PackedInt32Array = _top_two()
	if top[2] < 2:
		return false
	return frags_of(top[0]) == frags_of(top[1])


## `level.sortedClients[0]`, or -1.
func ranked_first() -> int:
	if not has_standings():
		return -1
	return _top_two()[0]


func _plays(index: int) -> bool:
	return not _eligible.is_valid() or bool(_eligible.call(index))


func _stars_of(index: int) -> int:
	return int(_stars.call(index)) if _stars.is_valid() else 0


## `SortRanks`' Duel order (`g_main.c:1208-1239`): round wins, then stars, then kills.
func _outranks(a: int, b: int) -> bool:
	if _round_wins[a] != _round_wins[b]:
		return _round_wins[a] > _round_wins[b]
	var stars_a: int = _stars_of(a)
	var stars_b: int = _stars_of(b)
	if stars_a != stars_b:
		return stars_a > stars_b
	return frags_of(a) > frags_of(b)


## `[first, second, playing]`, -1 for an absent slot. A selection, not a sort: players equal
## on all three columns are interchangeable to `ScoreIsTied`.
func _top_two() -> PackedInt32Array:
	var first: int = -1
	var second: int = -1
	var playing: int = 0
	for index: int in _round_wins.size():
		if not _plays(index):
			continue
		playing += 1
		if first < 0 or _outranks(index, first):
			second = first
			first = index
		elif second < 0 or _outranks(index, second):
			second = index
	return PackedInt32Array([first, second, playing])


## A real spectator (`SetTeam(ent, "s")`, `g_active.c:1802-1804`, `:1817-1821`): the
## body leaves the live roster, and nothing returns a dead duellist inside their session.
func death_disposition(_victim: int) -> int:
	return DEATH_SPECTATE


## Never read for `DEATH_SPECTATE`. The seven second dead-to-spectator wait is another clock.
func respawn_delay_ms(_victim: int) -> int:
	return 0


func spawn_class(_actor: int) -> int:
	return SPAWN_DUEL


## The buy zone and window are `>= GT_RTP` only (`g_cmds.c:2548,2554`). Duel's pistol-only
## gate is on the item (`g_cmds.c:2593-2598`), which this call is not handed.
func may_buy(_actor: int, _elapsed_ms: int) -> bool:
	return true


## `CheckExitRules` in the source's order (`g_main.c:1918-1978`): `ScoreIsTied` defers
## both limits, then the timelimit, then fewer than two playing, then `duellimit` (`>=`).
## `leader` leads round wins; a sole leader suffices because one player wins per round.
func check_end(leader: int, leader_score: int, _elapsed_ms: int, at_time_limit: bool, overtime: bool) -> int:
	end_subject = -1
	end_reason = ""
	if is_tied():
		return END_NONE
	if overtime or at_time_limit:
		var subject: int = ranked_first() if has_standings() else leader
		if subject < 0:
			return END_NONE
		end_subject = subject
		end_reason = "overtime" if overtime else "time_limit"
		return END_MATCH
	# `g_main.c:1941-1943`.
	if has_standings() and playing_count() < 2:
		return END_NONE
	if score_limit > 0 and leader >= 0 and leader_score >= score_limit:
		end_subject = leader
		end_reason = "duel_limit"
		return END_MATCH
	return END_NONE


## Empty: `CheckDuel` ends sessions and rounds, never the match, and its
## per-part survivor test needs the part table, which the part scheduler owns.
func on_tick(_elapsed_ms: int, _alive_count: int) -> int:
	end_subject = -1
	end_reason = ""
	return END_NONE


## `du_enabletrio`/`du_forcetrio` are read by `SetupNextRound` (`g_main.c:3021-3085`);
## only `.integer`'s truth matters. The timelimit applies in Duel (`g_main.c:1923-1940`).
func config_schema() -> Dictionary:
	return {
		"duel_limit": {"type": TYPE_INT, "min": 0, "max": MAX_DUEL_LIMIT, "default": DEFAULT_DUEL_LIMIT, "error": "invalid_duel_limit"},
		"du_enabletrio": {"type": TYPE_INT, "min": 0, "max": 1, "default": DEFAULT_DU_ENABLETRIO, "error": "invalid_du_enabletrio"},
		"du_forcetrio": {"type": TYPE_INT, "min": 0, "max": 1, "default": DEFAULT_DU_FORCETRIO, "error": "invalid_du_forcetrio"},
		"time_limit_seconds": {"type": TYPE_INT, "min": 0, "max": 1800, "default": 0, "error": "invalid_time_limit_seconds"},
	}
