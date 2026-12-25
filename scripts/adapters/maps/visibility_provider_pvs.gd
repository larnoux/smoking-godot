extends "res://scripts/domain/ai/visibility_provider.gd"
## Treat PVS membership as directional (SV_inPVS). Even a shared cluster only gives MAYBE.
## Use CM_PointLeafnum for points on a node plane because the renderer can assign them
## to a different leaf.

const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")
const SOURCE_UNITS_PER_METRE: float = MapLoadProfile.SOURCE_UNITS_PER_METRE

## 0 until a hull with visibility data is configured.
var clusters: int = 0
## `rejections` counts the `NO` answers.
var locates: int = 0
var relations: int = 0
var rejections: int = 0

var _hull: RefCounted = null
var _has_data: bool = false


## `hull` is `arena.world_hull` (a `map_visibility.gd`) or null. Without visibility data
## nothing is hidden.
func configure(hull: RefCounted) -> void:
	_hull = hull
	_has_data = hull != null and bool(hull.call("has_vis"))
	clusters = int(hull.get("cluster_count")) if _has_data else 0


func _init() -> void:
	kind = "map_pvs"


func _is_built() -> bool:
	return _has_data


## `UNKNOWN` outside the world, inside a solid the tree split, or with no data.
func locate(point: Vector3) -> int:
	locates += 1
	if not _has_data:
		return UNKNOWN
	var cluster: int = _hull.collision_cluster_at(SourceAxes.to_source(point, SOURCE_UNITS_PER_METRE))
	return cluster if cluster >= 0 else UNKNOWN


## `NO` only when the first cluster's row has no bit for the second.
func relation(a: int, b: int) -> int:
	relations += 1
	if a < 0 or b < 0 or a == b or not _has_data:
		return MAYBE
	if _hull.is_cluster_visible(a, b):
		return MAYBE
	rejections += 1
	return NO


func stats() -> Dictionary:
	var result: Dictionary = super.stats()
	result["clusters"] = clusters
	result["locates"] = locates
	result["relations"] = relations
	result["rejections"] = rejections
	return result
