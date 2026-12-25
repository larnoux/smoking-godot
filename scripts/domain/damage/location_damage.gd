# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived port of G_LocationDamage: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, game/g_combat.c:1230-1446,
# game/bg_public.h hit_locations (:1491-1512), game/bg_misc.c hit_info (:3411),
# qcommon/q_math.c vectoangles (:432) and AngleNormalize360/180 (:652/:664).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later; WITHOUT ANY
# WARRANTY.
extends RefCounted

const DamageRequest = preload("res://scripts/domain/damage/damage_request.gd")
const DamageResult = preload("res://scripts/domain/damage/damage_result.gd")

## G_LocationDamage: per-location factor, front/back, boiler plate, dynamite hand, final 0.8.
## `take` is a C `float`, so every product rounds to float32; that decides the
## `(int)(take+.5)` rounding at .5 boundaries.

# Aliases so the switch below reads like the source.
const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")
const NONE := HitLocations.NONE
const HEAD := HitLocations.HEAD
const NECK := HitLocations.NECK
const SHOULDER_R := HitLocations.SHOULDER_R
const UPPER_ARM_R := HitLocations.UPPER_ARM_R
const LOWER_ARM_R := HitLocations.LOWER_ARM_R
const HAND_R := HitLocations.HAND_R
const SHOULDER_L := HitLocations.SHOULDER_L
const UPPER_ARM_L := HitLocations.UPPER_ARM_L
const LOWER_ARM_L := HitLocations.LOWER_ARM_L
const HAND_L := HitLocations.HAND_L
const CHEST := HitLocations.CHEST
const STOMACH := HitLocations.STOMACH
const UPPER_LEG_R := HitLocations.UPPER_LEG_R
const LOWER_LEG_R := HitLocations.LOWER_LEG_R
const FOOT_R := HitLocations.FOOT_R
const UPPER_LEG_L := HitLocations.UPPER_LEG_L
const LOWER_LEG_L := HitLocations.LOWER_LEG_L
const FOOT_L := HitLocations.FOOT_L
const PELVIS := HitLocations.PELVIS
const COUNT := HitLocations.COUNT

## g_combat.c:1281-1372 (switch), indexed by location. Stored as float32 so each value is
## exactly the source's `f` literal (2.6f is 2.5999999046...).
const MULTIPLIER: PackedFloat32Array = [
	5.5,  # HEAD         :1283
	2.8,  # NECK         :1286
	2.0,  # SHOULDER_R   :1290
	1.0,  # UPPER_ARM_R  :1308
	1.0,  # LOWER_ARM_R  :1308
	1.0,  # HAND_R       :1300 (unless it holds dynamite)
	2.0,  # SHOULDER_L   :1290
	1.0,  # UPPER_ARM_L  :1308
	1.0,  # LOWER_ARM_L  :1308
	1.0,  # HAND_L       :1308
	2.6,  # CHEST        :1329 (unless boiler plate)
	2.0,  # STOMACH      :1350 (unless boiler plate)
	1.5,  # UPPER_LEG_R  :1359
	1.5,  # LOWER_LEG_R  :1359
	1.2,  # FOOT_R       :1367
	1.5,  # UPPER_LEG_L  :1359
	1.5,  # LOWER_LEG_L  :1359
	1.2,  # FOOT_L       :1367
	2.0,  # PELVIS       :1353
]
## `take *= 0.8f`, applied to every located hit that reaches the end (:1431).
const FINAL_FACTOR := 0.8

## hit_info[].hit_part (bg_misc.c:3411).
const PART_NONE := HitLocations.PART_NONE
const PART_HEAD := HitLocations.PART_HEAD
const PART_UPPER := HitLocations.PART_UPPER
const PART_LOWER := HitLocations.PART_LOWER

## bg_public.h:1440-1441.
const LOCATION_FRONT := 0x400
const LOCATION_BACK := 0x800
## g_combat.c:1272 `fabs(impactRotation) > 70` is the front.
const FRONT_THRESHOLD_DEGREES := 70

