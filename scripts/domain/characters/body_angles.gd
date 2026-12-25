# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived domain logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/qcommon/q_math.c (AngleMod, AngleSubtract, AngleVectors,
# vectoangles), as code/game/g_hit.c:1107-1400 (G_PlayerAngles) applies them.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends RefCounted
## The angle arithmetic of the server's body pose, in source degrees (PITCH, YAW, ROLL).


## AngleMod: wrap to [0, 360) on the 16-bit angle grid.
static func angle_mod(a: float) -> float:
	return (360.0 / 65536.0) * float(int(a * (65536.0 / 360.0)) & 65535)


static func angle_subtract(a1: float, a2: float) -> float:
	var a := a1 - a2
	while a > 180.0:
		a -= 360.0
	while a < -180.0:
		a += 360.0
	return a


## vectoangles(AngleVectors(pitch, yaw).forward): what G_PlayerAngles stores.
static func forward_angles(pitch: float, yaw: float) -> Vector3:
	if pitch > -90.0 and pitch < 90.0:
		# cos(pitch) > 0 makes the round trip the identity on the circle, up to float64
		# rounding far under the original's float32; this runs twice a frame.
		return Vector3(pitch - 360.0 if pitch > 0.0 else pitch, fposmod(yaw, 360.0), 0.0)
	return forward_angles_trig(pitch, yaw)


## The literal AngleVectors -> vectoangles round trip, for any pitch.
static func forward_angles_trig(pitch: float, yaw: float) -> Vector3:
	var pitch_radians := deg_to_rad(pitch)
	var yaw_radians := deg_to_rad(yaw)
	var cp := cos(pitch_radians)
	var x := cp * cos(yaw_radians)
	var y := cp * sin(yaw_radians)
	var z := -sin(pitch_radians)
	var out_yaw: float
	var out_pitch: float
	if x == 0.0 and y == 0.0:
		out_yaw = 0.0
		out_pitch = 90.0 if z > 0.0 else 270.0
	else:
		if x != 0.0:
			out_yaw = rad_to_deg(atan2(y, x))
		elif y > 0.0:
			out_yaw = 90.0
		else:
			out_yaw = 270.0
		if out_yaw < 0.0:
			out_yaw += 360.0
		out_pitch = rad_to_deg(atan2(z, sqrt(x * x + y * y)))
		if out_pitch < 0.0:
			out_pitch += 360.0
	return Vector3(-out_pitch, out_yaw, 0.0)
