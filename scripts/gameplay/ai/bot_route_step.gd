# SPDX-License-Identifier: GPL-2.0-or-later
## The door recheck and route reading both bot hosts share: the session's driver and a bot
## client's brain. Each host keeps its own clock, profiling and body-blocked test.
extends RefCounted

const Follower = preload("res://scripts/adapters/navigation/bot_path_follower.gd")


static func status_stale(follower: Follower) -> bool:
	return follower.status == "unreachable" or (follower.status == "arrived" and follower.query_reason == "approach_dynamic_obstacle")


## `from_body` asks from the bot's own body, which may be pressed into a face (`pressed_start`).
static func leg_clear(navigation: Object, position: Vector3, next_point: Vector3, from_body: bool) -> bool:
	return bool(navigation.call(&"segment_clear_from_body", position, next_point) if from_body else navigation.call(&"segment_clear", position, next_point))


## Returns whether the route had failed before this call; only then is it requeried.
static func requery_unreachable(follower: Follower, goal: Vector3, position: Vector3, now_ms: int, seen_tick: int, tick: int) -> bool:
	if follower.status != "unreachable":
		return false
	if follower.needs_query and now_ms >= follower.next_query_ms:
		follower.goal = goal
		follower._query(position, now_ms, seen_tick, tick)
	return true


## The 0.2 m probe a failed route that a new query reopened must pass before it counts as
## moving again, or INF. The host tests it against the body its own way.
static func recovery_motion(follower: Follower, navigation: Object, position: Vector3, previous_request: int, from_body: bool) -> Vector3:
	if follower.request_id == previous_request or not (follower.query_reason in ["ok", "approach_dynamic_obstacle"]) or follower.waypoint >= follower.path.size():
		return Vector3.INF
	var next_point: Vector3 = follower.path[follower.waypoint]
	var recovery: Vector3 = next_point - position
	recovery.y = 0.0
	if not leg_clear(navigation, position, next_point, from_body):
		return Vector3.INF
	return recovery.normalized() * 0.2


## `basis` turns the world-space steering into the command's frame.
static func fill_route(observation: RefCounted, route: Dictionary, basis: Basis, follower: Follower) -> void:
	observation.navigation_request_id = int(route.request_id)
	observation.navigation_result_tick = int(route.result_tick)
	observation.navigation_status_tick = int(route.status_tick)
	observation.navigation_goal = route.goal
	observation.navigation_observed_tick = int(route.observed_tick)
	observation.navigation_status = str(route.status)
	observation.navigation_reachable = str(route.status) != "unreachable"
	var steering: Vector3 = route.direction
	observation.navigation_move = Vector2(steering.dot(basis.x), steering.dot(basis.z)).limit_length(1.0)
	var climb: Dictionary = follower.ladder_climb()
	if not climb.is_empty():
		observation.navigation_climb = true
		observation.navigation_climb_stage = climb.stage
		observation.navigation_face = true
		observation.navigation_face_point = climb.face_point
