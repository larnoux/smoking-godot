# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# game/bg_pmove.c:1156-1317 (PM_CrashLand), 1710-1863 (PM_Footsteps); cgame/cg_view.c:453-632
# (CG_OffsetFirstPersonView), 861-864; cgame/cg_weapons.c:1060-1131 (CG_CalculateWeaponPosition);
# cgame/cg_main.c:373-382 (view cvar defaults). The SMOKINGUNS branches.
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Advance bob only for display. Convert Quake units at 1/32 m each and PITCH/YAW/ROLL
## degrees to Godot x/y/z with pitch and roll negated.

## PM_Footsteps' bob rates, in cycle steps per millisecond: `bobmove = 0.5;` ducked (bg_pmove.c:1783).
const BOBMOVE_DUCKED: float = 0.5
## `bobmove = 0.4f; // faster speeds bob faster` (bg_pmove.c:1804), BUTTON_WALKING up.
const BOBMOVE_RUN: float = 0.4
## `bobmove = 0.3f; // walking bobs slow` (bg_pmove.c:1827), BUTTON_WALKING held.
const BOBMOVE_WALK: float = 0.3
## Not trying to move and slower than this: `bobCycle = 0` (bg_pmove.c:1745-1746).
const RESET_SPEED: float = 5.0
## `(int)( old + bobmove * pml.msec ) & 255` (bg_pmove.c:1843).
const CYCLE_MASK: int = 255

## The gun (cg_weapons.c:1076-1090): roll and yaw follow the leg's sign, pitch does not.
const GUN_ROLL_SCALE: float = 0.005  # cg_weapons.c:1083
const GUN_YAW_SCALE: float = 0.01  # cg_weapons.c:1084
const GUN_PITCH_SCALE: float = 0.005  # cg_weapons.c:1085
## `cg.bobfracsin*0.5f` units along the entity's normalised velocity (cg_weapons.c:1088-1090, SMOKINGUNS).
const GUN_PUSH_UNITS: float = 0.5
## A port rule, u/s: the drawn gun takes the whole push from here, fading to 0 at `RESET_SPEED`.
## A flat walk (101) and crouched run (100) keep the source's push.
const PUSH_FULL_SPEED: float = 100.0
## The idle drift: `scale = cg.xyspeed + 40; fracsin = sin( cg.time * 0.001 )`, then
## `scale * fracsin * 0.01` on ROLL, YAW and PITCH (cg_weapons.c:1113-1122).
const DRIFT_BASE_SPEED: float = 40.0
const DRIFT_TIME_SCALE: float = 0.001
const DRIFT_SCALE: float = 0.01
## The SMOKINGUNS pitch pose (cg_weapons.c:1060-1061, 1120-1129): the gun's pitch gets
## `refdefViewAngles[PITCH] / ANGLE_REDUCTION` more, and the hand goes `MAX_WP_DISTANCE *
## (|pitch| / 90)` units along the unbobbed view forward.
const ANGLE_REDUCTION: float = 30.0
const MAX_WP_DISTANCE: float = 0.75

## The view (cg_view.c:520-567). The original's view does not bob: all five cvars are 0 in the
## shipped game; the formulas below take other values.
const SG_BOBPITCH: float = 0.0  # cg_main.c:381, CVAR_CHEAT
const SG_BOBROLL: float = 0.0  # cg_main.c:382, CVAR_CHEAT
const SG_BOBUP: float = 0.0  # cg_main.c:380, CVAR_CHEAT
const SG_RUNPITCH: float = 0.0  # smokinguns/default.cfg:144 (cg_main.c:373 says 0.002)
const SG_RUNROLL: float = 0.0  # smokinguns/default.cfg:143 (cg_main.c:374 says 0.005)
## `speed = cg.xyspeed > 200 ? cg.xyspeed : 200` (cg_view.c:532).
const VIEW_MIN_SPEED: float = 200.0
## `delta *= 3; // crouching` on the bob pitch and roll (cg_view.c:535-540).
const VIEW_DUCK_FACTOR: float = 3.0
## `if (bob > 6) bob = 6` (cg_view.c:561-563), units.
const VIEW_BOB_UP_MAX: float = 6.0

## `ps->bobCycle`, 0..255.
var cycle: int = 0


## One PM_Footsteps pass of `pml.msec`, from the state after the move: `xyspeed` in units a
## second (bg_pmove.c:1719-1720), `move_input` forwardmove or rightmove (on a ladder also
## upmove). Float32 products, as the source rounds them. A moving climber holds the cycle:
## the source adds an uninitialised `bobmove` there (:1779-1782, :1843).
func step(msec: int, xyspeed: float, on_ground: bool, on_ladder: bool, move_input: bool, ducked: bool, walking: bool) -> int:
	if not on_ground and not on_ladder:
		# :1729-1735 airborne leaves the position in the cycle intact, but does not advance it.
		return cycle
	if not move_input:
		# :1742-1764 not trying to move: back to the start of the cycle once nearly stopped.
		if xyspeed < RESET_SPEED:
			cycle = 0
		return cycle
	if on_ladder:
		return cycle
	var bobmove: float = BOBMOVE_DUCKED if ducked else (BOBMOVE_WALK if walking else BOBMOVE_RUN)
	var rate: float = _f32(bobmove)
	var advanced: float = _f32(float(cycle) + _f32(rate * float(msec)))
	cycle = int(advanced) & CYCLE_MASK
	return cycle


## PM_CrashLand's last line, `pm->ps->bobCycle = 0` (bg_pmove.c:1316), when
## `crash_land_resets` says the landing gets there.
func land() -> void:
	cycle = 0


