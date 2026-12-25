# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed water portions retain notices from bg_pmove.c and g_active.c:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
## Swimming, translated from Smokin' Guns 1.1 at 633725a6: PM_SetWaterLevel, PM_Friction's water terms,
## PM_WaterMove, PM_CheckWaterJump, PM_WaterJumpMove (bg_pmove.c:50-67, 285-360, 595-735,
## 1568-1610, 1872-1902) and P_WorldEffects' drowning (g_active.c:101-156). Collision stays an
## adapter concern; the world traces this needs arrive as observations.
extends RefCounted

const METRES_PER_LEGACY_UNIT: float = 1.0 / 32.0

# bg_public.h:142-149. The port's origin is at the feet, so a source height measured from the
# origin gains MINS_Z here, and viewheight - MINS_Z is the profile's eye height.
const SOURCE_MINS_Z: float = -24.0

## Run speed, ground friction and stop speed come from the movement profile, not from here.
const SOURCE_SWIM_SCALE: float = 0.60
const SOURCE_WATER_ACCELERATE: float = 5.6
const SOURCE_WATER_FRICTION: float = 1.2
## PM_WaterMove's idle wish velocity: straight down, before the swim cap.
const SOURCE_SINK_SPEED: float = 60.0
const SOURCE_MINIMUM_FRICTION_SPEED: float = 1.0
## cl_input.c:325-364 holds a walked axis at 64 rather than the run value 127.
const SOURCE_WALK_AXIS: float = 64.0 / 127.0
const OVERCLIP: float = 1.001

# PM_CheckWaterJump probe geometry, all relative to the source body origin.
const SOURCE_WATER_JUMP_REACH: float = 30.0
const SOURCE_WATER_JUMP_BARRIER_Z: float = 4.0
const SOURCE_WATER_JUMP_CLEAR_Z: float = 20.0
const SOURCE_WATER_JUMP_FORWARD_SPEED: float = 200.0
const SOURCE_WATER_JUMP_UP_SPEED: float = 350.0
const SOURCE_WATER_JUMP_TIME_MS: int = 2000

# g_active.c:101-156 drowning schedule.
const SOURCE_AIR_MS: int = 12000
const SOURCE_DROWN_INTERVAL_MS: int = 1000
const SOURCE_DROWN_BASE_DAMAGE: int = 2
const SOURCE_DROWN_DAMAGE_STEP: int = 2
const SOURCE_DROWN_MAX_DAMAGE: int = 15

const SINK_SPEED: float = SOURCE_SINK_SPEED * METRES_PER_LEGACY_UNIT
const MINIMUM_FRICTION_SPEED: float = SOURCE_MINIMUM_FRICTION_SPEED * METRES_PER_LEGACY_UNIT
const WATER_JUMP_REACH: float = SOURCE_WATER_JUMP_REACH * METRES_PER_LEGACY_UNIT
const WATER_JUMP_BARRIER_HEIGHT: float = (SOURCE_WATER_JUMP_BARRIER_Z - SOURCE_MINS_Z) * METRES_PER_LEGACY_UNIT
const WATER_JUMP_CLEAR_HEIGHT: float = (SOURCE_WATER_JUMP_BARRIER_Z + SOURCE_WATER_JUMP_CLEAR_Z - SOURCE_MINS_Z) * METRES_PER_LEGACY_UNIT
const WATER_JUMP_FORWARD_SPEED: float = SOURCE_WATER_JUMP_FORWARD_SPEED * METRES_PER_LEGACY_UNIT
const WATER_JUMP_UP_SPEED: float = SOURCE_WATER_JUMP_UP_SPEED * METRES_PER_LEGACY_UNIT

## Q3/SG content bits, as the pinned BSP texture lump stores them.
const CONTENTS_WATER: int = 0x20
const CONTENTS_SLIME: int = 0x10
const CONTENTS_LAVA: int = 0x8
const MASK_WATER: int = CONTENTS_WATER | CONTENTS_SLIME | CONTENTS_LAVA


## Metres a second; 200 * 0.6 / 32 = 3.75 with the shipped profile.
static func swim_speed(profile: RefCounted) -> float:
	return profile.run_speed * SOURCE_SWIM_SCALE


## PM_SetWaterLevel's three heights above the feet, in metres: 1 unit, sample2 / 2 and sample2,
## where sample2 = viewheight - MINS_Z. The source's division is integer, so the middle one is
## floored in legacy units (eye 50 samples at 25, crouched 36 at 18).
static func sample_heights(eye_height: float) -> PackedFloat32Array:
	var eye_legacy := eye_height / METRES_PER_LEGACY_UNIT
	var middle := floorf(eye_legacy / 2.0)
	return PackedFloat32Array([
		METRES_PER_LEGACY_UNIT,
		middle * METRES_PER_LEGACY_UNIT,
		eye_height,
	])


