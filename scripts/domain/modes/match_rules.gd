# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rule vocabulary: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_combat.c (AddScore,
# AddScoreRTPTeam, player_die), code/game/g_main.c (CheckExitRules, ScoreIsTied,
# G_RunFrame), code/game/g_client.c SelectSpawnPoint, code/game/bg_public.h
# team_t.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## Actors are roster indices. Scoring, body, spawn and purchase rules must agree on them.
## End checks run every mode tick without allocating and report via end_subject and end_reason.

## `AddScore` credits a client; `AddScoreRTPTeam` credits a team; a round mode's kill
## scores neither.
const SCORE_NONE := 0
const SCORE_ACTOR := 1
const SCORE_TEAM := 2

## `bg_public.h` team_t's three-state split: a round roster counts team spectators
## and excludes real ones.
const DEATH_RESPAWN := 0
const DEATH_TEAM_SPECTATE := 1
const DEATH_SPECTATE := 2

## The selector owns the geometry; the rules only name the class. Which duel part an
## actor is in is the part scheduler's answer, not this one.
const SPAWN_DEATHMATCH := 0
const SPAWN_TEAM := 1
const SPAWN_DUEL := 2

## A round mode ends a round many times before it ends the match.
const END_NONE := 0
const END_ROUND := 1
const END_MATCH := 2

## Set by `check_end` and `on_tick` for `END_ROUND` and `END_MATCH`: an actor index in
## an individual mode, a team index in a team mode, -1 when nothing won.
var end_subject: int = -1
var end_reason: String = ""

## The limit on whatever table `check_end` reads: `fraglimit`, a round mode's
## `score_limit` or Duel's `duel_limit`. 0 or less is no limit.
var score_limit: int = 0


## -1 in the base class: it is an interface, not a mode.
func gametype() -> int:
	return -1


func score_target_for_death(_victim: int, _killer: int) -> int:
	return SCORE_NONE


## An actor index for `SCORE_ACTOR`, a team index for `SCORE_TEAM`, -1 for
## `SCORE_NONE`. A world or self death scores the victim, not the killer.
func score_subject_for_death(_victim: int, _killer: int) -> int:
	return -1


## `AddScore`'s argument.
func score_amount_for_death(_victim: int, _killer: int) -> int:
	return 0


## Anything but `DEATH_RESPAWN` holds the body out of play until something explicitly
## releases it; no clock undoes it.
func death_disposition(_victim: int) -> int:
	return DEATH_RESPAWN


func respawn_delay_ms(_victim: int) -> int:
	return 0


func spawn_class(_actor: int) -> int:
	return SPAWN_DEATHMATCH


## Smokin' Guns' registration default (`g_main.c:267`); Quake's `"0"` is compiled out,
## so teammates damage each other by default.
const DEFAULT_FRIENDLY_FIRE := 1

## `g_friendlyFire.integer`. On the base so the team modes share one copy; inert in a
## mode without teams, where `is_teamkill` is always false.
var friendly_fire: int = DEFAULT_FRIENDLY_FIRE


## `g_combat.c:1700`.
func damages_teammates() -> bool:
	return friendly_fire != 0


## False on the base, as `OnSameTeam` is for `GT_FFA` and `GT_DUEL`. `damage_lands`
## reads this, so the damage gate and the teamkill penalty agree on who is a teammate.
func is_teamkill(_victim: int, _killer: int) -> bool:
	return false


## `G_Damage`'s friendly-fire gate (`g_combat.c:1691-1706`). Under SMOKINGUNS no damage
## flag or means of death bypasses team protection, and `targ != attacker`: a player always
## hurts themselves, friendly fire or not.
func damage_lands(victim: int, killer: int) -> bool:
	if victim == killer:
		return true
	if damages_teammates():
		return true
	return not is_teamkill(victim, killer)


## The round modes' buy-zone and `BUY_TIME` gates apply only at `>= GT_RTP`
## (`g_cmds.c:2548,2554`). Duel's pistol-only rule is a gate on the item, which this
## call is not handed (`g_cmds.c:2593-2598`).
func may_buy(_actor: int, _elapsed_ms: int) -> bool:
	return true


## `leader` is the unique leader of the table this mode scores, or -1 on a tie
## (`ScoreIsTied`). `overtime` means regulation expired on a tie and play goes on.
## Elimination is not tested here: it decides rounds (`CheckRound`), not the table.
func check_end(_leader: int, _leader_score: int, _elapsed_ms: int, _at_time_limit: bool, _overtime: bool) -> int:
	end_subject = -1
	end_reason = ""
	return END_NONE


## `CheckRound`/`CheckDuel`/`CheckExitRules` run from `G_RunFrame` at `sv_fps` 20
## (`g_main.c:4107-4125`): callers run this on a coarser timer than the simulation,
## with no fixed divisor. Reports like `check_end`.
func on_tick(_elapsed_ms: int, _alive_count: int) -> int:
	end_subject = -1
	end_reason = ""
	return END_NONE
