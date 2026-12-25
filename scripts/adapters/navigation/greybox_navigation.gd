## Bounded static-geometry navigation for the local Western greybox. It queries collision
## layer 1 only, never Nodes or actors; callers give an already-permitted goal.
extends RefCounted

const GRID_STEP: float = 0.65
const MIN_XZ: float = -13.0
const MAX_XZ: float = 13.0
const GROUND_Y: float = 0.05
const HEIGHT_TOLERANCE: float = 0.12
# The controller's 0.875 m box reaches ~1.237 m across when yawed 45 degrees.
const BODY_WIDTH: float = 1.30
const BODY_HEIGHT: float = 1.65
const STATIC_COLLISION_MASK: int = 1
const MAX_ENDPOINT_DISTANCE: float = GRID_STEP * 1.3
const SNAP_STEP: float = GRID_STEP / 8.0
## -4 and +4 are the boundaries a cell shares with its neighbours; keeping both keeps the
## snapped lattice mirror-symmetric.
const SNAP_OFFSETS: Array[int] = [-4, -3, -2, -1, 1, 2, 3, 4]
## Narrower than the 0.875 m body, so a bot flat against a wall does not read that wall as an
## obstacle, while a 0.35 m baffle still is one.
const WALK_CLEARANCE_WIDTH: float = 0.75
## Measured: a bot in a missed lane can have 28 nearer points, all across a baffle.
const FALLBACK_CANDIDATES: int = 64

## Lets a cell whose centre does not fit snap within its own cell, so a corridor narrower than
## 1.95 m that falls between lattice lines still gets points. Read by `configure`.
var snap_missed_corridors: bool = true

var _world: World3D
var _graph := AStar3D.new()
var _points: Dictionary = {}
var _configured := false
var _roam_ids := PackedInt64Array()
var _components: Dictionary = {}
## Built once: `_fits` runs tens of thousands of times in `configure`. Named apart from the
## subclasses' own `_floor_query` / `_body_query`.
var _fits_floor_query: PhysicsRayQueryParameters3D = _make_fits_floor_query()
var _fits_body_query: PhysicsShapeQueryParameters3D = _make_fits_body_query()
## Made on the main thread at build: a `shape_create` on a think worker races the main thread's
## physics-server calls.
var _fits_shapes: Dictionary = _make_fits_shapes()
## Set by the think seam (think_space.gd) while engaged.
static var think_space_of: Callable = Callable()
static var think_excluded: Callable = Callable()


## Build after the host has registered static colliders on a physics tick.
func configure(world: World3D) -> void:
	_world = world
	_graph = AStar3D.new()
	_points.clear()
	_configured = _world != null
	if not _configured:
		return
	var next_id := 0
	var cells := int(round((MAX_XZ - MIN_XZ) / GRID_STEP))
	# Kept apart from `_points`, so snapped points are never taken for a walkable neighbour.
	var nominal := PackedByteArray()
	nominal.resize((cells + 1) * (cells + 1))
	for x_index: int in range(cells + 1):
		for z_index: int in range(cells + 1):
			var point := _cell_centre(x_index, z_index)
			if _is_walkable(point):
				_graph.add_point(next_id, point)
				_points[_cell_key(x_index, z_index)] = next_id
				nominal[x_index * (cells + 1) + z_index] = 1
				next_id += 1
	var nominal_count: int = next_id
	if snap_missed_corridors:
		for x_index: int in range(cells + 1):
			for z_index: int in range(cells + 1):
				if nominal[x_index * (cells + 1) + z_index] == 1:
					continue
				var moved: Vector3 = _snapped_position(x_index, z_index, nominal, cells + 1)
				if moved.is_finite():
					_graph.add_point(next_id, moved)
					_points[_cell_key(x_index, z_index)] = next_id
					next_id += 1
	for x_index: int in range(cells + 1):
		for z_index: int in range(cells + 1):
			var from_id: Variant = _points.get(_cell_key(x_index, z_index))
			if from_id == null:
				continue
			for offset: Vector2i in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, -1)]:
				var neighbor_x := x_index + offset.x
				var neighbor_z := z_index + offset.y
				var to_id: Variant = _points.get(_cell_key(neighbor_x, neighbor_z))
				if to_id == null:
					continue
				# Do not allow a diagonal to cut between two blocked orthogonal cells.
				if offset.x != 0 and offset.y != 0 and (_points.get(_cell_key(x_index + offset.x, z_index)) == null or _points.get(_cell_key(x_index, z_index + offset.y)) == null):
					continue
				var from_point := _graph.get_point_position(int(from_id))
				var to_point := _graph.get_point_position(int(to_id))
				if _edge_clear(from_point, to_point):
					_graph.connect_points(int(from_id), int(to_id), true)
	if next_id > nominal_count:
		_drop_orphan_snapped_points(nominal_count)


