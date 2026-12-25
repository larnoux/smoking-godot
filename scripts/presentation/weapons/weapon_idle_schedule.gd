# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived presentation logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_pmove.c:117-130 PM_AnimLength, 2458-2513 PM_WeaponIdle,
# 2920-2955 fire animation/idle timer, 3050-3052 timer decrement, and the two places
# that zero the timer, 2166 PM_FinishWeaponChange and 2675 a reload's end.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later, as published by the
# Free Software Foundation. Distributed WITHOUT ANY WARRANTY, without even implied
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
# This is conservatively classified as source-derived presentation code.
extends RefCounted
## Schedule the held firing frame and next idle from stats[IDLE_TIMER] for one gun.
## The view supplies clip lengths and owns playback. This clock affects presentation only.

## PM_WeaponIdle's re-arm and PM_Weapon's fire timer: `2500 + rand()%5000` (bg_pmove.c:2512, 2955).
const IDLE_PAUSE_BASE_MS := 2500
const IDLE_PAUSE_JITTER_MAX_MS := 4999
## The view's own rand(), never gameplay's; a reset replays it, so an idle's start is
## reproducible.
const COSMETIC_RNG_SEED := 1858
## `if(!addTime) addTime = 800;` (bg_pmove.c:2949-2950).
const NO_ADD_TIME_MS := 800

const FIRE_ACTION := "FIRE"
const ALT_FIRE_ACTION := "ALT_FIRE"

enum Phase {
	STOPPED, ## Nothing is due: a reload, a change of gun, or a weapon that never idles.
	IDLE_CLIP, ## The idle clip is playing; its pause is drawn when it ends.
	COUNTING, ## A fired frame or a played-out idle is held until the timer runs out.
}

var _idles := true
var _idle_ms := 0
var _fire_ms := 0
var _alt_fire_ms := 0
var _add_time_ms := 0
var _phase := Phase.STOPPED
var _remaining_ms := 0
var _random := RandomNumberGenerator.new()


## `animations` is a recipe's clip table, `add_time_ms` its `gameplay.add_time`, `idles` its
## registry `idle_animation`. A missing clip reads as length 0, as PM_AnimLength's empty row.
func configure(animations: Dictionary, add_time_ms: int, idles: bool) -> void:
	_idle_ms = _clip_length(animations, "IDLE")
	_fire_ms = _clip_length(animations, FIRE_ACTION)
	_alt_fire_ms = _clip_length(animations, ALT_FIRE_ACTION)
	_add_time_ms = add_time_ms
	_idles = idles


func reset(seed: int = COSMETIC_RNG_SEED) -> void:
	_random.seed = seed
	start_idle()


## PM_Weapon's shot (bg_pmove.c:2922-2955): the alternate's own length, or
## `fire_add_time_ms`, then the pause. FIRE's length even when another clip played, as
## the source has it.
func shot(alternate: bool) -> void:
	if not _idles:
		clear()
		return
	var add_time := _or_no_add_time(_alt_fire_ms) if alternate else fire_add_time_ms()
	_phase = Phase.COUNTING
	_remaining_ms = add_time + IDLE_PAUSE_BASE_MS + _next_jitter_ms()


## PM_Weapon's addTime for a normal shot (bg_pmove.c:2941-2950): FIRE's length plus the
## table's addTime, 800 when that comes to nothing.
func fire_add_time_ms() -> int:
	return _or_no_add_time(_fire_ms + _add_time_ms)


## PM_AnimLength(WP_ANIM_IDLE) of this weapon.
func idle_length_ms() -> int:
	return _idle_ms


## PM_WeaponIdle re-arms to `2500 + rand()%5000 + PM_AnimLength(IDLE)` at once
## (bg_pmove.c:2512); drawing the pause when the clip ends comes to the same moment, and a
## shot that cuts the clip short spends no draw.
func start_idle() -> void:
	if not _idles:
		clear()
		return
	_phase = Phase.IDLE_CLIP
	_remaining_ms = _idle_ms


## A reload (bg_pmove.c:2675) or a change of gun (:2166).
func clear() -> void:
	_phase = Phase.STOPPED
	_remaining_ms = 0


## Counts down (bg_pmove.c:3050-3052). Answers how far past the expiry this step went, or
## -1 while running or nothing is due. After an expiry nothing is due until the caller
## starts what comes next.
func advance(elapsed_ms: int) -> int:
	if _phase == Phase.STOPPED:
		return -1
	var left := maxi(elapsed_ms, 0)
	if _phase == Phase.IDLE_CLIP:
		var into_clip := mini(left, _remaining_ms)
		_remaining_ms -= into_clip
		left -= into_clip
		if _remaining_ms > 0:
			return -1
		_phase = Phase.COUNTING
		_remaining_ms = IDLE_PAUSE_BASE_MS + _next_jitter_ms()
	var into_pause := mini(left, _remaining_ms)
	_remaining_ms -= into_pause
	left -= into_pause
	if _remaining_ms > 0:
		return -1
	clear()
	return left


## True once a fire clip has played out and only its last frame is held (loopFrames 0,
## cg_players.c:1651-1660): the model is at rest though the action is still a fire.
func holds_fired_frame(action: String, clip_elapsed_ms: int) -> bool:
	if action == FIRE_ACTION:
		return clip_elapsed_ms >= _fire_ms
	if action == ALT_FIRE_ACTION:
		return clip_elapsed_ms >= _alt_fire_ms
	return false


func _next_jitter_ms() -> int:
	return _random.randi_range(0, IDLE_PAUSE_JITTER_MAX_MS)


static func _or_no_add_time(add_time: int) -> int:
	return add_time if add_time != 0 else NO_ADD_TIME_MS


## The recipe's `duration_ms` is BG_AnimLength of the row, held to it by
## `definition_validation_error`.
static func _clip_length(animations: Dictionary, action: String) -> int:
	var clip: Variant = animations.get(action, animations.get(action.to_lower(), null))
	return int((clip as Dictionary).get("duration_ms", 0)) if clip is Dictionary else 0
