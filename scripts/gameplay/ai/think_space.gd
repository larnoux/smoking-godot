extends RefCounted
## Routes bot queries to the live or mirrored space and substitutes for test_move on workers.
## Use preload to avoid shadowing same-named constants across the project.

const EyePivot = preload("res://scripts/adapters/aim/eye_pivot.gd")
const ShotQuery = preload("res://scripts/adapters/aim/actor_shot_query.gd")
const Navigation = preload("res://scripts/adapters/navigation/greybox_navigation.gd")
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")
const WorldShapes = preload("res://scripts/adapters/weapons/missile_world_shapes.gd")

## A worker may not fetch one (physics_server_3d_wrap_mt.h:122). One static for the process: a
## routed site on the main thread asks it too, unless `worker_only`.
static var state: PhysicsDirectSpaceState3D = null:
	set(value):
		state = value
		_engage()
## Live RID -> mirror RID: a live RID excludes nothing in the mirror.
static var rid_map: Dictionary = {}
## On: `travel` and `blocked` use a `cast_motion` stand-in, which is not `test_move`: no recovery,
## and blind to a contact at zero gap.
static var stand_in: bool = false
## Plain Dictionary: never count during a worker batch, two threads would write it.
static var asks: Dictionary = {}
static var counting: bool = false:
	set(value):
		counting = value
		_engage()
## On: `state`, `rid_map` and `stand_in` apply to non-main threads only. Set and cleared on the
## main thread, outside the batch.
static var worker_only: bool = false
## `{"source": the mirror's world body}`, or empty when the mirror holds no copy of the bullets'
## world. Read by `shot_ray`; applies wherever `state` does.
static var shot_world: Dictionary = {}


static func of(node: Node3D, site: StringName = &"") -> PhysicsDirectSpaceState3D:
	if counting:
		_count(site)
	if state != null and _handed_here():
		return state
	return node.get_world_3d().direct_space_state


static func of_world(world: World3D, site: StringName = &"") -> PhysicsDirectSpaceState3D:
	if counting:
		_count(site)
	if state != null and _handed_here():
		return state
	return world.direct_space_state


## The Callable is not called while `state` is set: on a worker it would fetch a state the
## wrapper refuses.
static func of_source(source: Callable, site: StringName = &"") -> PhysicsDirectSpaceState3D:
	if counting:
		_count(site)
	if state != null and _handed_here():
		return state
	return source.call() as PhysicsDirectSpaceState3D


static func _handed_here() -> bool:
	return not worker_only or OS.get_thread_caller_id() != OS.get_main_thread_id()


## With the map empty (or not handed here) it is `rids` itself, not a copy, so it allocates nothing.
static func excluded(rids: Array[RID]) -> Array[RID]:
	if rid_map.is_empty() or not _handed_here():
		return rids
	var out: Array[RID] = []
	for rid: RID in rids:
		out.append(rid_map.get(rid, rid) as RID)
	return out


## Clip, botclip and ladder brushes are no wall to MASK_SHOT (bg_public.h:1346). Ask it of the
## space `of` answers for the same call. `world_of` is called only when live, never on a worker.
static func shot_ray(world_of: Callable, from: Vector3, to: Vector3, collision_mask: int, rids: Array[RID]) -> PhysicsRayQueryParameters3D:
	if state != null and _handed_here():
		var mapped: Array[RID] = excluded(rids)
		# The world body is never dropped from a space that does not hold the copy.
		if shot_world.is_empty():
			return PhysicsRayQueryParameters3D.create(from, to, collision_mask, mapped)
		var out: Array[RID] = mapped.duplicate()
		out.append(shot_world.source as RID)
		var with_copy: int = collision_mask | WorldShapes.LAYER if (collision_mask & ShotWorld.WORLD_LAYER) != 0 else collision_mask
		return PhysicsRayQueryParameters3D.create(from, to, with_copy, out)
	var world: World3D = world_of.call() as World3D if world_of.is_valid() else null
	return ShotWorld.ray(world, from, to, collision_mask, excluded(rids))


## `ActorShotQuery.corrected_origin` against `of(actor)`. `_eye_of` is called, not copied: the
## sight ray and the bullet must leave from one point.
static func eye_origin(actor: CharacterBody3D, aim: Vector2, site: StringName = &"driver/eye") -> Vector3:
	var exclude: Array[RID] = [actor.get_rid()]
	return EyePivot.pivoted(of(actor, site), ShotQuery._eye_of(actor), aim, excluded(exclude))


## -1.0 when it meets nothing, so the caller keeps its own full length bit-identical. The
## stand-in leaves `collision` unfilled: a script cannot fill one.
static func travel(actor: CharacterBody3D, motion: Vector3, collision: KinematicCollision3D, site: StringName = &"") -> float:
	if counting:
		_count(site)
	if not stand_in or not _handed_here():
		if actor.test_move(actor.global_transform, motion, collision):
			return collision.get_travel().length()
		return -1.0
	var fraction: float = _safe_fraction(actor, motion)
	return motion.length() * fraction if fraction < 1.0 else -1.0


static func blocked(actor: CharacterBody3D, motion: Vector3, site: StringName = &"") -> bool:
	if counting:
		_count(site)
	if not stand_in or not _handed_here():
		return actor.test_move(actor.global_transform, motion)
	return _safe_fraction(actor, motion) < 1.0


## Over the actor's enabled shapes, with the body's own mask and margin; 1.0 when nothing is met.
static func _safe_fraction(actor: CharacterBody3D, motion: Vector3) -> float:
	var space: PhysicsDirectSpaceState3D = of(actor)
	var exclude: Array[RID] = [actor.get_rid()]
	var lowest: float = 1.0
	for child: Node in actor.get_children():
		var shape_node: CollisionShape3D = child as CollisionShape3D
		if shape_node == null or shape_node.shape == null or shape_node.disabled:
			continue
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = shape_node.shape
		query.transform = shape_node.global_transform
		query.motion = motion
		query.collision_mask = actor.collision_mask
		query.exclude = excluded(exclude)
		query.margin = actor.safe_margin
		var fractions: PackedFloat32Array = space.cast_motion(query)
		if fractions.size() == 2:
			lowest = minf(lowest, fractions[0])
	return lowest


static func _count(site: StringName) -> void:
	asks[site] = int(asks.get(site, 0)) + 1


## The navigation adapters cannot preload this file (they are in the map bake's closure), so they
## carry two hooks of their own, set only while engaged.
static func _engage() -> void:
	if state != null or counting:
		Navigation.think_space_of = of_world
		Navigation.think_excluded = excluded
	else:
		Navigation.think_space_of = Callable()
		Navigation.think_excluded = Callable()