## Storing into it rounds exactly as a C `float` store does.
static var _f32_slot: PackedFloat32Array = [0.0]


static func is_valid(location: int) -> bool:
	return HitLocations.is_valid(location)


static func multiplier(location: int) -> float:
	return MULTIPLIER[location] if is_valid(location) else 1.0


static func part(location: int) -> int:
	return HitLocations.part_of(location)


## g_combat.c:1257-1275. Both yaws truncate to int; AngleNormalize180's 65536-step
## quantisation makes 71 behave as 70, so the back arc is |d| <= 71 deg.
static func impact_direction(victim_origin: Vector3, hit_point: Vector3, victim_view_yaw: float) -> int:
	var path: Vector3 = victim_origin - hit_point
	var client_rotation: int = int(victim_view_yaw)
	var bullet_rotation: int = int(_vectoangles_yaw(f32(path.x), f32(path.y)))
	var impact_rotation: int = absi(client_rotation - bullet_rotation)
	impact_rotation = impact_rotation % 360
	impact_rotation = int(_angle_normalize_180(float(impact_rotation)))
	return LOCATION_FRONT if absi(impact_rotation) > FRONT_THRESHOLD_DEGREES else LOCATION_BACK


## q_math.c:432 vectoangles, yaw only, float32 result.
static func _vectoangles_yaw(x: float, y: float) -> float:
	if x == 0.0 and y == 0.0:
		return 0.0
	var yaw: float
	if x != 0.0:
		yaw = f32(atan2(y, x) * 180.0 / PI)
	elif y > 0.0:
		yaw = 90.0
	else:
		yaw = 270.0
	if yaw < 0.0:
		yaw = f32(yaw + 360.0)
	return yaw


## q_math.c:652/664.
static func _angle_normalize_180(angle: float) -> float:
	var normalized: float = f32((360.0 / 65536.0) * float(int(angle * (65536.0 / 360.0)) & 65535))
	if normalized > 180.0:
		normalized = f32(normalized - 360.0)
	return normalized


## g_combat.c:1311-1327, 1332-1348: any remaining plate swallows the whole hit and loses
## `take*4` (float subtract, int truncation, floor 0); Sharps ignores it. -1: no plate acts.
static func boiler_plate_armor_after(armor: int, take: float, sharps: bool) -> int:
	if armor == 0 or sharps:
		return -1
	return maxi(0, int(f32(float(armor) - f32(take * 4.0))))


## `take` is G_Damage's float after min-1. Fills `result` and returns the new take.
static func apply(take: float, request: DamageRequest, armor: int, result: DamageResult) -> float:
	var location: int = request.location
	result.located = true
	result.location = location
	# :1253 "If we're not damaging them, why are we here?"
	if take == 0.0:
		return 0.0
	result.direction = impact_direction(request.victim_origin, request.hit_point, request.victim_view_yaw)
	var sharps: bool = request.weapon_id == "wp_sharps"
	var knife: bool = request.weapon_id == "wp_knife"
	var factor: float = multiplier(location)
	match location:
		HAND_R:
			# :1292-1303 the gun does no damage; the stick goes off at the point.
			if request.victim_holds_dynamite and not knife:
				result.dynamite_explodes = true
				result.explode_point = request.hit_point
				result.multiplier = 0.0
				return 0.0
		CHEST, STOMACH:
			var after: int = boiler_plate_armor_after(armor, take, sharps)
			if after >= 0:
				result.boiler_plate = true
				result.armor_after = after
				result.multiplier = 0.0
				return 0.0
		UPPER_LEG_R, LOWER_LEG_R, UPPER_LEG_L, LOWER_LEG_L, FOOT_R, FOOT_L:
			result.slows_movement = true
	result.multiplier = factor
	take = f32(take * factor)
	# :1431 "reduce damage"
	return f32(take * f32(FINAL_FACTOR))


## The storage type of the source's `take` and `damage`.
static func f32(value: float) -> float:
	_f32_slot[0] = value
	return _f32_slot[0]
