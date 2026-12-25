# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_interaction_adapter.gd"
## A map's entities in a match, stepped against the living once per tick; hurts wait for the
## session (`take_hurt_touches`). A match replaces the base's walkthrough `_physics_process`.

const Periodic = preload("res://scripts/domain/maps/map_periodic_movers.gd")

var stepped_ticks: int = 0
var respawn_ask_always: bool = false
var door_prefilter_off: bool = false
## Metres. Covers the query's 1 mm margin and the engine's tolerance, so touching still counts.
const DOOR_PREFILTER_MARGIN: float = 0.05
var door_overlap_tests: int = 0
var door_overlap_skipped: int = 0
## `Blocked_Door` (g_mover.c:1053-1077) hits every 50 ms server frame, whatever the tick here.
const BLOCKED_DAMAGE_INTERVAL_MS: int = 50
## Absent while the door is not blocked, so the first blocked tick hits at once.
var _blocked_damage_at: Dictionary = {}

## SURFACE_CLIP_EPSILON in metres. The engine rests a player ~0.4 mm off, so flush is not zero.
const MOVER_SOLID_DEPTH: float = 0.125 / 32.0
const MOVER_DEPTH_NOISE: float = 0.001
## PM_GroundTrace's 0.25 units plus the movement's resting slop (`PENETRATION_TOLERANCE`).
const MOVER_GROUND_REACH: float = 0.03
## The part of the reach a MIN_WALK_NORMAL (0.7) floor takes, less a ~6 mm rest gap.
const MOVER_GROUND_DEPTH: float = 0.015
## `ps.origin` above the feet (`r.mins[2]` -24), the point G_TryPushingEntity turns (g_mover.c:160-168).
const PLAYER_ORIGIN_ABOVE_FEET: float = 24.0 / 32.0
## In metres: a player stands 56 units and their box can be turned.
const MOVER_SWEEP_MARGIN: float = 2.0
## G_Damage(check, pusher, pusher, NULL, NULL, 99999, 0, MOD_CRUSH), g_mover.c:420.
const MOVER_KILL_DAMAGE: int = 99999
var _mover_sweeps: Dictionary = {}
var _mover_shapes: Dictionary = {}
var mover_near_tests: int = 0
## Triggers do not move, so only actors inside a trigger's grown box run the shape query.
var _trigger_boxes: Dictionary = {}
const TRIGGER_REACH: float = 2.0
## `{actor_index (into `living`), entity_id, damage, silent, no_protection}`, door hits too.
## `hurt_touch` (g_trigger.c:415-441) calls G_Damage itself; here only the session owns health.
var _hurt_touches: Array[Dictionary] = []
## A shootable button has no touch function (g_mover.c:1969-1975).
var _button_boxes: Dictionary = {}
var _button_boxes_built: bool = false
## Source units from the feet: `G_TouchTriggers` (g_active.c:277-279) clips these, not `absmin`.
const PLAYER_MINS_SOURCE := Vector3(-15.0, -15.0, 0.0)
const PLAYER_MAXS_SOURCE := Vector3(15.0, 15.0, 56.0)

## The base makes the anchor actor solid, which a vacant or dead slot must not become.
func configure_world(reader: Node, anchor: CharacterBody3D) -> void:
	var layer: int = anchor.collision_layer
	configure(reader, anchor)
	anchor.collision_layer = layer
	_trigger_boxes.clear()
	_button_boxes.clear()
	_button_boxes_built = false

