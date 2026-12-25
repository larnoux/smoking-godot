# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived scoring/exit-rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_combat.c AddScore
# and player_die; code/game/g_main.c CheckExitRules and ScoreIsTied.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/modes/match_rules.gd"
## Free-for-all (`GT_FFA`). A kill scores the killer +1; a suicide or a world death
## scores the victim -1 (`AddScore`'s self path); a tie at the time limit plays on as
## overtime (`CheckExitRules`/`ScoreIsTied`). Every answer is O(1) and allocates nothing.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## Port values for a local match, not source cvar defaults.
const RESPAWN_DELAY_MS := 3000
## Overwritten by the match configuration's validated `frag_limit`.
const DEFAULT_SCORE_LIMIT := 5
## Port-local: `g_fraglimit` (`g_main.c:243`) has no ceiling in the original. One cvar,
## so team deathmatch and round rules take this as their ceiling too. 0 is "no limit"
## (`g_main.c:1981-1982`) in every mode.
const MAX_SCORE_LIMIT := 999


func _init() -> void:
	score_limit = DEFAULT_SCORE_LIMIT


func gametype() -> int:
	return Gametype.GT_FFA


func score_target_for_death(_victim: int, _killer: int) -> int:
	return SCORE_ACTOR


## `AddScore` credits the attacker for a kill, the victim for a suicide or world death.
func score_subject_for_death(victim: int, killer: int) -> int:
	if killer >= 0 and killer != victim:
		return killer
	return victim


func score_amount_for_death(victim: int, killer: int) -> int:
	if killer >= 0 and killer != victim:
		return 1
	return -1


func death_disposition(_victim: int) -> int:
	return DEATH_RESPAWN


func respawn_delay_ms(_victim: int) -> int:
	return RESPAWN_DELAY_MS


func spawn_class(_actor: int) -> int:
	return SPAWN_DEATHMATCH


## No buy window in deathmatch.
func may_buy(_actor: int, _elapsed_ms: int) -> bool:
	return true


## `CheckExitRules`. `leader` is -1 on a tie, so a tie never ends the match. A
## `score_limit` of 0 or less is no limit (`&& g_fraglimit.integer`, `g_main.c:1981-1982`).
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
	if score_limit > 0 and leader >= 0 and leader_score >= score_limit:
		end_subject = leader
		end_reason = "frag_limit"
		return END_MATCH
	return END_NONE


## Empty because every way free-for-all ends is a score change, seen by `check_end`.
func on_tick(_elapsed_ms: int, _alive_count: int) -> int:
	end_subject = -1
	end_reason = ""
	return END_NONE


func config_schema() -> Dictionary:
	return {
		"frag_limit": {"type": TYPE_INT, "min": 0, "max": MAX_SCORE_LIMIT, "default": 20, "error": "invalid_frag_limit"},
		"time_limit_seconds": {"type": TYPE_INT, "min": 0, "max": 1800, "default": 0, "error": "invalid_time_limit_seconds"},
	}
