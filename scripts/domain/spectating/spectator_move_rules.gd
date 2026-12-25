# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived free-spectator mover: Smokin' Guns v1.1, code/game/bg_pmove.c --
# the PM_SPECTATOR dispatch (:3929-3934), PM_FlyMove (:755-792), PM_Friction
# (:288-357, whose spectator term is :346-348), Smokin' Guns' own PM_Accelerate
# (:365-452), PM_CmdScale (:456-483) and the SMOKINGUNS movement-parameter block
# (:50-68) -- and code/game/g_active.c SpectatorThink (:532-614), which is what
# sets `ps.speed` to 400 and the trace mask that lets the spectator through bodies.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## PM_FlyMove uses only friction and acceleration. PM_SPECTATOR returns before
## PM_SetWaterLevel (bg_pmove.c:3933). The caller handles collision.

## `SpectatorThink`'s `ps.speed = 400` (`g_active.c:583-584`). Source units.
const SPECTATOR_SPEED_UNITS := 400.0

## `pm_spectatorfriction = 5.0f` (`bg_pmove.c:66`): the only friction a free spectator
## pays, not the walker's.
const SOURCE_SPECTATOR_FRICTION := 5.0
## `pm_flyaccelerate = 8.0f` (`bg_pmove.c:60`).
const SOURCE_FLY_ACCELERATE := 8.0
## `PM_Friction`'s `if (speed < 1)` early-out (`bg_pmove.c:306`), in source units.
const SOURCE_MINIMUM_FRICTION_SPEED := 1.0
## A `usercmd_t` move axis's range and `PM_CmdScale`'s divisor (`bg_pmove.c:480`).
const SOURCE_AXIAL_RANGE := 127.0

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")

const METRES_PER_LEGACY_UNIT := MovementProfile.METRES_PER_LEGACY_UNIT

const MINIMUM_FRICTION_SPEED := SOURCE_MINIMUM_FRICTION_SPEED * METRES_PER_LEGACY_UNIT


## Metres per second: 12.5, exactly double the 200-unit run speed.
static func speed() -> float:
	return SPECTATOR_SPEED_UNITS * METRES_PER_LEGACY_UNIT


## The caller slides the body with the returned velocity against the world, excluding
## bodies (`MASK_PLAYERSOLID & ~CONTENTS_BODY`), and passes the slid velocity back next
## call: the source's `PM_StepSlideMove( qfalse )` (`bg_pmove.c:791`) is not here.
static func step(
	velocity: Vector3, wish_direction: Vector3, wish_speed: float, delta: float
) -> Vector3:
	return accelerate(friction(velocity, delta), wish_direction, wish_speed, delta)


## `PM_Friction`'s spectator term alone (`bg_pmove.c:346-348`): no `pm_stopspeed`
## floor, so speed decays geometrically, clamped at rest. Below 1 unit/s it zeroes the
## horizontal pair only and keeps the vertical (`:306-311`).
static func friction(velocity: Vector3, delta: float) -> Vector3:
	var speed := velocity.length()
	if speed < MINIMUM_FRICTION_SPEED:
		return Vector3(0.0, velocity.y, 0.0)
	var drop := speed * SOURCE_SPECTATOR_FRICTION * delta
	return velocity * (maxf(0.0, speed - drop) / speed)


## Smokin' Guns' own `PM_Accelerate` (`bg_pmove.c:365-452`) at `pm_flyaccelerate`.
## Every push is capped at the distance to the wish velocity, so the wish speed is a
## ceiling. `water_movement_rules.accelerate` is the same but for the constant.
static func accelerate(
	velocity: Vector3, wish_direction: Vector3, wish_speed: float, delta: float
) -> Vector3:
	if wish_speed <= 0.0 or wish_direction == Vector3.ZERO:
		return velocity
	var vertical_before := velocity.y
	var push := wish_direction * wish_speed - velocity
	var push_length := push.length()
	if push_length <= 0.0:
		return velocity
	var push_direction := push / push_length
	var can_push := minf(SOURCE_FLY_ACCELERATE * delta * wish_speed, push_length)
	if can_push > 0.0:
		var corrected := minf(
			SOURCE_FLY_ACCELERATE,
			SOURCE_FLY_ACCELERATE * sqrt(can_push / push_length) * 1.5
		)
		can_push = minf(corrected * delta * wish_speed, push_length)
	var result := velocity + push_direction * can_push
	if can_push > 0.0:
		var vertical := minf(
			SOURCE_FLY_ACCELERATE,
			SOURCE_FLY_ACCELERATE * sqrt(can_push / push_length) * 1.6
		)
		var vertical_push := minf(vertical * delta * wish_speed, push_length)
		result.y = vertical_before + vertical_push * push_direction.y
	return result


## `pml.forward`, pitch included. Radians, +pitch is up; yaw 0, pitch 0 is -Z.
static func look_forward(yaw: float, pitch: float) -> Vector3:
	var horizontal := cos(pitch)
	return Vector3(-sin(yaw) * horizontal, sin(pitch), -cos(yaw) * horizontal)


## Unpitched, as `AngleVectors`' right vector is.
static func look_right(yaw: float) -> Vector3:
	return Vector3(cos(yaw), 0.0, -sin(yaw))


## `PM_FlyMove`'s wish velocity in m/s (`bg_pmove.c:770-788`); moves are `usercmd_t`
## axes, -127 to 127. Full 3D with no floor projection: looking down and pressing
## forward descends. `PM_CmdScale` (`:479-481`) keeps a diagonal at single-axis speed.
static func wish_velocity(
	yaw: float, pitch: float, forward_move: float, right_move: float, up_move: float
) -> Vector3:
	var largest := maxf(maxf(absf(forward_move), absf(right_move)), absf(up_move))
	if largest <= 0.0:
		return Vector3.ZERO
	var total := sqrt(
		forward_move * forward_move + right_move * right_move + up_move * up_move
	)
	if total <= 0.0:
		return Vector3.ZERO
	var scale := speed() * largest / (SOURCE_AXIAL_RANGE * total)
	var wish := look_forward(yaw, pitch) * forward_move + look_right(yaw) * right_move
	wish.y += up_move
	return wish * scale