## PM_SetWaterLevel's 0..3 level. A higher sample counts only once the lower one did, as the
## source's nested tests do, so dry feet under an overhanging water brush are not submerged.
static func classify(contents: PackedInt32Array) -> Dictionary:
	var level := 0
	var water_type := 0
	for index: int in mini(contents.size(), 3):
		if contents[index] & MASK_WATER == 0:
			break
		if index == 0:
			water_type = contents[index]
		level = index + 1
	return {"level": level, "type": water_type}


## True when PmoveSingle's dispatch would reach PM_WaterMove.
static func is_swimming(water_level: int) -> bool:
	return water_level > 1


## The walking path's wading clamp (bg_pmove.c:974-981), as a fraction of the normal speed.
static func wade_speed_scale(water_level: int) -> float:
	if water_level <= 0:
		return 1.0
	var water_scale := float(water_level) / 3.0
	return 1.0 - (1.0 - SOURCE_SWIM_SCALE) * water_scale


## PM_CrashLand's falling-damage reduction in water (bg_pmove.c:1241-1252).
static func falling_damage_scale(water_level: int) -> float:
	match water_level:
		3: return 0.0
		2: return 0.25
		1: return 0.5
		_: return 1.0


## Mutates the velocity, water-jump and air timers on `state`; returns the step's events.
## forward and right are the full view vectors (PM_WaterMove uses pml.forward unflattened, so
## looking down swims down). `observation` carries PM_CheckWaterJump's barrier and clear_above.
func advance(
	state: RefCounted,
	command: RefCounted,
	profile: RefCounted,
	forward: Vector3,
	right: Vector3,
	ground_normal: Vector3,
	observation: Dictionary,
	delta: float
) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	var milliseconds := int(roundf(delta * 1000.0))
	_drop_water_jump_timer(state, milliseconds)
	if state.water_jump_time_ms > 0:
		_water_jump_move(state, profile, delta)
		return _finish(state, events, milliseconds)
	if _check_water_jump(state, forward, observation):
		_water_jump_move(state, profile, delta)
		return _finish(state, events, milliseconds)

	state.velocity = apply_friction(state.velocity, state.water_level, state.grounded, profile, delta)
	var wish := _wish_velocity(command, profile, forward, right)
	var wish_speed := wish.length()
	var wish_direction := wish / wish_speed if wish_speed > 0.0 else Vector3.ZERO
	wish_speed = minf(wish_speed, swim_speed(profile))
	state.velocity = accelerate(
		state.velocity, wish_direction, wish_speed, SOURCE_WATER_ACCELERATE, delta
	)
	state.velocity = climb_ground_plane(state.velocity, ground_normal)
	return _finish(state, events, milliseconds)


## PM_Friction's terms in water. Ground friction is gated on waterlevel <= 1, so a swimmer pays
## only the water term and a wading player pays both.
func apply_friction(velocity: Vector3, water_level: int, grounded: bool, profile: RefCounted, delta: float) -> Vector3:
	var measured := velocity
	if grounded:
		measured.y = 0.0
	var speed := measured.length()
	if speed < MINIMUM_FRICTION_SPEED:
		# Source zeroes only the horizontal pair, so a still player keeps sinking.
		return Vector3(0.0, velocity.y, 0.0)
	var drop := 0.0
	if water_level <= 1 and grounded:
		drop += maxf(speed, profile.stop_speed) * profile.ground_friction * delta
	if water_level > 0:
		drop += speed * SOURCE_WATER_FRICTION * float(water_level) * delta
	return velocity * (maxf(0.0, speed - drop) / speed)


## Smokin' Guns' own PM_Accelerate (bg_pmove.c:369-450), not Quake III's: a push toward the
## whole wish velocity with a square-root correction, then the vertical alone with a larger
## factor. Both corrections are capped at `acceleration`.
static func accelerate(
	velocity: Vector3,
	wish_direction: Vector3,
	wish_speed: float,
	acceleration: float,
	delta: float
) -> Vector3:
	if wish_speed <= 0.0 or wish_direction == Vector3.ZERO:
		return velocity
	var vertical_before := velocity.y
	var push := wish_direction * wish_speed - velocity
	var push_length := push.length()
	if push_length <= 0.0:
		return velocity
	var push_direction := push / push_length
	var can_push := minf(acceleration * delta * wish_speed, push_length)
	if can_push > 0.0:
		var corrected := minf(acceleration, acceleration * sqrt(can_push / push_length) * 1.5)
		can_push = minf(corrected * delta * wish_speed, push_length)
	var result := velocity + push_direction * can_push
	if can_push > 0.0:
		var vertical := minf(acceleration, acceleration * sqrt(can_push / push_length) * 1.6)
		var vertical_push := minf(vertical * delta * wish_speed, push_length)
		result.y = vertical_before + vertical_push * push_direction.y
	return result


