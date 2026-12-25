## A dry-ground movement approximation. Its parameters and ordering follow Smokin' Guns 1.1
## at 633725a6, bg_pmove.c:50-67, 542-592, 956-970, but it is not a line-by-line translation: Godot's
## sweep and slide, 60 Hz stepping and float arithmetic differ.
extends RefCounted

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const MovementState = preload("res://scripts/domain/movement/movement_state.gd")
const WaterMovementRules = preload("res://scripts/domain/movement/water_movement_rules.gd")

## bg_public.h:337 KNOCKTIME: how long ps.stats[STAT_KNOCKTIME] runs after a hit.
const KNOCKTIME_MS: int = 500
## bg_pmove.c:401-404: while STAT_KNOCKTIME runs, on the ground and in the air alike.
const KNOCK_ACCELERATION_SCALE: float = 0.25
## g_combat.c:1821-1827, before the push: a PART_LOWER hit clears the victim's velocity;
## any other located client hit keeps 60% of it.
const KNOCK_LEG_VELOCITY_SCALE: float = 0.0
const KNOCK_VELOCITY_SCALE: float = 0.6
## g_combat.c:1876-1883: the PMF_TIME_KNOCKBACK timer's bounds.
const KNOCKBACK_TIME_MIN_MS: int = 50
const KNOCKBACK_TIME_MAX_MS: int = 200


## g_active.c:1511-1521: once per accepted command, before pmove. The magnitude grows by
## the command's length and the knock ends once it reaches KNOCKTIME; a dead client's at once.
static func count_knock_time(state: RefCounted, msec: int, alive: bool = true) -> void:
	if state.knock_time_ms == 0:
		return
	if absi(state.knock_time_ms) >= KNOCKTIME_MS or not alive:
		state.knock_time_ms = 0
	elif state.knock_time_ms < 0:
		state.knock_time_ms -= msec
	else:
		state.knock_time_ms += msec


## PM_DropTimers' share of ps.pm_time (bg_pmove.c:3430-3439), which runs inside
## PmoveSingle before the move that reads PMF_TIME_KNOCKBACK.
static func drop_knockback_timer(state: RefCounted, msec: int) -> void:
	if state.knockback_time_ms <= 0:
		return
	state.knockback_time_ms = 0 if msec >= state.knockback_time_ms else state.knockback_time_ms - msec


## G_Damage's two knock blocks, in source order (g_combat.c:1817-1888). `knock`: -1 a leg
## hit, +1 another located client hit, 0 a blast, missile or the world. `speed` is m/s, 0
## when the hit had no direction. The timer is taken only when no pm_time runs (:1874): here
## neither this timer nor the water jump's (PMF_TIME_LAND has no port equivalent).
static func apply_knock(
	state: RefCounted, direction: Vector3, speed: float, knock: int, knockback_time_ms: int
) -> void:
	if knock != 0:
		state.knock_time_ms = -1 if knock < 0 else 1
		state.velocity *= KNOCK_LEG_VELOCITY_SCALE if knock < 0 else KNOCK_VELOCITY_SCALE
	if speed <= 0.0 or direction.length_squared() <= 0.0:
		return
	state.velocity += direction.normalized() * speed
	if state.knockback_time_ms == 0 and state.water_jump_time_ms <= 0:
		state.knockback_time_ms = clampi(knockback_time_ms, KNOCKBACK_TIME_MIN_MS, KNOCKBACK_TIME_MAX_MS)


func advance(
	state: RefCounted,
	command: RefCounted,
	profile: RefCounted,
	desired_direction: Vector3,
	grounded: bool,
	standing_clear: bool,
	delta: float
) -> void:
	_update_stance(state, command, standing_clear)
	var horizontal := Vector3(state.velocity.x, 0.0, state.velocity.z)
	var wish_magnitude := minf(desired_direction.length(), 1.0)
	var desired := desired_direction.normalized() if wish_magnitude > 0.0 else Vector3.ZERO
	var max_speed := _capped_speed(command, profile, state.crouched, state.water_level) * wish_magnitude
	# bg_pmove.c:986-999, 319-326: during PMF_TIME_KNOCKBACK, PM_WalkMove uses
	# pm_airaccelerate and keeps gravity, and PM_Friction skips its ground term only.
	var knocked_back: bool = state.knockback_time_ms > 0
	var acceleration_scale: float = KNOCK_ACCELERATION_SCALE if state.knock_time_ms != 0 else 1.0
	if grounded:
		horizontal = _apply_friction(horizontal, profile, state.water_level, delta, not knocked_back)
		var ground_acceleration: float = profile.air_acceleration if knocked_back else profile.ground_acceleration
		horizontal = _accelerate(horizontal, desired, max_speed, ground_acceleration * acceleration_scale, delta)
	else:
		horizontal = _accelerate(horizontal, desired, max_speed, profile.air_acceleration * acceleration_scale, delta)

	var vertical: float = state.velocity.y
	if grounded:
		if command.jump_held and not state.jump_latched:
			vertical = profile.jump_speed
			horizontal *= 0.75
			state.jump_latched = true
		elif knocked_back:
			vertical -= profile.gravity * delta
		elif vertical < 0.0:
			vertical = 0.0
	else:
		vertical -= profile.gravity * delta
	if not command.jump_held:
		state.jump_latched = false
	state.velocity = Vector3(horizontal.x, vertical, horizontal.z)


func _update_stance(state: RefCounted, command: RefCounted, standing_clear: bool) -> void:
	if command.crouch_held:
		state.crouched = true
	elif standing_clear:
		state.crouched = false


func _capped_speed(
	command: RefCounted, profile: RefCounted, crouched: bool, water_level: int
) -> float:
	var cap: float = profile.walk_speed if command.walk_held else profile.run_speed
	if crouched:
		cap = minf(cap, profile.crouch_speed)
	if command.reload_active:
		cap = minf(cap, profile.reload_speed)
	# Wading is one more clamp in PM_CmdScale's sequence, not a multiplier. Only depth 1
	# reaches here: deeper water goes to the swimming rules.
	if water_level > 0:
		cap = minf(cap, profile.run_speed * WaterMovementRules.wade_speed_scale(water_level))
	return cap


func _apply_friction(
	horizontal: Vector3, profile: RefCounted, water_level: int, delta: float, ground_term: bool = true
) -> Vector3:
	var speed := horizontal.length()
	if speed <= 0.0:
		return Vector3.ZERO
	var drop: float = 0.0
	if ground_term:
		drop = maxf(speed, profile.stop_speed) * profile.ground_friction * delta
	# PM_Friction adds the water term on top of the ground term while wading.
	if water_level > 0:
		drop += speed * WaterMovementRules.SOURCE_WATER_FRICTION * float(water_level) * delta
	var retained := maxf(0.0, speed - drop) / speed
	return horizontal * retained


func _accelerate(
	horizontal: Vector3,
	desired: Vector3,
	max_speed: float,
	acceleration: float,
	delta: float
) -> Vector3:
	if desired == Vector3.ZERO:
		return horizontal
	var current_speed := horizontal.dot(desired)
	var additional_speed := max_speed - current_speed
	if additional_speed <= 0.0:
		return horizontal
	var acceleration_speed := minf(additional_speed, acceleration * max_speed * delta)
	return horizontal + desired * acceleration_speed
