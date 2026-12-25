extends RefCounted
## Walk connected links for Evade and Retreat, limiting planar distance and visits to
## one candidate per square. Direct AStar3D reads agree with the public API only while
## point_position and point_connections forward to the same graph.

## Nodes visited at most, whatever the radius asks for.
const DEFAULT_VISIT_CAP: int = 1500
## A point this far above or below the start is another floor, not a place to run to.
const MAX_HEIGHT_M: float = 6.0


## Points within `max_flat_m` and at least `min_flat_m` (flat, metres) of `origin` and
## connected to it, one per `cell_m` square, nearest first in walk order. Empty when there
## is no graph or no start. `place` means `origin` is a map place, not a body: the start
## is then `nearest_place_point` when the navigation has it.
static func around(navigation: Object, origin: Vector3, min_flat_m: float, max_flat_m: float, cell_m: float = 2.0, visit_cap: int = DEFAULT_VISIT_CAP, place: bool = false) -> Array[Vector3]:
	var result: Array[Vector3] = []
	if navigation == null:
		return result
	var public: bool = navigation.has_method("point_connections") and navigation.has_method("point_position") and navigation.has_method("nearest_route_point")
	var astar: AStar3D = null
	var graph: Variant = navigation.get("_graph")
	if graph is AStar3D and (graph as AStar3D).get_point_count() > 0:
		astar = graph as AStar3D
	var start: int = -1
	if public:
		var lookup: String = "nearest_place_point" if place and navigation.has_method("nearest_place_point") else "nearest_route_point"
		start = int(navigation.call(lookup, origin))
	elif astar != null:
		start = astar.get_closest_point(origin)
	if start < 0:
		return result
	if astar != null:
		return _walk_graph(astar, start, origin, min_flat_m, max_flat_m, cell_m, visit_cap)
	return _walk_public(navigation, start, origin, min_flat_m, max_flat_m, cell_m, visit_cap)


## `around` from a start the caller chose, so `origin` need not be on the graph: for a
## target inside a wall, the band round it reachable from a nearby graph point.
static func around_from(navigation: Object, start: int, origin: Vector3, min_flat_m: float, max_flat_m: float, cell_m: float = 2.0, visit_cap: int = DEFAULT_VISIT_CAP) -> Array[Vector3]:
	var result: Array[Vector3] = []
	if navigation == null or start < 0:
		return result
	var graph: Variant = navigation.get("_graph")
	if graph is AStar3D and (graph as AStar3D).get_point_count() > 0:
		if not (graph as AStar3D).has_point(start):
			return result
		return _walk_graph(graph as AStar3D, start, origin, min_flat_m, max_flat_m, cell_m, visit_cap)
	if navigation.has_method("point_connections") and navigation.has_method("point_position"):
		return _walk_public(navigation, start, origin, min_flat_m, max_flat_m, cell_m, visit_cap)
	return result


## `seen` is a byte per point id, sized from the point count and grown when a link names
## an id past it (the greybox removes points it could not join).
static func _walk_graph(astar: AStar3D, start: int, origin: Vector3, min_flat_m: float, max_flat_m: float, cell_m: float, visit_cap: int) -> Array[Vector3]:
	var result: Array[Vector3] = []
	var seen := PackedByteArray()
	seen.resize(astar.get_point_count())
	seen.fill(0)
	var capacity: int = seen.size()
	if start >= capacity:
		seen = _grown(seen, start)
		capacity = seen.size()
	seen[start] = 1
	var seen_count: int = 1
	var taken: Dictionary = {}
	var queue: Array[int] = [start]
	var head: int = 0
	var cell: float = maxf(0.1, cell_m)
	var link_reads: int = 0
	while head < queue.size() and seen_count <= visit_cap:
		var id: int = queue[head]
		head += 1
		var position: Vector3 = astar.get_point_position(id)
		var flat: float = Vector2(position.x - origin.x, position.z - origin.z).length()
		if flat >= min_flat_m and flat <= max_flat_m and absf(position.y - origin.y) <= MAX_HEIGHT_M:
			var key := Vector2i(floori(position.x / cell), floori(position.z / cell))
			if not taken.has(key):
				taken[key] = true
				result.append(position)
		if flat > max_flat_m:
			continue
		var links: PackedInt64Array = astar.get_point_connections(id)
		link_reads += links.size()
		for link: int in links:
			if link >= capacity:
				seen = _grown(seen, link)
				capacity = seen.size()
			if seen[link] != 0:
				continue
			seen[link] = 1
			seen_count += 1
			queue.append(link)
	_count(head, seen_count, link_reads, result.size())
	return result


static func _walk_public(navigation: Object, start: int, origin: Vector3, min_flat_m: float, max_flat_m: float, cell_m: float, visit_cap: int) -> Array[Vector3]:
	var result: Array[Vector3] = []
	var seen: Dictionary = {start: true}
	var taken: Dictionary = {}
	var queue: Array[int] = [start]
	var head: int = 0
	var cell: float = maxf(0.1, cell_m)
	var link_reads: int = 0
	while head < queue.size() and seen.size() <= visit_cap:
		var id: int = queue[head]
		head += 1
		var position: Vector3 = navigation.call("point_position", id) as Vector3
		var flat: float = Vector2(position.x - origin.x, position.z - origin.z).length()
		if flat >= min_flat_m and flat <= max_flat_m and absf(position.y - origin.y) <= MAX_HEIGHT_M:
			var key := Vector2i(floori(position.x / cell), floori(position.z / cell))
			if not taken.has(key):
				taken[key] = true
				result.append(position)
		if flat > max_flat_m:
			continue
		var links: PackedInt64Array = navigation.call("point_connections", id) as PackedInt64Array
		link_reads += links.size()
		for link: int in links:
			if seen.has(link):
				continue
			seen[link] = true
			queue.append(link)
	_count(head, seen.size(), link_reads, result.size())
	return result


## At least doubles, so many ids past the count grow it a few times, not once a link.
static func _grown(seen: PackedByteArray, id: int) -> PackedByteArray:
	var tail := PackedByteArray()
	tail.resize(maxi(id + 1, seen.size() * 2) - seen.size())
	tail.fill(0)
	seen.append_array(tail)
	return seen


static func _count(walked: int, seen: int, link_reads: int, kept: int) -> void:
	FrameProfiler.count(&"nearby nodes walked", walked)
	FrameProfiler.count(&"nearby nodes seen", seen)
	FrameProfiler.count(&"nearby links read", link_reads)
	FrameProfiler.count(&"nearby points kept", kept)
