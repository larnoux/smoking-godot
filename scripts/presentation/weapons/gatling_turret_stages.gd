# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_players.c:2909-3228 CG_Turret (tripod frames, part visibility and
# the g_mag_v build frames); code/game/bg_public.h:78-79 TRIPOD_TIME/STAGE_TIME.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## What a Gatling looks like while it is built up or packed: pure timings on the
## host's phase and the milliseconds spent in it. Presentation only.
##
## CG_Turret works from `time2`, the time the build ends; packing negates the clock,
## so a pack plays the build backwards. Both reduce to `remaining_ms`.
##
##   tripod     folds out over the first TRIPOD_TIME (frame 21 closed -> 0 open)
##   middle     hidden in first person until half the tripod time has passed
##   magazine   hidden until one stage after the tripod
##   g_mag_v    frame 40 until two stages remain, then 41 -> 0 (it slides home)

const GatlingMount = preload("res://scripts/domain/weapons/gatling_mount_rules.gd")
const TRIPOD_FRAMES: int = 21
const MAG_FRAMES: int = 41
## g_gravity (g_main.c default, units/s^2) and LaunchGatling's trTime head start
## ("move a bit on the very first frame", g_sg_utils.c:513).
const GRAVITY_UNITS: float = 800.0
const FALL_HEAD_START_MS: int = 50


## Milliseconds still to go before the gun stands built; 0 for a built gun.
static func remaining_ms(phase: String, phase_ms: int) -> int:
	match phase:
		"building":
			return clampi(GatlingMount.BUILD_MS - phase_ms, 0, GatlingMount.BUILD_MS)
		"packing":
			return clampi(phase_ms, 0, GatlingMount.BUILD_MS)
	return 0


## Whether the source is staging the gun at all (`time2` set).
static func staged(phase: String) -> bool:
	return phase == "building" or phase == "packing"


static func tripod_frame(phase: String, phase_ms: int) -> int:
	if not staged(phase):
		return 0
	var remaining: int = remaining_ms(phase, phase_ms)
	if remaining > GatlingMount.TRIPOD_MS + 4 * GatlingMount.STAGE_MS:
		return TRIPOD_FRAMES
	if remaining < 4 * GatlingMount.STAGE_MS:
		return 0
	var delta: int = GatlingMount.TRIPOD_MS + 4 * GatlingMount.STAGE_MS - remaining
	var pos: float = float(delta) * float(TRIPOD_FRAMES) / float(GatlingMount.TRIPOD_MS)
	return maxi(0, TRIPOD_FRAMES - int(pos - 0.5))


## The middle part, head, barrels and crank.
static func middle_visible(phase: String, phase_ms: int, viewer_first_person: bool) -> bool:
	if not staged(phase) or not viewer_first_person:
		return true
	return float(remaining_ms(phase, phase_ms)) <= float(4 * GatlingMount.STAGE_MS) + float(GatlingMount.TRIPOD_MS) * 0.5


## The magazine, and with it the gunner's hand and the muzzle flash.
static func magazine_visible(phase: String, phase_ms: int) -> bool:
	if not staged(phase):
		return true
	return remaining_ms(phase, phase_ms) <= 3 * GatlingMount.STAGE_MS


## The g_mag_v frame the gunner sees in first person while the gun is staged, or
## -1 once it stands (then the gunner's reload, or the plain magazine, is shown).
static func first_person_magazine_frame(phase: String, phase_ms: int) -> int:
	if not staged(phase):
		return -1
	var remaining: int = remaining_ms(phase, phase_ms)
	if remaining > 2 * GatlingMount.STAGE_MS:
		return MAG_FRAMES - 1
	if remaining <= 0:
		return -1
	var delta: int = 2 * GatlingMount.STAGE_MS - remaining
	var pos: float = float(delta) * float(MAG_FRAMES) / float(2 * GatlingMount.STAGE_MS)
	return maxi(0, MAG_FRAMES - int(pos + 0.5))


## Metres above its resting place: TR_GRAVITY from `drop` metres up, 50 ms ahead
## (LaunchGatling, g_sg_utils.c:500-513). The host keeps the gun at rest; the fall
## is presentation only, and its bounce is not drawn.
static func fall_height(phase: String, phase_ms: int, drop: float) -> float:
	if phase != "building" or drop <= 0.0:
		return 0.0
	var seconds: float = float(phase_ms + FALL_HEAD_START_MS) / 1000.0
	return maxf(0.0, drop - 0.5 * GRAVITY_UNITS / 32.0 * seconds * seconds)
