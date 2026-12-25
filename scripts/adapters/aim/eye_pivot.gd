# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/bg_misc.c:3231-3284 (BG_ModifyEyeAngles), applied to the shot by
# g_weapon.c:1862-1905 (CalcMuzzlePoint/CalcMuzzlePointOrigin) and to the view by
# cg_view.c:453-493 (CG_OffsetFirstPersonView).
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2000-2003 Iron Claw
# Interactive; Copyright (C) 2005-2012 Smokin' Guns. GNU GPL version 2 or later;
# WITHOUT ANY WARRANTY.
extends RefCounted
## The source's neck pivot: 3 units up and pitch/3.5 units along the flat view, stopped by
## world solids. The shot and the camera must both take it from here, or the bullet line
## and the sight line run parallel and apart.

const UNIT: float = 1.0 / 32.0
## `origin[2] += 3.0f`.
const RISE_UNITS: float = 3.0
## `VectorScale(forward, (pitch/3.5f), temp)`. The source's pitch is positive
## downward and Godot's is positive up, hence the sign on the way in.
const PITCH_DIVISOR: float = 3.5
## `VectorSet(mins, -5)` / `VectorSet(maxs, 5)`, both then scaled by 1.3.
const BOX_UNITS: float = 2.0 * 5.0 * 1.3
## The source's `CONTENTS_SOLID` trace: a neck does not lean around a body.
const SOLID_MASK: int = 1
## Made once at load on the main thread and only read: a per-call box creates and frees
## physics-server shapes, which from a bot's off-thread think raced the main thread and crashed.
static var _box: BoxShape3D = _make_box()


## In world terms, before anything gets in the way; `aim` is (yaw, pitch) in radians.
static func offset(aim: Vector2) -> Vector3:
	var flat_forward: Vector3 = -Basis(Vector3.UP, aim.x).z
	return Vector3.UP * (RISE_UNITS * UNIT) + flat_forward * (-rad_to_deg(aim.y) / PITCH_DIVISOR * UNIT)


## In the yawed body's frame: local -Z is forward, so the pitch term lands on +Z.
static func local_offset(pitch: float) -> Vector3:
	return Vector3(0.0, RISE_UNITS * UNIT, rad_to_deg(pitch) / PITCH_DIVISOR * UNIT)


## The fraction of the pivot the source's box trace allows: 1.0 clear, 0.0 nothing fits.
## `cast_motion` is blind to what the box already touches, so a start flush against a surface
## reports full travel; the 13-unit box needs a body wedged into geometry for that.
static func clearance(space: PhysicsDirectSpaceState3D, from: Vector3, pivot: Vector3, exclude: Array[RID]) -> float:
	if space == null or pivot.is_zero_approx():
		return 1.0
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _box
	query.transform = Transform3D(Basis.IDENTITY, from)
	query.motion = pivot
	query.margin = 0.0
	query.exclude = exclude
	query.collision_mask = SOLID_MASK
	FrameProfiler.count(&"space queries")
	var travel: PackedFloat32Array = space.cast_motion(query)
	return travel[0] if not travel.is_empty() else 0.0


static func pivoted(space: PhysicsDirectSpaceState3D, from: Vector3, aim: Vector2, exclude: Array[RID]) -> Vector3:
	var pivot: Vector3 = offset(aim)
	return from + pivot * clearance(space, from, pivot, exclude)


static func _make_box() -> BoxShape3D:
	var box := BoxShape3D.new()
	box.size = Vector3.ONE * (BOX_UNITS * UNIT)
	return box
