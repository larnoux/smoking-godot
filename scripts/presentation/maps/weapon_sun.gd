extends RefCounted
## One lazy, map-local visibility query shared by all live weapon views.
## Player collision includes invisible sky boundaries. Use the shadow baker's
## two-sided render occluders instead, without gathering or baking lightmaps.

const Builder = preload("res://scripts/adapters/maps/sun_split_builder.gd")
const Table = preload("res://scripts/domain/maps/sun_edge_table.gd")
const TableFile = preload("res://scripts/adapters/maps/sun_edge_table_file.gd")

var direction: Vector3
var _geometry: Node3D
var _hash: String
var _bounds: AABB
var _attempted := false
var _trace: VisibilityTrace


## Keep this one-ray consumer separate from the versioned lightmap bake.
class VisibilityTrace extends Builder:
	func visible_at(point: Vector3) -> bool:
		var query := _new_query()
		query.from = point
		query.to = point + _sun * reach
		return _direct.intersect_ray(query).is_empty()


func _init(geometry: Node3D, bsp_hash: String, bounds: AABB) -> void:
	_geometry = geometry
	_hash = bsp_hash.to_lower()
	_bounds = bounds


func available() -> bool:
	if _attempted:
		return _trace != null
	if not is_instance_valid(_geometry) or not _geometry.is_inside_tree():
		return false
	_attempted = true
	var sun := Table.lookup(TableFile.load_table(Table.PATH), _hash)
	if sun.is_empty():
		return false
	var gathered := {"pages": [], "stats": {"faces_us": 0, "surface_arrays_us": 0, "total_us": 0}}
	Builder.add_faces(_geometry, gathered)
	_trace = VisibilityTrace.new()
	_trace.configure(gathered, sun, Builder.reach_for(_bounds))
	var error := _trace.prepare()
	if not error.is_empty():
		_release()
		return false
	direction = Builder.sun_vector(sun.degrees, sun.elevation)
	_geometry.tree_exiting.connect(_release, CONNECT_ONE_SHOT)
	return true


func visible_at(point: Vector3) -> bool:
	return _trace != null and _trace.visible_at(point)


func _release() -> void:
	if _trace != null:
		_trace.release()
		_trace = null
