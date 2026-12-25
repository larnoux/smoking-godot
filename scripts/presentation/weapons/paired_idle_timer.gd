# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived presentation logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_pmove.c:2497-2513 PM_WeaponIdle, 2670-2676 a reload's end,
# 2941-2955 the shot's timer, 3050-3052 timer decrement, and 3361-3364 the order of the hands.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even implied MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
# This is conservatively classified as source-derived presentation code.
extends RefCounted
## The original's idle timer (`stats[IDLE_TIMER]`) as a pair of pistols has it: one number
## for the player, read by both hands. A literal port with no phases: it holds the value the
## source would hold, negative included. `dual_pistol_view.gd` decides which hand reads it.

const IdleSchedule = preload("res://scripts/presentation/weapons/weapon_idle_schedule.gd")

var _timer_ms := 0
var _random := RandomNumberGenerator.new()


## The timer is due afterwards; the caller re-arms it.
func reset(seed: int = IdleSchedule.COSMETIC_RNG_SEED) -> void:
	_random.seed = seed
	_timer_ms = 0


## PM_Weapon's shot, from either hand (bg_pmove.c:2949-2955): `addTime + 2500 + rand()%5000`, where
## addTime is the firing hand's own and 800 when it comes to nothing.
func shot(add_time_ms: int) -> void:
	var add_time := add_time_ms if add_time_ms != 0 else IdleSchedule.NO_ADD_TIME_MS
	_timer_ms = add_time + IdleSchedule.IDLE_PAUSE_BASE_MS + _next_jitter_ms()


## A reload's end (bg_pmove.c:2675).
func zero() -> void:
	_timer_ms = 0


## Counts down only from above zero (bg_pmove.c:3050-3052), so the value can stay below 0.
## Answers how far this step ran past the expiry; 0 unless it expired during this step.
func advance(elapsed_ms: int) -> int:
	if _timer_ms <= 0:
		return 0
	_timer_ms -= maxi(elapsed_ms, 0)
	return maxi(-_timer_ms, 0)


## `stats[IDLE_TIMER] <= 0` (bg_pmove.c:2497).
func expired() -> bool:
	return _timer_ms <= 0


## `stats[IDLE_TIMER] == -1 && weapon2` starts nothing on the second hand (bg_pmove.c:2505).
func skips_second_hand() -> bool:
	return _timer_ms == -1


## PM_WeaponIdle's re-arm: `2500 + rand()%5000 + PM_AnimLength(IDLE)` (bg_pmove.c:2512). A
## rendered step can be long, so its overshoot comes off here, unlike the source's short tick.
## One draw per call; the timer is left running at least 1 ms.
func rearm(idle_ms: int, overshoot_ms: int = 0) -> void:
	var pause := IdleSchedule.IDLE_PAUSE_BASE_MS + _next_jitter_ms()
	_timer_ms = maxi(pause + idle_ms - overshoot_ms, 1)


func remaining_ms() -> int:
	return _timer_ms


func _next_jitter_ms() -> int:
	return _random.randi_range(0, IdleSchedule.IDLE_PAUSE_JITTER_MAX_MS)