## P_WorldEffects' drowning schedule. Returns the damage owed; the caller applies it.
func advance_air(state: RefCounted, milliseconds: int) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if state.water_level != 3:
		state.air_remaining_ms = SOURCE_AIR_MS
		state.drown_damage = SOURCE_DROWN_BASE_DAMAGE
		return events
	state.air_remaining_ms -= milliseconds
	# Source pushes the deadline out by a whole second, so the interval is fixed whatever the frame.
	while state.air_remaining_ms < 0:
		state.air_remaining_ms += SOURCE_DROWN_INTERVAL_MS
		state.drown_damage = mini(
			state.drown_damage + SOURCE_DROWN_DAMAGE_STEP,
			SOURCE_DROWN_MAX_DAMAGE
		)
		events.append({"kind": "drown", "damage": state.drown_damage})
	return events


## PM_WaterEvents.
func water_events(previous_level: int, water_level: int) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if previous_level == 0 and water_level != 0:
		events.append({"kind": "water_touch"})
	if previous_level != 0 and water_level == 0:
		events.append({"kind": "water_leave"})
	if previous_level != 3 and water_level == 3:
		events.append({"kind": "water_under"})
	if previous_level == 3 and water_level != 3:
		events.append({"kind": "water_clear"})
	return events


## PM_WaterMove's closing correction: velocity driven into the ground plane slides along it at
## the original speed. Public for the wading walk path.
func climb_ground_plane(velocity: Vector3, ground_normal: Vector3) -> Vector3:
	if ground_normal == Vector3.ZERO or velocity.dot(ground_normal) >= 0.0:
		return velocity
	var speed := velocity.length()
	if speed <= 0.0:
		return velocity
	var clipped := velocity - ground_normal * (velocity.dot(ground_normal) * OVERCLIP)
	if clipped.length() <= 0.0:
		return Vector3.ZERO
	return clipped.normalized() * speed


func _finish(
	state: RefCounted, events: Array[Dictionary], milliseconds: int
) -> Array[Dictionary]:
	events.append_array(advance_air(state, milliseconds))
	return events


func _wish_velocity(command: RefCounted, profile: RefCounted, forward: Vector3, right: Vector3) -> Vector3:
	var axis_scale := SOURCE_WALK_AXIS if command.walk_held else 1.0
	var forward_input := clampf(-command.move.y, -1.0, 1.0) * axis_scale
	var right_input := clampf(command.move.x, -1.0, 1.0) * axis_scale
	var up_input := float(int(command.jump_held) - int(command.crouch_held)) * axis_scale
	var maximum_axis := maxf(absf(forward_input), maxf(absf(right_input), absf(up_input)))
	if maximum_axis <= 0.0:
		# PM_CmdScale is 0 for a still command; PM_WaterMove then wishes straight down.
		return Vector3.DOWN * SINK_SPEED
	var total := sqrt(
		forward_input * forward_input + right_input * right_input + up_input * up_input
	)
	# PM_CmdScale; the normalized command already carries its division by 127.
	var command_scale: float = profile.run_speed * maximum_axis / total
	# Source adds the up axis to world Z, not the view's up, so pitch does not tilt swimming up.
	var wish := (forward * forward_input + right * right_input) * command_scale
	wish.y += command_scale * up_input
	return wish


func _drop_water_jump_timer(state: RefCounted, milliseconds: int) -> void:
	if state.water_jump_time_ms <= 0:
		return
	state.water_jump_time_ms = maxi(0, state.water_jump_time_ms - milliseconds)


## PM_CheckWaterJump. Its probes arrive as observations: barrier is solid 30 units ahead, 4 above
## the source origin; clear_above is no contents at all 16 units higher, so water refuses it too.
func _check_water_jump(state: RefCounted, forward: Vector3, observation: Dictionary) -> bool:
	if state.water_jump_time_ms > 0:
		return false
	if state.water_level != 2:
		return false
	if not bool(observation.get("barrier", false)):
		return false
	if not bool(observation.get("clear_above", false)):
		return false
	# Source scales the full view vector, not the flattened one it probed with.
	state.velocity = forward * WATER_JUMP_FORWARD_SPEED
	state.velocity.y = WATER_JUMP_UP_SPEED
	state.water_jump_time_ms = SOURCE_WATER_JUMP_TIME_MS
	return true


## PM_WaterJumpMove. Gravity is subtracted twice a step, as in the source: PM_StepSlideMove(qtrue)
## folds one step into the velocity it restores under pm_time, and the caller subtracts another.
## The adapter restores that pre-collision velocity too, so the arc is the source's.
func _water_jump_move(state: RefCounted, profile: RefCounted, delta: float) -> void:
	state.velocity.y -= 2.0 * profile.gravity * delta
	if state.velocity.y < 0.0:
		# Falling again ends the no-control window early.
		state.water_jump_time_ms = 0
