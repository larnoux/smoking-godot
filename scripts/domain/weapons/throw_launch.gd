# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived launch and trajectory rules: Smokin' Guns v1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_weapon.c
# (weapon_knife_fire 153-161, weapon_dynamite_fire 1398-1423,
# weapon_molotov_fire 1431-1456, CalcMuzzlePointOrigin 1888-1905,
# FireWeapon 1985-1987), g_missile.c (fire_knife 1258-1294, fire_dynamite
# 1385-1454, fire_molotov 1456-1497, MISSILE_PRESTEP_TIME 27), bg_misc.c
# (BG_EvaluateTrajectory 2601-2616, BG_EvaluateTrajectoryDelta 2656-2671,
# BG_ModifyEyeAngles 3231-3284, BG_SetWhiskeyDrop 3346-3358), bg_public.h:41
# (DEFAULT_GRAVITY 900 under SMOKINGUNS), q_shared.h:582 (SnapVector).
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2000-2003 Iron Claw
# Interactive; Copyright (C) 2005-2012 Smokin' Guns. GNU GPL version 2 or later;
# WITHOUT ANY WARRANTY. See docs/PROVENANCE.md.
extends RefCounted
## The launch of a thrown knife, dynamite or Molotov, in legacy units (Z up; degrees as PITCH,
## YAW, ROLL, pitch positive looking down). `launch` answers the trajectory exactly as the
## original server put it in the entity state, so it compares field by field with captures.
## The source's two world queries are injected callables; without them, the open-air answer.

const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

## g_missile.c:27. SG adds it (trTime = level.time + 50, g_missile.c:1287/1446/1482)
## where Quake subtracts it: the missile holds its base for its first 50 ms.
const MISSILE_PRESTEP_TIME_MS: int = 50
## g_weapon.c:158 (knife) and 1422/1455 (dynamite, Molotov).
const SPEEDS: Dictionary = {"wp_knife": 1200.0, "wp_dynamite": 700.0, "wp_molotov": 700.0}
## g_weapon.c:1403/1436: extra vertical component before normalizing.
const EXPLOSIVE_UP_BIAS: float = 0.1
## g_weapon.c:1417/1450: the start-solid nudge step along the throw direction.
const START_SOLID_STEP: float = 0.3
## g_weapon.c:1407-1408: the explosives' start-solid test box.
const START_SOLID_HALF_EXTENT: float = 8.0
## The source loops until free; the port stops after this many steps (300 units).
const START_SOLID_MAX_STEPS: int = 1000
## bg_misc.c:3240-3270: BG_ModifyEyeAngles traces a 5-unit box scaled by 1.3.
const EYE_BOX_HALF_EXTENT: float = 5.0 * 1.3
## bg_misc.c:3243 and 3262: the eye rises 3 units and moves pitch/3.5 flat-forward.
const EYE_RISE: float = 3.0
const EYE_PITCH_DIVISOR: float = 3.5
## bg_misc.c:3353: a whiskey drop leaves at 180 units/s along its byte direction.
const WHISKEY_DROP_SPEED: float = 180.0
## bg_misc.c:3349: a whiskey drop starts 8 units off the broken bottle's plane.
const WHISKEY_DROP_OFFSET: float = 8.0

const TR_STATIONARY := "TR_STATIONARY"
const TR_LINEAR := "TR_LINEAR"
const TR_GRAVITY := "TR_GRAVITY"
const TR_GRAVITY_LOW := "TR_GRAVITY_LOW"
const TR_GRAVITY_LOW2 := "TR_GRAVITY_LOW2"


## q_shared.h:582 SnapVector: a C (int) cast, which truncates toward zero.
static func snap(v: Vector3) -> Vector3:
	return Vector3(float(int(v.x)), float(int(v.y)), float(int(v.z)))


## q_math.c AngleVectors, forward only: (cp*cy, cp*sy, -sp).
static func forward_of(viewangles: Vector3) -> Vector3:
	var pitch := deg_to_rad(viewangles.x)
	var yaw := deg_to_rad(viewangles.y)
	return Vector3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), -sin(pitch))


