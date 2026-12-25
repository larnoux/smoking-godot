# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_entity_host.gd"
## Check ladder contact, Activate and bot door rules before movement. The match detects
## the Activate edge. Send shot, blast and interaction changes through the entity world
## so listeners receive every update.

const MapRadius = preload("res://scripts/domain/weapons/radius_damage.gd")
const DoorState = preload("res://scripts/domain/maps/map_entity_state.gd")

## A dedicated server has no local human, so every seat gets the ladder contact a
## player gets from the original movement code.
var every_player_equal: bool = false
## Every actor gets a player's ladder contact, on a ladder link or not: `CheckLadder`
## (bg_pmove.c:3717, called for every client at :3980) has no such test. Costs each bot
## 2 or 3 body sweeps a tick.
const BOT_LADDERS: bool = true
var bot_ladders: bool = BOT_LADDERS
var ladder_observations: int = 0

## Each door's world-space box at its closed pose, grown by `DOOR_REACH`. An eye outside
## every box cannot meet a closed door within reach, so the eye trace is skipped there.
var _door_boxes: Dictionary = {}
var _door_boxes_built: bool = false
const DOOR_REACH: float = 45.0 / 32.0
## In m/s. The session gives a standing bot `bot_moving` only through the approach
## reason, so walking past an open door never closes it.
const BOT_STANDING_SPEED: float = 0.1
## In simulation time (`world.elapsed_ms`), never wall time. The original has no such
## wait: it keeps the path follower's stale approach state from shutting a slow door the
## tick it reaches open. 500 ms is two of the follower's ~250 ms re-queries.
const BOT_OPEN_DOOR_DWELL_MS: int = 500
## Per actor id: `{door: String, since: int}`, the open door a standing host bot faces
## and the `world.elapsed_ms` it was first seen at rest open.
var _open_dwell: Dictionary = {}
## Per rotating door id, a scratch state the swing rule can be asked of without
## touching the real state.
var _swing_probes: Dictionary = {}

func aimed_hit(distance: float = 4096.0) -> Dictionary:
	var eye: Transform3D = player.eye_global_transform()
	FrameProfiler.count(&"space queries")
	return player.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(eye.origin, eye.origin - eye.basis.z * distance, 7, [player.get_rid()]))

func configure_world(reader: Node, anchor: CharacterBody3D) -> void:
	super.configure_world(reader, anchor)
	_door_boxes.clear()
	_door_boxes_built = false

## From `initial_transform`, not the current transform: a door's model is authored shut
## (InitMover moves a START_OPEN entity to pos2, never the brush), and a START_OPEN door
## already stands off its closed pose.
func _build_door_boxes() -> void:
	for id: String in bodies:
		if not (str(world.states[id].kind) in ["func_door", "func_door_rotating"]):
			continue
		var body: Node3D = bodies[id]
		var closed_transform: Transform3D = body.get_parent_node_3d().global_transform * body.initial_transform
		var bounds: AABB = body.bounds_source
		var box := AABB()
		var first: bool = true
		for corner_index in range(8):
			var corner := Vector3(
				bounds.position.x if (corner_index & 1) == 0 else bounds.end.x,
				bounds.position.y if (corner_index & 2) == 0 else bounds.end.y,
				bounds.position.z if (corner_index & 4) == 0 else bounds.end.z)
			var world_point: Vector3 = closed_transform * Body.to_godot(corner)
			box = AABB(world_point, Vector3.ZERO) if first else box.expand(world_point)
			first = false
		if not first:
			_door_boxes[id] = box.grow(DOOR_REACH)

func _near_a_door(actor: CharacterBody3D) -> bool:
	if _door_boxes.is_empty():
		return true
	if not actor.has_eye():
		return true
	var point: Vector3 = actor.eye_global_origin()
	for id: String in _door_boxes:
		if (_door_boxes[id] as AABB).has_point(point):
			return true
	return false