func step_match(milliseconds: int, living: Array[CharacterBody3D]) -> void:
	FrameProfiler.begin(&"map/entities")
	FrameProfiler.gauge(&"map bodies", float(bodies.size()))
	FrameProfiler.gauge(&"map entity states", float(world.states.size()))
	var blocked := {}
	var respawn_safe := {}
	var any_broken: bool = false
	# Here, not in the triggers pass: the doors add their hits first.
	_hurt_touches.clear()
	for id: String in bodies:
		var state: RefCounted = world.states[id]
		var body: Node3D = bodies[id]
		# Not `in [...]`, which builds the array again for every body on every tick.
		var status: String = state.status
		if status == "opening" or status == "closing":
			blocked[id] = false
			var motion: Dictionary = world.rules.preview_motion(state, milliseconds)
			# Sound only while every mover's shapes lie inside its `bounds_source` box.
			var reach := AABB()
			if not door_prefilter_off:
				reach = _door_reach_box(body, motion)
			# Only the first blocker is hurt: the original's push loop stops at the first obstacle.
			var blocker: int = -1
			for index: int in living.size():
				var actor: CharacterBody3D = living[index]
				if not door_prefilter_off and not _collider_may_touch(actor, reach):
					door_overlap_skipped += 1
					continue
				door_overlap_tests += 1
				if body.overlaps_player_at(motion, actor) and not push_from_the_way(body, motion, actor):
					blocked[id] = true
					if blocker < 0:
						blocker = index
			if blocker < 0:
				_blocked_damage_at.erase(id)
			else:
				_hurt_the_blocker(id, state, blocker)
		elif not _blocked_damage_at.is_empty():
			_blocked_damage_at.erase(id)
		if state.broken:
			any_broken = true
			if respawn_ask_always:
				respawn_safe[id] = true
				for actor: CharacterBody3D in living:
					player = actor
					FrameProfiler.count(&"respawn asks")
					if not _safe_to_respawn(body, state):
						respawn_safe[id] = false
			# `world.step` reads the answer only once due; a missing entry reads as false.
			elif world.respawn_due(id, milliseconds):
				respawn_safe[id] = true
				for actor: CharacterBody3D in living:
					player = actor
					FrameProfiler.count(&"respawn asks")
					if not _safe_to_respawn(body, state):
						respawn_safe[id] = false
						break
	if any_broken and not living.is_empty():
		player = living[living.size() - 1]
	if not world.periodic_ids.is_empty():
		_push_for_periodic(milliseconds, living, blocked)
	FrameProfiler.end(&"map/entities")
	FrameProfiler.begin(&"map/step")
	last_events = announce(world.step(milliseconds, blocked, respawn_safe))
	stepped_ticks += 1
	FrameProfiler.end(&"map/step")
	FrameProfiler.begin(&"map/apply")
	apply_states()
	FrameProfiler.end(&"map/apply")
	FrameProfiler.begin(&"map/triggers")
	if _trigger_boxes.is_empty():
		_build_trigger_boxes()
	for index: int in living.size():
		var actor: CharacterBody3D = living[index]
		player = actor
		for id: String in _trigger_boxes:
			if not (_trigger_boxes[id] as AABB).has_point(actor.global_position):
				continue
			if not _inside_trigger(bodies[id]):
				continue
			# One walk over both kinds, living only, as `G_TouchTriggers` (g_active.c:251-300).
			if str(world.states[id].kind) == "trigger_hurt":
				var hurt: Dictionary = world.touch_hurt(id)
				if not hurt.is_empty():
					hurt["actor_index"] = index
					_hurt_touches.append(hurt)
			else:
				last_events.append_array(announce(world.touch_trigger(id, Body.to_source(actor.global_position))))
	if not _button_boxes_built:
		_build_button_boxes()
		_button_boxes_built = true
	if not _button_boxes.is_empty():
		for actor: CharacterBody3D in living:
			var reach: AABB = _player_box(actor)
			for id: String in _button_boxes:
				if (_button_boxes[id] as AABB).intersects(reach):
					last_events.append_array(announce(world.touch_button(id, Body.to_source(actor.global_position))))
		apply_states()
	FrameProfiler.end(&"map/triggers")
	FrameProfiler.begin(&"map/apply")
	apply_states()
	FrameProfiler.end(&"map/apply")

## G_MoverPush per periodic mover; `blocked[id]` becomes G_MoverTeam's hold in `world.step`.
func _push_for_periodic(milliseconds: int, living: Array[CharacterBody3D], blocked: Dictionary) -> void:
	var feet := PackedVector3Array()
	feet.resize(living.size())
	for index: int in living.size():
		feet[index] = living[index].global_position
	for id: String in world.periodic_ids:
		if not bodies.has(id):
			continue
		var sweep: AABB = _mover_sweep(id)
		for index: int in feet.size():
			if sweep.has_point(feet[index]):
				if _mover_refused(id, milliseconds, living, feet):
					blocked[id] = true
				break


