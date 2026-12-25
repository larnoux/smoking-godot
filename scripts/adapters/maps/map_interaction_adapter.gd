# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed activation, ladder contact, breakable material and respawn queries:
# SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a, g_active.c, bg_pmove.c,
# g_combat.c and g_mover.c. Copyright 1999-2005 Id Software; 2000-2003 Iron Claw;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends Node
## Player/world queries and the private map checkpoint's input adapter.

## One authoritative `func_breakable_die`, carrying what the source event does:
## the broken entity's material and its bounds (`s.angles2[0]`/`s.count`, plus
## `r.mins`/`r.maxs`). Presentation listens; it never decides that this happened.
signal entity_broken(record: Dictionary)

const World = preload("res://scripts/gameplay/maps/map_entity_world.gd")
const Body = preload("res://scripts/adapters/maps/map_entity_body.gd")
const Weapon = preload("res://scripts/domain/weapons/remington_state.gd")
const Ballistics = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const ShotQuery = preload("res://scripts/adapters/aim/shot_query.gd")
const Penetration = preload("res://scripts/adapters/weapons/penetration_query.gd")
const PenetrationRules = preload("res://scripts/domain/weapons/surface_penetration.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const LadderContactProbe = preload("res://scripts/adapters/maps/ladder_contact_probe.gd")
const SURFACE_CLIP_EPSILON: float = LadderContactProbe.SURFACE_CLIP_EPSILON
var world := World.new()
var weapon := Weapon.new()
var shot_query := ShotQuery.new()
var player: CharacterBody3D
var bodies: Dictionary = {}
var surface_flags: Dictionary = {}
## The swept boxes by size: one for each stance a body here has been in.
var _sweep_boxes: Dictionary = {}
var enabled := true
var message := ""
var last_events: Array[Dictionary] = []
## Counted by the standalone walkthrough only; a match host applies the damage instead.
var hurt_touches_observed: int = 0
var _milliseconds := 0.0
var _use_held := false
var _random := RandomNumberGenerator.new()
var _ladder_probe := LadderContactProbe.new()

func configure(reader: Node, actor: CharacterBody3D) -> void:
	player = actor
	player.collision_layer = 2
	player.set_external_driver(true)
	_random.seed = 7007
	for texture: Variant in reader.textures: surface_flags[str(texture.name).to_lower()] = int(texture.flags)
	for body: Node3D in reader.entity_nodes: bodies[body.entity_id] = body
	world.rules.mover_gravity = MovementSettingsLoader.mover_gravity()
	var map_id := str(_reader_map_id(reader))
	for record: Dictionary in reader.entity_records:
		var id := map_id + ":" + str(record.index)
		var fields: Dictionary = record.fields
		var body: Node3D = bodies.get(id)
		var bounds: AABB = body.bounds_source if body != null else AABB()
		var hint := _infer_material(body) if body != null and str(fields.get("classname", "")).to_lower() == "func_breakable" else "unknown"
		world.register_entity(id, fields, bounds, hint)
	world.finish_registration()
	apply_states()

func _physics_process(delta: float) -> void:
	if not enabled or not is_instance_valid(player): return
	_milliseconds += delta * 1000.0
	var milliseconds := int(_milliseconds)
	_milliseconds -= milliseconds
	var blocked := {}
	var respawn_safe := {}
	for id: String in bodies:
		var state: RefCounted = world.states[id]
		var body: Node3D = bodies[id]
		if state.status in ["opening", "closing"]:
			var motion: Dictionary = world.rules.preview_motion(state, milliseconds)
			blocked[id] = body.overlaps_player_at(motion, player) and not push_from_the_way(body, motion, player)
		if state.broken: respawn_safe[id] = _safe_to_respawn(body, state)
	last_events = announce(world.step(milliseconds, blocked, respawn_safe))
	apply_states()
	for id: String in bodies:
		var trigger_kind: String = str(world.states[id].kind)
		if trigger_kind == "trigger_multiple" and _inside_trigger(bodies[id]):
			last_events.append_array(announce(world.touch_trigger(id, Body.to_source(player.global_position))))
		elif trigger_kind == "trigger_hurt" and _inside_trigger(bodies[id]):
			# The walkthrough owns no health; a match host turns this into damage.
			var hurt: Dictionary = world.touch_hurt(id)
			if not hurt.is_empty():
				hurt_touches_observed += 1
				message = "trigger_hurt %s: %d damage" % [id, int(hurt.damage)]
	player.set_ladder_observation(ladder_observation())
	player.advance_command(player.sample_local_movement(), delta)
	var input_enabled: bool = player.accepts_local_input()
	# The walkthrough has no session or command, so it reads the bound actions itself.
	# Match hosts never reach this: the replication layer overrides _physics_process.
	ControlBindings.ensure_installed()
	var use_now := input_enabled and Input.is_action_pressed(&"use")
	if use_now and not _use_held: activate_aimed()
	_use_held = use_now
	for event: Dictionary in weapon.step(milliseconds, input_enabled and Input.is_action_pressed(&"attack"), false, input_enabled and Input.is_action_pressed(&"reload")):
		if event.kind == "shot": fire_shot()
	apply_states()

## Off on a dedicated server: the interpolation writes a transform per mover per
## rendered frame, and a headless server renders as many frames as it can.
func draw_movers_between_ticks(enabled: bool) -> void:
	for id: String in bodies:
		bodies[id].draws_between_ticks = enabled
		if not enabled:
			bodies[id].set_process(false)


## Pushes onto its node every state that has moved since this last ran, from the
## rules' own moved list rather than a walk of every body; it runs several times a tick.
func apply_states() -> void:
	for id: String in world.rules.take_moved():
		if bodies.has(id) and world.states.has(id): bodies[id].apply_state(world.states[id])

func reset() -> void:
	world.reset()
	weapon.reset()
	_random.seed = 7007
	_use_held = false
	_milliseconds = 0.0
	message = "Map entities reset"
	last_events.clear()
	apply_states()
	if is_instance_valid(player): player.set_ladder_observation({})

func aimed_hit(distance: float = 4096.0) -> Dictionary:
	# The body's own eye (`player_body.eye_global_transform`), not a camera node.
	var eye: Transform3D = player.eye_global_transform()
	FrameProfiler.count(&"space queries")
	return player.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(eye.origin, eye.origin - eye.basis.z * distance, 1, [player.get_rid()]))