## One participant's turn with the map, before they move. `activate` is an edge-detected
## Activate press that nothing nearer on their view ray took. `human` is the host's own
## local human. `bot_moving` applies the bots' door rule (g_active.c:397-402: an SVF_BOT
## opens a door at rest in its eye trace without Activate); the session sets it only for
## its own bots, as a remote seat is a client, never SVF_BOT.
func prepare_actor(id: String, actor: CharacterBody3D, human: bool, bot_moving: bool, activate: bool = false) -> void:
	player = actor
	if human or every_player_equal or bot_ladders:
		ladder_observations += 1
		actor.set_ladder_observation(ladder_observation())
	else:
		actor.set_ladder_observation({})
	if activate:
		_open_dwell.erase(id)
		activate_aimed()
	elif bot_moving:
		var standing: bool = Vector2(actor.velocity.x, actor.velocity.z).length() < BOT_STANDING_SPEED
		var entity_id: String = door_at_rest_in_reach(actor, standing)
		# Any tick that is not a standing bot facing an open door at rest restarts the dwell.
		if standing and not entity_id.is_empty() and world.states[entity_id].status == "open":
			if not _open_dwell_elapsed(id, entity_id):
				entity_id = ""
		else:
			_open_dwell.erase(id)
		if not entity_id.is_empty():
			announce(world.activate(entity_id, Body.to_source(actor.global_position)))
			apply_states()
	else:
		_open_dwell.erase(id)


func _open_dwell_elapsed(id: String, door_id: String) -> bool:
	var entry: Dictionary = _open_dwell.get(id, {})
	if entry.is_empty() or str(entry.door) != door_id:
		entry = {"door": door_id, "since": world.elapsed_ms}
		_open_dwell[id] = entry
	return world.elapsed_ms - int(entry.since) >= BOT_OPEN_DOOR_DWELL_MS


## The closed door `actor`'s eye trace meets within Activate's reach, or "".
func closed_door_in_reach(actor: CharacterBody3D) -> String:
	return door_at_rest_in_reach(actor, false)


## The door at rest that `actor`'s eye trace meets within Activate's reach, or "".
## The original lets an SVF_BOT use a mover at either rest position (g_active.c:392-398):
## a rotating use door without RETURN stays open across the graph links behind it
## (g_mover.c:682-688), and only closing it clears them. `include_open` adds an open
## door a press would close and re-open to another pose; the caller passes it only
## for a standing host bot, the port's own narrowing so a passing bot does not flap it.
func door_at_rest_in_reach(actor: CharacterBody3D, include_open: bool) -> String:
	player = actor
	if not _door_boxes_built:
		_build_door_boxes()
		_door_boxes_built = true
	if not _near_a_door(actor):
		return ""
	var entity_id := _hit_entity_id(aimed_hit(45.0 / 32.0))
	if not world.states.has(entity_id):
		return ""
	var state: RefCounted = world.states[entity_id]
	if not str(state.kind) in ["func_door", "func_door_rotating"]:
		return ""
	if state.status == "closed":
		return entity_id
	if include_open and state.status == "open" and _press_would_close(state, actor):
		return entity_id
	return ""


## Mirrors the rules' `activate`: a trigger-only door refuses a press, and a press on a
## door with an automatic return only refreshes its wait, bar a start-open door at its
## initial position.
func _press_would_close(state: RefCounted, actor: CharacterBody3D) -> bool:
	if state.trigger_only:
		return false
	if state.automatic_return and not (state.start_open and state.at_initial_position):
		return false
	return _reopens_to_another_pose(state, actor)


## Whether closing this open door and pressing it again from where `actor` stands would
## open it to a different pose. Use_BinaryMover picks a rotating door's side from the
## activator's position at each opening (g_mover.c:735-775), so a door re-pressed from
## the side that opened it opens into the same place; a slider always does. The side is
## asked of a scratch copy, so nothing real is mutated.
func _reopens_to_another_pose(state: RefCounted, actor: CharacterBody3D) -> bool:
	if state.kind != "func_door_rotating":
		return false
	var probe: RefCounted = _swing_probes.get(state.id)
	if probe == null:
		probe = DoorState.new()
		probe.raw_fields = state.raw_fields
		probe.bounds_source = state.bounds_source
		probe.rotation_axis = state.rotation_axis
		probe.rotation_distance = state.rotation_distance
		_swing_probes[state.id] = probe
	world.rules._select_rotating_side(probe, Body.to_source(actor.global_position))
	return ((probe.open_angles_source as Vector3) - (state.open_angles_source as Vector3)).length() > 0.001


