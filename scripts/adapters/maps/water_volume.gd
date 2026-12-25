## One liquid volume the movement seam can sample, in place of the original's point
## contents query: the port has no content-carrying brush world, so each liquid brush is
## a non-solid Area3D on its own layer and `WaterQuery` samples the areas a point is in.
extends Area3D

const WaterMovementRules = preload("res://scripts/domain/movement/water_movement_rules.gd")

## Layer 1 is the static world and layer 2 the actors; liquids stay out of both.
const LIQUID_LAYER: int = 4
const GROUP := &"liquid_volume"

## The content bits as the BSP texture lump stores them, set by whichever of the
## reader's three liquid scenes built the volume.
@export_flags("Lava:8", "Slime:16", "Water:32") var contents: int = WaterMovementRules.CONTENTS_WATER

## While zero the movement seam skips its three point queries per actor per step.
static var live_count: int = 0

## Broad phase: one box test rejects the actors nowhere near any water.
static var _merged_bounds: AABB = AABB()
static var _merged_valid: bool = false
## Cleared by any shape this cannot bound, which turns the broad phase off rather
## than letting it answer "dry" for water it failed to measure.
static var _broad_phase_usable: bool = true

var bounds: AABB = AABB()


func _ready() -> void:
	collision_layer = LIQUID_LAYER
	# Nothing is looked for by the volume itself; the player samples points.
	collision_mask = 0
	monitoring = false
	monitorable = true
	add_to_group(GROUP)
	# The BSP reader parents the volume first and adds its brush shapes straight
	# afterwards, so the bounds can only be measured once this frame settles.
	call_deferred("refresh_bounds")


func _enter_tree() -> void:
	live_count += 1
	_merged_valid = false


func _exit_tree() -> void:
	live_count = maxi(0, live_count - 1)
	_merged_valid = false


## Call after adding a shape.
func refresh_bounds() -> void:
	bounds = AABB()
	var first := true
	for child: Node in get_children():
		if not (child is CollisionShape3D):
			continue
		var shape: Shape3D = (child as CollisionShape3D).shape
		if shape == null:
			continue
		var local: Variant = _shape_bounds(shape)
		if local == null:
			_broad_phase_usable = false
			_merged_valid = false
			return
		var world := (child as Node3D).global_transform * (local as AABB)
		bounds = world if first else bounds.merge(world)
		first = false
	_merged_valid = false


## True only when the point is certainly outside every liquid volume.
static func rejects(point: Vector3) -> bool:
	if not _merged_valid:
		_rebuild_merged_bounds()
	if not _broad_phase_usable or _merged_bounds.size == Vector3.ZERO:
		return false
	return not _merged_bounds.has_point(point)


static func _rebuild_merged_bounds() -> void:
	_merged_bounds = AABB()
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		# Called before the tree exists; leave the cache invalid and let the
		# caller fall back to its own query.
		return
	var first := true
	for volume: Node in tree.get_nodes_in_group(GROUP):
		var box: AABB = volume.get("bounds")
		if box.size == Vector3.ZERO:
			continue
		_merged_bounds = box if first else _merged_bounds.merge(box)
		first = false
	_merged_valid = true


## Null for a shape this cannot measure.
static func _shape_bounds(shape: Shape3D) -> Variant:
	if shape is BoxShape3D:
		var size: Vector3 = (shape as BoxShape3D).size
		return AABB(-size * 0.5, size)
	if shape is SphereShape3D:
		var radius: float = (shape as SphereShape3D).radius
		return AABB(Vector3.ONE * -radius, Vector3.ONE * radius * 2.0)
	if shape is ConvexPolygonShape3D:
		return _points_bounds((shape as ConvexPolygonShape3D).points)
	if shape is ConcavePolygonShape3D:
		return _points_bounds((shape as ConcavePolygonShape3D).get_faces())
	return null


static func _points_bounds(points: PackedVector3Array) -> Variant:
	if points.is_empty():
		return null
	var box := AABB(points[0], Vector3.ZERO)
	for point: Vector3 in points:
		box = box.expand(point)
	return box


## For an authored arena with no scene to load.
static func box(size: Vector3, position: Vector3, liquid_contents: int = WaterMovementRules.CONTENTS_WATER) -> Area3D:
	var volume: Area3D = preload("res://scripts/adapters/maps/water_volume.gd").new()
	volume.contents = liquid_contents
	var shape := CollisionShape3D.new()
	var box_shape := BoxShape3D.new()
	box_shape.size = size
	shape.shape = box_shape
	volume.add_child(shape)
	volume.position = position
	return volume