func activate_aimed() -> void:
	# Source ACTIVATE_RANGE is 45 units; solid occluders stop the eye trace.
	var hit := aimed_hit(45.0 / 32.0)
	var id := _hit_entity_id(hit)
	if id.is_empty():
		message = "Move closer and aim at a door"
		return
	# A player's Activate uses only a door at rest: g_active.c:400-402 skips a
	# mover whose trajectory is not TR_STATIONARY. A trigger still reverses one.
	var state: RefCounted = world.states.get(id)
	if state != null and str(state.status) in ["opening", "closing"]:
		message = "The door is moving"
		return
	last_events = announce(world.activate(id, Body.to_source(player.global_position)))
	message = "Door activated" if not last_events.is_empty() else "This door is trigger-controlled"
	apply_states()

func fire_shot() -> void:
	var snapshot: Dictionary = player.get_snapshot()
	var spread := Ballistics.spread_for(snapshot.movement_input.length() > 0.0, snapshot.crouch_input, false)
	var offset := Ballistics.offset_for(spread, _random.randf(), _random.randf_range(-1, 1), _random.randf_range(-1, 1))
	var segment := shot_query.cast_from_player(player, player.get_aim(), offset)
	var damage := 23.0
	var messages: Array[String] = []
	last_events = []
	# Source Bullet_Fire re-enters its trace up to ten times while the bullet
	# keeps crossing eligible material.
	for index: int in range(PenetrationRules.MAX_SEGMENTS):
		var hit: Dictionary = segment.get("hit", {})
		var id := _hit_entity_id(hit)
		last_events.append_array(announce(world.remington_hit(id, float(segment.distance_legacy), Body.to_source(player.global_position), damage)))
		if world.states.has(id):
			messages.append("Broken" if world.states[id].broken else "Hit — %d health" % world.states[id].health)
		if hit.is_empty():
			break
		var crossing: Dictionary = Penetration.resolve(player.get_world_3d().direct_space_state, hit.position, segment.origin, surface_flags_at(hit), damage, 1, [player.get_rid()])
		if not bool(crossing.get("penetrated", false)):
			break
		damage = float(crossing.damage)
		messages.append("Through %s — %.0f damage left" % [str(crossing.material), damage])
		segment = shot_query.cast_continuation(player, crossing.exit, segment.end)
	message = "Shot" if messages.is_empty() else " | ".join(messages)
	apply_states()