## From `RadiusFromBounds` as G_MoverPush takes it (g_mover.c:297), plus a bobber's travel.
func _mover_sweep(id: String) -> AABB:
	var cached: Variant = _mover_sweeps.get(id)
	if cached != null:
		return cached
	var body: Node3D = bodies[id]
	var state: RefCounted = world.states[id]
	var bounds: AABB = body.bounds_source
	var longest := Vector3(
		maxf(absf(bounds.position.x), absf(bounds.end.x)),
		maxf(absf(bounds.position.y), absf(bounds.end.y)),
		maxf(absf(bounds.position.z), absf(bounds.end.z)))
	var reach: float = (longest.length() + Periodic.travel_of(state.mover)) / 32.0 + MOVER_SWEEP_MARGIN
	var center: Vector3 = (body.get_parent_node_3d().global_transform * body.initial_transform).origin
	var sweep := AABB(center - Vector3.ONE * reach, Vector3.ONE * reach * 2.0)
	_mover_sweeps[id] = sweep
	return sweep


## One G_MoverPush (g_mover.c:280-452): true when the mover cannot take its next pose.
## Nobody is moved when it returns true, the original's roll-back of `pushed` (:431-447).
func _mover_refused(id: String, milliseconds: int, living: Array[CharacterBody3D], feet: PackedVector3Array) -> bool:
	var body: Node3D = bodies[id]
	var state: RefCounted = world.states[id]
	var motion: Dictionary = world.periodic_motion(id, milliseconds)
	var parent: Transform3D = body.get_parent_node_3d().global_transform
	var here: Transform3D = parent * body.simulated_transform()
	var destination: Transform3D = parent * body.proposed_transform(motion.offset_source, motion.angles_source)
	var rigid: Transform3D = destination * here.affine_inverse()
	if rigid.is_equal_approx(Transform3D.IDENTITY):
		return false
	var reach: AABB = _door_reach_box(body, motion)
	var carried: Array[Array] = []
	for index: int in living.size():
		var actor: CharacterBody3D = living[index]
		if not (_mover_sweeps[id] as AABB).has_point(feet[index]) or not _collider_may_touch(actor, reach):
			continue
		mover_near_tests += 1
		var was: Vector3 = feet[index]
		# :389-404: a rider is moved; anyone else only if their box is in the pusher's destination.
		if not _stands_on_mover(id, here, actor, living) and _mover_depth(id, destination, actor, living, was) <= MOVER_SOLID_DEPTH:
			continue
		# G_TryPushingEntity (:131-213). The mover at its destination is asked as well as the
		# world (:184): a box that does not turn with what turns the player can end up in it.
		var up := Vector3.UP * PLAYER_ORIGIN_ABOVE_FEET
		var pushed: Vector3 = rigid * (was + up) - up
		# G_TestEntityPosition's "solid", relative: a player may settle 2 cm into their floor, so only
		# going deeper counts, or a player landing on a rising plate is crushed.
		var solid: float = maxf(MOVER_SOLID_DEPTH, _mover_depth(id, here, actor, living, was) + MOVER_DEPTH_NOISE)
		if not _wedged_in_the_world(body, actor, pushed) and _mover_depth(id, destination, actor, living, pushed) <= solid:
			carried.append([index, pushed])
			continue
		# :196-209: "if it is ok to leave in the old position, do it".
		if not _wedged_in_the_world(body, actor, was) and _mover_depth(id, destination, actor, living, was) <= solid:
			continue
		# :413-424: a TR_SINE mover kills what it cannot move, but under SMOKINGUNS only with
		# a `dmg` above 0, and then goes on. Every other case is the obstacle.
		if Periodic.is_sine(state.mover) and int(state.mover_damage) > 0:
			_hurt_touches.append({"actor_index": index, "entity_id": id, "damage": MOVER_KILL_DAMAGE})
			continue
		pushes_refused += 1
		return true
	for pair: Array in carried:
		var moved: int = pair[0]
		living[moved].global_position = pair[1]
		# The next mover this tick starts from where this one left the player (G_MoverPush reads their origin).
		feet[moved] = pair[1]
		pushes_made += 1
	return false