## q_math.c AngleNormalize360: quantized to a 16-bit short turn.
static func angle_normalize_360(angle: float) -> float:
	return (360.0 / 65536.0) * float(int(angle * (65536.0 / 360.0)) & 65535)


## q_math.c AngleNormalize180.
static func angle_normalize_180(angle: float) -> float:
	var normalized := angle_normalize_360(angle)
	return normalized - 360.0 if normalized > 180.0 else normalized


## The usercmd round trip of every ps.viewangles: ANGLE2SHORT (truncating), then SHORT2ANGLE
## of the signed short. Idempotent, so captured angles pass through unchanged.
static func quantize_angle(angle: float) -> float:
	var short := int(angle * (65536.0 / 360.0)) & 65535
	if short >= 32768:
		short -= 65536
	return float(short) * (360.0 / 65536.0)


static func quantize_viewangles(viewangles: Vector3) -> Vector3:
	return Vector3(quantize_angle(viewangles.x), quantize_angle(viewangles.y), quantize_angle(viewangles.z))


## BG_ModifyEyeAngles before its solid check: the point the eye box is traced to.
## `eye` is ps.origin + viewheight.
static func modified_eye_target(eye: Vector3, viewangles: Vector3) -> Vector3:
	var pitch := angle_normalize_180(viewangles.x)
	var flat := forward_of(Vector3(0.0, angle_normalize_180(viewangles.y), 0.0))
	return eye + Vector3(0.0, 0.0, EYE_RISE) + flat * (pitch / EYE_PITCH_DIVISOR)


## CalcMuzzlePointOrigin under SMOKINGUNS: the eye moved by G_ModifyEyeAngles (no Quake +14
## forward), then SnapVector. `eye_clip(start, end) -> Vector3` ends the 13-unit CONTENTS_SOLID
## box trace from the unmodified eye to the modified one.
static func muzzle_point(origin: Vector3, viewheight: float, viewangles: Vector3, eye_clip: Callable = Callable()) -> Vector3:
	return launch(origin, viewheight, viewangles, Vector3.ZERO, "wp_knife", eye_clip).muzzle


## The normalized throw direction: AngleVectors(ps.viewangles) forward, with the
## explosives' +0.1 vertical bias (g_weapon.c:1403/1436). The knife has none.
static func throw_direction(viewangles: Vector3, weapon_id: String) -> Vector3:
	var forward := forward_of(viewangles)
	if weapon_id != "wp_knife":
		forward.z += EXPLOSIVE_UP_BIAS
	return forward.normalized()


## The arguments are ps's, legacy; `origin` is the box middle, 24 units above the feet.
## `start_solid(point) -> bool` is the explosives' 16-unit MASK_SOLID box test. Answers
## {trType, trBase, trDelta, trTime_offset_ms, trTime, muzzle, direction, speed, nudges};
## trTime equals trTime_offset_ms, from when the throw was processed (level.time).
static func launch(origin: Vector3, viewheight: float, viewangles: Vector3, velocity: Vector3, weapon_id: String, eye_clip: Callable = Callable(), start_solid: Callable = Callable()) -> Dictionary:
	var start := origin + Vector3(0.0, 0.0, viewheight)
	var eye := modified_eye_target(start, viewangles)
	if eye_clip.is_valid():
		eye = eye_clip.call(start, eye)
	return launch_from_eye(eye, viewangles, velocity, weapon_id, start_solid)


