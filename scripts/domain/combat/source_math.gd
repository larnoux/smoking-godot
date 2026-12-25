# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived angle/vector helpers: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/qcommon/q_math.c
# (RotateVectorAroundVector 315-344, vectoangles 432-470, AngleNormalize360/180
# 650-670, AnglesNormalize180 673-686, AngleVectors 1004-1036) and
# code/game/g_hit.c RotateDirection (41-49).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The q_math routines the hit model is built on, ported verbatim. Source space: +X forward,
## +Y left, Z up; degrees as (PITCH, YAW, ROLL), positive pitch looking down. The C code uses
## 32-bit floats and these 64-bit: about 1e-6 relative, which matters only at a grazing edge.

const DEG_TO_RAD: float = PI / 180.0


## Yaw in [0, 360); pitch is the negated [0, 360) elevation, in (-360, 0]: straight up is
## -90, a little below level -359.x.
static func vectoangles(value: Vector3) -> Vector3:
	var yaw: float
	var pitch: float
	if value.y == 0.0 and value.x == 0.0:
		yaw = 0.0
		pitch = 90.0 if value.z > 0.0 else 270.0
	else:
		if value.x != 0.0:
			yaw = atan2(value.y, value.x) * 180.0 / PI
		elif value.y > 0.0:
			yaw = 90.0
		else:
			yaw = 270.0
		if yaw < 0.0:
			yaw += 360.0
		var forward: float = sqrt(value.x * value.x + value.y * value.y)
		pitch = atan2(value.z, forward) * 180.0 / PI
		if pitch < 0.0:
			pitch += 360.0
	return Vector3(-pitch, yaw, 0.0)


## The `forward` output of `AngleVectors`.
static func angle_vectors_forward(angles: Vector3) -> Vector3:
	var yaw: float = angles.y * (PI * 2.0 / 360.0)
	var pitch: float = angles.x * (PI * 2.0 / 360.0)
	var cp: float = cos(pitch)
	return Vector3(cp * cos(yaw), cp * sin(yaw), -sin(pitch))


## `RotateDirection`: not a true rotation. Roll is dropped and pitch is added in the
## direction's own frame, as the source does.
static func rotate_direction(direction: Vector3, angles: Vector3) -> Vector3:
	var summed: Vector3 = vectoangles(direction) + angles
	return angle_vectors_forward(summed).normalized()


## Quantises to 1/65536 of a turn; truncation toward zero and the mask match C.
static func angle_normalize_360(angle: float) -> float:
	return (360.0 / 65536.0) * float(int(angle * (65536.0 / 360.0)) & 65535)


## `AngleNormalize180`: (-180, 180].
static func angle_normalize_180(angle: float) -> float:
	var result: float = angle_normalize_360(angle)
	if result > 180.0:
		result -= 360.0
	return result


## `AnglesNormalize180` (Smokin' Guns addition) applied to all three angles.
static func angles_normalize_180(angles: Vector3) -> Vector3:
	return Vector3(_normalize_component_180(angles.x), _normalize_component_180(angles.y),
		_normalize_component_180(angles.z))


static func _normalize_component_180(angle: float) -> float:
	var result: float = angle_normalize_360(angle)
	if result > 180.0:
		result -= 360.0
	if result < -180.0:
		result += 360.0
	return result


## Smokin' Guns' `RotateVectorAroundVector` (its `origin` is always `vec3_origin`): pitch
## about Y, yaw about Z, then roll about the WORLD X axis, as the source does.
static func rotate_vector_around_vector(angles: Vector3, point: Vector3) -> Vector3:
	var a0: float = angles.x * DEG_TO_RAD
	var a1: float = angles.y * DEG_TO_RAD
	var a2: float = angles.z * DEG_TO_RAD
	return rotate_with_trig(point, cos(a0), sin(a0), cos(a1), sin(a1), cos(a2), sin(a2))


## Precomputed trigonometry, for several points under one set of angles.
static func rotate_with_trig(point: Vector3, c0: float, s0: float, c1: float, s1: float,
		c2: float, s2: float) -> Vector3:
	# zx: rotation by pitch
	var pz: float = point.z * c0 - point.x * s0
	var px: float = point.z * s0 + point.x * c0
	var py: float = point.y
	# xy: rotation by yaw
	var p1x: float = px * c1 - py * s1
	var p1y: float = px * s1 + py * c1
	var p1z: float = pz
	# yz: rotation by roll
	var p2y: float = p1y * c2 - p1z * s2
	var p2z: float = p1y * s2 + p1z * c2
	return Vector3(p1x, p2y, p2z)