## A snapped pocket joined to no first-pass point would be taken as a bot's start and reach
## nowhere. Ids above the first-pass range may have gaps afterwards.
func _drop_orphan_snapped_points(first_snapped_id: int) -> void:
	var reached: Dictionary = {}
	var frontier: Array[int] = []
	for point_id: int in range(first_snapped_id):
		reached[point_id] = true
		frontier.append(point_id)
	while not frontier.is_empty():
		var current: int = frontier.pop_back()
		for neighbour: int in _graph.get_point_connections(current):
			if not reached.has(neighbour):
				reached[neighbour] = true
				frontier.append(neighbour)
	var orphans: Array[int] = []
	for point_id: int in _graph.get_point_ids():
		if not reached.has(point_id):
			orphans.append(point_id)
	for point_id: int in orphans:
		_graph.remove_point(point_id)
	if orphans.is_empty():
		return
	var stale_keys: Array = []
	for key: Variant in _points:
		if not _graph.has_point(int(_points[key])):
			stale_keys.append(key)
	for key: Variant in stale_keys:
		_points.erase(key)


## Return a safe, ground-plane route. Unsupported heights fail closed.
func query(start: Vector3, goal: Vector3) -> Dictionary:
	if not _configured:
		return _result(false, PackedVector3Array(), &"not_configured")
	if not _is_supported_endpoint(start):
		return _result(false, PackedVector3Array(), &"unsupported_start")
	if not _is_supported_endpoint(goal):
		return _result(false, PackedVector3Array(), &"unsupported_goal")
	var start_id := _nearest_connectable_point(start)
	var goal_id := _nearest_connectable_point(goal)
	if start_id < 0:
		return _result(false, PackedVector3Array(), &"blocked_start")
	if goal_id < 0:
		return _result(false, PackedVector3Array(), &"blocked_goal")
	var ids := _graph.get_id_path(start_id, goal_id)
	if ids.is_empty():
		return _result(false, PackedVector3Array(), &"unreachable")
	if _start_is_past_first_point(start, ids):
		ids.remove_at(0)
	var path := PackedVector3Array([start])
	for point_id: int in ids:
		var waypoint := _graph.get_point_position(point_id)
		if waypoint.distance_to(path[-1]) > 0.01:
			path.append(waypoint)
	if goal.distance_to(path[-1]) > 0.01:
		path.append(goal)
	return _result(true, path, &"ok")


## A bot re-planning mid-edge is nearest the point behind it; with no `segment_clear` here the
## follower would walk back to it first.
func _start_is_past_first_point(start: Vector3, ids: PackedInt64Array) -> bool:
	if ids.size() < 2:
		return false
	var first: Vector3 = _graph.get_point_position(ids[0])
	var onward: Vector3 = _graph.get_point_position(ids[1])
	var offset := Vector2(start.x - first.x, start.z - first.z)
	var edge := Vector2(onward.x - first.x, onward.z - first.z)
	return offset.dot(edge) > 0.0 and _edge_clear(start, onward)


## A point at least `min_distance` away in the bot's own island; where no route starts, a point
## it can walk straight to (`_reachable_point_near`). Map knowledge only. INF on an empty graph.
func roam_point(from: Vector3, random: RandomNumberGenerator, min_distance: float = 12.0) -> Vector3:
	var count: int = _graph.get_point_count()
	if not _configured or count == 0:
		return Vector3.INF
	if _roam_ids.size() != count:
		_roam_ids = _graph.get_point_ids()
		_components.clear()
	var start_id: int = _graph.get_closest_point(from)
	if not _routable_from(from):
		return _reachable_point_near(from, start_id)
	var component: int = _component_of(start_id)
	var best := Vector3.INF
	var best_distance: float = -1.0
	for _attempt: int in 12:
		var candidate: int = _roam_ids[random.randi_range(0, count - 1)]
		if _component_of(candidate) != component:
			continue
		var point: Vector3 = _graph.get_point_position(candidate)
		var distance: float = Vector2(point.x - from.x, point.z - from.z).length()
		if distance >= min_distance:
			return point
		if distance > best_distance:
			best = point
			best_distance = distance
	return best if best.is_finite() else _graph.get_point_position(start_id)


