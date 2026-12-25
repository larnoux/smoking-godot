# SPDX-License-Identifier: GPL-2.0-or-later
# The key-to-axis rule is translated from the Smokin' Guns 1.1 client, tag v1.1 (GPL-2.0-or-later):
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2005-2010 Smokin' Guns.
# File: code/client/cl_input.c. Line numbers below are those of that tree.
## The one place the port's movement vocabulary (metres, Y up, an analog `move`, yaw in radians)
## becomes the original's (32 units to a metre, Z up, signed-char axes, a 16-bit yaw).
## Positions map as `godot = (-x, z, y) / 32`; the body's `rotation.y` is the original's yaw + 90°.
## A `move` is a direction with strength min(|move|, 1): its larger component carries all of it,
## so a unit move at any angle wishes the full speed through PM_CmdScale (bg_pmove.c:463-484).
extends RefCounted

const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

## One metre is 32 of the original's units (a power of two: a conversion loses nothing).
const UNITS_PER_METRE: float = 32.0
## The axis value of a held run key (client/cl_input.c:336-338): the range of a signed char.
const RUN_AXIS: int = 127
## `rotation.y` of the port's body minus the original's yaw, in degrees.
const YAW_OFFSET_DEGREES: float = 90.0
## 360 degrees in the original's 16-bit angle units.
const ANGLE_UNITS_PER_DEGREE: float = 65536.0 / 360.0


## A velocity, direction or position offset: the port's metres, Y up, as the original's units, Z up.
static func to_source(v: Vector3) -> Vector3:
	return SourceAxes.to_source(v, UNITS_PER_METRE)


static func to_port(v: Vector3) -> Vector3:
	return SourceAxes.to_port(v, UNITS_PER_METRE)


## The port body's yaw (`rotation.y`, radians) as the original's 16-bit yaw (-32768..32767).
static func yaw_to_short(yaw_radians: float) -> int:
	var degrees := rad_to_deg(yaw_radians) - YAW_OFFSET_DEGREES
	return wrap_short(roundi(degrees * ANGLE_UNITS_PER_DEGREE))


static func wrap_short(units: int) -> int:
	return ((units + 32768) & 0xFFFF) - 32768


## Writes every field of `out` as the original's client would have for these inputs. `move` is
## x right, y backward; `walk_axis` is what a held +speed key sends. The pitch is written level:
## the rules this serves flatten the view onto the ground.
static func fill_command(out: SourcePmove.Command, move: Vector2, jump_held: bool, crouch_held: bool,
		walk_held: bool, yaw_radians: float, walk_axis: int) -> void:
	var strength: int = walk_axis if walk_held else RUN_AXIS
	var largest := maxf(absf(move.x), absf(move.y))
	var forward_axis := 0
	var right_axis := 0
	if largest > 0.0:
		var scale := minf(move.length(), 1.0) * float(strength) / largest
		forward_axis = _axis(-move.y * scale)
		right_axis = _axis(move.x * scale)
	out.forwardmove = forward_axis
	out.rightmove = right_axis
	out.upmove = (strength if jump_held else 0) - (strength if crouch_held else 0)  # :356-357
	out.yaw = yaw_to_short(yaw_radians)
	out.pitch = 0
	out.walk = walk_held


## One axis value to the nearest whole number, clamped like ClampChar (q_math.c:194-202) to -128..127.
static func _axis(value: float) -> int:
	return clampi(roundi(value), -128, 127)
