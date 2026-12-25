extends RefCounted
## Turning, walking and result building shared by the bot behaviours. Every function
## is stateless: the difficulty profile and the bot's own SearchBotState come in as
## arguments, so Fight, Go and Roam share one copy of the aim-rate and steering rules.
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Decision = preload("res://scripts/domain/ai/bot_decision.gd")
## A route that asks for less travel than this (length squared, the same 0.01 cut-off
## `walk_facing_travel` uses) is no travel.
const TRAVEL_EPSILON_SQ: float = 0.0001
## A face point nearer than this (flat, squared: 5 cm) to the bot has no direction to turn to.
const FACE_MIN_DISTANCE_SQ: float = 0.0025
const CLIMB_REASON: String = "ladder"
## The stage of a climb on the column (`navigation_climb_stage`), the one that moves the body along the ladder.
const CLIMB_STAGE: String = "climb"
## A body on the column is not moved while its yaw is further than this from the ladder (30 degrees): pushed along
## the ladder's axis in a turned frame it would slide sideways out of the column.
const CLIMB_TURNING_RAD: float = PI / 6.0


## Turns towards the way the route leads and moves along it. Navigation steering is
## in the frame of the aim the observation reports, so it is carried into the frame
## of the aim this command sets, as the approach branch does.
static func walk_facing_travel(profile: RefCounted, command: RefCounted, observation: RefCounted, elapsed_ms: int, walk: bool) -> void:
	var travel: Vector2 = observation.navigation_move.rotated(-observation.self_aim_yaw)
	var yaw: float = atan2(-travel.x, -travel.y) if travel.length_squared() > 0.0001 else command.aim_yaw
	walk_facing(profile, command, observation, elapsed_ms, yaw, walk)


## Turns towards `yaw` while moving along the route. With no travel and `navigation_face` set, it turns to
## `navigation_face_point` instead: a door opens only for a level eye trace that meets it, and a parked bot has no
## route leg to turn it there.
static func walk_facing(profile: RefCounted, command: RefCounted, observation: RefCounted, elapsed_ms: int, yaw: float, walk: bool) -> void:
	if observation.navigation_face and observation.navigation_move.length_squared() <= TRAVEL_EPSILON_SQ:
		var toward := Vector2(observation.navigation_face_point.x - observation.self_position.x, observation.navigation_face_point.z - observation.self_position.z)
		if toward.length_squared() > FACE_MIN_DISTANCE_SQ:
			yaw = atan2(-toward.x, -toward.y)
	track(profile, command, elapsed_ms, yaw, 0.0, true)
	command.move = observation.navigation_move.rotated(command.aim_yaw - observation.self_aim_yaw).limit_length(1.0)
	command.walk_held = walk