## A point across a wall is no use: the bot would press against it forever.
func _reachable_point_near(from: Vector3, closest_id: int) -> Vector3:
	var closest: Vector3 = _graph.get_point_position(closest_id)
	if not _is_finite_vector(from):
		return closest
	# Sorted by (flat distance, id).
	var near_distance: Array[float] = []
	var near_ids: Array[int] = []
	for point_id: int in _roam_ids:
		var point: Vector3 = _graph.get_point_position(point_id)
		var distance: float = Vector2(point.x - from.x, point.z - from.z).length_squared()
		var slot: int = near_ids.size()
		while slot > 0 and (near_distance[slot - 1] > distance or (near_distance[slot - 1] == distance and near_ids[slot - 1] > point_id)):
			slot -= 1
		if slot >= FALLBACK_CANDIDATES:
			continue
		near_distance.insert(slot, distance)
		near_ids.insert(slot, point_id)
		if near_ids.size() > FALLBACK_CANDIDATES:
			near_distance.pop_back()
			near_ids.pop_back()
	for candidate: int in near_ids:
		var target: Vector3 = _graph.get_point_position(candidate)
		if _straight_walk_clear(from, target):
			return target
	return closest


## Samples skip both ends: `from` is where the bot stands and `to` is a graph point.
func _straight_walk_clear(from: Vector3, to: Vector3) -> bool:
	var start := Vector3(from.x, GROUND_Y, from.z)
	var end := Vector3(to.x, GROUND_Y, to.z)
	var samples: int = maxi(1, ceili(start.distance_to(end) / (GRID_STEP * 0.45)))
	for index: int in range(1, samples):
		if not _fits(start.lerp(end, float(index) / float(samples)), WALK_CLEARANCE_WIDTH):
			return false
	return true


func _component_of(point_id: int) -> int:
	if _components.is_empty():
		var next_component: int = 0
		for seed_id: int in _roam_ids:
			if _components.has(seed_id):
				continue
			var frontier: Array[int] = [seed_id]
			_components[seed_id] = next_component
			while not frontier.is_empty():
				var current: int = frontier.pop_back()
				for neighbour: int in _graph.get_point_connections(current):
					if not _components.has(neighbour):
						_components[neighbour] = next_component
						frontier.append(neighbour)
			next_component += 1
	return int(_components.get(point_id, -1))


func _routable_from(point: Vector3) -> bool:
	return _is_supported_endpoint(point) and _nearest_connectable_point(point) >= 0


func _nearest_connectable_point(endpoint: Vector3) -> int:
	var nearest_id := -1
	var nearest_distance := INF
	for point_id: int in _graph.get_point_ids():
		var candidate := _graph.get_point_position(point_id)
		var distance := candidate.distance_to(endpoint)
		if distance <= MAX_ENDPOINT_DISTANCE and distance < nearest_distance and _edge_clear(endpoint, candidate):
			nearest_id = point_id
			nearest_distance = distance
	return nearest_id


func _is_supported_endpoint(point: Vector3) -> bool:
	return _is_finite_vector(point) and point.x >= MIN_XZ and point.x <= MAX_XZ and point.z >= MIN_XZ and point.z <= MAX_XZ and absf(point.y - GROUND_Y) <= HEIGHT_TOLERANCE and _is_walkable(point)


func _is_walkable(point: Vector3) -> bool:
	return _fits(point, BODY_WIDTH)


func _make_fits_floor_query() -> PhysicsRayQueryParameters3D:
	var query := PhysicsRayQueryParameters3D.new()
	query.collision_mask = STATIC_COLLISION_MASK
	return query


func _make_fits_body_query() -> PhysicsShapeQueryParameters3D:
	var query := PhysicsShapeQueryParameters3D.new()
	query.collision_mask = STATIC_COLLISION_MASK
	return query


func _make_fits_shapes() -> Dictionary:
	var shapes: Dictionary = {}
	for width: float in [WALK_CLEARANCE_WIDTH, BODY_WIDTH]:
		var body_shape := BoxShape3D.new()
		body_shape.size = Vector3(width, BODY_HEIGHT, width)
		shapes[width] = body_shape
	return shapes