## From an eye already through BG_ModifyEyeAngles (such as cgame's reported view position):
## SnapVector of it, then the weapon's own rules.
static func launch_from_eye(eye: Vector3, viewangles: Vector3, velocity: Vector3, weapon_id: String, start_solid: Callable = Callable()) -> Dictionary:
	var muzzle := snap(eye)
	var direction := throw_direction(viewangles, weapon_id)
	var speed: float = float(SPEEDS.get(weapon_id, 0.0))
	var base := muzzle
	var nudges := 0
	if weapon_id != "wp_knife" and start_solid.is_valid():
		while nudges < START_SOLID_MAX_STEPS and bool(start_solid.call(base)):
			base += direction * START_SOLID_STEP
			nudges += 1
	# fire_*: VectorScale(dir, speed, trDelta); SnapVector(trDelta).
	var delta := snap(direction * speed)
	if weapon_id == "wp_knife":
		# weapon_knife_fire adds ps.velocity after the snap: fractional parts stay.
		delta += velocity
	return {
		"trType": TR_GRAVITY, "trBase": base, "trDelta": delta,
		"trTime_offset_ms": MISSILE_PRESTEP_TIME_MS, "trTime": MISSILE_PRESTEP_TIME_MS,
		"muzzle": muzzle, "direction": direction, "speed": speed, "nudges": nudges,
		"weapon_id": weapon_id,
	}


## BG_SetWhiskeyDrop: a drop from a broken Molotov. `dir` is the ByteToDir unit
## vector, `at_ms` the level.time the bottle broke (sprotz trTime = level.time).
static func whiskey_drop(impact: Vector3, normal: Vector3, dir: Vector3, at_ms: int = 0) -> Dictionary:
	return {"trType": TR_GRAVITY_LOW2, "trBase": impact + normal * WHISKEY_DROP_OFFSET, "trDelta": dir * WHISKEY_DROP_SPEED, "trTime": at_ms}


## BG_EvaluateTrajectory's position acceleration: result[2] -= k * G * t^2, k 0.5/0.3/0.4,
## returned as 2k*G. `trajectory_gravity` is DEFAULT_GRAVITY (bg_public.h:41; 800 in base
## Quake), set from `[world] trajectory_gravity`; by default the original's 900.
static func position_gravity(tr_type: String, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> float:
	match tr_type:
		TR_GRAVITY: return trajectory_gravity
		TR_GRAVITY_LOW: return 0.6 * trajectory_gravity
		TR_GRAVITY_LOW2: return 0.8 * trajectory_gravity
	return 0.0


## The acceleration BG_EvaluateTrajectoryDelta applies to the velocity. For the
## LOW kinds it disagrees with the position (G/2 vs 0.6G, G/1.5 vs 0.8G); that
## inconsistency is the source's and is kept.
static func velocity_gravity(tr_type: String, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> float:
	match tr_type:
		TR_GRAVITY: return trajectory_gravity
		TR_GRAVITY_LOW: return trajectory_gravity / 2.0
		TR_GRAVITY_LOW2: return trajectory_gravity / 1.5
	return 0.0


## BG_EvaluateTrajectory for the kinds a thrown weapon uses. `at_ms` is on the
## same clock as tr.trTime.
static func evaluate(tr: Dictionary, at_ms: int, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> Vector3:
	var base: Vector3 = tr.get("trBase", Vector3.ZERO)
	var type: String = str(tr.get("trType", TR_STATIONARY))
	if type == TR_STATIONARY:
		return base
	var delta: Vector3 = tr.get("trDelta", Vector3.ZERO)
	var seconds := float(at_ms - int(tr.get("trTime", 0))) * 0.001
	var result := base + delta * seconds
	result.z -= 0.5 * position_gravity(type, trajectory_gravity) * seconds * seconds
	return result


## BG_EvaluateTrajectoryDelta, the velocity at `at_ms`.
static func evaluate_delta(tr: Dictionary, at_ms: int, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> Vector3:
	var type: String = str(tr.get("trType", TR_STATIONARY))
	if type == TR_STATIONARY:
		return Vector3.ZERO
	var result: Vector3 = tr.get("trDelta", Vector3.ZERO)
	var seconds := float(at_ms - int(tr.get("trTime", 0))) * 0.001
	result.z -= velocity_gravity(type, trajectory_gravity) * seconds
	return result