## Whether `delta` (bg_pmove.c:1205-1219, before the water reduction) reaches :1316: not fully
## under water (:1241-1245), and at least 1 after waist-deep quarters and shallow halves it
## (:1247-1256).
static func crash_land_resets(delta: float, water_level: int) -> bool:
	if water_level >= 3:
		return false
	var reduced: float = delta
	if water_level == 2:
		reduced *= 0.25
	elif water_level == 1:
		reduced *= 0.5
	return reduced >= 1.0


## `cg.bobcycle = ( ps->bobCycle & 128 ) >> 7` (cg_view.c:861): 0 on one leg, 1 on the other.
static func leg(bob_cycle: int) -> int:
	return (bob_cycle & 128) >> 7


## `cg.bobfracsin = fabs( sin( ( ps->bobCycle & 127 ) / 127.0 * M_PI ) )` (cg_view.c:862).
static func fracsin(bob_cycle: int) -> float:
	return absf(sin(float(bob_cycle & 127) / 127.0 * PI))


## The same two on a cycle drawn between ticks: `phase` in 0..256, its whole part the source's
## cycle. Equal to `leg` and `fracsin` on a whole `phase`.
static func leg_at(phase: float) -> int:
	return leg(int(floorf(phase)) & CYCLE_MASK)


static func fracsin_at(phase: float) -> float:
	var whole: float = floorf(phase)
	var within: float = float(int(whole) & 127) + (phase - whole)
	return absf(sin(within / 127.0 * PI))


## The gun's turn from the bob, Quake degrees `Vector3(PITCH, YAW, ROLL)` added to the view's
## angles (cg_weapons.c:1075-1085): `scale = ±xyspeed` by the leg, ROLL `scale * bobfracsin *
## 0.005`, YAW `scale * bobfracsin * 0.01`, PITCH `xyspeed * bobfracsin * 0.005`.
static func gun_bob_angles(xyspeed: float, bob_fracsin: float, bob_leg: int) -> Vector3:
	var scale: float = -xyspeed if (bob_leg & 1) != 0 else xyspeed
	return Vector3(
		xyspeed * bob_fracsin * GUN_PITCH_SCALE,
		scale * bob_fracsin * GUN_YAW_SCALE,
		scale * bob_fracsin * GUN_ROLL_SCALE
	)


## At `cg.time`, Quake degrees `Vector3(PITCH, YAW, ROLL)` (cg_weapons.c:1112-1122). The pitch pose
## beside it needs the view's pitch, which only the drawing side knows (`gun_pitch_pose_angle`).
static func gun_drift_angles(xyspeed: float, time_ms: float) -> Vector3:
	var drift: float = (xyspeed + DRIFT_BASE_SPEED) * sin(time_ms * DRIFT_TIME_SCALE) * DRIFT_SCALE
	return Vector3(drift, drift, drift)


## `cg.refdefViewAngles[PITCH] / ANGLE_REDUCTION` (cg_weapons.c:1068, 1120-1122), positive
## looking down; signed. Not a bob: the "Gun bob" setting leaves it on.
static func gun_pitch_pose_angle(view_pitch: float) -> float:
	return view_pitch / ANGLE_REDUCTION


## Units along the UNBOBBED view forward, whichever way the player looks (cg_weapons.c:1125-1129).
static func gun_pitch_pose_forward_units(view_pitch: float) -> float:
	return MAX_WP_DISTANCE * (absf(view_pitch) / 90.0)


## A port rule (the original has no iron sights): raised sights stay on the shot line, so the
## pitch pose fades out on the sights' own blend.
static func gun_pitch_pose_share(sight_blend: float) -> float:
	return 1.0 - clampf(sight_blend, 0.0, 1.0)


## Along the last snapshot's velocity, normalised; zero at rest (cg_weapons.c:1088-1090).
static func gun_push_units(bob_fracsin: float) -> float:
	return bob_fracsin * GUN_PUSH_UNITS


## A port rule: the source's push drops to 0 in one frame when the cycle resets after a slide,
## a visible jump; this fade reaches 0 exactly at that reset.
static func gun_push_speed_share(xyspeed: float) -> float:
	return clampf((xyspeed - RESET_SPEED) / (PUSH_FULL_SPEED - RESET_SPEED), 0.0, 1.0)


## Quake degrees `Vector3(PITCH, 0, ROLL)` (cg_view.c:520-543); `forward_speed` and
## `right_speed` along the view's axes, units a second. Zero on the original's values.
static func view_angles(forward_speed: float, right_speed: float, xyspeed: float, bob_fracsin: float, bob_leg: int, ducked: bool,
		bobpitch: float = SG_BOBPITCH, bobroll: float = SG_BOBROLL, runpitch: float = SG_RUNPITCH, runroll: float = SG_RUNROLL) -> Vector3:
	var pitch: float = forward_speed * runpitch
	var roll: float = -right_speed * runroll
	var speed: float = maxf(xyspeed, VIEW_MIN_SPEED)
	var bob_pitch: float = bob_fracsin * bobpitch * speed
	var bob_roll: float = bob_fracsin * bobroll * speed
	if ducked:
		bob_pitch *= VIEW_DUCK_FACTOR
		bob_roll *= VIEW_DUCK_FACTOR
	if (bob_leg & 1) != 0:
		bob_roll = -bob_roll
	return Vector3(pitch + bob_pitch, 0.0, roll + bob_roll)


## Units (cg_view.c:559-565). Zero on the original's value.
static func view_bob_up(xyspeed: float, bob_fracsin: float, bobup: float = SG_BOBUP) -> float:
	return minf(bob_fracsin * xyspeed * bobup, VIEW_BOB_UP_MAX)


## Single precision, as the source's `float` arithmetic rounds (`Vector2` holds float32).
static func _f32(value: float) -> float:
	return Vector2(value, 0.0).x
