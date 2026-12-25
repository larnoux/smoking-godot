# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived port of Smokin' Guns 1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: game/g_combat.c G_RadiusDamage
# (2161-2223) and CanDamage (2062-2154), game/g_missile.c G_ExplodeMissile
# (103-131), SetWhiskeyPool (441-481) and fire_dynamite (1396-1404),
# game/bg_misc.c playerMins/playerMaxs (31-32), game/bg_pmove.c PM_CheckDuck
# (1640-1695) and server/sv_world.c SV_LinkEntity's one-unit absbox pad.
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2012 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The source's radius damage, in legacy units and source axes (z up). Line of sight is
## the caller's `trace` callable.

const LocationDamage = preload("res://scripts/domain/damage/location_damage.gd")

## SV_LinkEntity widens every absmin/absmax by one unit ("because movement is
## clipped an epsilon away from an actual edge"); G_RadiusDamage measures to it.
const ABSBOX_PAD := 1.0
## CanDamage's four fall-back traces aim 15 units off the midpoint in x and y.
const CORNER_OFFSET := 15.0
## G_RadiusDamage pushes the knockback direction 24 units up (g_combat.c:2214).
const KNOCK_LIFT := 24.0
## bg_misc.c playerMins/playerMaxs, with PM_CheckDuck's MAXS_Z - 16 crouched.
const PLAYER_MINS := Vector3(-14.0, -14.0, -24.0)
const PLAYER_MAXS := Vector3(14.0, 14.0, 28.0)
const PLAYER_CROUCH_MAXS_Z := 12.0
## fire_dynamite's (-8,-8,-1)/(8,8,8) and SetWhiskeyPool's +-30 box.
const DYNAMITE_MINS := Vector3(-8.0, -8.0, -1.0)
const DYNAMITE_MAXS := Vector3(8.0, 8.0, 8.0)
const POOL_HALF_EXTENT := 30.0


## G_ExplodeMissile snaps the evaluated origin (SnapVector truncates).
static func snap(origin: Vector3) -> Vector3:
	return Vector3(float(int(origin.x)), float(int(origin.y)), float(int(origin.z)))


static func absbox(origin: Vector3, mins: Vector3, maxs: Vector3) -> AABB:
	var low := origin + mins - Vector3.ONE * ABSBOX_PAD
	return AABB(low, (maxs - mins) + Vector3.ONE * (2.0 * ABSBOX_PAD))


static func player_absbox(origin: Vector3, crouched: bool = false) -> AABB:
	var maxs := PLAYER_MAXS
	if crouched:
		maxs.z = PLAYER_CROUCH_MAXS_Z
	return absbox(origin, PLAYER_MINS, maxs)


static func dynamite_absbox(origin: Vector3) -> AABB:
	return absbox(origin, DYNAMITE_MINS, DYNAMITE_MAXS)


static func pool_absbox(origin: Vector3) -> AABB:
	return absbox(origin, -Vector3.ONE * POOL_HALF_EXTENT, Vector3.ONE * POOL_HALF_EXTENT)


## g_combat.c:2193-2204: the distance from `origin` to the nearest point of the
## box (0 inside it).
static func box_distance(origin: Vector3, box: AABB) -> float:
	var low := box.position
	var high := box.end
	var v := Vector3.ZERO
	for axis: int in 3:
		if origin[axis] < low[axis]:
			v[axis] = low[axis] - origin[axis]
		elif origin[axis] > high[axis]:
			v[axis] = origin[axis] - high[axis]
	return LocationDamage.f32(v.length())


## g_combat.c:2172-2210: `(int)points`, or -1 out of range (dist >= radius); a radius below
## 1 is 1. The game runs as a QVM, where every step rounds to float32:
## 600 * (1 - 43/200) is 470, not 471.
static func points(damage: float, distance: float, radius: float) -> int:
	var r := maxf(radius, 1.0)
	if distance >= r:
		return -1
	var value: float = LocationDamage.f32(LocationDamage.f32(damage) * LocationDamage.f32(1.0 - LocationDamage.f32(distance / r)))
	return int(value)


## CanDamage. `trace.call(from, to, midpoint: bool) -> bool`: a MASK_SOLID line passes. The
## midpoint first, where a line stopped by the target itself also passes; then four corners
## 15 units off in x and y, which must be clear. Answers the passing trace, 1..5, or 0.
static func can_damage_trace(origin: Vector3, box: AABB, trace: Callable) -> int:
	var midpoint := box.get_center()
	if bool(trace.call(origin, midpoint, true)):
		return 1
	var corners := [Vector3(CORNER_OFFSET, CORNER_OFFSET, 0.0), Vector3(CORNER_OFFSET, -CORNER_OFFSET, 0.0),
		Vector3(-CORNER_OFFSET, CORNER_OFFSET, 0.0), Vector3(-CORNER_OFFSET, -CORNER_OFFSET, 0.0)]
	for index: int in corners.size():
		if bool(trace.call(origin, midpoint + corners[index], false)):
			return index + 2
	return 0


static func can_damage(origin: Vector3, box: AABB, trace: Callable) -> bool:
	return can_damage_trace(origin, box, trace) > 0


## g_combat.c:2212-2215: the knockback direction handed to G_Damage (it
## normalises it), from the blast to the target's origin, lifted 24 units.
static func knock_direction(origin: Vector3, target_origin: Vector3) -> Vector3:
	var dir := target_origin - origin
	dir.z += KNOCK_LIFT
	return dir.normalized() if not dir.is_zero_approx() else Vector3.ZERO


## One entity's share of a blast: `{damage, distance, trace}` or empty when it
## is out of range or unseen.
static func resolve(origin: Vector3, box: AABB, damage: float, radius: float, trace: Callable) -> Dictionary:
	var distance := box_distance(origin, box)
	var amount := points(damage, distance, radius)
	if amount < 0:
		return {}
	var seen := can_damage_trace(origin, box, trace)
	if seen == 0:
		return {}
	return {"damage": amount, "distance": distance, "trace": seen}