## A climb fixes the view whatever the behaviour decided: `BotTravel_Ladder` sets MOVERESULT_MOVEMENTVIEW
## (be_ai_move.c:1975), which every battle node puts before the enemy (ai_dmnet.c:3356); the contact sweep runs along
## the body's forward, so a bot looking at the enemy would let go. Jump and crouch are released: they are
## PM_LadderMove's third axis, and a crouching bot pressing forward would not rise.
static func climb(profile: RefCounted, decision: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	var command: RefCounted = decision.command
	var yaw: float = climb_yaw(observation.self_position, observation.navigation_face_point, observation.self_aim_yaw)
	command.aim_yaw = observation.self_aim_yaw
	command.aim_pitch = observation.self_aim_pitch
	track(profile, command, state.step_ms, yaw, 0.0, true)
	command.move = observation.navigation_move.rotated(command.aim_yaw - observation.self_aim_yaw).limit_length(1.0)
	if observation.navigation_climb_stage == CLIMB_STAGE and absf(wrapf(yaw - command.aim_yaw, -PI, PI)) > CLIMB_TURNING_RAD:
		command.move = Vector2.ZERO
	command.primary_held = false
	command.alternate_held = false
	command.jump_held = false
	command.crouch_held = false
	command.walk_held = false
	state.primary_held = false
	state.alternate_held = false
	decision.reason = CLIMB_REASON


## The yaw from `position` to the face point, or `fallback` when the point is too near to give one.
static func climb_yaw(position: Vector3, face_point: Vector3, fallback: float) -> float:
	var toward := Vector2(face_point.x - position.x, face_point.z - position.z)
	return atan2(-toward.x, -toward.y) if toward.length_squared() > FACE_MIN_DISTANCE_SQ else fallback


## Whether a body at `position` with this yaw is further than CLIMB_TURNING_RAD from facing the point.
static func climb_turning(position: Vector3, face_point: Vector3, yaw: float) -> bool:
	return absf(wrapf(climb_yaw(position, face_point, yaw) - yaw, -PI, PI)) > CLIMB_TURNING_RAD


## The yaw rate while searching or walking a route: the profile's own `search_yaw_rate` when it sets one (a stance session), else
## the legacy table by id.
static func search_yaw_rate(profile: RefCounted) -> float:
	if profile.search_yaw_rate > 0.0:
		return profile.search_yaw_rate
	return float({"easy": 1.6, "normal": 2.8, "hard": 4.5}[profile.id])


static func search_pitch_rate(profile: RefCounted) -> float:
	if profile.search_pitch_rate > 0.0:
		return profile.search_pitch_rate
	return float({"easy": 1.2, "normal": 2.2, "hard": 3.5}[profile.id])


## The turn rate for `error_rad` still to go: `base_rate` up to `turn_flick_from_rad`, rising on a smoothstep to
## `base_rate * turn_flick_scale` at `turn_flick_full_rad`, so a bot flicks to a far target and slows for the last
## stretch. A scale of 1 or less (a profile with the flick off reads 0) returns `base_rate`.
static func flick_rate(profile: RefCounted, base_rate: float, error_rad: float) -> float:
	var scale: float = profile.turn_flick_scale
	if scale <= 1.0:
		return base_rate
	var from_rad: float = profile.turn_flick_from_rad
	var span: float = profile.turn_flick_full_rad - from_rad
	var error: float = absf(error_rad)
	var t: float = (1.0 if error >= from_rad else 0.0) if span <= 0.0 else clampf((error - from_rad) / span, 0.0, 1.0)
	return base_rate + (base_rate * scale - base_rate) * (t * t * (3.0 - 2.0 * t))


## Turns the aim towards (`yaw`, `pitch`) by what the rate allows over `elapsed_ms`. `flick` false holds the base rate whatever the angle:
## for a turn whose duration is the point (a look round at a constant rate), not a target to get on.
static func track(profile: RefCounted, command: RefCounted, elapsed_ms: int, yaw: float, pitch: float, searching: bool = false, flick: bool = true) -> void:
	var dt: float = float(elapsed_ms) / 1000.0
	var yaw_rate: float = profile.yaw_rate
	var pitch_rate: float = profile.pitch_rate
	if searching:
		yaw_rate = search_yaw_rate(profile)
		pitch_rate = search_pitch_rate(profile)
	var yaw_error: float = wrapf(yaw - command.aim_yaw, -PI, PI)
	var pitch_error: float = pitch - command.aim_pitch
	if flick:
		yaw_rate = flick_rate(profile, yaw_rate, yaw_error)
		pitch_rate = flick_rate(profile, pitch_rate, pitch_error)
	command.aim_yaw += clampf(yaw_error, -yaw_rate * dt, yaw_rate * dt)
	command.aim_pitch = clampf(command.aim_pitch + clampf(pitch_error, -pitch_rate * dt, pitch_rate * dt), -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH)


## Records the buttons the command holds, so the next decision can release them, and
## wraps the command as the decision.
static func result(state: RefCounted, command: RefCounted, reason: String) -> RefCounted:
	state.primary_held = command.primary_held
	state.alternate_held = command.alternate_held
	state.reload_held = command.reload_held
	return Decision.new(command, reason)