## `site` names the query for the seam's count.
func _think_space(site: StringName) -> PhysicsDirectSpaceState3D:
	if think_space_of.is_valid():
		return think_space_of.call(_world, site) as PhysicsDirectSpaceState3D
	return _world.direct_space_state


func _think_exclude(rids: Array[RID]) -> Array[RID]:
	if think_excluded.is_valid():
		return think_excluded.call(rids) as Array[RID]
	return rids


func _fits(point: Vector3, width: float) -> bool:
	if _world == null or point.x < MIN_XZ or point.x > MAX_XZ or point.z < MIN_XZ or point.z > MAX_XZ:
		return false
	var space := _think_space(&"nav/fits")
	_fits_floor_query.from = point + Vector3.UP * 1.0
	_fits_floor_query.to = point - Vector3.UP * 0.35
	var floor_hit := space.intersect_ray(_fits_floor_query)
	if floor_hit.is_empty() or absf((floor_hit.position as Vector3).y) > HEIGHT_TOLERANCE:
		return false
	var body_shape: BoxShape3D = _fits_shapes.get(width) as BoxShape3D
	# Only a width `_make_fits_shapes` does not know gets here; none of this file's calls passes one.
	if body_shape == null:
		body_shape = BoxShape3D.new()
		body_shape.size = Vector3(width, BODY_HEIGHT, width)
		_fits_shapes[width] = body_shape
	_fits_body_query.shape = body_shape
	_fits_body_query.transform = Transform3D(Basis.IDENTITY, point + Vector3.UP * (BODY_HEIGHT * 0.5 + 0.01))
	return space.intersect_shape(_fits_body_query, 1).is_empty()


func _edge_clear(from: Vector3, to: Vector3) -> bool:
	var distance := from.distance_to(to)
	var samples := maxi(1, ceili(distance / (GRID_STEP * 0.45)))
	for index: int in range(1, samples):
		if not _is_walkable(from.lerp(to, float(index) / float(samples))):
			return false
	return true


func _cell_centre(x_index: int, z_index: int) -> Vector3:
	return Vector3(MIN_XZ + float(x_index) * GRID_STEP, GROUND_Y, MIN_XZ + float(z_index) * GRID_STEP)


## Only along an axis whose two neighbours are not walkable either, so a cell beside open floor
## never grows a point. The middle of the fitting run nearest the centre; INF if none.
func _snapped_position(x_index: int, z_index: int, nominal: PackedByteArray, side: int) -> Vector3:
	var centre: Vector3 = _cell_centre(x_index, z_index)
	for axis: Vector2i in [Vector2i(1, 0), Vector2i(0, 1)]:
		if _nominal_at(nominal, side, x_index - axis.x, z_index - axis.y) or _nominal_at(nominal, side, x_index + axis.x, z_index + axis.y):
			continue
		var direction := Vector3(float(axis.x), 0.0, float(axis.y))
		var fits: Dictionary = {}
		var nearest: int = 0
		for offset: int in SNAP_OFFSETS:
			if _is_walkable(centre + direction * (float(offset) * SNAP_STEP)):
				fits[offset] = true
				if nearest == 0 or absi(offset) < absi(nearest):
					nearest = offset
		if nearest == 0:
			continue
		var low: int = nearest
		var high: int = nearest
		while fits.has(low - 1):
			low -= 1
		while fits.has(high + 1):
			high += 1
		var half: float = float(low + high) * 0.5
		var below: int = floori(half)
		var above: int = ceili(half)
		var middle: int = below if absi(below) <= absi(above) else above
		return centre + direction * (float(middle) * SNAP_STEP)
	return Vector3.INF


func _nominal_at(nominal: PackedByteArray, side: int, x_index: int, z_index: int) -> bool:
	if x_index < 0 or z_index < 0 or x_index >= side or z_index >= side:
		return false
	return nominal[x_index * side + z_index] == 1


func _cell_key(x_index: int, z_index: int) -> String:
	return "%d:%d" % [x_index, z_index]


func _result(reachable: bool, path: PackedVector3Array, reason: StringName) -> Dictionary:
	return {"reachable": reachable, "path": path, "reason": String(reason)}


func _is_finite_vector(value: Vector3) -> bool:
	return is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
