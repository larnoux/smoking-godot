extends RefCounted
## Go: walk to a remembered point (`act`), face it for the last stretch, then search round it; or walk to a goal the
## host offered (`follow_offer`), then finish or hold it.
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")

## Within this flat distance of a remembered or heard point the bot has arrived: it stops and looks instead of walking
## on into whoever is standing there, as two bots chasing each other's footsteps would.
const ARRIVAL_METRES: float = 2.0
## On the last stretch the bot faces the point, not the route, so a route bending round a corner does not walk it
## past its enemy looking the other way.
const FACE_GOAL_METRES: float = 6.0
const GOAL_GIVE_UP_MS: int = 45000
## Finishes on arrival, without the look round.
const EXPLORE_GOAL_KIND: String = "explore"
## Reached exactly, for the Bank Robbery bag's thin touch band (a port invention): its own arrival radius, a straight
## walk over the last metres, and a short give-up. Every other kind keeps `ARRIVAL_METRES` and `GOAL_GIVE_UP_MS`.
const EXACT_GOAL_KIND: String = "mode_fact_exact"
const EXACT_ARRIVAL_METRES: float = 0.2
const EXACT_DIRECT_METRES: float = 3.0
const EXACT_SLOW_METRES: float = 1.0
## The slowest the last stretch is walked, as a share of the walking speed.
const EXACT_MIN_MOVE: float = 0.2
const EXACT_GIVE_UP_MS: int = 6000
## A guard's post on a leash (a port invention): held as a "mode_fact" goal, but see `beyond_leash`.
const POST_GOAL_KIND: String = "mode_fact_post"
## Flat metres. A post is at most 12 m from the bag it watches (`DefendPosts.BAG_POST_MAX_M`) and 10 m from its exit's
## centre, so the guarded place is always inside the leash.
const POST_LEASH_METRES: float = 12.0


## `nav_matches` is whether the observation's route leads to `goal` and was requested
## no later than the bot's last knowledge of it (the selector's goal lock).
static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted, goal: Vector3, nav_matches: bool) -> RefCounted:
	if _turn_to_near(profile, observation, state, command):
		return Steering.result(state, command, "search")
	var to_goal := Vector2(goal.x - observation.self_position.x, goal.z - observation.self_position.z)
	var close: bool = to_goal.length() <= ARRIVAL_METRES
	if nav_matches and observation.navigation_status == "route" and not close:
		if to_goal.length() <= FACE_GOAL_METRES:
			Steering.walk_facing(profile, command, observation, state.step_ms, atan2(-to_goal.x, -to_goal.y), true)
		else:
			Steering.walk_facing_travel(profile, command, observation, state.step_ms, true)
		return Steering.result(state, command, "investigate")
	if nav_matches and observation.navigation_status == "unreachable" and not close:
		state.has_location = false
		return Steering.result(state, command, "unreachable")
	if close or (nav_matches and observation.navigation_status == "arrived"):
		if state.search_started_ms < 0:
			state.search_started_ms = observation.host_time_ms
			# Arriving short of the point, look at it: whatever made the noise is
			# standing there, and it is what the view cone has to take in.
			if to_goal.length() > 0.5:
				state.last_seen_aim_yaw = atan2(-to_goal.x, -to_goal.y)
		var seconds: float = float(observation.host_time_ms - state.search_started_ms) / 1000.0
		Steering.track(profile, command, state.step_ms, state.last_seen_aim_yaw + sin(seconds * 2.5) * 0.9, state.last_seen_aim_pitch, true)
		return Steering.result(state, command, "search")
	return Steering.result(state, command, "await_route")


