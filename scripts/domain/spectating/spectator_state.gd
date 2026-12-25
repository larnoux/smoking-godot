# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived spectator state: Smokin' Guns v1.1, code/game/g_cmds.c -- SetTeam's
# "spectator"/"s" branch (:654-670), the saved-wallet restore on the way back to
# TEAM_FREE (:766-771), the no-score suicide that empties the body (:826-833),
# StopFollowing (:931-946), ChaseCam_CheckClient (:948-974), ChaseCam_Start
# (:983-1018) and Cmd_FollowCycle_f (:1236-1281) -- and code/game/g_active.c
# SpectatorThink (:532-735).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## Share one spectator and wallet state across modes because SetTeam checks spectators
## before the gametype (g_cmds.c:654).

## `SPECTATOR_NOT`: an ordinary seated player.
const NOT := 0
## `SPECTATOR_FREE`: `PM_SPECTATOR` at `ps.speed = 400` (`g_active.c:583-585`).
const FREE := 1
## `SPECTATOR_FOLLOW`: pinned to another client, `PMF_FOLLOW`, no pmove of their own
## (`g_active.c:558-559`).
const FOLLOW := 2

## The source's `spectatorClient` is 0 here, a legal slot; -1 cannot be read as an actor.
const NO_TARGET := -1

var _actor_count: int = 0

var _states := PackedInt32Array()
var _targets := PackedInt32Array()
## `ChaseCam_CheckClient`'s tests a domain object cannot see: connected, alive and, in
## Duel, in the watcher's map part (`g_cmds.c:951-972`). Set by the caller.
var _followable := PackedInt32Array()

## `pers.savedMoney`, `pers.savedWins`, `pers.savedScore`.
var _saved_money := PackedInt32Array()
var _saved_wins := PackedInt32Array()
var _saved_score := PackedInt32Array()
## Stands for `oldTeam != TEAM_SPECTATOR` whatever order the caller saves and begins in.
var _wallet_held := PackedInt32Array()

var _spectating_count: int = 0

## Duel's branch, `g_gametype.integer == GT_DUEL` (`g_cmds.c:660`): stash money and wins.
var _saves_wins: bool = false
## The `else` of that branch (`:663-668`): stash the score. Defaults are deathmatch's.
var _saves_score: bool = true


## Preserves nothing: a new roster renumbers the indices the tables are keyed by.
func configure(actor_count: int) -> void:
	_actor_count = maxi(0, actor_count)
	_states.resize(_actor_count)
	_targets.resize(_actor_count)
	_followable.resize(_actor_count)
	_saved_money.resize(_actor_count)
	_saved_wins.resize(_actor_count)
	_saved_score.resize(_actor_count)
	_wallet_held.resize(_actor_count)
	_states.fill(NOT)
	_targets.fill(NO_TARGET)
	_followable.fill(0)
	_saved_money.fill(0)
	_saved_wins.fill(0)
	_saved_score.fill(0)
	_wallet_held.fill(0)
	_spectating_count = 0


## Sets only the keys present, so a mode may state one fact and leave the rest.
func configure_policy(policy: Dictionary) -> void:
	if policy.has("saves_wins"):
		_saves_wins = bool(policy["saves_wins"])
	if policy.has("saves_score"):
		_saves_score = bool(policy["saves_score"])


## `SetTeam` restores `STAT_MONEY`/`STAT_WINS` under `GT_DUEL` (`g_cmds.c:768-771`),
## `PERS_SCORE` otherwise (`:905`, `:917`).
func saves_wins() -> bool:
	return _saves_wins


func saves_score() -> bool:
	return _saves_score


func state_of(actor: int) -> int:
	if not _valid(actor):
		return NOT
	return _states[actor]


func is_spectating(actor: int) -> bool:
	return state_of(actor) != NOT


## The followed roster index, or `NO_TARGET` while free.
func follow_target(actor: int) -> int:
	if not _valid(actor):
		return NO_TARGET
	return _targets[actor]


