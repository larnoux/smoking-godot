# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_combat.c AddScore
# (:56-73), player_die's three score calls (:731-744) and its world-death call
# (:780-782), the death respawn clock (:944) and the teamkill money branch
# (:1012-1043); code/game/g_main.c ScoreIsTied (:1866-1881), CheckExitRules'
# timelimit block (:1924-1939), its two-client guard (:1941-1943) and its live
# fraglimit block (:1981-2015), CalculateRanks' numPlayingClients (:1266,
# :1284-1292) and the cvar registrations (:243-244, :255, :267);
# code/game/g_client.c ClientSpawn's spawn dispatch (:2052-2110),
# SelectSpawnPoint (:520-521), SelectRandomFurthestSpawnPoint's scan (:248) and
# PERS_TEAM (:2173); code/game/g_active.c the dead-body branch (:1776-1828);
# code/game/g_cmds.c Cmd_BuyItem_f's gates (:2545-2558, :2593-2599);
# code/game/g_team.c OnSameTeam (:197-211); code/game/bg_public.h gametype_t
# (:199-222), team_t (:1122-1133) and LOSE_MONEY (:118).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/modes/match_rules.gd"
## Team Deathmatch: a kill moves `PERS_SCORE` and the team total (`g_combat.c:69-71`), and
## sudden death is a team-score tie (`g_main.c:1873-1874`).

const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const DeathmatchRules = preload("res://scripts/domain/modes/deathmatch_rules.gd")

## `respawnTime = level.time + 3000` (`g_combat.c:944`), as in free-for-all.
const RESPAWN_DELAY_MS := 3000

## `fraglimit`'s registration default (`g_main.c:243`), not free-for-all's local 5.
const DEFAULT_SCORE_LIMIT := 20

## Port-local: `g_fraglimit` is unbounded; 0 is "no limit" (`g_main.c:1981-1982`).
const MAX_SCORE_LIMIT := DeathmatchRules.MAX_SCORE_LIMIT

## `LOSE_MONEY` (`bg_public.h:118`), a float `7.00` that reaches the int wallet as 7.
const LOSE_MONEY := 7

## `2*LOSE_MONEY` (`g_combat.c:1028`); not the round settlement's `m_teamlose`.
const TEAMKILL_MONEY_PENALTY := 2 * LOSE_MONEY

## `g_moneyRespawn`'s default (`g_main.c:255`).
const DEFAULT_MONEY_RESPAWN := 1

var team_state: TeamState = null

## `level.numPlayingClients` (`g_main.c:1266`), kept current so `check_end` stays O(1).
var playing_client_count: int = 0

var money_respawn: int = DEFAULT_MONEY_RESPAWN


func _init() -> void:
	score_limit = DEFAULT_SCORE_LIMIT
	team_state = TeamState.new()


func gametype() -> int:
	return Gametype.GT_TEAM


## `SCORE_TEAM` would drop `PERS_SCORE`; see [method apply_team_score_for_death].
func score_target_for_death(_victim: int, _killer: int) -> int:
	return SCORE_ACTOR


## `g_combat.c:731-744`, `:780-782`: the killer for a kill or a teamkill, else the victim.
func score_subject_for_death(victim: int, killer: int) -> int:
	if killer >= 0 and killer != victim:
		return killer
	return victim


## +1 a kill (`g_combat.c:743`); -1 suicide (`:734`), world death (`:781`), teamkill (`:739`).
func score_amount_for_death(victim: int, killer: int) -> int:
	if killer < 0 or killer == victim:
		return -1
	if is_teamkill(victim, killer):
		return -1
	return 1


## `OnSameTeam` (`g_combat.c:735`), false below `GT_TEAM` (`g_team.c:202-204`).
func is_teamkill(victim: int, killer: int) -> bool:
	if killer < 0 or killer == victim:
		return false
	return team_state.on_same_team(victim, killer, Gametype.GT_TEAM)


## The scorer's `PERS_TEAM` (`g_combat.c:70-71`), unchecked: `TEAM_FREE` writes its own slot.
func team_score_subject_for_death(victim: int, killer: int) -> int:
	return team_state.team_of(score_subject_for_death(victim, killer))


func team_score_amount_for_death(victim: int, killer: int) -> int:
	return score_amount_for_death(victim, killer)


## C-truthy warmup gate (`g_combat.c:60-62`).
func apply_team_score_for_death(victim: int, killer: int, warmup_time_ms: int) -> int:
	if TeamState.is_scoring_suppressed(warmup_time_ms):
		return 0
	var team: int = team_score_subject_for_death(victim, killer)
	if team == TeamState.TEAM_NONE:
		return 0
	var amount: int = team_score_amount_for_death(victim, killer)
	if not team_state.add_team_score(team, amount):
		return 0
	return amount