## How deep a body may already be in the world before this counts it as wedged:
## the player controller's own resting slop (`PENETRATION_TOLERANCE`), so a player
## standing on a floor is not mistaken for a player inside it.
const PUSH_PENETRATION_TOLERANCE: float = 0.03
var pushes_made: int = 0
var pushes_refused: int = 0


## `G_TryPushingEntity` (g_mover.c:131-210): carries `actor` by the mover's own rigid
## displacement. `false` means the actor cannot be placed, so the door must answer for it
## (`Blocked_Door`). Only the world is asked, not the mover; the yaw the original adds to
## a pushed view (g_mover.c:175) is not ported.
func push_from_the_way(body: Node3D, motion: Dictionary, actor: CharacterBody3D) -> bool:
	if not is_instance_valid(actor) or not is_instance_valid(body):
		return false
	var parent: Node3D = body.get_parent_node_3d()
	if parent == null:
		pushes_refused += 1
		return false
	var destination: Transform3D = parent.global_transform * body.proposed_transform(motion.offset_source, motion.angles_source)
	# Where the simulation has the mover, not where this frame draws it.
	var here: Transform3D = parent.global_transform * body.simulated_transform()
	var was: Vector3 = actor.global_position
	var pushed: Vector3 = (destination * here.affine_inverse()) * was
	# During the 50 ms start delay (g_mover.c:799) the push is the identity: a player touching
	# the door's face is not being crushed, and refusing would hold the door in its delay.
	if pushed.is_equal_approx(was):
		return true
	if _wedged_in_the_world(body, actor, pushed):
		pushes_refused += 1
		return false
	actor.global_position = pushed
	pushes_made += 1
	return true


## Asked of the place rather than by moving the actor there: inside a physics step a moved
## body is not where a space query says it is.
func _wedged_in_the_world(body: Node3D, actor: CharacterBody3D, at: Vector3) -> bool:
	var collider: CollisionShape3D = actor.get_node_or_null(NodePath("PlayerCollider")) as CollisionShape3D
	if collider == null or collider.shape == null:
		return false
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = collider.shape
	# Under the original's rules the box does not turn with the view; a plain
	# CharacterBody3D has no `box_basis` and its box turns with it.
	var box_basis: Basis = actor.global_transform.basis
	if actor.has_method(&"box_basis"):
		box_basis = actor.call(&"box_basis")
	query.transform = Transform3D(box_basis, at + actor.global_transform.basis * collider.position)
	query.collision_mask = 1
	query.margin = 0.001
	var excluded: Array[RID] = [actor.get_rid()]
	_collect_body_rids(body, excluded)
	query.exclude = excluded
	FrameProfiler.count(&"space queries")
	var contacts: PackedVector3Array = actor.get_world_3d().direct_space_state.collide_shape(query, 8)
	for index: int in range(0, contacts.size() - 1, 2):
		if contacts[index].distance_to(contacts[index + 1]) > PUSH_PENETRATION_TOLERANCE:
			return true
	return false


func _collect_body_rids(node: Node, into: Array[RID]) -> void:
	if node is CollisionObject3D:
		into.append((node as CollisionObject3D).get_rid())
	for child: Node in node.get_children():
		_collect_body_rids(child, into)


func _hit_entity_id(hit: Dictionary) -> String:
	var collider: Object = hit.get("collider")
	return str(collider.get_meta("map_entity_id", "")) if collider != null else ""


## Republishes the events presentation needs and returns them unchanged.
func announce(events: Array[Dictionary]) -> Array[Dictionary]:
	for event: Dictionary in events:
		if str(event.get("kind", "")) == "broken":
			entity_broken.emit(_break_record(event))
	return events


func _break_record(event: Dictionary) -> Dictionary:
	var id := str(event.get("entity_id", ""))
	var body: Node3D = bodies.get(id)
	var bounds: AABB = body.bounds_source if body != null else AABB()
	return {
		"entity_id": id,
		"material": str(event.get("material", "unknown")),
		"mins_source": bounds.position,
		"maxs_source": bounds.end,
	}


## SG surface flags of the face a shot query reported, for callers that need the
## material behind `BG_ShootThruWall` and the breakable feedback. Returns 0 for a
## hit that carries no imported surface metadata.
func surface_flags_at(hit: Dictionary) -> int:
	if hit.is_empty() or hit.get("collider") == null:
		return 0
	return _flags_for_collision(hit.collider, int(hit.get("shape", 0)), hit.get("normal", Vector3.UP))

