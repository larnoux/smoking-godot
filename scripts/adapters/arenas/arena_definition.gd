## A local-match host's arena: respawn safety and a static-world navigation query; the geometry
## stays the host's Node3D. Callers pass navigation only goals they are permitted to know.
## `spawn_aim` keeps the contract's zero facing (maps keep authored facing).
extends "res://scripts/gameplay/contracts/arena.gd"

const GreyboxNavigation = preload("res://scripts/adapters/navigation/greybox_navigation.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")

const OCCUPIED_DISTANCE_SQUARED: float = 4.0
const FLOOR_MASK: int = 1
const CLEARANCE_MASK: int = 7
const DEFAULT_SPAWN_BOUNDS := AABB(Vector3(-13.0, -2.0, -13.0), Vector3(26.0, 4.0, 26.0))

var spawn_points: Array[Vector3] = []
var spawn_bounds: AABB = DEFAULT_SPAWN_BOUNDS
var navigation_build_count: int = 0
var navigation_startup_us: int = 0


## After the geometry is in the world. A host gives this one object to every BotPathFollower.
func configure_western_greybox_navigation(world: World3D) -> void:
	if navigation != null or world == null:
		return
	var started_us := Time.get_ticks_usec()
	var shared_navigation := GreyboxNavigation.new()
	shared_navigation.configure(world)
	navigation = shared_navigation
	navigation_build_count += 1
	navigation_startup_us = Time.get_ticks_usec() - started_us


## "" when usable. Checks the narrow interface only, not map construction or goal authorization.
func validate() -> String:
	if spawn_points.is_empty():
		return "spawn_points_empty"
	for point: Vector3 in spawn_points:
		if not _is_finite_vector(point):
			return "spawn_point_not_finite"
		if not spawn_bounds.has_point(point):
			return "spawn_point_out_of_bounds"
	if navigation == null or not navigation.has_method(&"query"):
		return "navigation_query_missing"
	return ""


## A clear spawn at least two horizontal metres from every living actor, farthest from the
## nearest one, the earliest on a tie; Vector3.INF when none is safe.
func choose_spawn(actor: CharacterBody3D, living_actors: Array[CharacterBody3D]) -> Vector3:
	if not is_instance_valid(actor) or actor.get_world_3d() == null:
		return Vector3.INF
	var best := Vector3.INF
	var best_minimum_distance_squared := -1.0
	for candidate: Vector3 in spawn_points:
		if not _is_finite_vector(candidate) or not _spawn_is_clear(actor, candidate):
			continue
		var minimum_distance_squared := INF
		var occupied := false
		for living_actor: CharacterBody3D in living_actors:
			if not is_instance_valid(living_actor) or living_actor == actor:
				continue
			# Height must not make an occupied footprint look safe (jumping/stacked actors).
			var offset := candidate - living_actor.global_position
			var distance_squared := Vector2(offset.x, offset.z).length_squared()
			if distance_squared < OCCUPIED_DISTANCE_SQUARED:
				occupied = true
				break
			minimum_distance_squared = minf(minimum_distance_squared, distance_squared)
		if occupied:
			continue
		if minimum_distance_squared > best_minimum_distance_squared:
			best = candidate
			best_minimum_distance_squared = minimum_distance_squared
	return best


func _spawn_is_clear(actor: CharacterBody3D, candidate: Vector3) -> bool:
	var profile: RefCounted = MovementSettingsLoader.profile()
	var shape := BoxShape3D.new()
	shape.size = profile.call("standing_box_size")
	var clearance := PhysicsShapeQueryParameters3D.new()
	clearance.shape = shape
	clearance.collision_mask = CLEARANCE_MASK
	clearance.exclude = [actor.get_rid()]
	clearance.transform = Transform3D(Basis.IDENTITY, candidate + Vector3.UP * (shape.size.y * 0.5))
	var space: PhysicsDirectSpaceState3D = actor.get_world_3d().direct_space_state
	if not space.intersect_shape(clearance, 8).is_empty():
		return false
	var floor_ray := PhysicsRayQueryParameters3D.create(candidate + Vector3.UP * 0.2, candidate + Vector3.DOWN * 0.3, FLOOR_MASK, [actor.get_rid()])
	var floor_hit: Dictionary = space.intersect_ray(floor_ray)
	var floor_normal: Vector3 = floor_hit.get("normal", Vector3.ZERO)
	return not floor_hit.is_empty() and floor_normal.y > min_floor_normal_y()


## The body's own walkable-slope limit (`[body] min_walk_normal`), so a spawn floor is one the
## body can stand on. Callers in a loop read it once, outside the loop.
static func min_floor_normal_y() -> float:
	var body: RefCounted = MovementSettingsLoader.shared().get("body")
	return float(body.get("min_walk_normal"))


func _is_finite_vector(value: Vector3) -> bool:
	return is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