## `g_active.c:1807`, `:1824`, as in free-for-all.
func death_disposition(_victim: int) -> int:
	return DEATH_RESPAWN


## The earliest instant (`g_active.c:1779`); the port has no press-to-respawn.
func respawn_delay_ms(_victim: int) -> int:
	return RESPAWN_DELAY_MS


## Teams do not spawn apart (`g_client.c:2085`, `:248`).
func spawn_class(_actor: int) -> int:
	return SPAWN_DEATHMATCH


## Every buy gate is `>= GT_RTP` or `== GT_DUEL` (`g_cmds.c:2548`, `:2554`, `:2593-2599`).
func may_buy(_actor: int, _elapsed_ms: int) -> bool:
	return true


## Not `TEAM_SPECTATOR` (`g_main.c:1284-1292`). O(roster): never from [method check_end].
func refresh_playing_client_count() -> int:
	var total: int = 0
	var count: int = team_state.size()
	for index: int in count:
		if not team_state.is_eligible(index):
			continue
		if TeamState.is_real_spectator(team_state.team_of(index)):
			continue
		total += 1
	playing_client_count = total
	return total


## `ScoreIsTied` (`g_main.c:1866-1881`), guard included: a one-player match is never tied.
func score_is_tied() -> bool:
	if playing_client_count < 2:
		return false
	return team_state.scores_are_tied()


## A lone player's level table answers -1: their time limit waits (`g_main.c:1930-1938`).
func leader_team() -> int:
	if score_is_tied():
		return TeamState.TEAM_NONE
	var red: int = team_state.red_score()
	var blue: int = team_state.blue_score()
	if red > blue:
		return TeamState.TEAM_RED
	if blue > red:
		return TeamState.TEAM_BLUE
	return TeamState.TEAM_NONE


func team_score_for(team: int) -> int:
	if not TeamState.is_side(team):
		return 0
	return team_state.team_score(team)


## A team index, not a roster slot (`g_main.c:1984`, `:1991`).
func team_name_for(team: int) -> String:
	if not TeamState.is_side(team):
		return ""
	return team_state.name_for(team)


## `g_main.c:1981-2015`, testing the leader, not red first: equal unless the limit falls live.
func check_end(leader: int, leader_score: int, _elapsed_ms: int, at_time_limit: bool, overtime: bool) -> int:
	end_subject = -1
	end_reason = ""
	if overtime:
		if leader < 0:
			return END_NONE
		end_subject = leader
		end_reason = "overtime"
		return END_MATCH
	if at_time_limit:
		if leader < 0:
			return END_NONE
		end_subject = leader
		end_reason = "time_limit"
		return END_MATCH
	# g_main.c:1941-1943, below the time limit and above the fraglimit.
	if playing_client_count < 2:
		return END_NONE
	if score_limit > 0 and TeamState.is_side(leader) and leader_score >= score_limit:
		end_subject = leader
		end_reason = "frag_limit"
		return END_MATCH
	return END_NONE


func on_tick(_elapsed_ms: int, _alive_count: int) -> int:
	end_subject = -1
	end_reason = ""
	return END_NONE


## Returns before the kill reward (`g_combat.c:1042`): a teamkill earns nothing.
func teamkill_money_penalty() -> int:
	return TEAMKILL_MONEY_PENALTY


## Floored at 0 (`g_combat.c:1030-1036`).
func teamkill_money_after_penalty(killer_money: int) -> int:
	return maxi(0, killer_money - TEAMKILL_MONEY_PENALTY)


## `killer_money` is before the penalty; only `g_moneyRespawn == 1` pays (`g_combat.c:1031`).
func teamkill_money_transfer(killer_money: int) -> int:
	if money_respawn != 1:
		return 0
	return mini(maxi(killer_money, 0), TEAMKILL_MONEY_PENALTY)


## `scorelimit` is `>= GT_RTP` only and absent (`g_main.c:2017`).
func config_schema() -> Dictionary:
	return {
		"frag_limit": {"type": TYPE_INT, "min": 0, "max": MAX_SCORE_LIMIT, "default": DEFAULT_SCORE_LIMIT, "error": "invalid_frag_limit"},
		"time_limit_seconds": {"type": TYPE_INT, "min": 0, "max": 1800, "default": 0, "error": "invalid_time_limit_seconds"},
	}