## Metres. The mover's shapes move the other way: a space query sees `actor` where physics last had it.
func _mover_depth(id: String, pose: Transform3D, actor: CharacterBody3D, living: Array[CharacterBody3D], at: Vector3) -> float:
	var physics: Transform3D = PhysicsServer3D.body_get_state(actor.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM)
	var shifted: Transform3D = pose.translated(physics.origin - at)
	var query := PhysicsShapeQueryParameters3D.new()
	query.collision_mask = 2
	query.margin = 0.001
	var others: Array[RID] = []
	for other: CharacterBody3D in living:
		if other != actor:
			others.append(other.get_rid())
	query.exclude = others
	var space: PhysicsDirectSpaceState3D = actor.get_world_3d().direct_space_state
	var deepest: float = 0.0
	for entry: Array in _mover_shapes_of(id):
		query.shape = entry[0]
		query.transform = shifted * (entry[1] as Transform3D)
		FrameProfiler.count(&"space queries")
		var contacts: PackedVector3Array = space.collide_shape(query, 8)
		for index: int in range(0, contacts.size() - 1, 2):
			deepest = maxf(deepest, contacts[index].distance_to(contacts[index + 1]))
	return deepest


## `groundEntityNum == pusher` asked by geometry: the floor flag drops for a tick when a plate moves.
func _stands_on_mover(id: String, here: Transform3D, actor: CharacterBody3D, living: Array[CharacterBody3D]) -> bool:
	return _mover_depth(id, here.translated(Vector3.UP * MOVER_GROUND_REACH), actor, living, actor.global_position) > MOVER_GROUND_DEPTH


func _mover_shapes_of(id: String) -> Array:
	var cached: Variant = _mover_shapes.get(id)
	if cached != null:
		return cached
	var body: Node3D = bodies[id]
	var found: Array = []
	_collect_mover_shapes(body, body.global_transform.affine_inverse(), found)
	_mover_shapes[id] = found
	return found


func _collect_mover_shapes(node: Node, to_body: Transform3D, into: Array) -> void:
	if node is CollisionShape3D and (node as CollisionShape3D).shape != null:
		var shape: Shape3D = (node as CollisionShape3D).shape
		# Each mover trimesh is one convex brush; as a trimesh the query reads 0 for a player inside.
		if shape is ConcavePolygonShape3D:
			var brush := ConvexPolygonShape3D.new()
			brush.points = (shape as ConcavePolygonShape3D).get_faces()
			shape = brush
		into.append([shape, to_body * (node as Node3D).global_transform])
	for child: Node in node.get_children():
		_collect_mover_shapes(child, to_body, into)


## Drains the list: only the host calls it, straight after `step_match`, or a touch applies twice.
func take_hurt_touches() -> Array[Dictionary]:
	var touches: Array[Dictionary] = _hurt_touches.duplicate()
	_hurt_touches.clear()
	return touches


func _build_button_boxes() -> void:
	for id: String in bodies:
		var state: RefCounted = world.states[id]
		if str(state.kind) != "func_button" or bool(state.shootable):
			continue
		_button_boxes[id] = _world_box(bodies[id])


func _world_box(body: Node3D) -> AABB:
	return bounds_box_at(body, body.get_parent_node_3d().global_transform * body.initial_transform)


static func bounds_box_at(body: Node3D, pose: Transform3D) -> AABB:
	var bounds: AABB = body.bounds_source
	var box := AABB()
	for corner_index in range(8):
		var corner := Vector3(
			bounds.position.x if (corner_index & 1) == 0 else bounds.end.x,
			bounds.position.y if (corner_index & 2) == 0 else bounds.end.y,
			bounds.position.z if (corner_index & 4) == 0 else bounds.end.z)
		var world_point: Vector3 = pose * Body.to_godot(corner)
		box = AABB(world_point, Vector3.ZERO) if corner_index == 0 else box.expand(world_point)
	return box


