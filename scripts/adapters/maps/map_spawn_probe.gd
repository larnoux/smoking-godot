# SPDX-License-Identifier: GPL-2.0-or-later
extends Node
## The physical proof that a start is a start, in the Godot world the match will use:
## inside the sealed world, grounded after 90 idle ticks, not fallen through, and able to
## walk 0.2 m. The map tester's conservative threshold, not an original rule. Valid only in a
## physics frame after the world has ticked: `move_and_slide` moves by that frame's delta.

const PlayerController = preload("res://scripts/adapters/movement/player_body.gd")
const MovementCommand = preload("res://scripts/domain/movement/movement_command.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

## The tester's constants, by the same names, so a reader can diff the two.
const IDLE_TICKS := 90
const WALK_TICKS := 30
const TICK := 1.0 / 60.0
const MINIMUM_TRAVEL: float = 0.2
const SAFE_END_HEIGHT: float = 2.0
const FALL_THROUGH_TOLERANCE: float = 0.15
const SWEEP_DEPTH: float = 8.0
const WALK_DIRECTIONS: Array[Vector2] = [Vector2(0, -1), Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1)]
const SOURCE_UNITS_PER_METRE: float = 32.0
## `map_arena.PLAYER_FOOT_OFFSET`. The hull test is taken at the body's origin, the point
## `build_navgraph.py` tests; at the feet, a floor plane's side is float noise.
const PLAYER_ORIGIN_OFFSET: float = 0.67

## Created and freed by `run()`.
var _actor: CharacterBody3D = null
## Anything answering `cluster_at(source_point)`, or null; set before `run()`.
var world_hull: RefCounted = null


## Each record gains `proven`, `probed` and `probe` (the evidence). Returns counts and
## the microseconds spent. Drops nothing: an unproven start is reported.
func run(records: Array, world_parent: Node3D) -> Dictionary:
	var started_us := Time.get_ticks_usec()
	var summary := {"probed": 0, "proven": 0, "failed": 0, "reasons": {}, "microseconds": 0}
	if records.is_empty() or not is_instance_valid(world_parent):
		return summary
	_actor = PlayerController.new()
	world_parent.add_child(_actor)
	_actor.set_external_driver(true)
	for index: int in records.size():
		var record := records[index] as Dictionary
		if record == null:
			continue
		var verdict := _probe_one(record.get("feet", Vector3.INF) as Vector3,
			float(record.get("angle_degrees", 0.0)))
		record["probed"] = true
		record["proven"] = bool(verdict["ok"])
		record["probe"] = verdict
		summary["probed"] = int(summary["probed"]) + 1
		if bool(verdict["ok"]):
			summary["proven"] = int(summary["proven"]) + 1
		else:
			summary["failed"] = int(summary["failed"]) + 1
			var reasons: Dictionary = summary["reasons"]
			var reason := str(verdict["reason"])
			reasons[reason] = int(reasons.get(reason, 0)) + 1
	if is_instance_valid(_actor):
		_actor.queue_free()
	_actor = null
	summary["microseconds"] = Time.get_ticks_usec() - started_us
	return summary


## One start, entirely inside the physics callback the caller resumed in.
func _probe_one(feet: Vector3, angle_degrees: float) -> Dictionary:
	if not (is_finite(feet.x) and is_finite(feet.y) and is_finite(feet.z)):
		return {"ok": false, "reason": "not_finite", "grounded": false, "moved": 0.0,
			"fell_through": false, "settled": 0.0}
	# First: the lid of the sealed box passes every physical test.
	if world_hull != null:
		var origin := feet + Vector3.UP * PLAYER_ORIGIN_OFFSET
		var cluster := int(world_hull.call("cluster_at",
			SourceAxes.to_source(origin, SOURCE_UNITS_PER_METRE)))
		if cluster < 0:
			return {"ok": false, "reason": "outside_world", "grounded": false, "moved": 0.0,
				"fell_through": false, "settled": 0.0, "cluster": cluster}
	var aim := deg_to_rad(angle_degrees + 90.0)
	_actor.reset_player(feet)
	_actor.apply_aim(aim, 0.0)
	var initial: Vector3 = _actor.position
	var idle: RefCounted = MovementCommand.new()
	for _tick: int in IDLE_TICKS:
		_actor.advance_command(idle, TICK)
	var grounded: bool = _actor.is_on_floor()
	var settled: Vector3 = _actor.position
	# From where `reset_player` put the body, not the authored centre 0.67 m higher,
	# which puts the box through beams the standing body is below.
	var descent := _sweep_below(initial)
	var best := 0.0
	for direction: Vector2 in WALK_DIRECTIONS:
		_actor.reset_player(settled)
		_actor.apply_aim(aim, 0.0)
		var command: RefCounted = MovementCommand.new()
		command.set("move", direction)
		for _tick: int in WALK_TICKS:
			_actor.advance_command(command, TICK)
		var end: Vector3 = _actor.position
		# Not `is_on_floor()`: from a roof or ledge a usable walk ends a step down.
		if end.is_finite() and absf(end.y - settled.y) < SAFE_END_HEIGHT:
			best = maxf(best, Vector2(end.x - settled.x, end.z - settled.z).length())
	var fell_through: bool = bool(descent["found_floor"]) \
		and settled.y < float(descent["sweep_stop_y"]) - FALL_THROUGH_TOLERANCE
	var ok := grounded and not fell_through and best >= MINIMUM_TRAVEL and settled.is_finite()
	var reason := ""
	if not ok:
		if fell_through:
			reason = "fell_through"
		elif not grounded:
			reason = "not_grounded"
		elif not settled.is_finite():
			reason = "not_finite"
		else:
			reason = "cannot_walk_away"
	return {
		"ok": ok,
		"reason": reason,
		"grounded": grounded,
		"moved": best,
		"fell_through": fell_through,
		"settled": initial.distance_to(settled),
		"settled_y": settled.y,
		"expected_floor_y": descent["sweep_stop_y"],
	}


## Null outside `run`.
func actor() -> CharacterBody3D:
	return _actor


## The tester's `_sweep_below`: where this body's own box stops when it is cast straight
## down. A start that settles below this has gone through something solid.
func _sweep_below(from: Vector3) -> Dictionary:
	var collider := _actor.get_node_or_null(^"PlayerCollider") as CollisionShape3D
	if collider == null or _actor.get_world_3d() == null:
		return {"found_floor": false, "sweep_stop_y": from.y}
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = collider.shape
	query.collision_mask = 1
	query.margin = 0.001
	query.exclude = [_actor.get_rid()]
	var start := from + Vector3.UP * 0.05
	# `_actor` is always a PlayerController (`run`), whose box is axis-aligned under the original's rules.
	query.transform = Transform3D(_actor.call(&"box_basis"),
		start + _actor.global_transform.basis * collider.position)
	query.motion = Vector3.DOWN * SWEEP_DEPTH
	# `cast_motion` backs off by a fraction of the motion, and the fall-through tolerance
	# is calibrated against 8 m of it. Beyond 8 m, `found_floor` is false.
	var fractions := _actor.get_world_3d().direct_space_state.cast_motion(query)
	return {
		"found_floor": fractions[0] < 1.0,
		"sweep_stop_y": start.y - SWEEP_DEPTH * fractions[0],
	}
