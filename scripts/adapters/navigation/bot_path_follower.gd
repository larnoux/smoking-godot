extends RefCounted
const Navigation = preload("res://scripts/adapters/navigation/greybox_navigation.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
const FollowGeometry = preload("res://scripts/domain/ai/route_follow_geometry.gd")

const QUERY_INTERVAL_MS: int = 250

## Every skipped point must lie in the corridor, because `segment_clear` alone lets a bot cut across a hole.
const SHORTCUT_LOOKAHEAD: int = 8
const SHORTCUT_MAX_M: float = 8.0
const CORRIDOR_M: float = FollowGeometry.CORRIDOR_M
const SHORTCUT_MAX_PROBES: int = 4
## A bot parked this long at an approach stub, with no door seen moving, is unreachable.
const STUB_BLOCKED_TIMEOUT_MS: int = 3000
const STUB_PARK_CAP_MS: int = 10000
const STUB_BLOCKED_REASON: String = "stub_blocked_timeout"
## Farther than a yield sidestep goes (0.9 m plus momentum), so a sidestep does not count as leaving the stub.
const STUB_LEFT_M: float = 1.25
const ARRIVAL_DISPLACED_M: float = 1.0
const BODY_SENSE_M: float = 2.0
const BODY_MAX_DY_M: float = 1.5
## A body is in the way when it is within this flat distance and this cone around the direction of travel.
const BODY_AHEAD_M: float = 1.3
const BODY_AHEAD_DEGREES: float = 60.0
const BODY_YIELD_AFTER_MS: int = 500
const BODY_YIELD_MS: int = 900
const BODY_YIELD_LATERAL_M: float = 0.9
const BODY_YIELD_PACE: float = 0.5
## A 1 m lattice is never more than 0.71 m from any spot.
const BODY_YIELD_GROUND_M: float = 0.75
## A failed yield steps aside and walks back, so distance gained, not the progress clock, clears the count.
const BODY_YIELD_TRIES: int = 3
const BODY_CLEARED_M: float = 1.5
const BODY_BLOCKED_REASON: String = "body_blocked"
## Ladder stages, as `ladder_climb` names them. While a climb runs nothing else here acts on the bot.
const LADDER_TO_COLUMN: String = "to_column"
const LADDER_CLIMB: String = Steering.CLIMB_STAGE
const LADDER_EXIT: String = "exit"
## The column is 1 unit off the face and the contact sweep reaches 2.
const LADDER_COLUMN_M: float = 0.15
const LADDER_ARRIVE_M: float = FollowGeometry.LADDER_ARRIVE_M
## No progress for this long ends the climb. Progress is flat distance in the two walks and height on the column.
const LADDER_STALL_MS: int = 1800
const LADDER_PROGRESS_M: float = 0.04
const LADDER_OVER_M: float = 0.25
## A bot this far below `exit_y` after stepping off has fallen and climbs again, at most LADDER_MAX_FALLS times.
const LADDER_FELL_M: float = 0.5
const LADDER_MAX_FALLS: int = 2
const LADDER_BLOCKED_REASON: String = "ladder_blocked"
const LADDER_RESUME_REASON: String = "ladder_resume"
var navigation := Navigation.new()
## The movement profile's `step_height`, the same number the navigation holds: keep one copy.
var max_step_y: float = MovementSettingsLoader.profile().step_height
var shortcut: bool = true
## Above zero, two parallel lines this far either side of `segment_clear` must also be clear.
var shortcut_margin: float = 0.0
## The route point steered at, at or beyond `waypoint`, which still indexes the next unpassed point.
var aim: int = -1
var shortcut_picks: int = 0
var shortcut_rays: int = 0
var shortcut_skipped: int = 0
var _aim_direction := Vector2.ZERO
## True when the aim point is reached within 0.12 m, slowing, rather than passed: at a route end, at a step, or when no shortcut was found.
var _aim_terminal: bool = true
var _probed_navigation: Object = null
var _can_clear: bool = false
var _can_travel: bool = false
var _can_ladder: bool = false
var _can_ladder_near: bool = false
var configured: bool = false
var path: PackedVector3Array = PackedVector3Array()
var goal: Vector3 = Vector3.ZERO
var waypoint: int = 0
var next_query_ms: int = 0
var last_position: Vector3 = Vector3.ZERO
var last_progress_ms: int = 0
var active: bool = false
var status: String = "none"
var query_reason: String = "none"
var best_distance: float = INF
var needs_query: bool = false
var query_goal: Vector3 = Vector3.ZERO
var query_observed_tick: int = -1
var query_result_tick: int = -1
var request_id: int = 0
var status_tick: int = -1
## Survives the parked bot's re-queries, so a bot re-queried into the same stub times out at once.
var stub_since_ms: int = -1
var stub_first_ms: int = -1
var _stub_goal: Vector3 = Vector3.ZERO
var _stub_anchor: Vector3 = Vector3.ZERO
var _bodies: Array[Vector3] = []
var _yield_until_ms: int = -1
var _yield_direction := Vector3.ZERO
var _yield_side := Vector3.ZERO
var _yield_from := Vector3.ZERO
## Not cleared by a re-query, or a bot replanning every 250 ms would never run out of tries.
var _yield_tries: int = 0
var _yield_origin := Vector3.ZERO
var _yield_travel := Vector3.ZERO
var yields: int = 0
## `reset` leaves this alone, because the follower is reset before the explore director reads the outcome.
var body_blocked_goal: Vector3 = Vector3.INF
var _blocked_next: Vector3 = Vector3.INF
var _ladder_stage: String = ""
var _ladder: Dictionary = {}
var _ladder_steering := Vector3.ZERO
var _ladder_best: float = INF
var _ladder_progress_ms: int = 0
var _ladder_falls: int = 0
## The climb came from `ladder_near`, whose route ends at the far waypoint rather than the goal, so its end owes a query.
var _ladder_resumed: bool = false

func configure(world: World3D) -> void:
	navigation.configure(world)
	configured = true

func reset() -> void:
	path = PackedVector3Array()
	goal = Vector3.ZERO
	waypoint = 0
	aim = -1
	_aim_terminal = true
	next_query_ms = 0
	last_position = Vector3.ZERO
	last_progress_ms = 0
	active = false
	status = "none"
	query_reason = "none"
	best_distance = INF
	needs_query = false
	query_goal = Vector3.ZERO
	query_observed_tick = -1
	query_result_tick = -1
	request_id = 0
	status_tick = -1
	stub_since_ms = -1
	stub_first_ms = -1
	_stub_goal = Vector3.ZERO
	_stub_anchor = Vector3.ZERO
	_bodies.clear()
	_yield_until_ms = -1
	_yield_direction = Vector3.ZERO
	_yield_side = Vector3.ZERO
	_yield_tries = 0
	_blocked_next = Vector3.INF
	_ladder_stage = ""
	_ladder = {}
	_ladder_steering = Vector3.ZERO
	_ladder_resumed = false

## {} or `{"face_point", "stage"}`; the bot looks at the face point, since the contact sweep runs along its forward.
func ladder_climb() -> Dictionary:
	if _ladder_stage.is_empty():
		return {}
	# Off the column the bot faces where it goes, as BotTravel_Ladder does, because facing the ladder would hold it there.
	return {"face_point": _ladder.target if _ladder_stage == LADDER_EXIT else FollowGeometry.ladder_face_point(_ladder), "stage": _ladder_stage}


## True while the bot is on the column but still too far turned to be moved along it.
func ladder_turning(position: Vector3, yaw: float) -> bool:
	return _ladder_stage == LADDER_CLIMB and Steering.climb_turning(position, FollowGeometry.ladder_face_point(_ladder), yaw)

## Where a parked bot must face for its eye trace to meet the door, else INF.
func approach_face_point() -> Vector3:
	return _blocked_next if query_reason == "approach_dynamic_obstacle" else Vector3.INF

func set_nearby_bodies(points: Array[Vector3]) -> void:
	_bodies.assign(points)

func follow(position: Vector3, permitted_goal: Vector3, now_ms: int, observed_tick: int = 0, host_tick: int = 0) -> Dictionary:
	var result: Dictionary = _follow(position, permitted_goal, now_ms, observed_tick, host_tick)
	_bodies.clear()
	return result

func _follow(position: Vector3, permitted_goal: Vector3, now_ms: int, observed_tick: int, host_tick: int) -> Dictionary:
	status_tick = host_tick
	if not _ladder_stage.is_empty():
		if _ladder_run(position, now_ms):
			return _result(_ladder_steering)
		if status != "route":
			return _result(Vector3.ZERO)
	if not active:
		active = true
		goal = permitted_goal
		last_position = position
		last_progress_ms = now_ms
		_query(position, now_ms, observed_tick, host_tick)
	elif goal != permitted_goal:
		goal = permitted_goal
		needs_query = true
		_blocked_next = Vector3.INF
		_yield_until_ms = -1
		_yield_tries = 0
	elif _displaced_from_arrival(position):
		needs_query = true
		# Time spent standing at the goal was not being stuck; counting it would make the new route unreachable at once.
		last_progress_ms = now_ms
	if needs_query and now_ms >= next_query_ms:
		_query(position, now_ms, observed_tick, host_tick)
	if needs_query:
		# Withhold an old path rather than relabel it to the latest sighting.
		return {"status": "none", "direction": Vector3.ZERO, "query_reason": "await_replan", "path": path, "waypoint": waypoint}
	# A sidestep is neither progress nor standing still, so the clocks stop while it runs.
	var yielding: bool = _yield_running(position, now_ms)
	var remaining: float = _flat_distance(position, _aim_point()) if waypoint < path.size() else INF
	if not yielding and remaining < best_distance - 0.04:
		best_distance = remaining
		last_progress_ms = now_ms
	if not yielding and _yield_tries > 0 and _flat_dot(position - _yield_origin, _yield_travel) >= BODY_CLEARED_M:
		_yield_tries = 0
	if not yielding and status == "route" and now_ms - last_progress_ms > 1800:
		status = "unreachable"
		# A bot out of yields with a body still touching it is blocked by that body rather than a wall.
		if _yield_tries >= BODY_YIELD_TRIES and _body_within(position, BODY_AHEAD_M):
			query_reason = BODY_BLOCKED_REASON
			body_blocked_goal = goal
		else:
			query_reason = "blocked_timeout"
	_watch_stub(position, now_ms)
	if status != "route":
		return _result(Vector3.ZERO)
	_advance_waypoints(position, now_ms)
	if not _ladder_stage.is_empty():
		if _ladder_run(position, now_ms):
			return _result(_ladder_steering)
		if status != "route":
			return _result(Vector3.ZERO)
	if waypoint >= path.size():
		if needs_query:
			return {"status": "none", "direction": Vector3.ZERO, "query_reason": "await_replan", "path": path, "waypoint": waypoint}
		status = "arrived"
		_watch_stub(position, now_ms)
		return _result(Vector3.ZERO)
	if _parked_at_stub(position):
		# A short leg back to the stub still counts as parked, and the stub clocks keep running.
		if _stub_expired(now_ms):
			status = "unreachable"
			query_reason = STUB_BLOCKED_REASON
			return _result(Vector3.ZERO)
	else:
		# A route leg to walk is not a parked bot, whatever the query called it.
		stub_since_ms = -1
		stub_first_ms = -1
	if not yielding and _start_yield(position, now_ms):
		yielding = true
	return _result(_yield_direction if yielding else _direction_to_waypoint(position))


## Measured from both the route end and the goal, because a goal off the graph ends its route on the nearest point.
func _displaced_from_arrival(position: Vector3) -> bool:
	if status != "arrived" or needs_query or query_reason == "approach_dynamic_obstacle":
		return false
	var end: Vector3 = path[path.size() - 1] if not path.is_empty() else goal
	return _flat_distance(position, end) > ARRIVAL_DISPLACED_M and _flat_distance(position, goal) > ARRIVAL_DISPLACED_M


func _watch_stub(position: Vector3, now_ms: int) -> void:
	if status != "arrived" or query_reason != "approach_dynamic_obstacle":
		return
	if stub_since_ms < 0 or goal != _stub_goal:
		stub_since_ms = now_ms
		stub_first_ms = now_ms
		_stub_goal = goal
		_stub_anchor = position
	elif _stub_expired(now_ms):
		status = "unreachable"
		query_reason = STUB_BLOCKED_REASON


func _stub_expired(now_ms: int) -> bool:
	return now_ms - stub_since_ms > STUB_BLOCKED_TIMEOUT_MS or now_ms - stub_first_ms > STUB_PARK_CAP_MS


func _parked_at_stub(position: Vector3) -> bool:
	return stub_first_ms >= 0 and query_reason == "approach_dynamic_obstacle" and goal == _stub_goal and _flat_distance(position, _stub_anchor) <= STUB_LEFT_M


## Called when a door moves near the bot. It restarts the at-rest count, and STUB_PARK_CAP_MS still bounds the holds.
func hold_stub(now_ms: int) -> void:
	if status != "arrived" or query_reason != "approach_dynamic_obstacle":
		return
	if stub_since_ms < 0 or goal != _stub_goal:
		return
	stub_since_ms = now_ms


## Between thinks: no query, watchdog or status change, except a climb's own, as in `follow`.
func steer(position: Vector3, now_ms: int) -> Vector3:
	if not _ladder_stage.is_empty() and _ladder_run(position, now_ms):
		return _ladder_steering
	if status != "route" or needs_query:
		return Vector3.ZERO
	var picks_before: int = shortcut_picks
	_advance_waypoints(position, now_ms)
	if shortcut_picks != picks_before:
		FrameProfiler.count(&"nav shortcut on replay")
	if not _ladder_stage.is_empty():
		return _ladder_steering if _ladder_run(position, now_ms) else Vector3.ZERO
	if waypoint >= path.size():
		return Vector3.ZERO
	if _yield_until_ms >= 0 and now_ms < _yield_until_ms and not _yield_stepped(position):
		return _yield_direction
	return _direction_to_waypoint(position)


func _yield_stepped(position: Vector3) -> bool:
	return _flat_dot(position - _yield_from, _yield_side) >= BODY_YIELD_LATERAL_M


## A sidestep that has just ended is closed here, so the watchdog and the next yield count from its end.
func _yield_running(position: Vector3, now_ms: int) -> bool:
	if _yield_until_ms < 0:
		return false
	if now_ms < _yield_until_ms and not _yield_stepped(position):
		last_progress_ms = now_ms
		return true
	_yield_until_ms = -1
	best_distance = _flat_distance(position, _aim_point()) if waypoint < path.size() else 0.0
	last_progress_ms = now_ms
	return false


func _start_yield(position: Vector3, now_ms: int) -> bool:
	if _bodies.is_empty() or _yield_tries >= BODY_YIELD_TRIES or now_ms - last_progress_ms <= BODY_YIELD_AFTER_MS:
		return false
	var travel: Vector3 = _aim_point() - position
	travel.y = 0.0
	if travel.length_squared() <= 0.0001:
		return false
	travel = travel.normalized()
	var limit: float = cos(deg_to_rad(BODY_AHEAD_DEGREES))
	var ahead: bool = false
	for body: Vector3 in _bodies:
		var gap := Vector3(body.x - position.x, 0.0, body.z - position.z)
		if absf(body.y - position.y) > BODY_MAX_DY_M or gap.length() > BODY_AHEAD_M:
			continue
		if gap.length_squared() < 0.0001 or gap.normalized().dot(travel) >= limit:
			ahead = true
			break
	if not ahead:
		return false
	# Godot is right-handed and y is up: `forward x up` is the right of a bot facing `forward`.
	var side: Vector3 = travel.cross(Vector3.UP).normalized()
	if not _ground_beside(position, side):
		return false
	_yield_side = side
	_yield_from = position
	_yield_direction = side * BODY_YIELD_PACE
	if _yield_tries == 0:
		_yield_origin = position
		_yield_travel = travel
	_yield_until_ms = now_ms + BODY_YIELD_MS
	_yield_tries += 1
	yields += 1
	last_progress_ms = now_ms
	return true


## Prefers `nearest_place_point`, because its full probes reject a spot pressed into a wall.
func _ground_beside(position: Vector3, side: Vector3) -> bool:
	if not navigation.has_method("nearest_route_point") or not navigation.has_method("point_position"):
		return false
	var target: Vector3 = position + side * BODY_YIELD_LATERAL_M
	var lookup: String = "nearest_place_point" if navigation.has_method("nearest_place_point") else "nearest_route_point"
	var point_id: int = int(navigation.call(lookup, target))
	if point_id < 0:
		return false
	var point: Vector3 = navigation.call("point_position", point_id) as Vector3
	return _flat_distance(point, target) <= BODY_YIELD_GROUND_M and absf(point.y - position.y) <= max_step_y


func _body_within(position: Vector3, radius: float) -> bool:
	for body: Vector3 in _bodies:
		if absf(body.y - position.y) <= BODY_MAX_DY_M and _flat_distance(position, body) <= radius:
			return true
	return false


func take_body_blocked(anchor: Vector3) -> bool:
	var blocked: bool = body_blocked_goal.is_finite() and body_blocked_goal == anchor
	body_blocked_goal = Vector3.INF
	return blocked


func _advance_waypoints(position: Vector3, now_ms: int) -> void:
	if _ladder_begin(position, now_ms):
		return
	if shortcut and aim < waypoint and waypoint < path.size():
		_choose_aim(position)
	var moved: bool = false
	while waypoint < path.size() and (_flat_distance(position, path[waypoint]) < 0.12 or _passed(position)):
		waypoint += 1
		moved = true
		# Never on past a ladder's far waypoint, which may lie straight over the near one.
		if _ladder_begin(position, now_ms):
			break
	if not moved:
		return
	if shortcut and waypoint > aim and waypoint < path.size():
		_choose_aim(position)
	best_distance = _flat_distance(position, _aim_point()) if waypoint < path.size() else 0.0
	last_progress_ms = now_ms


## Asked only when the route point before, or the body, is more than a step from the next point in height.
func _ladder_begin(position: Vector3, now_ms: int) -> bool:
	if waypoint >= path.size():
		return false
	var to_point: Vector3 = path[waypoint]
	var from_route: bool = waypoint > 0 and absf(to_point.y - path[waypoint - 1].y) > max_step_y
	var from_body: bool = absf(to_point.y - position.y) > max_step_y
	if not from_route and not from_body:
		return false
	_probe_navigation()
	if not _can_ladder:
		return false
	var record: Dictionary = {}
	if from_route:
		record = navigation.call("ladder_between", path[waypoint - 1], to_point) as Dictionary
	if record.is_empty() and from_body:
		record = navigation.call("ladder_between", position, to_point) as Dictionary
	if record.is_empty():
		return false
	_ladder_start(record, LADDER_TO_COLUMN, now_ms)
	return true


func _ladder_start(record: Dictionary, stage: String, now_ms: int) -> void:
	_ladder = record
	_ladder_falls = 0
	_ladder_resumed = false
	_ladder_enter(stage, now_ms)
	# The walking bot's yield and stub clocks must not run on through the climb or resume after it.
	_yield_until_ms = -1
	stub_since_ms = -1
	stub_first_ms = -1


func _ladder_enter(stage: String, now_ms: int) -> void:
	_ladder_stage = stage
	_ladder_best = INF
	_ladder_progress_ms = now_ms


## Leaves this tick's steering in `_ladder_steering`; false when the climb has ended, the status saying how.
func _ladder_run(position: Vector3, now_ms: int) -> bool:
	# This holds off the hosts' door rechecks, which ask from the body. `_ladder_finish` sets the time right.
	next_query_ms = now_ms + QUERY_INTERVAL_MS
	var column: Vector3 = _ladder.column
	var target: Vector3 = _ladder.target
	var up: bool = _ladder.up
	var exit_y: float = _ladder.exit_y
	if _ladder_stage == LADDER_TO_COLUMN and _flat_distance(position, column) <= LADDER_COLUMN_M:
		_ladder_enter(LADDER_CLIMB, now_ms)
	if _ladder_stage == LADDER_CLIMB and (position.y >= exit_y if up else position.y <= exit_y):
		_ladder_enter(LADDER_EXIT, now_ms)
	# The floor at the ladder's head may lie below the baked exit height, so a bot past the face is off at any height.
	if _ladder_stage == LADDER_CLIMB and up and (position - column).dot(_ladder.into_face) > LADDER_OVER_M:
		_ladder_enter(LADDER_EXIT, now_ms)
	if _ladder_stage == LADDER_EXIT:
		if up and _ladder_falls < LADDER_MAX_FALLS and position.y < exit_y - LADDER_FELL_M:
			_ladder_falls += 1
			_ladder_enter(LADDER_CLIMB, now_ms)
		elif _flat_distance(position, target) <= LADDER_ARRIVE_M:
			_ladder_finish(position, now_ms)
			return false
	var distance: float = (-position.y if up else position.y) if _ladder_stage == LADDER_CLIMB else _flat_distance(position, column if _ladder_stage == LADDER_TO_COLUMN else target)
	if distance < _ladder_best - LADDER_PROGRESS_M:
		_ladder_best = distance
		_ladder_progress_ms = now_ms
	elif now_ms - _ladder_progress_ms > LADDER_STALL_MS:
		_ladder_stage = ""
		next_query_ms = now_ms
		status = "unreachable"
		query_reason = LADDER_BLOCKED_REASON
		return false
	if _ladder_stage == LADDER_CLIMB:
		_ladder_steering = FollowGeometry.ladder_on_column(_ladder, position, column, up)
	elif _ladder_stage == LADDER_TO_COLUMN:
		_ladder_steering = FollowGeometry.ladder_walk(position, column)
	else:
		_ladder_steering = FollowGeometry.ladder_off_column(_ladder, position, target, up)
	return true


func _ladder_finish(position: Vector3, now_ms: int) -> void:
	_ladder_stage = ""
	waypoint += 1
	next_query_ms = now_ms
	needs_query = needs_query or _ladder_resumed
	_ladder_resumed = false
	aim = -1
	_aim_terminal = true
	if shortcut and waypoint < path.size():
		_choose_aim(position)
	best_distance = _flat_distance(position, _aim_point()) if waypoint < path.size() else 0.0
	last_progress_ms = now_ms


func _ladder_resume(position: Vector3, now_ms: int) -> void:
	_probe_navigation()
	if not _can_ladder_near:
		return
	var record: Dictionary = navigation.call("ladder_near", position) as Dictionary
	if record.is_empty():
		return
	path = PackedVector3Array([position, record.target as Vector3])
	waypoint = 1
	aim = -1
	_aim_terminal = true
	status = "route"
	query_reason = LADDER_RESUME_REASON
	_ladder_start(record, LADDER_CLIMB, now_ms)
	_ladder_resumed = true


func _direction_to_waypoint(position: Vector3) -> Vector3:
	var direction: Vector3 = _aim_point() - position
	direction.y = 0
	var braking: float = clampf(direction.length() / 0.5, 0.2, 1.0)
	if shortcut and not _aim_terminal and aim >= waypoint:
		return direction.normalized() * lerpf(1.0, braking, FollowGeometry.turn_at_aim(path, aim, direction))
	return direction.normalized() * braking


func _aim_point() -> Vector3:
	return path[aim] if shortcut and aim >= waypoint and aim < path.size() else path[waypoint]


func _passed(position: Vector3) -> bool:
	if not shortcut or waypoint > aim or (waypoint == aim and _aim_terminal):
		return false
	var behind: Vector2 = Vector2(position.x - path[waypoint].x, position.z - path[waypoint].z)
	return behind.dot(_aim_direction) >= 0.0


func _choose_aim(position: Vector3) -> void:
	FrameProfiler.begin(&"nav/shortcut")
	shortcut_picks += 1
	var rays_before: int = shortcut_rays
	aim = waypoint
	var first: Vector3 = path[waypoint]
	_aim_direction = Vector2(first.x - position.x, first.z - position.z).normalized()
	_probe_navigation()
	var last: int = mini(waypoint + SHORTCUT_LOOKAHEAD, path.size() - 1)
	var entered_by_drop: bool = _can_clear and _bad_link(position, first)
	if _can_clear and last > waypoint and not entered_by_drop:
		var reach: int = waypoint
		for index: int in range(waypoint, last):
			if _bad_link(path[index], path[index + 1]):
				break
			reach = index + 1
		while reach > waypoint and _flat_distance(position, path[reach]) > SHORTCUT_MAX_M:
			reach -= 1
		var probes: int = 0
		var low: int = waypoint
		var high: int = reach
		var candidate: int = high
		while low < high and probes < SHORTCUT_MAX_PROBES:
			var clear: bool = false
			if FollowGeometry.in_corridor(path, waypoint, position, candidate):
				probes += 1
				clear = _line_clear(position, path[candidate])
			if clear:
				low = candidate
			else:
				high = candidate - 1
			candidate = (low + high + 1) >> 1
		if low > waypoint:
			aim = low
			var target: Vector3 = path[low]
			_aim_direction = Vector2(target.x - position.x, target.z - position.z).normalized()
	shortcut_skipped += aim - waypoint
	_aim_terminal = aim == waypoint or not _can_clear or aim >= path.size() - 1 or _bad_link(path[aim], path[aim + 1])
	FrameProfiler.count(&"nav shortcut rays", shortcut_rays - rays_before)
	FrameProfiler.end(&"nav/shortcut")


func _line_clear(from_point: Vector3, to_point: Vector3) -> bool:
	shortcut_rays += 1
	if not bool(navigation.call("segment_clear", from_point, to_point)):
		return false
	if shortcut_margin <= 0.0:
		return true
	var across: Vector3 = Vector3(to_point.z - from_point.z, 0.0, from_point.x - to_point.x).normalized() * shortcut_margin
	shortcut_rays += 1
	if not bool(navigation.call("segment_clear", from_point + across, to_point + across)):
		return false
	shortcut_rays += 1
	return bool(navigation.call("segment_clear", from_point - across, to_point - across))


func _bad_link(from_point: Vector3, to_point: Vector3) -> bool:
	if absf(to_point.y - from_point.y) > max_step_y:
		return true
	return _can_travel and int(navigation.call("travel_between", from_point, to_point)) != 0


func _probe_navigation() -> void:
	if navigation == _probed_navigation:
		return
	_probed_navigation = navigation
	_can_clear = navigation.has_method("segment_clear")
	_can_travel = navigation.has_method("travel_between")
	_can_ladder = navigation.has_method("ladder_between")
	_can_ladder_near = navigation.has_method("ladder_near")

func _query(position: Vector3, now_ms: int, observed_tick: int, host_tick: int) -> void:
	_ladder_stage = ""
	_ladder_resumed = false
	FrameProfiler.begin(&"nav/query")
	var result: Dictionary = navigation.query(position, goal)
	FrameProfiler.end(&"nav/query")
	FrameProfiler.count(&"nav path points", (result.path as PackedVector3Array).size())
	body_blocked_goal = Vector3.INF
	query_goal = goal
	query_observed_tick = observed_tick
	query_result_tick = host_tick
	request_id += 1
	# Only the first interval is spread, so a roster spawned together does not replan on one tick.
	next_query_ms = now_ms + (QUERY_INTERVAL_MS if request_id > 1 else _first_interval(position))
	path = result.path
	needs_query = false
	best_distance = INF
	waypoint = 1 if path.size() > 1 else 0
	aim = -1
	_aim_terminal = true
	if shortcut and result.reachable and waypoint < path.size():
		_choose_aim(position)
	best_distance = _flat_distance(position, _aim_point()) if waypoint < path.size() else 0.0
	status = "route" if result.reachable else "unreachable"
	query_reason = result.reason
	_blocked_next = Vector3.INF
	if query_reason == "approach_dynamic_obstacle":
		_blocked_next = result.get("blocked_next", Vector3.INF) as Vector3
	else:
		stub_since_ms = -1
		stub_first_ms = -1
	# A goal atop a ladder may lie flat within reach of its foot, and reaching it is a climb rather than an arrival.
	if result.reachable and _flat_distance(position, goal) < 0.25 and not _ladder_begin(position, now_ms):
		status = "arrived"
	elif query_reason == "blocked_start":
		_ladder_resume(position, now_ms)

## Keyed on the bot's own position rather than an id or counter, so it is reproducible and order-invariant.
func _first_interval(position: Vector3) -> int:
	var key := Vector3i(roundi(position.x * 16.0), roundi(position.y * 16.0), roundi(position.z * 16.0))
	return 1 + absi(hash(key)) % QUERY_INTERVAL_MS


func note_stale_check(stale: bool, permitted_goal: Vector3) -> void:
	FrameProfiler.count(&"nav stale asked")
	if needs_query or goal != permitted_goal:
		FrameProfiler.count(&"nav stale unused")
	if stale:
		FrameProfiler.count(&"nav stale found")


## Sound because inside `follow` progress and yield count only move toward "less stuck" before the reads.
func bodies_wanted(now_ms: int) -> bool:
	return _yield_tries >= BODY_YIELD_TRIES or now_ms - last_progress_ms > BODY_YIELD_AFTER_MS


func _flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()

func _flat_dot(a: Vector3, b: Vector3) -> float:
	return a.x * b.x + a.z * b.z

func _result(direction: Vector3) -> Dictionary:
	return {"status": status, "direction": direction, "query_reason": query_reason, "path": path, "waypoint": waypoint, "goal": query_goal, "observed_tick": query_observed_tick, "result_tick": query_result_tick, "status_tick": status_tick, "request_id": request_id}
