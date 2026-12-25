# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed ladder portions retain notices from bg_pmove.c:
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive; 2005-2010 Smokin'
# Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Node-free PM_LadderMove input, cap, friction and acceleration, from Smokin' Guns 1.1
## commit 633725a6276cf2ab1be878d37fde0c953e79668a. Collision is the adapter's, and its
## move-and-slide is not source parity.
extends RefCounted

const METRES_PER_LEGACY_UNIT: float = 1.0 / 32.0
## The run speed comes from the movement profile (`[ground] speed`).
const SOURCE_LADDER_SCALE: float = 0.80
const SOURCE_LADDER_ACCELERATION: float = 3000.0
const SOURCE_LADDER_FRICTION: float = 3000.0
const SOURCE_MINIMUM_FRICTION_SPEED: float = 1.0

const ACCELERATION: float = SOURCE_LADDER_ACCELERATION
const FRICTION: float = SOURCE_LADDER_FRICTION
const MINIMUM_FRICTION_SPEED: float = SOURCE_MINIMUM_FRICTION_SPEED * METRES_PER_LEGACY_UNIT


## Metres a second.
static func max_speed(profile: RefCounted) -> float:
	return profile.run_speed * SOURCE_LADDER_SCALE


func advance(
	velocity: Vector3,
	command: RefCounted,
	profile: RefCounted,
	forward: Vector3,
	right: Vector3,
	ground_below: bool,
	delta: float
) -> Vector3:
	var slowed := _apply_ladder_friction(velocity, delta)
	var wish_velocity := _wish_velocity(command, profile, forward, right, ground_below)
	var wish_speed := wish_velocity.length()
	if wish_speed <= 0.0:
		return slowed
	var wish_direction := wish_velocity / wish_speed
	wish_speed = minf(wish_speed, max_speed(profile))
	return _accelerate(slowed, wish_direction, wish_speed, delta)


## PM_CmdScale's test, the largest command axis: PM_LadderMove's `if (!scale)` and the
## BOTH_LADDER_STAND choice (bg_pmove.c:1742). `LadderPresence.begin_step` also gates
## taking hold on it, which the source does not; an intentional deviation (design document).
static func asks_to_move(command: RefCounted) -> bool:
	if command == null:
		return false
	var up_input: float = float(int(command.jump_held) - int(command.crouch_held))
	return maxf(absf(command.move.y), maxf(absf(command.move.x), absf(up_input))) > 0.0


func _wish_velocity(
	command: RefCounted,
	profile: RefCounted,
	forward: Vector3,
	right: Vector3,
	ground_below: bool
) -> Vector3:
	var forward_input := clampf(-command.move.y, -1.0, 1.0)
	var right_input := clampf(command.move.x, -1.0, 1.0)
	var up_input := float(int(command.jump_held) - int(command.crouch_held))
	var vertical_forward_input := forward_input
	# PM_CmdScale runs before PM_LadderMove may clear the forward axis.
	var maximum_axis := maxf(absf(forward_input), maxf(absf(right_input), absf(up_input)))
	if not asks_to_move(command):
		return Vector3.ZERO
	var total := sqrt(forward_input * forward_input + right_input * right_input + up_input * up_input)
	if total <= 0.0:
		return Vector3.ZERO
	# PM_LadderMove drops a backward input from the horizontal wish unless the 20-unit-down
	# trace found support; the vertical part still uses the original forward input.
	if forward_input < 0.0 and not ground_below:
		forward_input = 0.0
	# PM_CmdScale reduces diagonals against the configured normal player speed.
	var command_scale: float = profile.run_speed * maximum_axis / total
	var horizontal_forward := forward
	horizontal_forward.y = 0.0
	var horizontal_right := right
	horizontal_right.y = 0.0
	return command_scale * (horizontal_forward * forward_input + horizontal_right * right_input) + Vector3.UP * command_scale * (vertical_forward_input + up_input)


func _apply_ladder_friction(velocity: Vector3, delta: float) -> Vector3:
	var speed := velocity.length()
	if speed < MINIMUM_FRICTION_SPEED:
		return Vector3.ZERO
	var retained := maxf(0.0, speed - speed * FRICTION * maxf(delta, 0.0)) / speed
	return velocity * retained


func _accelerate(velocity: Vector3, wish_direction: Vector3, wish_speed: float, delta: float) -> Vector3:
	# Smokin' Guns' PM_Accelerate pushes toward the desired velocity, then applies its
	# nonlinear correction; both passes are kept though one tick usually reaches it.
	var desired_velocity := wish_direction * wish_speed
	var push := desired_velocity - velocity
	var push_length := push.length()
	if push_length <= 0.0:
		return velocity
	var push_direction := push / push_length
	var can_push := minf(ACCELERATION * maxf(delta, 0.0) * wish_speed, push_length)
	if can_push <= 0.0:
		return velocity
	var adjusted_acceleration := minf(ACCELERATION, ACCELERATION * sqrt(can_push / push_length) * 1.5)
	can_push = minf(adjusted_acceleration * maxf(delta, 0.0) * wish_speed, push_length)
	var result := velocity + push_direction * can_push
	if can_push > 0.0:
		var vertical_acceleration := minf(ACCELERATION, ACCELERATION * sqrt(can_push / push_length) * 1.6)
		var vertical_push := minf(vertical_acceleration * maxf(delta, 0.0) * wish_speed, push_length)
		result.y = velocity.y + vertical_push * push_direction.y
	return result
