extends RefCounted
## Solve launch pitch in radians using world gravity and Y-up metres, without bounce.
## Correct for eye motion and +0.1 bias (g_weapon.c:1398-1423, bg_misc.c:3231-3284).
const ThrowLaunch = preload("res://scripts/domain/weapons/throw_launch.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

const WEAPON_ID: String = "wp_dynamite"
const UNITS_PER_METRE: float = 32.0
## Nearer than this (flat, metres) there is no useful arc: the throw would be a drop.
const MIN_RANGE_M: float = 0.5
## The refinement stops when the stick passes within this many source units (3 cm) of the target height.
const CONVERGED_UNITS: float = 1.0
## A solution whose real launch (with the source's snapping of the base, the velocity and the angles)
## still misses by more than this many metres is refused.
const ACCEPT_MISS_M: float = 0.25
const MAX_ITERATIONS: int = 40
## The refinement never moves the pitch by more than this in one step (radians).
const MAX_STEP: float = 0.05


## Returns `{ok, reason, pitch, yaw, flight_s, miss_m, high}`. `pitch` is positive looking up, `yaw` is the
## Godot `rotation.y`; `flight_s` is the time from the stick leaving the hand to it being level with the
## target; `miss_m` is how far the REAL launch (`ThrowLaunch`, snapped as the source snaps it) passes from
## the target at that moment. `reason` is "" or one of "out_of_range" (further than the arc reaches),
## "too_close", "pitch_limit" (the view cannot look that far up) and "no_convergence".
static func solve(eye: Vector3, target: Vector3, high: bool = false, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> Dictionary:
	var result: Dictionary = {"ok": false, "reason": "", "pitch": 0.0, "yaw": 0.0, "flight_s": 0.0, "miss_m": INF, "high": high}
	if not eye.is_finite() or not target.is_finite():
		result.reason = "out_of_range"
		return result
	var from: Vector3 = _to_source(eye)
	var to: Vector3 = _to_source(target)
	var flat := Vector2(to.x - from.x, to.y - from.y)
	var yaw_source: float = atan2(flat.y, flat.x)
	result.yaw = wrapf(yaw_source + PI / 2.0, -PI, PI)
	if flat.length() < MIN_RANGE_M * UNITS_PER_METRE:
		result.reason = "too_close"
		return result
	var speed: float = float(ThrowLaunch.SPEEDS[WEAPON_ID])
	var gravity: float = trajectory_gravity
	var d: float = flat.length()
	var h: float = to.z - (from.z + ThrowLaunch.EYE_RISE)
	var discriminant: float = speed * speed * speed * speed - gravity * (gravity * d * d + 2.0 * h * speed * speed)
	if discriminant < 0.0:
		result.reason = "out_of_range"
		return result
	var root: float = sqrt(discriminant)
	var tangent: float = (speed * speed + root) / (gravity * d) if high else (speed * speed - root) / (gravity * d)
	var pitch: float = atan(tangent)
	var previous: float = pitch + 0.01
	var previous_error: float = _height_error(from, to, yaw_source, previous, trajectory_gravity)
	var error: float = _height_error(from, to, yaw_source, pitch, trajectory_gravity)
	var iterations: int = 0
	while absf(error) > CONVERGED_UNITS and iterations < MAX_ITERATIONS:
		iterations += 1
		var slope: float = (error - previous_error) / (pitch - previous) if absf(pitch - previous) > 1e-9 else 0.0
		if absf(slope) < 1e-6:
			break
		var step: float = clampf(-error / slope, -MAX_STEP, MAX_STEP)
		previous = pitch
		previous_error = error
		pitch += step
		error = _height_error(from, to, yaw_source, pitch, trajectory_gravity)
	if absf(pitch) > Command.MAX_AIM_PITCH:
		result.reason = "pitch_limit"
		return result
	var launch: Dictionary = launch_for(eye, pitch, result.yaw)
	var miss: Dictionary = _miss(launch, target, trajectory_gravity)
	result.pitch = pitch
	result.flight_s = float(miss.seconds)
	result.miss_m = float(miss.distance)
	if float(miss.distance) > ACCEPT_MISS_M:
		result.reason = "no_convergence"
		return result
	result.ok = true
	return result


## The farthest flat range (metres) an arc reaches from `eye` to a target `height_m` above it, ignoring
## the eye's rise and slide (they move it by a few centimetres). Zero when the target is out of reach
## at any pitch. The textbook bound v^2/g at equal height is 17.0 m for a stick.
static func max_range_m(height_m: float = 0.0, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> float:
	var speed: float = float(ThrowLaunch.SPEEDS[WEAPON_ID])
	var gravity: float = trajectory_gravity
	var h: float = height_m * UNITS_PER_METRE
	var under: float = speed * speed * speed * speed - 2.0 * gravity * h * speed * speed
	if under < 0.0:
		return 0.0
	return sqrt(under) / gravity / UNITS_PER_METRE


## The real launch (`ThrowLaunch.launch`, in source units) of a throw from `eye` at this pitch and yaw,
## with the angles put through the usercmd round trip as `RangeProjectiles.thrower_from_actor` does.
static func launch_for(eye: Vector3, pitch: float, yaw: float) -> Dictionary:
	var viewangles := ThrowLaunch.quantize_viewangles(Vector3(-rad_to_deg(pitch), fposmod(rad_to_deg(yaw) - 90.0, 360.0), 0.0))
	return ThrowLaunch.launch(_to_source(eye), 0.0, viewangles, Vector3.ZERO, WEAPON_ID)


## Where a launch's stick is `seconds` after it leaves the hand, in Godot metres (free flight: no walls).
static func position_at(launch: Dictionary, seconds: float, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> Vector3:
	var at_ms: int = int(launch.get("trTime", 0)) + roundi(seconds * 1000.0)
	return _to_godot(ThrowLaunch.evaluate(launch, at_ms, trajectory_gravity))


## `steps + 1` points of the flight from the hand to `flight_s` seconds, in Godot metres.
static func path(launch: Dictionary, flight_s: float, steps: int, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> PackedVector3Array:
	var points := PackedVector3Array()
	var count: int = maxi(1, steps)
	for index: int in count + 1:
		points.append(position_at(launch, flight_s * float(index) / float(count), trajectory_gravity))
	return points


## The height error, in source units, of the continuous model at `pitch` (radians, up): the height of the
## stick when it is as far along the heading as the target is, minus the target's height.
static func _height_error(from: Vector3, to: Vector3, yaw_source: float, pitch: float, trajectory_gravity: float) -> float:
	var speed: float = float(ThrowLaunch.SPEEDS[WEAPON_ID])
	var gravity: float = trajectory_gravity
	var heading := Vector2(cos(yaw_source), sin(yaw_source))
	# BG_ModifyEyeAngles: the eye rises and slides pitch/3.5 units along the flat heading (pitch in
	# source degrees, positive down: looking up slides the eye back).
	var slide: float = (-rad_to_deg(pitch)) / ThrowLaunch.EYE_PITCH_DIVISOR
	var eye_flat: Vector2 = Vector2(from.x, from.y) + heading * slide
	var eye_z: float = from.z + ThrowLaunch.EYE_RISE
	# The throw direction: forward with +0.1 on its vertical component, normalised.
	var direction := Vector3(cos(pitch) * heading.x, cos(pitch) * heading.y, sin(pitch) + ThrowLaunch.EXPLOSIVE_UP_BIAS).normalized()
	var flat_speed: float = speed * Vector2(direction.x, direction.y).length()
	if flat_speed < 1e-6:
		return INF
	var along: float = (Vector2(to.x, to.y) - eye_flat).dot(heading)
	var seconds: float = along / flat_speed
	return eye_z + speed * direction.z * seconds - 0.5 * gravity * seconds * seconds - to.z


## How near the real launch passes to `target` (Godot metres) and when: the instant it is level with the
## target's horizontal distance along the launch's own heading.
static func _miss(launch: Dictionary, target: Vector3, trajectory_gravity: float) -> Dictionary:
	var base: Vector3 = _to_godot(launch.trBase)
	var delta: Vector3 = _to_godot_vector(launch.trDelta)
	var flat := Vector2(delta.x, delta.z)
	var seconds: float = 0.0
	if flat.length_squared() > 1e-9:
		seconds = maxf(0.0, (Vector2(target.x - base.x, target.z - base.z)).dot(flat.normalized()) / flat.length())
	var point: Vector3 = position_at(launch, seconds, trajectory_gravity)
	return {"seconds": seconds, "distance": point.distance_to(target)}


static func _to_source(point: Vector3) -> Vector3:
	return Vector3(-point.x, point.z, point.y) * UNITS_PER_METRE


static func _to_godot(source: Vector3) -> Vector3:
	return Vector3(-source.x, source.z, source.y) / UNITS_PER_METRE


static func _to_godot_vector(source: Vector3) -> Vector3:
	return Vector3(-source.x, source.z, source.y) / UNITS_PER_METRE
