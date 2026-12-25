# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item launch and flight: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/game/g_items.c LaunchItem and
# G_DropItem/G_dropWeapon (737-843), Drop_Item (853-891), G_RunItem (1310-1378),
# G_BounceItem (1275-1301); g_sg_utils.c G_ThrowWeapon (193-238); bg_misc.c
# BG_EvaluateTrajectory (2601-2616); q_shared.h:582 SnapVector.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends "res://scripts/domain/weapons/projectile_flight.gd"
## Integrate drops in Quake units with Z up. Each drop supplies its own bounce factor
## and settles by vertical speed after impact. The caller traces each segment and
## reports impacts to the flight model.

const ThrowLaunch = preload("res://scripts/domain/weapons/throw_launch.gd")

## g_items.c:836-837: ahead of `ent->s.pos.trBase`, the body origin, not the eye.
const DROP_FORWARD_OFFSET: float = 50.0
## g_items.c:828-831 normalizes forward*50 + up*10 into a direction; the speed is LaunchItem's
## FL_THROWN_ITEM branch (:795-801), and every command drop is thrown (g_sg_utils.c:209).
const DROP_FORWARD_BIAS: float = 50.0
const DROP_UP_BIAS: float = 10.0
const DROP_SPEED: float = 200.0
## g_items.c:869-871.
const TOSS_FORWARD_SPEED: float = 100.0
const TOSS_UP_SPEED: float = 200.0
const TOSS_UP_JITTER: float = 50.0
## g_combat.c:149,160: 66.6 is added *before* each drop, so the step index is 1-based. Only
## items that drop take a step, and a same-kind second pistol takes its own.
const TOSS_FIRST_YAW: float = 22.5
const TOSS_YAW_STEP: float = 66.6

## g_items.c `physicsBounce`: per drop, not per class.
const DROP_BOUNCE: float = 0.2
const TOSS_BOUNCE: float = 0.3

## G_BounceItem:1290, on a surface whose normal points up at all.
const ITEM_SETTLE_VERTICAL_SPEED: float = 40.0
## G_BounceItem:1291.
const ITEM_REST_LIFT: float = 1.0

const LEGACY_UP := Vector3(0.0, 0.0, 1.0)

var bounce_factor: float = DROP_BOUNCE
## Source units below the origin of the `G_SetItemBox` box. The original traces the box; this
## traces a point and adds the height, so on a slope the original's box catches the high side first.
var rest_height: float = 0.0


## DEFAULT_GRAVITY (bg_public.h:41) in legacy units, from `config/movement.cfg`, passed in.
func _init(trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> void:
	gravity = trajectory_gravity
	up_axis = LEGACY_UP


## G_BounceItem. A zero normal is a start-solid trace's plane (g_items.c:1348-1350, cm_trace.c:1157,
## :638-645): the velocity is only cut by the factor (:1283-1287) and it never rests (:1290).
## Vector3.bounce refuses a zero normal.
func bounce(normal: Vector3, elapsed_ms: int = 0, trace_fraction: float = 1.0) -> void:
	var plane := normal.normalized()
	var collision_velocity := velocity_at_trace_fraction(elapsed_ms, trace_fraction)
	var reflected := collision_velocity if plane.is_zero_approx() else collision_velocity.bounce(plane)
	velocity = reflected * bounce_factor
	# G_BounceItem restarts the trajectory from the impact (trBase, trTime).
	_segment_ms = 0
	settled = plane.dot(up_axis) > 0.0 and velocity.dot(up_axis) < ITEM_SETTLE_VERTICAL_SPEED
	if settled:
		velocity = Vector3.ZERO
		gravity = 0.0


## True when the item has rested. A rested item never slides: it holds the snapped point.
func on_impact(impact: Vector3, normal: Vector3, elapsed_ms: int = 0, trace_fraction: float = 1.0) -> bool:
	bounce(normal, elapsed_ms, trace_fraction)
	if settled:
		position = ThrowLaunch.snap(impact + up_axis * (ITEM_REST_LIFT + rest_height))
	else:
		# G_BounceItem:1298-1300: one unit off the plane, so the next segment does not
		# start inside the surface. A zero plane nudges nothing.
		position = impact + normal.normalized()
	return settled


## q_math.c AngleVectors forward for a yaw-only angle.
static func forward_for_yaw(yaw_degrees: float) -> Vector3:
	var yaw := deg_to_rad(yaw_degrees)
	return Vector3(cos(yaw), sin(yaw), 0.0)


## G_dropWeapon (g_items.c:815-841), at the view yaw with pitch 0. `body_origin` is
## `ent->s.pos.trBase`, 24 units above the feet; not the eye, which is higher and leans.
static func drop_launch(body_origin: Vector3, view_yaw: float) -> Dictionary:
	var forward := forward_for_yaw(view_yaw)
	var direction := (forward * DROP_FORWARD_BIAS + LEGACY_UP * DROP_UP_BIAS).normalized()
	return {
		# g_items.c:838 SnapVector.
		"origin": ThrowLaunch.snap(body_origin + forward * DROP_FORWARD_OFFSET),
		"velocity": direction * DROP_SPEED,
		"bounce": DROP_BOUNCE,
	}


## Drop_Item at death; `fan_step` is 1-based. `up_jitter` is the `crandom()` draw in -1..1,
## taken by the caller from the seeded match RNG so the toss is reproducible.
static func toss_launch(body_origin: Vector3, body_yaw: float, fan_step: int, up_jitter: float = 0.0) -> Dictionary:
	var yaw := body_yaw + TOSS_FIRST_YAW + TOSS_YAW_STEP * float(fan_step)
	var forward := forward_for_yaw(yaw)
	var rise := TOSS_UP_SPEED + TOSS_UP_JITTER * clampf(up_jitter, -1.0, 1.0)
	return {
		"origin": body_origin,
		"velocity": forward * TOSS_FORWARD_SPEED + LEGACY_UP * rise,
		"bounce": TOSS_BOUNCE,
		"yaw": yaw,
	}


## Separate from the static launches: a static function cannot instance its own script
## without a `class_name`.
func load_launch(launch: Dictionary) -> void:
	var origin: Vector3 = launch.get("origin", Vector3.ZERO)
	var launch_velocity: Vector3 = launch.get("velocity", Vector3.ZERO)
	position = origin
	velocity = launch_velocity
	bounce_factor = float(launch.get("bounce", DROP_BOUNCE))