## The near turn: with the enemy's contact (else the last sighting) within the table's `near_turn_m`, the bot stands and
## turns to them first, so it neither finishes a look round nor walks off with its back to them, until it is within the
## flick's `from` angle (0.35 rad if the profile has none). It re-centres the search sway on them. Returns whether it turned.
static func _turn_to_near(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> bool:
	var table: RefCounted = state.stances
	if table == null or not table.is_loaded():
		return false
	var near: float = table.near_turn_m()
	if near <= 0.0:
		return false
	var point: Vector3 = state.last_seen_position
	var toward := Vector2(point.x - observation.self_position.x, point.z - observation.self_position.z)
	if observation.contact:
		var heard := Vector2(observation.contact_position.x - observation.self_position.x, observation.contact_position.z - observation.self_position.z)
		if heard.length() <= near:
			toward = heard
	if toward.length() > near or toward.length_squared() <= Steering.FACE_MIN_DISTANCE_SQ:
		return false
	var yaw: float = atan2(-toward.x, -toward.y)
	state.last_seen_aim_yaw = yaw
	var done_rad: float = profile.turn_flick_from_rad if profile.turn_flick_from_rad > 0.0 else 0.35
	if absf(wrapf(yaw - command.aim_yaw, -PI, PI)) <= done_rad:
		return false
	Steering.track(profile, command, state.step_ms, yaw, 0.0, true)
	return true


## Walks to the offered goal in `state`, then looks round once and finishes, or holds
## and watches until the offer is withdrawn. `nav_matches` is whether the observation's
## route leads to the goal (the selector's goal lock for offers).
## An "explore" goal finishes on arrival with no look round: it is a waypoint of a walk, not a place to search.
static func follow_offer(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted, nav_matches: bool) -> RefCounted:
	var now: int = observation.host_time_ms
	if state.goal_look_until_ms >= 0:
		# Steering.track's rate limit makes the turn round continuous.
		if state.goal_look_until_ms > now:
			Steering.track(profile, command, state.step_ms, command.aim_yaw + 1.0, 0.0, true, false)
			return Steering.result(state, command, "goal_look_around")
		drop_offer(state, "arrived", now)
		return Steering.result(state, command, "goal_done")
	match goal_progress(observation, state, nav_matches):
		"abandoned":
			return Steering.result(state, command, "goal_abandoned")
		"unreachable":
			return Steering.result(state, command, "goal_unreachable")
		"arrived":
			return Steering.result(state, command, "goal_done")
	var to_goal := Vector2(state.goal_point.x - observation.self_position.x, state.goal_point.z - observation.self_position.z)
	var exact: bool = str(state.goal_kind) == EXACT_GOAL_KIND
	var close: bool = to_goal.length() <= (EXACT_ARRIVAL_METRES if exact else ARRIVAL_METRES)
	var arrived: bool = close or (nav_matches and observation.navigation_status == "arrived" and not exact)
	if exact and not close and to_goal.length() <= EXACT_DIRECT_METRES:
		_walk_onto(profile, state, command, to_goal)
		return Steering.result(state, command, "goal")
	if nav_matches and observation.navigation_status == "route" and not close:
		Steering.walk_facing_travel(profile, command, observation, state.step_ms, false)
		return Steering.result(state, command, "goal")
	if arrived:
		if not state.goal_hold and state.goal_look_until_ms < 0:
			# The arrival `goal_progress` stamped: look round once, at search speed.
			state.goal_look_until_ms = now + int(TAU / Steering.search_yaw_rate(profile) * 1000.0)
			return Steering.result(state, command, "goal_look_around")
		if state.goal_hold:
			if is_finite(observation.offered_goal_yaw):
				# The host said which way to face (a guard's watch point): turn to it and stay on it, with no sway.
				Steering.track(profile, command, state.step_ms, observation.offered_goal_yaw, 0.0, true)
				return Steering.result(state, command, "goal_hold")
			var seconds: float = float(now - state.goal_arrived_ms) / 1000.0
			Steering.track(profile, command, state.step_ms, state.goal_hold_yaw + sin(seconds * 2.5) * 0.9, 0.0, true)
			return Steering.result(state, command, "goal_hold")
	return Steering.result(state, command, "await_goal_route")


## The offered goal's bookkeeping for this think, shared by `follow_offer` and by a route-firing bot (`bot_selector.decide`).
## Returns "" while the goal is still under way (or being held, or its arrival is yet to be acted on), and otherwise how it ended,
## after doing the state change:
## - "abandoned": `GOAL_GIVE_UP_MS` passed without arriving (the offer is dropped);
## - "unreachable": the route to the goal says so away from it (dropped);
## - "arrived": the goal is finished on arrival and dropped, which is the case for an "explore" goal (no look round) and, with
##   `complete_on_arrival`, for any goal that is not a hold. A bot already in its look round counts as arrived too.
## Reaching the goal otherwise stamps `goal_arrived_ms` and `goal_hold_yaw` and returns "": the caller starts the look round or
## holds. `nav_matches` is whether the observation's route leads to the goal.
static func goal_progress(observation: RefCounted, state: RefCounted, nav_matches: bool, complete_on_arrival: bool = false) -> String:
	var now: int = observation.host_time_ms
	var to_goal := Vector2(state.goal_point.x - observation.self_position.x, state.goal_point.z - observation.self_position.z)
	# An exact goal: its own radius, no arrival from the route (which ends on the nearest graph point), a short give-up,
	# and no route verdict within `EXACT_DIRECT_METRES`, where it is walked straight.
	var exact: bool = str(state.goal_kind) == EXACT_GOAL_KIND
	var close: bool = to_goal.length() <= (EXACT_ARRIVAL_METRES if exact else ARRIVAL_METRES)
	var arrived: bool = close or (nav_matches and observation.navigation_status == "arrived" and not exact)
	var direct: bool = exact and to_goal.length() <= EXACT_DIRECT_METRES
	if not arrived and state.goal_arrived_ms < 0 and now - state.goal_started_ms > (EXACT_GIVE_UP_MS if exact else GOAL_GIVE_UP_MS):
		drop_offer(state, "abandoned", now)
		return "abandoned"
	if nav_matches and observation.navigation_status == "route" and not close:
		return ""
	if nav_matches and (observation.navigation_status == "unreachable" or (exact and observation.navigation_status == "arrived")) and not close and not direct:
		drop_offer(state, "unreachable", now)
		return "unreachable"
	if arrived or (complete_on_arrival and state.goal_arrived_ms >= 0):
		if state.goal_arrived_ms < 0:
			state.goal_arrived_ms = now
			# Watch from the way the route last led the bot: that is the facing it has.
			state.goal_hold_yaw = observation.self_aim_yaw
			if not state.goal_hold and str(state.goal_kind) == EXPLORE_GOAL_KIND:
				drop_offer(state, "arrived", now)
				return "arrived"
		if complete_on_arrival and not state.goal_hold:
			drop_offer(state, "arrived", now)
			return "arrived"
	return ""


## Ends the goal in `state` with `outcome` ("" for a withdrawn one). The point and kind
## stay, so the offer that was just finished can be told from a new one.
static func drop_offer(state: RefCounted, outcome: String, now_ms: int) -> void:
	state.goal_active = false
	state.goal_outcome = outcome
	state.goal_done_ms = now_ms
	state.goal_look_until_ms = -1


## True when the adopted goal is a leashed post and `point` lies more than `POST_LEASH_METRES` from it on the flat. The
## selector then takes no contact there and drops a remembered enemy there once out of sight; one in view is fought.
static func beyond_leash(state: RefCounted, point: Vector3) -> bool:
	if not state.goal_active or str(state.goal_kind) != POST_GOAL_KIND:
		return false
	return Vector2(point.x - state.goal_point.x, point.z - state.goal_point.z).length() > POST_LEASH_METRES


## Walks straight at the flat offset `to_goal`, facing along it, slowing over the last `EXACT_SLOW_METRES`. The move is
## in the frame of the aim this command sets.
static func _walk_onto(profile: RefCounted, state: RefCounted, command: RefCounted, to_goal: Vector2) -> void:
	var distance: float = to_goal.length()
	if distance * distance > Steering.FACE_MIN_DISTANCE_SQ:
		Steering.track(profile, command, state.step_ms, atan2(-to_goal.x, -to_goal.y), 0.0, true)
	var share: float = clampf(distance / EXACT_SLOW_METRES, EXACT_MIN_MOVE, 1.0)
	command.move = (to_goal.normalized() * share).rotated(command.aim_yaw).limit_length(1.0)
	command.walk_held = true
