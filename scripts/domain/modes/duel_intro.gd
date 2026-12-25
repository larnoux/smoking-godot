# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Duel intro/medal/spectate clock: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/bg_public.h (DU_INTRO_CAM,
# DU_INTRO_DRAW, DU_CROSSHAIR_START, DU_CROSSHAIR_FADE, MEDAL_TIME), code/game/g_main.c
# (Countdown, CheckDuel's du_introend and medal grant), code/game/g_active.c (the
# camera/draw movement freeze, SF_DU_INTRO, the dead-to-spectator delay and button
# press), code/game/g_client.c (ClientSpawn's WP_NONE draw) and
# code/cgame/cg_draw.c:2748-2757 (the crosshair fade, mirrored server-side in
# code/game/g_weapon.c:1971-1980 for accuracy).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## Compute Duel clocks without allocating each frame. Measure elapsed time from the
## specific event each method expects, whether round start, victory or death.

const PHASE_CAMERA := 0
const PHASE_DRAW := 1
const PHASE_FIGHTING := 2

## `COUNTDOWN_NONE` is both "not started" and "DRAW! has cleared".
const COUNTDOWN_NONE := 0
const COUNTDOWN_THREE := 3
const COUNTDOWN_TWO := 2
const COUNTDOWN_ONE := 1
const COUNTDOWN_DRAW := -1

## `bg_public.h:87-90`.
const DU_INTRO_CAM_MS := 7000
const DU_INTRO_DRAW_MS := 3000
const DU_CROSSHAIR_START_MS := 1500
const DU_CROSSHAIR_FADE_MS := 4500

## `bg_public.h` `MEDAL_TIME`; `g_main.c:3164-3174` grants `SF_DU_WON` after it.
const MEDAL_TIME_MS := 3000

## `g_active.c:1793`'s literal `4 * 1000`, measured from `respawnTime`, not the death.
const DEAD_TO_SPECTATE_MS := 4000

## `respawnTime = level.time + 3000` (`g_combat.c:944`; Quake's `+ 1700` is compiled
## out). The port stores only the death instant, so the offset is applied here.
const RESPAWN_LOCKOUT_MS := 3000

## Seven seconds after the death, which is neither number the source spells out.
const TEAM_EXIT_AFTER_DEATH_MS := RESPAWN_LOCKOUT_MS + DEAD_TO_SPECTATE_MS

## `du_introend` on the round clock (`g_main.c:3084`).
const INTRO_END_MS := DU_INTRO_CAM_MS + DU_INTRO_DRAW_MS

## `Countdown`'s last branch, `level.time < endtime + 500` (`g_main.c:2445`).
const DRAW_MESSAGE_WINDOW_MS := 500

## `cg.introend - DU_INTRO_DRAW <= cg.time <= cg.introend + DU_CROSSHAIR_FADE`
## (`cg_draw.c:2749-2750`, mirrored in `g_weapon.c:1972-1973`).
const CROSSHAIR_WINDOW_START_MS := DU_INTRO_CAM_MS
const CROSSHAIR_WINDOW_END_MS := INTRO_END_MS + DU_CROSSHAIR_FADE_MS

## `cg.introend + DU_CROSSHAIR_START <= cg.time` (`cg_draw.c:2754`): the ramp leaves 0.
const CROSSHAIR_BLEND_START_MS := INTRO_END_MS + DU_CROSSHAIR_START_MS


## `elapsed_ms` since `du_nextroundstart`. 7000 is already draw (the countdown shows "3"
## from `>=`, `g_main.c:2427`); 10000 is still draw, because the firing freeze is
## `du_introend >= level.time` (`g_active.c:1578`). "DRAW!" outlasts it by 500 ms.
static func phase(elapsed_ms: int) -> int:
	if elapsed_ms < DU_INTRO_CAM_MS:
		return PHASE_CAMERA
	if elapsed_ms <= INTRO_END_MS:
		return PHASE_DRAW
	return PHASE_FIGHTING


## `Countdown(du_introend, 1000)` (`g_main.c:2425-2470`) as a pure function of time:
## the number the source would show at that instant, not its print history.
static func countdown_number(elapsed_ms: int) -> int:
	if elapsed_ms < INTRO_END_MS - 3000:
		return COUNTDOWN_NONE
	if elapsed_ms < INTRO_END_MS - 2000:
		return COUNTDOWN_THREE
	if elapsed_ms < INTRO_END_MS - 1000:
		return COUNTDOWN_TWO
	if elapsed_ms < INTRO_END_MS:
		return COUNTDOWN_ONE
	if elapsed_ms < INTRO_END_MS + DRAW_MESSAGE_WINDOW_MS:
		return COUNTDOWN_DRAW
	return COUNTDOWN_NONE


## The per-frame gate is the freeze that zeroes `pm.cmd.buttons` while
## `du_introend >= level.time` (`g_active.c:1578-1594`), not the spawn's one-time
## `WP_NONE`. Firing is first allowed at `INTRO_END_MS + 1`.
static func may_shoot(elapsed_ms: int) -> bool:
	return elapsed_ms > INTRO_END_MS


## Both ends inclusive. Outside the window the caller draws its ordinary crosshair.
static func crosshair_in_fade_window(elapsed_ms: int) -> bool:
	return elapsed_ms >= CROSSHAIR_WINDOW_START_MS and elapsed_ms <= CROSSHAIR_WINDOW_END_MS


## Meaningful only inside `crosshair_in_fade_window`. Unclamped, as in `cg_draw.c:2751-2756`:
## the ramp ends at 3000 / 4500, not 1.0.
static func crosshair_blend(elapsed_ms: int) -> float:
	if elapsed_ms < CROSSHAIR_BLEND_START_MS:
		return 0.0
	return float(elapsed_ms - CROSSHAIR_BLEND_START_MS) / float(DU_CROSSHAIR_FADE_MS)


## Since the winner's `client->wontime` (`g_main.c:3360`). Strict, as
## `wontime + MEDAL_TIME < level.time` is (`g_main.c:3170`).
static func medal_elapsed(elapsed_since_won_ms: int) -> bool:
	return elapsed_since_won_ms > MEDAL_TIME_MS


## Since the player's death, not `respawnTime` (`g_active.c:1779-1820`). Nothing fires before
## death + 3001 ms, a press included; the timer fires from death + 7001 ms, and a press
## of attack or use (`:1809`) fires earlier.
static func spectate_due(elapsed_since_death_ms: int, attack_or_use_pressed: bool) -> bool:
	if elapsed_since_death_ms <= RESPAWN_LOCKOUT_MS:
		return false
	if elapsed_since_death_ms > TEAM_EXIT_AFTER_DEATH_MS:
		return true
	return attack_or_use_pressed