## `SetTeam(ent, "spectator")` (`g_cmds.c:657-658`). Unconditional: the source's
## early-out `team != TEAM_SPECTATOR` (`:818-820`) lets a repeat through, so asking
## while following drops the follow.
func begin_spectating(actor: int) -> void:
	if not _valid(actor):
		return
	if _states[actor] == NOT:
		_spectating_count += 1
	_states[actor] = FREE
	_targets[actor] = NO_TARGET


## `SetTeam`'s TEAM_FREE path (`g_cmds.c:641`). Releases the wallet guard: their next
## request is a first entry. The suicide on going spectator nets the score to zero
## (`g_cmds.c:826-833`) and is the session's, not this object's.
func stop_spectating(actor: int) -> void:
	if not _valid(actor):
		return
	if _states[actor] != NOT:
		_spectating_count -= 1
	_states[actor] = NOT
	_targets[actor] = NO_TARGET
	_wallet_held[actor] = 0


func set_followable(actor: int, value: bool) -> void:
	if not _valid(actor):
		return
	_followable[actor] = 1 if value else 0


func is_followable(actor: int) -> bool:
	if not _valid(actor):
		return false
	return _followable[actor] != 0


## `ChaseCam_Start` / `Cmd_FollowCycle_f` (`g_cmds.c:1236-1281`): the current target
## is tested last; on failure nothing changes. With no target, a forward cycle tries
## slot 0 first, where the source (from slot 0) tries it last. The sign of `direction`
## counts, not its magnitude.
func cycle_follow(actor: int, direction: int) -> int:
	if not _valid(actor) or _actor_count <= 0:
		return NO_TARGET
	var step := 1 if direction >= 0 else -1
	var origin := _targets[actor]
	if origin == NO_TARGET or origin >= _actor_count:
		origin = _actor_count - 1 if step > 0 else 0
	var candidate := origin
	for _pass in _actor_count:
		candidate += step
		if candidate >= _actor_count:
			candidate = 0
		elif candidate < 0:
			candidate = _actor_count - 1
		if candidate == actor:
			continue
		if _states[candidate] != NOT:
			continue
		if _followable[candidate] == 0:
			continue
		if _states[actor] == NOT:
			_spectating_count += 1
		_states[actor] = FOLLOW
		_targets[actor] = candidate
		return candidate
	return NO_TARGET


## `StopFollowing` (`g_cmds.c:931-946`): free again, still spectating. A non-spectator
## is untouched, as the source reaches this only for a spectator.
func stop_following(actor: int) -> void:
	if not _valid(actor) or _states[actor] == NOT:
		return
	_states[actor] = FREE
	_targets[actor] = NO_TARGET


func spectating_count() -> int:
	return _spectating_count


## `SetTeam`'s stash (`g_cmds.c:659-670`); the numbers the policy does not keep are
## zeroed, as the source assigns 0. A re-entry (`oldTeam == TEAM_SPECTATOR`) zeroes
## money and wins and keeps the score (`:664-665`): a Duel player who asks twice comes back broke.
func save_wallet(actor: int, money: int, wins: int, score: int) -> void:
	if not _valid(actor):
		return
	var re_entry := _wallet_held[actor] != 0 or _states[actor] != NOT
	_wallet_held[actor] = 1
	if re_entry:
		_saved_money[actor] = 0
		_saved_wins[actor] = 0
		return
	if _saves_wins:
		_saved_money[actor] = money
		_saved_wins[actor] = wins
		return
	_saved_money[actor] = 0
	_saved_wins[actor] = 0
	if _saves_score:
		_saved_score[actor] = score


## Handed back on the way to TEAM_FREE (`g_cmds.c:769-770`) or to a team (`:677`).
func saved_money(actor: int) -> int:
	if not _valid(actor):
		return 0
	return _saved_money[actor]


func saved_wins(actor: int) -> int:
	if not _valid(actor):
		return 0
	return _saved_wins[actor]


func saved_score(actor: int) -> int:
	if not _valid(actor):
		return 0
	return _saved_score[actor]


## The port's, not the source's: stops a restore being applied twice.
func clear_wallet(actor: int) -> void:
	if not _valid(actor):
		return
	_saved_money[actor] = 0
	_saved_wins[actor] = 0
	_saved_score[actor] = 0
	_wallet_held[actor] = 0


func _valid(actor: int) -> bool:
	return actor >= 0 and actor < _actor_count
