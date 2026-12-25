# SPDX-License-Identifier: GPL-2.0-or-later
# SG v1.1 bg_misc.c BG_EvaluateTrajectory(Delta) (TR_GRAVITY, TR_GRAVITY_LOW2) and
# g_missile G_BounceMissile; MISSILE_PRESTEP_TIME g_missile.c:27/1287/1446/1482.
# Id Software1999-2005; Iron Claw Interactive2000-2003; Smokin' Guns2005-2012.
# GPL version2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## A flight segment. Any frame partition reproduces BG_EvaluateTrajectory exactly: position
## base + delta*t - 0.5*position_gravity*t^2, velocity delta - gravity*t, t counted from the
## last trBase (launch or bounce).
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")
const SG_HALF_BOUNCE_FACTOR := 0.17
const SETTLE_SPEED := 40.0 / 32.0
var position := Vector3.ZERO
var velocity := Vector3.ZERO
## BG_EvaluateTrajectoryDelta's acceleration (DEFAULT_GRAVITY, bg_public.h:41), at 1/32.
## Only a default: a flight's owner sets it from `[world] trajectory_gravity`.
var gravity := MovementSettings.TRAJECTORY_GRAVITY / 32.0
## BG_EvaluateTrajectory's acceleration; negative means "same as gravity". Only
## TR_GRAVITY_LOW2 whiskey drops differ (0.8G for the position, G/1.5 velocity).
var position_gravity := -1.0
## Godot is Y up; a legacy-unit caller sets (0, 0, 1).
var up_axis := Vector3.UP
## Remaining MISSILE_PRESTEP_TIME: trTime = level.time + 50, so the missile holds
## its base for the first 50 ms after the throw.
var prestep_ms := 0
var age_ms := 0
var settled := false
var _segment_ms := 0


func advance(elapsed_ms: int) -> Vector3:
	var elapsed := maxi(0, elapsed_ms)
	age_ms += elapsed # A stationary dynamite's fuse still advances.
	if settled:
		return position
	var hold := mini(elapsed, prestep_ms)
	prestep_ms -= hold
	var moving := elapsed - hold
	if moving == 0:
		return position
	var start_seconds := float(_segment_ms) / 1000.0
	var seconds := float(moving) / 1000.0
	var position_accel := gravity if position_gravity < 0.0 else position_gravity
	# delta*dt - 0.5*gp*((t+dt)^2 - t^2), with delta = velocity + gravity*t.
	position += (velocity + up_axis * (gravity - position_accel) * start_seconds) * seconds - up_axis * position_accel * seconds * seconds * 0.5
	velocity -= up_axis * gravity * seconds
	_segment_ms += moving
	return position


func velocity_at_trace_fraction(elapsed_ms: int, trace_fraction: float) -> Vector3:
	# advance() leaves velocity at the frame endpoint. SG evaluates trajectory delta
	# at previousTime + frameTime * trace fraction before reflecting the impact.
	var remaining_seconds := float(maxi(0, elapsed_ms)) * (1.0 - clampf(trace_fraction, 0.0, 1.0)) / 1000.0
	return velocity + up_axis * gravity * remaining_seconds


func bounce(normal: Vector3, elapsed_ms: int = 0, trace_fraction: float = 1.0) -> void:
	var collision_velocity := velocity_at_trace_fraction(elapsed_ms, trace_fraction)
	# G_BounceMissile restarts the trajectory (trBase, trTime = level.time).
	_segment_ms = 0
	if normal.is_zero_approx():
		# A start-solid trace has a zeroed plane (cm_trace.c:1157, g_missile.c:870-886):
		# the velocity is only scaled by 0.17 and nothing settles, so a buried stick
		# hangs where it is. Vector3.bounce refuses a zero normal.
		velocity = collision_velocity * SG_HALF_BOUNCE_FACTOR
		settled = false
		return
	velocity = collision_velocity.bounce(normal.normalized()) * SG_HALF_BOUNCE_FACTOR
	settled = normal.normalized().dot(up_axis) > 0.2 and velocity.length() < SETTLE_SPEED
	if settled:
		stop()


## TR_STATIONARY.
func stop() -> void:
	velocity = Vector3.ZERO
	gravity = 0.0
	position_gravity = -1.0