func _inside_trigger(body: Node3D) -> bool:
	for shape: Shape3D in body.trigger_shapes:
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = shape
		query.transform = body.global_transform
		query.collision_mask = 2
		for hit: Dictionary in player.get_world_3d().direct_space_state.intersect_shape(query, 4):
			if hit.collider == player: return true
	return false

func ladder_observation() -> Dictionary:
	var collider: CollisionShape3D = player.get_node("PlayerCollider")
	var forward := -player.global_basis.z
	forward.y = 0.0
	return _ladder_probe.observe(player.get_world_3d().direct_space_state, _sweep_box(collider.shape as BoxShape3D),
		collider.global_transform, player.get_rid(), forward.normalized(), _flags_for_collision)

func _body_sweep(offset: Vector3, motion: Vector3) -> Dictionary:
	var collider: CollisionShape3D = player.get_node("PlayerCollider")
	return LadderContactProbe.sweep(player.get_world_3d().direct_space_state, _sweep_box(collider.shape as BoxShape3D),
		collider.global_transform, player.get_rid(), offset, motion, _flags_for_collision)

## `body` standing in `SURFACE_CLIP_EPSILON` on every face. A shape is a physics-server
## resource and this runs for every actor on every tick, so each size is built once.
func _sweep_box(body: BoxShape3D) -> BoxShape3D:
	var size: Vector3 = body.size - Vector3.ONE * (SURFACE_CLIP_EPSILON * 2.0)
	if not _sweep_boxes.has(size):
		var box := BoxShape3D.new()
		box.size = size
		_sweep_boxes[size] = box
	return _sweep_boxes[size]

func _flags_for_collision(collider: Object, shape_index: int, normal: Vector3) -> int:
	if not collider is CollisionObject3D: return 0
	var owner: Object = collider.shape_owner_get_owner(collider.shape_find_owner(shape_index))
	if not owner is Node: return 0
	var metadata: Dictionary = owner.get_meta("planes", {})
	var best_dot := -2.0
	var flags := 0
	var local_normal: Vector3 = collider.global_basis.inverse() * normal
	for plane_key: Variant in metadata:
		var plane_normal := Vector3(plane_key).normalized()
		if plane_normal.dot(local_normal) > best_dot:
			best_dot = plane_normal.dot(local_normal)
			var entry: Dictionary = metadata[plane_key]
			flags = int(surface_flags.get(str(entry.get("texture_name", "")).to_lower(), entry.get("flags", 0)))
	return flags

func _infer_material(body: Node3D) -> String:
	var center: Vector3 = body.bounds_source.get_center()
	var half: Vector3 = body.bounds_source.size * 0.5
	for axis in range(6):
		var from := center
		from[axis % 3] += (-1 if axis < 3 else 1) * (half[axis % 3] + 2.0)
		var query := PhysicsRayQueryParameters3D.create(body.to_global(Body.to_godot(from)), body.to_global(Body.to_godot(center)), 1)
		var hit := player.get_world_3d().direct_space_state.intersect_ray(query)
		if _hit_entity_id(hit) != body.entity_id: continue
		var flags := _flags_for_collision(hit.collider, int(hit.shape), hit.normal)
		for pair: Array in [[4096, "metal"], [524288, "wood"], [1048576, "cloth"], [2097152, "dirt"], [4194304, "glass"], [67108864, "stone"]]:
			if flags & int(pair[0]): return str(pair[1])
	return "unknown"

func _safe_to_respawn(body: Node3D, state: RefCounted) -> bool:
	var center := body.to_global(Body.to_godot(body.bounds_source.get_center()))
	if player.global_position.distance_to(center) < 300.0 / 32.0: return false
	if body.overlaps_player_at({"offset_source": state.offset_source, "angles_source": state.angles_source}, player): return false
	# `Node3D.to_local` of a camera at the body's eye: the eye's inverse applied to the point.
	var direction: Vector3 = (player.eye_global_transform() as Transform3D).affine_inverse() * center
	# Conservative fixed source 100-degree view guard; never respawn in front.
	return direction.z >= 0.0 or absf(atan2(direction.x, -direction.z)) > deg_to_rad(50) or absf(atan2(direction.y, -direction.z)) > deg_to_rad(50)

## From `bsp_path`, which works without the file; a shipped build has no `bsp_file`.
static func _reader_map_id(reader: Object) -> String:
	var path := ""
	if reader.get("bsp_path") != null:
		path = str(reader.get("bsp_path"))
	if path.is_empty():
		var handle: Variant = reader.get("bsp_file")
		if handle != null:
			path = str((handle as FileAccess).get_path())
	return path.get_file().get_basename()