## Both poses: the query tests the next one, `push_from_the_way` measures from the current one.
func _door_reach_box(body: Node3D, motion: Dictionary) -> AABB:
	var parent: Transform3D = body.get_parent_node_3d().global_transform
	var here: AABB = bounds_box_at(body, parent * body.simulated_transform())
	var next: AABB = bounds_box_at(body, parent * body.proposed_transform(motion.offset_source, motion.angles_source))
	return here.merge(next).grow(DOOR_PREFILTER_MARGIN)


## The `PlayerCollider` box the query hits (it turns and crouches), not `_player_box`. An actor
## without a box collider is never ruled out.
func _collider_may_touch(actor: CharacterBody3D, reach: AABB) -> bool:
	var collider: CollisionShape3D = actor.get_node_or_null(NodePath("PlayerCollider")) as CollisionShape3D
	if collider == null or not collider.shape is BoxShape3D:
		return true
	var half: Vector3 = (collider.shape as BoxShape3D).size * 0.5
	var pose: Transform3D = collider.global_transform
	var box := AABB()
	for corner_index in range(8):
		var corner := Vector3(
			-half.x if (corner_index & 1) == 0 else half.x,
			-half.y if (corner_index & 2) == 0 else half.y,
			-half.z if (corner_index & 4) == 0 else half.z)
		var world_point: Vector3 = pose * corner
		box = AABB(world_point, Vector3.ZERO) if corner_index == 0 else box.expand(world_point)
	return reach.intersects(box)


func _hurt_the_blocker(id: String, state: RefCounted, index: int) -> void:
	var damage: int = int(state.blocked_damage)
	if damage <= 0:
		return
	if _blocked_damage_at.has(id) and world.elapsed_ms - int(_blocked_damage_at[id]) < BLOCKED_DAMAGE_INTERVAL_MS:
		return
	_blocked_damage_at[id] = world.elapsed_ms
	_hurt_touches.append({"actor_index": index, "entity_id": id, "damage": damage})


func _player_box(actor: CharacterBody3D) -> AABB:
	var feet: Vector3 = actor.global_position
	var low: Vector3 = feet + Body.to_godot(PLAYER_MINS_SOURCE)
	var high: Vector3 = feet + Body.to_godot(PLAYER_MAXS_SOURCE)
	return AABB(low, Vector3.ZERO).expand(high)


func _build_trigger_boxes() -> void:
	for id: String in bodies:
		if not (str(world.states[id].kind) in ["trigger_multiple", "trigger_hurt"]):
			continue
		var body: Node3D = bodies[id]
		var box := AABB()
		var first: bool = true
		var bounded: bool = true
		for shape: Shape3D in body.trigger_shapes:
			if not shape is ConvexPolygonShape3D:
				bounded = false
				continue
			for point: Vector3 in (shape as ConvexPolygonShape3D).points:
				var world_point: Vector3 = body.global_transform * point
				box = AABB(world_point, Vector3.ZERO) if first else box.expand(world_point)
				first = false
		# A shape with no points to bound it is tested from anywhere.
		if not bounded:
			box = AABB(Vector3.ONE * -1.0e9, Vector3.ONE * 2.0e9)
		if not first or not bounded:
			_trigger_boxes[id] = box.grow(TRIGGER_REACH)


func reset() -> void:
	super.reset()
	stepped_ticks = 0
	_hurt_touches.clear()
	_blocked_damage_at.clear()
	_trigger_boxes.clear()
	_button_boxes.clear()
	_button_boxes_built = false


func activate_entity(id: String, actor_source: Vector3) -> void:
	last_events = announce(world.activate(id, actor_source))
	apply_states()


func damage_entity(id: String, amount: float, weapon_class: String = "") -> void:
	last_events = announce(world.damage(id, amount, weapon_class, Vector3.ZERO))
	apply_states()
