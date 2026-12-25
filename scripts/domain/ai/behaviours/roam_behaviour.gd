extends RefCounted
## Roam: with nothing sensed and nothing remembered, walk the map rather than stand
## still. The host offers a point of its navigation graph; the bot runs there, turns
## round once on arrival, then takes the next one. Any sighting or contact ends it.
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")

## A roam that has not arrived by now is abandoned and another point taken.
const ROAM_GIVE_UP_MS: int = 30000
## When no route leaves the bot's own position (a shut door, a ledge), it walks
## straight at the roam point this long before choosing again.
const ROAM_DIRECT_MS: int = 1500


static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if state.roam_direct_until_ms > now:
		var toward := Vector2(state.roam_goal.x - observation.self_position.x, state.roam_goal.z - observation.self_position.z)
		if toward.length_squared() > 0.0001:
			Steering.track(profile, command, state.step_ms, atan2(-toward.x, -toward.y), 0.0, true)
			# The host answers a bot a door leaf covers with its own position: running on would
			# take it straight into the leaf.
			command.move = Vector2(0.0, -1.0)
		return Steering.result(state, command, "roam_direct")
	if state.look_around_until_ms > now:
		# One full turn at search speed: the rate limit in Steering.track makes it continuous.
		Steering.track(profile, command, state.step_ms, command.aim_yaw + 1.0, 0.0, true, false)
		return Steering.result(state, command, "look_around")
	if state.roaming:
		if now - state.roam_started_ms > ROAM_GIVE_UP_MS:
			stop(state)
			return Steering.result(state, command, "roam_abandoned")
		var on_route: bool = observation.navigation_status != "none" and observation.navigation_goal == state.roam_goal
		if on_route and observation.navigation_status == "route":
			Steering.walk_facing_travel(profile, command, observation, state.step_ms, false)
			return Steering.result(state, command, "roam")
		if on_route and observation.navigation_status == "arrived":
			stop(state)
			state.look_around_until_ms = now + int(TAU / Steering.search_yaw_rate(profile) * 1000.0)
			return Steering.result(state, command, "look_around")
		if on_route and observation.navigation_status == "unreachable":
			stop(state)
			state.roam_direct_until_ms = now + ROAM_DIRECT_MS
			return Steering.result(state, command, "roam_unreachable")
		return Steering.result(state, command, "await_roam_route")
	if observation.roam_available:
		state.roaming = true
		state.roam_goal = observation.roam_point
		state.roam_started_ms = now
		return Steering.result(state, command, "roam")
	return Steering.result(state, command, "idle")


## Ends any roam in progress, and the look-around and blind walk that follow one.
static func stop(state: RefCounted) -> void:
	state.roaming = false
	state.roam_started_ms = -1
	state.look_around_until_ms = -1
	state.roam_direct_until_ms = -1
