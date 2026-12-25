extends RefCounted
## Evade outranks every other action while a hazard seen within 1.5 seconds threatens
## the bot or its next route segment. Route to safety or walk straight if clear.
## Without a usable route or point, run directly away from the hazard.
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")

## Within this flat distance of the flee point the bot has arrived and stands.
const ARRIVAL_METRES: float = 0.5


static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	if observation.evade_available:
		var to_point := Vector2(observation.evade_point.x - observation.self_position.x, observation.evade_point.z - observation.self_position.z)
		var on_route: bool = observation.navigation_status != "none" and observation.navigation_goal == observation.evade_point
		if to_point.length() <= ARRIVAL_METRES or (on_route and observation.navigation_status == "arrived"):
			# Arrived and still covered: stand rather than walk back in. The host picks a new point.
			return Steering.result(state, command, "evade")
		if on_route and observation.navigation_status == "route":
			Steering.walk_facing_travel(profile, command, observation, state.step_ms, false)
			return Steering.result(state, command, "evade")
		if observation.evade_direct:
			_walk_towards(profile, state, command, to_point)
			return Steering.result(state, command, "evade")
	var away := Vector2(observation.self_position.x - observation.hazard_point.x, observation.self_position.z - observation.hazard_point.z)
	if away.length_squared() < 0.0001:
		away = Vector2(0.0, 1.0)
	_walk_towards(profile, state, command, away)
	return Steering.result(state, command, "evade_await_route")


## Runs along the flat direction `toward`, in the frame of the aim this command sets.
static func _walk_towards(profile: RefCounted, state: RefCounted, command: RefCounted, toward: Vector2) -> void:
	var yaw: float = atan2(-toward.x, -toward.y)
	Steering.track(profile, command, state.step_ms, yaw, 0.0, true)
	command.move = toward.normalized().rotated(command.aim_yaw).limit_length(1.0)
	command.walk_held = false