## Whether a door within `radius_m` (flat, x/z) of `actor` is opening or closing; not
## aimed, so a bot facing away still counts. Measured to the door's box at its simulated
## pose, not its centre: a long leaf's centre can be far from the doorway it fills.
## Read-only: it sets no field, `player` included.
func door_moving_near(actor: CharacterBody3D, radius_m: float) -> bool:
	var at: Vector3 = actor.global_position
	for id: String in bodies:
		var state: RefCounted = world.states.get(id)
		if state == null or not (state.status == "opening" or state.status == "closing"):
			continue
		if not str(state.kind) in ["func_door", "func_door_rotating"]:
			continue
		var body: Node3D = bodies[id]
		var box: AABB = bounds_box_at(body, body.get_parent_node_3d().global_transform * body.simulated_transform())
		var gap := Vector2(
			maxf(maxf(box.position.x - at.x, at.x - box.end.x), 0.0),
			maxf(maxf(box.position.z - at.z, at.z - box.end.z), 0.0))
		if gap.length() <= radius_m:
			return true
	return false


## How far along `actor`'s view ray a usable map entity is met, or INF within 45 units.
## G_CanEntityBeActivated uses only the first entity its eye trace meets, so the session
## compares this with a Gatling's distance on the same ray.
func activation_distance(actor: CharacterBody3D) -> float:
	player = actor
	var hit: Dictionary = aimed_hit(45.0 / 32.0)
	if not world.states.has(_hit_entity_id(hit)):
		return INF
	return (actor.eye_global_origin() as Vector3).distance_to(hit.position)

func resolve_map_shot(actor: CharacterBody3D, query: Dictionary) -> void:
	player = actor
	var id := _hit_entity_id(query.get("hit", {}))
	last_events = announce(world.remington_hit(id, float(query.get("distance_legacy", 0.0)), Body.to_source(actor.global_position), float(query.get("base_damage", 23.0))))
	apply_states()

func clear_actor(id: String) -> void:
	_open_dwell.erase(id)

func reset() -> void:
	super.reset()
	_door_boxes.clear()
	_door_boxes_built = false
	_open_dwell.clear()
	_swing_probes.clear()


## What a bullet, pellet or knife stab does to the map entity it landed on: G_Damage with
## the damage left after range, from the shooter (g_combat.c:1606-1610), the same as for
## a player. The one way a shot in the game reaches the entity world.
func resolve_map_bullet(actor: CharacterBody3D, hit: Dictionary, amount: float, weapon_class: String) -> void:
	var id := _hit_entity_id(hit)
	# Most shots land on the world, and `apply_states` walks every body.
	if id.is_empty() or not world.states.has(id):
		return
	last_events = announce(world.damage(id, amount, weapon_class, Body.to_source(actor.global_position)))
	apply_states()


## Every map entity a blast can hurt, with the box G_RadiusDamage measures it to. Only
## takedamage entities count (g_combat.c:2183-2190): a breakable (g_mover.c:1481-1544)
## and a button with `health`, which G_Damage presses (g_combat.c:1594-1599). The box is
## the linked one: brush bounds moved by the entity's offset, padded a unit as
## SV_LinkEntity pads every absbox.
func blast_targets() -> Array[Dictionary]:
	var targets: Array[Dictionary] = []
	for id: String in bodies:
		var state: RefCounted = world.states.get(id)
		if state == null or state.broken:
			continue
		var kind: String = str(state.kind)
		if kind != "func_breakable" and not (kind == "func_button" and state.shootable):
			continue
		var bounds: AABB = state.bounds_source
		var low: Vector3 = bounds.position + (state.offset_source as Vector3)
		targets.append({"id": id, "box": MapRadius.absbox(Vector3.ZERO, low, low + bounds.size)})
	return targets


## The blast's snapped origin is the activator position, as G_Damage's `point` is.
func resolve_map_blast(id: String, amount: float, weapon_class: String, origin_source: Vector3) -> void:
	if not world.states.has(id):
		return
	last_events = announce(world.damage(id, amount, weapon_class, origin_source))
	apply_states()
