# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# game/g_missile.c:30-168, 349-947, 1309-1454; game/g_items.c:1275-1378; game/g_combat.c:2062-2223; cgame/cg_ents.c:565-591.
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Every thrown and launched thing, as the authority has it; nothing seen or heard: a host attaches a `View`.
signal impact_event(event: Dictionary)
## {from, to, step_ms, weapon_id, missile_id}
signal segment_event(segment: Dictionary)
signal missile_removed(missile_id: String)

const Flight = preload("res://scripts/domain/weapons/projectile_flight.gd")
const Whiskey = preload("res://scripts/domain/weapons/whiskey_pattern.gd")
const Pools = preload("res://scripts/domain/weapons/whiskey_pool_state.gd")
const Launch = preload("res://scripts/domain/weapons/throw_launch.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const Radius = preload("res://scripts/domain/weapons/radius_damage.gd")
const WorldShapes = preload("res://scripts/adapters/weapons/missile_world_shapes.gd")
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")
const Spawn = preload("res://scripts/adapters/weapons/missile_spawn.gd")


## Decides nothing; may keep only `visual` and `rest_pose` on a missile's entry.
class View:
	extends Node3D

	func missile_spawned(_item: Dictionary, _source_id: String) -> void:
		pass

	func drop_spawned(_item: Dictionary) -> void:
		pass

	func missile_advanced(_item: Dictionary, _elapsed_ms: int) -> void:
		pass

	func missile_gone(_item: Dictionary) -> void:
		pass

	func pool_added(_id: int, _origin: Vector3, _lit: bool, _normal: Vector3 = Vector3.UP) -> void:
		pass

	func pool_ignited(_id: int) -> void:
		pass

	func pool_expired(_id: int) -> void:
		pass

	func pool_burned(_at: Vector3) -> void:
		pass

	func pools_advanced(_elapsed_ms: int) -> void:
		pass

	## `items` is `active` before it is emptied.
	func world_reset(_items: Array[Dictionary]) -> void:
		pass


## surfaceflags.h:74, g_missile.c:899-921: a sky touch neither explodes nor bounces; one 5 s later frees it.
const SURF_NOIMPACT := 0x10
const SKY_LIFETIME_MS := 5000
## g_missile.c:801-803 and 46-49: freed at the first 100 ms think after level.time + 30000.
const KNIFE_ITEM_FREE_MS := 30100
const KNIFE_THINK_MS := 100
## g_missile.c:795, g_items.c:1274-1300 G_BounceItem.
const KNIFE_ITEM_BOUNCE := 0.01
const ITEM_SETTLE_SPEED := 40.0 / 32.0
## cm_trace.c: a trace ends an eighth of a unit short of the plane; a Godot ray would be past it.
const SURFACE_CLIP_EPSILON := 0.125 / 32.0
## A box that only touches: `cast_motion` answers [safe < 1, 1] and the rest query finds nothing.
const REST_MARGIN := 0.2 / 32.0
## fire_dynamite mins/maxs (-8,-8,-1)/(8,8,8) (g_missile.c:1401-1404) in Godot axes.
const DYNAMITE_BOX_SIZE := Vector3(16.0, 9.0, 16.0) / 32.0
const DYNAMITE_BOX_CENTER := Vector3(0.0, 3.5 / 32.0, 0.0)
## BG_ModifyEyeAngles' 13-unit CONTENTS_SOLID box (bg_misc.c:3269-3271); explosives' 16-unit one (g_weapon.c:1407-1411).
const EYE_BOX_SIZE := Vector3.ONE * (2.0 * Launch.EYE_BOX_HALF_EXTENT / 32.0)
const START_SOLID_BOX_SIZE := Vector3.ONE * (2.0 * Launch.START_SOLID_HALF_EXTENT / 32.0)
const WORLD_SOLID_MASK: int = CollisionLayers.WORLD_MASK
## fire_dynamite (g_missile.c:1396-1404), G_DynamiteDie (1364-1377): CONTENTS_CORPSE stops shots, not players: layer 2.
const DYNAMITE_HEALTH := 5
const DYNAMITE_DIE_DELAY_MS := 50
const MISSILE_BODY_LAYER := 2
## g_missile.c:628-630 spares an item dynamite a thrown knife only, not the stab (g_weapon.c:263-336).
const MEANS_THROWN_KNIFE := "thrown_knife"
## cg_marks.c:175: a mark projects 20 units along -dir, and a blast's dir is straight up.
const MARK_PROJECTION_UNITS := 20.0
const POOL_DYNAMITE_DAMAGE := 100
const MEANS_MOLOTOV := "molotov"
const PLATE_HALF_SIZE := Vector3(0.8, 0.8, 0.08)
var target_body: Node3D
var target_state: RefCounted
var exclude_rid: RID
# World layer 1 plus the range's default actor layer 2; hosts set their own.
var actor_collision_mask := 3
var target_provider: Callable
## `(hit: Dictionary) -> int`, the SG surface flags of a hit face.
var surface_flags_provider: Callable
## Only for a host whose hitscan routes box hits to `damage_missile`.
var shootable_missiles := false
var _world_source: StaticBody3D = null
var _missile_world: StaticBody3D = null
var damage_callback: Callable
## `() -> Array[{id, box}]`, boxes in source units; unset on a host with no map.
var map_entity_targets: Callable
## `(id, amount, weapon_id, point_source)`, G_Damage on one entity.
var map_entity_damage: Callable
var active: Array[Dictionary] = []
var impact_count := 0
var explosion_count := 0
var last_result: Dictionary = {}
var pool_state := Pools.new()
var view: View = null
var _effect_random := RandomNumberGenerator.new()

func _ready() -> void:
	_effect_random.seed = 18581

func configure_target_registry(provider: Callable, callback: Callable) -> void:
	target_provider = provider
	damage_callback = callback


func configure_map_entities(targets: Callable, damage: Callable) -> void:
	map_entity_targets = targets
	map_entity_damage = damage


static func missile_id(actor_id: String, weapon_id: String, shot_id: int) -> String:
	return Spawn.missile_id(actor_id, weapon_id, shot_id)


static func missile_source_id(weapon_id: String, recipe: Dictionary) -> String:
	return Spawn.missile_source_id(weapon_id, recipe)


## What FireWeapon reads, legacy units, from the actor's own (leaned) eye; angles round-trip as shorts.
static func thrower_from_actor(actor: Node3D, aim: Vector2) -> Dictionary:
	var eye_height := float(actor.call("get_eye_height"))
	var eye: Vector3 = actor.call("eye_position") if actor.has_method("eye_position") else actor.global_position + Vector3.UP * eye_height
	var viewheight := eye_height * SourceSpace.UNITS_PER_METRE - SourceSpace.ORIGIN_ABOVE_FEET_UNITS
	var velocity := Vector3.ZERO
	if actor is CharacterBody3D:
		velocity = (actor as CharacterBody3D).velocity
	return {
		"origin": SourceSpace.point(eye) - Vector3(0.0, 0.0, viewheight), "viewheight": viewheight,
		"viewangles": Launch.quantize_viewangles(Vector3(SourceSpace.pitch(aim.y), SourceSpace.yaw(aim.x), 0.0)),
		"velocity": SourceSpace.vector(velocity),
	}


## FireWeapon for a thrown weapon. Returns the launch trajectory in legacy units.
func spawn_throw(event: Dictionary, thrower: Dictionary, random: RandomNumberGenerator, source_id: String, actor_id: String = "", actor_exclude_rid: RID = RID()) -> Dictionary:
	var rid: RID = actor_exclude_rid if actor_exclude_rid.is_valid() else exclude_rid
	var launch: Dictionary = Launch.launch(thrower.get("origin", Vector3.ZERO), float(thrower.get("viewheight", 0.0)), thrower.get("viewangles", Vector3.ZERO), thrower.get("velocity", Vector3.ZERO), str(event.weapon_id), Callable(self, "_clip_eye").bind(rid), Callable(self, "_starts_solid").bind(rid))
	spawn_launched(event, launch, random, source_id, actor_id, actor_exclude_rid)
	return launch


func _clip_eye(start: Vector3, end: Vector3, rid: RID) -> Vector3:
	if not is_inside_tree():
		return end
	var from: Vector3 = SourceSpace.godot_point(start)
	var query := PhysicsShapeQueryParameters3D.new()
	var box := BoxShape3D.new()
	box.size = EYE_BOX_SIZE
	query.shape = box
	query.transform = Transform3D(Basis.IDENTITY, from)
	query.motion = SourceSpace.godot_point(end) - from
	query.margin = 0.0
	query.collision_mask = _missile_mask(WORLD_SOLID_MASK)
	query.exclude = _with_world(_rids_of(rid))
	var travel: PackedFloat32Array = get_world_3d().direct_space_state.cast_motion(query)
	if travel.size() < 1 or travel[0] >= 1.0:
		return end
	return SourceSpace.point(from + query.motion * travel[0])


func _starts_solid(point: Vector3, rid: RID) -> bool:
	if not is_inside_tree():
		return false
	var query := PhysicsShapeQueryParameters3D.new()
	var box := BoxShape3D.new()
	box.size = START_SOLID_BOX_SIZE
	query.shape = box
	query.transform = Transform3D(Basis.IDENTITY, SourceSpace.godot_point(point))
	query.margin = 0.0
	query.collision_mask = _missile_mask(WORLD_SOLID_MASK)
	query.exclude = _with_world(_rids_of(rid))
	return not get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty()


func configure_world_shapes(world_body: StaticBody3D) -> bool:
	_release_world_shapes()
	if world_body == null or not is_instance_valid(world_body) or not world_body.is_inside_tree() or not is_inside_tree():
		return false
	_world_source = world_body
	_missile_world = WorldShapes.build(world_body)
	add_child(_missile_world)
	_missile_world.global_transform = world_body.global_transform
	ShotWorld.register(_missile_world, world_body)
	return true


func _release_world_shapes() -> void:
	if _missile_world != null and is_instance_valid(_missile_world):
		ShotWorld.unregister(_missile_world)
		_missile_world.queue_free()
	_missile_world = null
	_world_source = null


func _world_shapes_active() -> bool:
	return _missile_world != null and is_instance_valid(_missile_world) and _world_source != null and is_instance_valid(_world_source)


func _missile_mask(mask: int) -> int:
	if (mask & WORLD_SOLID_MASK) != 0 and _world_shapes_active():
		return mask | WorldShapes.LAYER
	return mask


func _rids_of(rid: RID) -> Array[RID]:
	var rids: Array[RID] = []
	if rid.is_valid():
		rids.append(rid)
	return rids


func _with_world(rids: Array[RID]) -> Array[RID]:
	if not _world_shapes_active():
		return rids
	var out: Array[RID] = rids.duplicate()
	out.append(_world_source.get_rid())
	return out


func _solid_ray(from: Vector3, to: Vector3) -> PhysicsRayQueryParameters3D:
	return PhysicsRayQueryParameters3D.create(from, to, _missile_mask(WORLD_SOLID_MASK), _with_world([] as Array[RID]))


func spawn_launched(event: Dictionary, launch: Dictionary, random: RandomNumberGenerator, source_id: String, actor_id: String = "", actor_exclude_rid: RID = RID()) -> void:
	var flight := Spawn.launch_flight(launch, MovementSettingsLoader.trajectory_gravity())
	var origin: Vector3 = flight.position
	var data := Spawn.launch_data(event, launch, random, actor_id)
	active.append({"flight": flight, "data": data, "stuck": false, "actor_id": actor_id, "exclude_rid": actor_exclude_rid if actor_exclude_rid.is_valid() else exclude_rid, "origin": origin})
	# After the rule draws: nothing drawn reads `random`.
	if view != null:
		view.missile_spawned(active.back(), source_id)
	if shootable_missiles and str(event.weapon_id) == "wp_dynamite":
		attach_missile_body(active.back())


func attach_missile_body(item: Dictionary) -> void:
	var body := StaticBody3D.new()
	body.name = "DynamiteBody"
	body.collision_layer = MISSILE_BODY_LAYER
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = DYNAMITE_BOX_SIZE
	shape.shape = box
	shape.position = DYNAMITE_BOX_CENTER
	body.add_child(shape)
	add_child(body)
	body.global_position = (item.flight as RefCounted).position
	item["body"] = body
	item["health"] = DYNAMITE_HEALTH


func missile_for_collider(collider: Variant) -> Dictionary:
	if collider == null or not is_instance_valid(collider):
		return {}
	for item: Dictionary in active:
		if item.get("body") == collider:
			return item
	return {}


## G_Damage on a thrown dynamite (g_combat.c:1568, 1910-1943); true for any missile box.
func damage_missile(collider: Variant, damage: float, attacker_id: String, means: String = "", attacker_rid: RID = RID()) -> bool:
	var item: Dictionary = missile_for_collider(collider)
	if item.is_empty():
		return false
	if bool(item.get("dying", false)):
		return true
	if means == MEANS_THROWN_KNIFE and _is_item_dynamite(item):
		return true
	item["health"] = int(item.get("health", DYNAMITE_HEALTH)) - int(damage + 0.5)
	if int(item.health) > 0:
		return true
	item["dying"] = true
	item["actor_id"] = attacker_id
	if attacker_rid.is_valid():
		item["exclude_rid"] = attacker_rid
	var flight: RefCounted = item.flight
	item.data["fuseTimeMs"] = flight.age_ms + DYNAMITE_DIE_DELAY_MS
	last_result = {"missile_shot": true, "attacker_id": attacker_id}
	return true


## Unlit and at rest: "grenadeend" (g_missile.c:81-84), an ET_ITEM by G_Suck (1313-1340).
func _is_item_dynamite(item: Dictionary) -> bool:
	return bool((item.flight as RefCounted).settled) and int(item.data.get("fuseTimeMs", -1)) < 0 and not bool(item.get("dying", false))


func _exclusions(item: Dictionary) -> Array[RID]:
	var rids: Array[RID] = []
	var owner_rid: RID = item.get("exclude_rid", exclude_rid)
	if owner_rid.is_valid():
		rids.append(owner_rid)
	var body: Variant = item.get("body")
	if body != null and is_instance_valid(body):
		rids.append((body as StaticBody3D).get_rid())
	return rids


func advance(elapsed_ms: int) -> void:
	FrameProfiler.gauge(&"projectiles in flight", float(active.size()))
	if _missile_world != null and not _world_shapes_active():
		_release_world_shapes() # the map it copied is gone
	for index: int in range(active.size() - 1, -1, -1):
		var item: Dictionary = active[index]
		var flight: RefCounted = item.flight
		var trajectory_before: Vector3 = flight.position
		var before: Vector3 = item.get("origin", trajectory_before)
		flight.advance(elapsed_ms)
		var weapon_id: String = str(item.data.weapon_id)
		if bool(item.stuck):
			item["stuck_ms"] = int(item.get("stuck_ms", 0)) + elapsed_ms
			if weapon_id == "wp_knife":
				_advance_knife_item(item, elapsed_ms)
				if int(item.stuck_ms) >= KNIFE_ITEM_FREE_MS:
					_remove(index)
					continue
			else:
				flight.position = trajectory_before
		elif not before.is_equal_approx(flight.position):
			var attempted: Vector3 = flight.position
			var hit: Dictionary
			var trace_rids: Array[RID] = _exclusions(item)
			if weapon_id == "whiskey_drop":
				# SprotzThink (g_missile.c:489-495) traces from trBase, not the previous position.
				hit = _ray(item.get("base", before), attempted, WORLD_SOLID_MASK, trace_rids)
			elif weapon_id == "wp_dynamite":
				hit = _box_sweep(before, attempted, actor_collision_mask, trace_rids)
			else:
				hit = _ray(before, attempted, actor_collision_mask, trace_rids)
			# A start-solid hit keeps a zero plane and no surface flags (cm_trace.c:1157).
			var buried: bool = bool(hit.get("start_solid", false))
			var was_buried: bool = bool(item.get("buried", false))
			if buried:
				item["buried"] = true
			elif was_buried:
				item.erase("buried")
			if not hit.is_empty() and not buried and weapon_id != "whiskey_drop" and (_surface_flags(hit) & SURF_NOIMPACT) != 0:
				var sky_position: Vector3 = hit.position
				item["origin"] = sky_position
				_emit_segment(item, before, sky_position, elapsed_ms)
				var deadline: int = int(item.get("sky_deadline_ms", 0))
				if deadline == 0:
					item["sky_deadline_ms"] = flight.age_ms + SKY_LIFETIME_MS
				elif deadline < flight.age_ms:
					_remove(index)
					continue
			elif not hit.is_empty():
				var hit_position: Vector3 = hit.position
				var hit_normal: Vector3 = hit.normal
				var trace_fraction: float = float(hit.fraction)
				flight.position = hit_position
				var quiet: bool = buried and was_buried
				if not quiet:
					impact_count += 1
					_emit_segment(item, before, hit_position, elapsed_ms)
				if item.data.weapon_id == "wp_dynamite":
					# A zero plane (start solid) keeps velocity times 0.17 and stops nothing.
					flight.bounce(hit_normal, elapsed_ms, trace_fraction)
					item["last_normal"] = hit_normal
					if not quiet:
						_emit_impact("bounce", hit_position, Vector3.UP if buried else hit_normal, str(item.data.weapon_id), hit,
							{"settled": true} if flight.settled else ({"hold": true} if buried else {}), str(item.data.get("missile_id", "")))
					if not flight.settled:
						# G_BounceMissile offsets a continuing missile by one legacy unit.
						flight.position += hit_normal / 32.0
				elif item.data.weapon_id == "whiskey_drop":
					# A client has no drop to read `lit` off (CG_AddFragment, cg_localents.c:720-783).
					_emit_impact("impact", hit_position, hit_normal, str(item.data.weapon_id), hit, {"lit": bool(item.data.lit)}, str(item.data.get("missile_id", "")))
					_add_pool(hit_position, bool(item.data.lit), str(item.get("actor_id", "")), hit_normal)
					_remove(index)
					continue
				else:
					damage_missile(hit.get("collider"), float(item.data.get("baseDamage", 0)), str(item.get("actor_id", "")),
						MEANS_THROWN_KNIFE if weapon_id == "wp_knife" else "", item.get("exclude_rid", exclude_rid))
					_damage_map_impact(hit.get("collider"), float(item.data.get("baseDamage", 0)), weapon_id, hit_position)
					var victim: Dictionary = _target_for_collider(hit.get("collider"))
					if not victim.is_empty():
						# The missile's velocity is the knockback dir (G_MissileImpact, g_missile.c:608-639).
						last_result = _apply_damage(victim, float(item.data.baseDamage), 1e9, 0.0, "projectile", str(item.get("actor_id", "")), weapon_id,
							{"direction": flight.velocity_at_trace_fraction(elapsed_ms, trace_fraction)})
					if item.data.weapon_id == "wp_molotov":
						_spawn_whiskey(hit_position, hit_normal, bool(item.data.get("lit", false)), str(item.get("actor_id", "")), item.get("exclude_rid", exclude_rid))
						last_result["molotov_impact"] = true
						_emit_impact("impact", hit_position, hit_normal, str(item.data.weapon_id), hit, {"lit": bool(item.data.get("lit", false))}, str(item.data.get("missile_id", "")))
						_remove(index)
						continue
					# Only the server knows flesh from wall (knife_hitflesh, cg_event.c:1609).
					_emit_impact("impact", hit_position, hit_normal, str(item.data.weapon_id), hit,
						{"flesh": true} if not victim.is_empty() else {}, str(item.data.get("missile_id", "")))
					_stick_knife(item, hit_normal, attempted, flight.velocity_at_trace_fraction(elapsed_ms, trace_fraction))
				item["origin"] = flight.position
			else:
				item["origin"] = attempted
				_emit_segment(item, before, attempted, elapsed_ms)
		if view != null:
			view.missile_advanced(item, elapsed_ms)
		var missile_body: Variant = item.get("body")
		if missile_body != null and is_instance_valid(missile_body):
			(missile_body as StaticBody3D).global_position = flight.position
		var fuse: int = int(item.data.get("fuseTimeMs", -1))
		# SG moves missiles before G_RunThink: a fuse goes off at the frame's position.
		if fuse >= 0 and flight.age_ms >= fuse:
			_explode(item)
			_remove(index)
	var pool_targets: Array[Dictionary] = _pool_targets()
	var draws: Dictionary = {}
	for pool_target: Dictionary in pool_targets:
		draws[str(pool_target.id)] = _effect_random.randi_range(0, 5)
	var pool_events: Array[Dictionary] = pool_state.step_many(elapsed_ms, pool_targets, draws)
	if pool_state.think_ticks > 0:
		_burn_lying_dynamite()
	for event: Dictionary in pool_events:
		if event.kind == "burn":
			var burn_target: Dictionary = _target_by_id(str(event.target_id))
			last_result = _apply_damage(burn_target, float(event.damage), 1e9, 0.0, "fire", str(event.get("owner_id", "")))
			last_result["burn"] = true
			var burned: Node3D = burn_target.get("body")
			if burned != null and is_instance_valid(burned) and view != null:
				view.pool_burned(burned.global_position)
		elif event.kind == "expired":
			if view != null:
				view.pool_expired(int(event.id))
		elif event.kind == "ignited":
			if view != null:
				view.pool_ignited(int(event.id))
	if view != null:
		view.pools_advanced(elapsed_ms)


## G_MissileImpact's knife branch (g_missile.c:780-816); `attempted` is `origin2` (g_missile.c:895).
func _stick_knife(item: Dictionary, normal: Vector3, attempted: Vector3, velocity: Vector3) -> void:
	var flight: RefCounted = item.flight
	item["stuck"] = true
	item["resting"] = true
	item["think_ms"] = 0
	item["fall_gravity"] = float(flight.gravity)
	item["fall_position_gravity"] = float(flight.position_gravity)
	item["support_from"] = flight.position + normal * SURFACE_CLIP_EPSILON
	item["support_to"] = attempted
	# vectoangles gives pitch and yaw only: the flight's spin is not carried over.
	item["angles"] = missile_basis(velocity, 0.0)
	flight.stop()


## G_RunItem and G_KnifeThink (g_items.c:1306-1377, g_missile.c:30-50).
func _advance_knife_item(item: Dictionary, elapsed_ms: int) -> void:
	var flight: RefCounted = item.flight
	if not bool(item.get("resting", true)):
		var attempted: Vector3 = flight.position
		var before: Vector3 = item.get("origin", attempted)
		if before.is_equal_approx(attempted):
			return
		var hit: Dictionary = _ray(before, attempted, actor_collision_mask, _exclusions(item))
		if hit.is_empty():
			item["origin"] = attempted
		else:
			_land_knife_item(item, hit, attempted, elapsed_ms)
		return
	item["think_ms"] = int(item.get("think_ms", 0)) + elapsed_ms
	if int(item.think_ms) < KNIFE_THINK_MS:
		return
	item["think_ms"] = int(item.think_ms) % KNIFE_THINK_MS
	if _knife_supported(item):
		return
	item["resting"] = false
	item["origin"] = flight.position
	flight.velocity = Vector3.ZERO
	flight.gravity = float(item.get("fall_gravity", 0.0))
	flight.position_gravity = float(item.get("fall_position_gravity", -1.0))


## G_BounceItem (g_items.c:1274-1300): a floor stops it one unit clear; a steeper face, one unit out.
func _land_knife_item(item: Dictionary, hit: Dictionary, attempted: Vector3, elapsed_ms: int) -> void:
	var flight: RefCounted = item.flight
	var normal: Vector3 = (hit.normal as Vector3).normalized()
	var reflected: Vector3 = flight.velocity_at_trace_fraction(elapsed_ms, float(hit.fraction)).bounce(normal) * KNIFE_ITEM_BOUNCE
	var position: Vector3 = hit.position
	if normal.y > 0.0 and reflected.y < ITEM_SETTLE_SPEED:
		flight.position = position + Vector3.UP / 32.0
		flight.stop()
		item["resting"] = true
		item["think_ms"] = 0
	else:
		flight.position = position + normal / 32.0
		flight.velocity = reflected
	item["origin"] = flight.position
	item["support_from"] = flight.position + normal * SURFACE_CLIP_EPSILON
	item["support_to"] = attempted


## G_KnifeThink's trace (g_missile.c:36-44); clear means what it stuck into is gone.
func _knife_supported(item: Dictionary) -> bool:
	var from: Vector3 = item.get("support_from", Vector3.ZERO)
	var to: Vector3 = item.get("support_to", from)
	if from.is_equal_approx(to):
		return false
	return not _ray(from, to, actor_collision_mask, _exclusions(item)).is_empty()


## CG_Missile (cg_ents.c:568-591): forward along trDelta (up when none); the GLB's forward is local +X.
static func missile_basis(velocity: Vector3, spin_degrees: float) -> Basis:
	var forward: Vector3 = velocity.normalized() if not velocity.is_zero_approx() else Vector3.UP
	var reference: Vector3 = Vector3.UP if absf(forward.dot(Vector3.UP)) < 0.99 else Vector3.RIGHT
	var side: Vector3 = forward.cross(reference).normalized()
	var up: Vector3 = side.cross(forward).normalized()
	return Basis(forward, up, forward.cross(up)).rotated(forward, deg_to_rad(spin_degrees))


func _ray(from: Vector3, to: Vector3, mask: int, rids: Array[RID]) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(from, to, _missile_mask(mask), _with_world(rids))
	FrameProfiler.count(&"space queries")
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return {}
	var hit_position: Vector3 = hit.position
	var length := from.distance_to(to)
	hit["fraction"] = 0.0 if is_zero_approx(length) else clampf(from.distance_to(hit_position) / length, 0.0, 1.0)
	return hit


## G_RunMissile's box trace (g_missile.c:870-886, cm_trace.c:586-657, 1157); start pose first: `cast_motion` misses touched bodies.
func _box_sweep(from: Vector3, to: Vector3, mask: int, rids: Array[RID]) -> Dictionary:
	var query := PhysicsShapeQueryParameters3D.new()
	var box := BoxShape3D.new()
	box.size = DYNAMITE_BOX_SIZE
	query.shape = box
	query.transform = Transform3D(Basis.IDENTITY, from + DYNAMITE_BOX_CENTER)
	query.margin = 0.0
	query.collision_mask = _missile_mask(mask)
	query.exclude = _with_world(rids)
	var space := get_world_3d().direct_space_state
	FrameProfiler.count(&"space queries")
	var motion: Vector3 = to - from
	if space.intersect_shape(query, 1).is_empty():
		return _cast_box(space, query, from, motion, 0.0)
	box.size = DYNAMITE_BOX_SIZE - Vector3.ONE * (2.0 * SURFACE_CLIP_EPSILON)
	FrameProfiler.count(&"space queries")
	var buried: Array[Dictionary] = space.intersect_shape(query, 1)
	if buried.is_empty():
		return _cast_box(space, query, from, motion, SURFACE_CLIP_EPSILON)
	var inside: Dictionary = buried[0]
	return {"position": from, "normal": Vector3.ZERO, "fraction": 0.0, "start_solid": true,
		"collider": inside.collider, "shape": int(inside.shape), "rid": inside.rid}


## `back_off`: the shrink of a box that started in contact; the hit is pulled back `back_off * |n|_1`.
func _cast_box(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D, from: Vector3, motion: Vector3, back_off: float) -> Dictionary:
	query.motion = motion
	FrameProfiler.count(&"space queries")
	var travel: PackedFloat32Array = space.cast_motion(query)
	if travel.size() < 2 or travel[0] >= 1.0:
		return {}
	var rest: Dictionary = _rest_at(space, query, from + motion * travel[1])
	if rest.is_empty():
		return {}
	var normal: Vector3 = rest.normal
	normal = normal.normalized() if not normal.is_zero_approx() else Vector3.UP
	var fraction: float = travel[0]
	if back_off > 0.0:
		var along: float = absf(motion.dot(normal))
		var reach: float = back_off * (absf(normal.x) + absf(normal.y) + absf(normal.z))
		fraction = maxf(0.0, fraction - reach / along) if along > 1e-6 else 0.0
	return {"position": from + motion * fraction, "normal": normal,
		"collider": instance_from_id(int(rest.collider_id)), "shape": int(rest.shape), "rid": rest.rid, "fraction": fraction}


func _rest_at(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D, origin: Vector3) -> Dictionary:
	query.transform = Transform3D(Basis.IDENTITY, origin + DYNAMITE_BOX_CENTER)
	query.motion = Vector3.ZERO
	var rest: Dictionary = space.get_rest_info(query)
	if rest.is_empty():
		query.margin = REST_MARGIN
		rest = space.get_rest_info(query)
		query.margin = 0.0
	return rest


func _surface_flags(hit: Dictionary) -> int:
	return int(surface_flags_provider.call(hit)) if surface_flags_provider.is_valid() else 0


## G_InstantExplode (g_missile.c:141, from g_combat.c:1296); `splash_radius_units` is legacy.
func explode_at(position: Vector3, actor_id: String, splash_damage: float, splash_radius_units: float) -> void:
	_explode({"flight": {"position": position}, "actor_id": actor_id,
		"data": {"weapon_id": "wp_dynamite", "splashDamage": splash_damage, "splashRadius": splash_radius_units}})


## G_ExplodeMissile (g_missile.c:103-131), then G_RadiusDamage, the thrower included.
func _explode(item: Dictionary) -> void:
	explosion_count += 1
	var origin_source: Vector3 = Radius.snap(SourceSpace.point(item.flight.position))
	var origin: Vector3 = SourceSpace.godot_point(origin_source)
	var damage: float = float(item.data.get("splashDamage", 0))
	var radius_units: float = float(item.data.get("splashRadius", 0))
	var extra := {"splash_radius": radius_units}
	var mark := _mark_surface(origin)
	if not mark.is_empty():
		extra["mark_position"] = mark.position
		extra["mark_normal"] = mark.normal
	_emit_impact("explosion", origin, Vector3.UP, str(item.data.weapon_id), {}, extra, str((item.data as Dictionary).get("missile_id", "")))
	if damage > 0.0:
		var trace := Callable(self, "_solid_clear")
		for victim: Dictionary in _targets():
			var victim_trace := Callable(self, "_solid_clear").bind(victim.get("body"))
			var share: Dictionary = Radius.resolve(origin_source, _victim_absbox(victim), damage, radius_units, victim_trace)
			if share.is_empty():
				continue
			# Knockback away from the snapped origin (g_combat.c:2214).
			last_result = _apply_damage(victim, float(share.damage), 1e9, float(share.distance), "splash", str(item.get("actor_id", "")), "",
				{"blast_origin": origin})
		# After the clients, in `trap_EntitiesInBox` order: clients hold the lowest entity numbers.
		_blast_map_entities(origin_source, damage, radius_units, str(item.data.weapon_id))
		_chain_blast(item, origin_source, damage, radius_units, trace)
		_ignite_pools(origin_source, damage, radius_units, trace)
	last_result["exploded"] = true


## G_RadiusDamage on breakables (g_mover.c:1481-1544) and buttons with a `health` key.
func _blast_map_entities(origin_source: Vector3, damage: float, radius_units: float, weapon_id: String) -> void:
	if not map_entity_targets.is_valid() or not map_entity_damage.is_valid():
		return
	for entity: Dictionary in map_entity_targets.call():
		var id: String = str(entity.get("id", ""))
		if id.is_empty():
			continue
		var share: Dictionary = Radius.resolve(origin_source, entity.get("box", AABB()) as AABB, damage, radius_units,
			Callable(self, "_solid_clear_entity").bind(id))
		if share.is_empty():
			continue
		# G_Damage lifts anything under 1 to 1 (g_combat.c:1756).
		map_entity_damage.call(id, maxf(1.0, float(share.damage)), weapon_id, origin_source)


## G_MissileImpact's G_Damage (g_missile.c:597-641); dynamite never gets here (`ent->s.weapon != WP_DYNAMITE`).
func _damage_map_impact(collider: Variant, amount: float, weapon_id: String, position: Vector3) -> void:
	if not map_entity_damage.is_valid() or amount <= 0.0 or collider == null:
		return
	var id: String = str((collider as Object).get_meta("map_entity_id", ""))
	if id.is_empty():
		return
	map_entity_damage.call(id, amount, weapon_id, SourceSpace.point(position))


## The midpoint line also passes when it stops on the entity itself (g_combat.c:2069-2073).
func _solid_clear_entity(from_source: Vector3, to_source: Vector3, midpoint: bool, entity_id: String) -> bool:
	if not is_inside_tree():
		return true
	var from: Vector3 = SourceSpace.godot_point(from_source)
	var to: Vector3 = SourceSpace.godot_point(to_source)
	if from.is_equal_approx(to):
		return true
	FrameProfiler.count(&"space queries")
	var hit := get_world_3d().direct_space_state.intersect_ray(_solid_ray(from, to))
	if hit.is_empty():
		return true
	if not midpoint:
		return false
	var collider: Object = hit.get("collider")
	return collider != null and str(collider.get_meta("map_entity_id", "")) == entity_id


## G_RadiusDamage (g_combat.c:2175-2220) on the other sticks, lit or lying, as the blast's owner.
func _chain_blast(source: Dictionary, origin_source: Vector3, damage: float, radius_units: float, trace: Callable) -> void:
	for other: Dictionary in active.duplicate():
		if other == source or other.get("body") == null or bool(other.get("dying", false)):
			continue
		var box := Radius.dynamite_absbox(SourceSpace.point((other.flight as RefCounted).position))
		var share: Dictionary = Radius.resolve(origin_source, box, damage, radius_units, trace)
		if share.is_empty():
			continue
		damage_missile(other.body, maxf(1.0, float(share.damage)), str(source.get("actor_id", "")))


## WhiskeyDie lights an unburnt pool (g_missile.c:421-434, 459-461; cg_event.c:1514-1517).
func _ignite_pools(origin_source: Vector3, damage: float, radius_units: float, trace: Callable) -> void:
	for pool: Dictionary in pool_state.pools.duplicate():
		if bool(pool.lit):
			continue
		var centre := SourceSpace.point((pool.position as Vector3) / 32.0)
		if Radius.resolve(origin_source, Radius.pool_absbox(centre), damage, radius_units, trace).is_empty():
			continue
		if pool_state.ignite(int(pool.id)):
			if view != null:
				view.pool_ignited(int(pool.id))
			_emit_impact("whiskey_ignited", (pool.position as Vector3) / 32.0, Vector3.UP, "wp_molotov")


## WhiskeyThink (g_missile.c:398-413): a lying stick is CONTENTS_TRIGGER2; a lit one, CONTENTS_CORPSE.
func _burn_lying_dynamite() -> void:
	for pool: Dictionary in pool_state.burning_pools():
		var centre := SourceSpace.point((pool.position as Vector3) / 32.0)
		var reach := AABB(centre - Vector3.ONE * Radius.POOL_HALF_EXTENT, Vector3.ONE * (2.0 * Radius.POOL_HALF_EXTENT))
		for item: Dictionary in active.duplicate():
			if item.get("body") == null or not _is_item_dynamite(item):
				continue
			var box := Radius.dynamite_absbox(SourceSpace.point((item.flight as RefCounted).position))
			if reach.intersects(box):
				damage_missile(item.body, float(POOL_DYNAMITE_DAMAGE), str(pool.get("owner_id", "")), MEANS_MOLOTOV)


## CanDamage's MASK_SOLID trace, legacy; the midpoint line also passes on `target` itself.
func _solid_clear(from_source: Vector3, to_source: Vector3, midpoint: bool, target: Object = null) -> bool:
	if not is_inside_tree():
		return true
	var from: Vector3 = SourceSpace.godot_point(from_source)
	var to: Vector3 = SourceSpace.godot_point(to_source)
	if from.is_equal_approx(to):
		return true
	FrameProfiler.count(&"space queries")
	var hit := get_world_3d().direct_space_state.intersect_ray(_solid_ray(from, to))
	return hit.is_empty() or (midpoint and target != null and hit.get("collider") == target)


func _victim_absbox(victim: Dictionary) -> AABB:
	var body: Node3D = victim.get("body")
	if body is CharacterBody3D and body.has_method("is_crouched"):
		return Radius.player_absbox(SourceSpace.actor_origin(body.global_position), bool(body.call("is_crouched")))
	var low: Vector3
	var high: Vector3
	if victim.has("bounds_min") and victim.has("bounds_max"):
		low = (victim.bounds_min as Vector3) / 32.0
		high = (victim.bounds_max as Vector3) / 32.0
	else:
		low = body.global_position - PLATE_HALF_SIZE
		high = body.global_position + PLATE_HALF_SIZE
	var a := SourceSpace.point(low)
	var b := SourceSpace.point(high)
	var box := AABB(a.min(b), (a - b).abs())
	return box.grow(Radius.ABSBOX_PAD)


func _mark_surface(origin: Vector3) -> Dictionary:
	if not is_inside_tree():
		return {}
	var below := origin - Vector3.UP * (MARK_PROJECTION_UNITS / 32.0)
	FrameProfiler.count(&"space queries")
	var hit := get_world_3d().direct_space_state.intersect_ray(_solid_ray(origin + Vector3.UP * 0.001, below))
	if hit.is_empty():
		return {}
	return {"position": hit.position, "normal": hit.normal}


func _emit_impact(kind: String, position: Vector3, normal: Vector3, weapon_id: String, hit: Dictionary = {}, extra: Dictionary = {}, id: String = "") -> void:
	var event := {"kind": kind, "position": position, "normal": normal, "weapon_id": weapon_id}
	if hit.has("collider"):
		event["collider"] = hit.collider
		# They decide the observer's mark (cg_weapons.c:3685-3694).
		event["surface_flags"] = _surface_flags(hit)
	if not id.is_empty():
		event["missile_id"] = id
	event.merge(extra)
	impact_event.emit(event)


## `r.currentOrigin` at both ends; a client draws from `to` (cg_ents.c:1208-1209).
func _emit_segment(item: Dictionary, from: Vector3, to: Vector3, step_ms: int) -> void:
	segment_event.emit({"from": from, "to": to, "step_ms": step_ms,
		"weapon_id": str(item.data.weapon_id), "missile_id": str(item.data.get("missile_id", ""))})


## Stuck knives in Godot space, touchable once stuck (g_missile.c:795-799).
func knife_items() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for item: Dictionary in active:
		if str(item.data.get("weapon_id", "")) != "wp_knife" or not bool(item.get("stuck", false)):
			continue
		rows.append({
			"missile_id": str(item.data.get("missile_id", "")),
			"position": (item.flight as RefCounted).position,
		})
	return rows


func remove_missile(id: String) -> bool:
	if id.is_empty():
		return false
	for index: int in range(active.size() - 1, -1, -1):
		if str(active[index].data.get("missile_id", "")) == id:
			_remove(index)
			return true
	return false

func _remove(index: int) -> void:
	if view != null:
		view.missile_gone(active[index])
	_free_body(active[index])
	var gone: String = str(active[index].data.get("missile_id", ""))
	active.remove_at(index)
	if not gone.is_empty():
		missile_removed.emit(gone)

func _free_body(item: Dictionary) -> void:
	var body: Variant = item.get("body")
	if body != null and is_instance_valid(body):
		# Out of every query at once, not at the end of the frame.
		(body as StaticBody3D).collision_layer = 0
		(body as StaticBody3D).queue_free()

func reset_projectiles() -> void:
	if view != null:
		view.world_reset(active)
	for item: Dictionary in active:
		_free_body(item)
	active.clear()
	impact_count = 0
	explosion_count = 0
	last_result.clear()
	pool_state = Pools.new()
	_effect_random.seed = 18581

func _spawn_whiskey(origin: Vector3, normal: Vector3, lit: bool, owner_id: String = "", owner_exclude_rid: RID = RID()) -> void:
	var trajectory_gravity := MovementSettingsLoader.trajectory_gravity()
	for index: int in Whiskey.DROP_COUNT:
		var drop: Dictionary = Whiskey.drop_for_draws(_effect_random.randi_range(0, 9), _effect_random.randi_range(0, 9), _effect_random.randi_range(0, 9))
		var velocity_legacy: Vector3 = drop.velocity
		var flight := Spawn.whiskey_drop_flight(origin, normal, velocity_legacy, trajectory_gravity)
		active.append({"flight": flight, "data": {"weapon_id": "whiskey_drop", "lit": lit, "fuseTimeMs": -1}, "stuck": false, "actor_id": owner_id, "exclude_rid": owner_exclude_rid if owner_exclude_rid.is_valid() else exclude_rid, "origin": flight.position, "base": flight.position})
		if view != null:
			view.drop_spawned(active.back())

func _add_pool(origin: Vector3, lit: bool, owner_id: String = "", normal: Vector3 = Vector3.UP) -> void:
	var id: int = pool_state.add_pool(origin * 32.0, lit, owner_id)
	if view != null:
		view.pool_added(id, origin, lit, normal)


func _targets() -> Array[Dictionary]:
	if target_provider.is_valid():
		var valid: Array[Dictionary] = []
		for candidate: Dictionary in target_provider.call():
			var body: Variant = candidate.get("body")
			if body != null and is_instance_valid(body) and bool(candidate.get("alive", true)):
				valid.append(candidate)
		return valid
	if target_body == null or not is_instance_valid(target_body):
		return []
	return [{"id": "range_target", "body": target_body, "target": target_state}]


func _target_for_collider(collider: Variant) -> Dictionary:
	for candidate: Dictionary in _targets():
		if candidate.get("body") == collider:
			return candidate
	return {}


func _target_by_id(id: String) -> Dictionary:
	for candidate: Dictionary in _targets():
		if str(candidate.get("id", "")) == id:
			return candidate
	return {}


func _pool_targets() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for candidate: Dictionary in _targets():
		var body: Node3D = candidate.get("body")
		if body == null or not is_instance_valid(body):
			continue
		if body is CharacterBody3D and body.has_method("is_crouched"):
			# G_TouchTriggers tests the player's own source box against the pool's +-30.
			var origin := SourceSpace.actor_origin(body.global_position)
			var maxs := Radius.PLAYER_MAXS
			if bool(body.call("is_crouched")):
				maxs.z = Radius.PLAYER_CROUCH_MAXS_Z
			var a := SourceSpace.godot_point(origin + Radius.PLAYER_MINS) * 32.0
			var b := SourceSpace.godot_point(origin + maxs) * 32.0
			result.append({"id": str(candidate.get("id", "")), "bounds_min": a.min(b), "bounds_max": a.max(b)})
			continue
		if candidate.has("bounds_min") and candidate.has("bounds_max"):
			result.append({"id": str(candidate.get("id", "")), "bounds_min": candidate.bounds_min, "bounds_max": candidate.bounds_max})
			continue
		var half_size := PLATE_HALF_SIZE * 32.0
		result.append({"id": str(candidate.get("id", "")), "bounds_min": body.global_position * 32.0 - half_size, "bounds_max": body.global_position * 32.0 + half_size})
	return result


## 7 arguments add `weapon_id` (g_missile.c:1383, 1432); 8 add `impact`, none for a burn (g_missile.c:371).
func _apply_damage(victim: Dictionary, base: float, falloff: float, distance: float, kind: String, shooter_id: String, weapon_id: String = "", impact: Dictionary = {}) -> Dictionary:
	if victim.is_empty():
		return {}
	var victim_id: String = str(victim.get("id", ""))
	if damage_callback.is_valid():
		if not impact.is_empty() and damage_callback.get_argument_count() >= 8:
			return damage_callback.call(victim_id, base, falloff, distance, kind, shooter_id, weapon_id, impact)
		if not weapon_id.is_empty() and damage_callback.get_argument_count() >= 7:
			return damage_callback.call(victim_id, base, falloff, distance, kind, shooter_id, weapon_id)
		return damage_callback.call(victim_id, base, falloff, distance, kind, shooter_id)
	var state: RefCounted = victim.get("target")
	if state == null:
		return {}
	return state.apply_source_chest_hit(base, falloff, distance) if kind == "projectile" else state.apply_raw_damage(int(base))
