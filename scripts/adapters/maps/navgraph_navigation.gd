## Navigation over a multi-level graph built off-line from the map's own brushes. A missing
## graph file is a named failure, never a fallback to rasterising.
extends "res://scripts/adapters/navigation/greybox_navigation.gd"

const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const TaggedFile = preload("res://scripts/adapters/files/tagged_file.gd")

## "SGNV", little-endian; the section magics below are "SGNC", "SGND" and "SGNL".
const MAGIC: int = 0x564E4753
const SCHEMA_VERSION: int = 1
const _HEADER_REFUSALS := {
	TaggedFile.REFUSED_TAG: "navgraph_not_a_graph",
	TaggedFile.REFUSED_VERSION: "navgraph_schema_unsupported",
}
const CONDITIONAL_MAGIC: int = 0x434E4753
const CONDITIONAL_VERSION: int = 1
const DOOR_SWING_MAGIC: int = 0x444E4753
const DOOR_SWING_VERSION: int = 1
const LADDER_MAGIC: int = 0x4C4E4753
const LADDER_VERSION: int = 1
## 1 stays while lane copies hold version-1 files. Bump both sides when a field's meaning changes.
const SUPPORTED_BUILDER_VERSIONS: Array[int] = [1, 2]
const CURRENT_BUILDER_VERSION: int = 2
const CACHE_DIRECTORY := "res://assets/_restricted_derivatives/map_navigation"

const TRAVEL_WALK: int = 0
const TRAVEL_WALK_OFF_LEDGE: int = 1
## The builder's `TRAVEL["ladder"]`. It never appears in the edge block; the `SGNL` section implies it.
const TRAVEL_LADDER: int = 4
## Everything else is one-way: a ledge a bot walks off must not become a wall it walks up.
const TRAVEL_BIDIRECTIONAL: int = 0x100

## A bigger graph must not move the radius or the scan-order tie-break.
const ENDPOINT_RADIUS: float = 2.25
const ENDPOINT_HEIGHT: float = 1.0
## `roam_point`'s reach from a start no route leaves: about 1.5 and 2.3 times the worst spawn.
const REACHABLE_RADIUS: float = 8.0
const REACHABLE_CANDIDATES: int = 32
const EDGE_SAMPLE_DISTANCE: float = 0.35
## `PENETRATION_TOLERANCE`: the builder traces exact brushes, the world a rendered mesh a hair off.
const PROBE_SHRINK: float = 0.03
## A route may start from a body pressed into a face; the full probes are always tried first.
const PRESSED_START: bool = true
## Per side, beyond PROBE_SHRINK: the deepest press plus Jolt's `penetration_slop`, rounded up.
const PRESSED_START_TOLERANCE: float = 0.06
## Thin, because a body-tall box overlaps a low ceiling at its start pose and Jolt then reports no motion.
const FLOOR_PROBE_HEIGHT: float = 0.1
## Below this rise a walk link is level and gets no floor probe: it has no riser.
const LEVEL_LINK_EPSILON: float = 0.03

## A follower replans about every two metres; `result.complete` means none of this moved.
const LIVE_CHECK_DISTANCE: float = 16.0

const LADDER_LINKS: bool = true
const LADDER_TARGET_TOLERANCE: float = 0.05
## `_query` drops a waypoint within 5 cm of the body, so the route can read [body, target].
const LADDER_SOURCE_FLAT: float = 0.75
const LADDER_SOURCE_HEIGHT: float = 0.75
## Beyond the record's two ends in height.
const LADDER_NEAR_FLAT: float = 1.0
const LADDER_NEAR_HEIGHT: float = 0.5


var map_id: String = ""
var waypoint_count: int = 0
var edge_count: int = 0
var spacing: float = 1.0
var header: Dictionary = {}
var load_error: String = ""
var pressed_start: bool = PRESSED_START
## May be set before a graph is loaded; `load_graph` applies it and does not change it.
var ladder_links: bool = LADDER_LINKS:
	set(value):
		if value == ladder_links:
			return
		ladder_links = value
		_apply_conditional()

var _grid_origin := Vector2.ZERO
## (column, row) -> PackedInt32Array of every waypoint id in that column, all levels.
var _columns: Dictionary = {}
var _dynamic_exclude: Array[RID] = []
var _no_exclude: Array[RID] = []
var _body_query := PhysicsShapeQueryParameters3D.new()
var _cast_query := PhysicsShapeQueryParameters3D.new()
var _pressed_body_query := PhysicsShapeQueryParameters3D.new()
var _pressed_cast_query := PhysicsShapeQueryParameters3D.new()
## Metres, read once; `load_graph` refuses a graph built with a different step.
var max_step_y: float = MovementSettingsLoader.profile().step_height
var _body_size := Vector3.ONE
var _probe_size := Vector3.ONE
## The builder's undirected union-find, used because the base's directed flood fill denies a one-way reverse.
var _island := PackedInt32Array()

## The `SGNC` entities, parallel arrays: world id, classname, bounds in Godot units, broken (0/1).
var _entity_ids := PackedStringArray()
var _entity_classnames := PackedStringArray()
var _entity_bounds: Array[AABB] = []
var _entity_broken := PackedByteArray()
var _entity_index: Dictionary = {}
var _condition_entities: Array[PackedInt32Array] = []
var _condition_met := PackedByteArray()
## waypoint id -> the condition its links wait on.
var _conditional_points: Dictionary = {}
var _link_source := PackedInt32Array()
var _link_target := PackedInt32Array()
var _link_bidirectional := PackedByteArray()
var _link_condition := PackedInt32Array()
## Edge key (source << 32 | target), directed so a one-way record spares the permanent reverse.
var _live_edges: Dictionary = {}
## Record edges the permanent blocks already connected. These are never switched off.
var _permanent_edges: Dictionary = {}
var _enabled_link_count: int = 0
## island id -> the lowest island it joins through an enabled link. An island not keyed is its own root.
var _island_root: Dictionary = {}
## Polled, because `reset` and `round_reset` change `broken` without an event this could hear.
var _bound_entities := PackedInt32Array()
var _bound_states: Array = []

## `SGND`: the directed link, the door (index into `_door_ids`), the swing it blocks (-1, +1, 0 any).
var _door_ids := PackedStringArray()
var _swing_source := PackedInt32Array()
var _swing_target := PackedInt32Array()
var _swing_door := PackedInt32Array()
var _swing_value := PackedInt32Array()
## 0 while closed, unbound or unknown, else `2 + swing`; only a change touches the graph.
var _door_code := PackedInt32Array()
var _swing_off_edges: Dictionary = {}
var _bound_doors := PackedInt32Array()
var _bound_door_states: Array = []

## `SGNL`: the directed link, face index, column, flat (x, z) into the face, exit feet height.
var _ladder_source := PackedInt32Array()
var _ladder_target := PackedInt32Array()
var _ladder_face := PackedInt32Array()
var _ladder_column := PackedVector2Array()
var _ladder_into := PackedVector2Array()
var _ladder_exit_y := PackedFloat32Array()
## The target waypoint's column key -> PackedInt32Array of the records ending there.
var _ladder_by_target: Dictionary = {}


func load_graph(path: String, world: World3D) -> String:
	_configured = false
	load_error = ""
	_graph = AStar3D.new()
	_points.clear()
	_columns.clear()
	_components.clear()
	_roam_ids = PackedInt64Array()
	_clear_conditional()
	waypoint_count = 0
	edge_count = 0
	_world = world
	if world == null:
		return _fail("navgraph_world_missing")
	if not FileAccess.file_exists(path):
		return _fail("navgraph_missing_%s" % path.get_file())
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _fail("navgraph_unreadable_%s" % path.get_file())
	var refused := TaggedFile.refusal(file, MAGIC, SCHEMA_VERSION, _HEADER_REFUSALS, 0)
	if not refused.is_empty():
		return _fail(refused)
	var header_length := file.get_32()
	var parsed: Variant = JSON.parse_string(file.get_buffer(header_length).get_string_from_utf8())
	if not parsed is Dictionary:
		return _fail("navgraph_header_invalid")
	header = parsed as Dictionary
	if int(header.get("builder_version", -1)) not in SUPPORTED_BUILDER_VERSIONS:
		return _fail("navgraph_builder_version_unsupported")
	var movement_error := _check_movement(header.get("movement", {}))
	if not movement_error.is_empty():
		return _fail(movement_error)
	map_id = str(header.get("map_id", ""))
	spacing = float(header.get("spacing", 1.0))
	if spacing <= 0.0:
		return _fail("navgraph_spacing_invalid")
	var origin: Array = header.get("grid_origin_godot", [0.0, 0.0])
	_grid_origin = Vector2(float(origin[0]), float(origin[1])) if origin.size() == 2 else Vector2.ZERO

	var count := file.get_32()
	var positions := file.get_buffer(count * 12).to_float32_array()
	var attributes := file.get_buffer(count * 16).to_int32_array()
	if positions.size() != count * 3 or attributes.size() != count * 4:
		return _fail("navgraph_waypoints_truncated")
	var links := file.get_32()
	var edges := file.get_buffer(links * 12).to_int32_array()
	# Read only to catch truncation; routes use AStar3D's own Euclidean cost.
	var costs := file.get_buffer(links * 4).to_float32_array()
	if edges.size() != links * 3 or costs.size() != links:
		file.close()
		return _fail("navgraph_links_truncated")
	# Applied only after the permanent links are connected below.
	var section_error := _read_trailing_sections(file, count)
	file.close()
	if not section_error.is_empty():
		_clear_conditional()
		return _fail(section_error)

	_island.resize(count)
	# The point id is the file index, so the endpoint tie-break on file order is on the id.
	if count > 0:
		_graph.reserve_space(count)
	for index: int in count:
		_graph.add_point(index, Vector3(positions[index * 3], positions[index * 3 + 1], positions[index * 3 + 2]))
		_island[index] = attributes[index * 4 + 3]
		var key := _column_key(positions[index * 3], positions[index * 3 + 2])
		if _columns.has(key):
			var column: PackedInt32Array = _columns[key]
			column.append(index)
			_columns[key] = column
		else:
			_columns[key] = PackedInt32Array([index])
	for index: int in links:
		var source := edges[index * 3]
		var target := edges[index * 3 + 1]
		if source < 0 or source >= count or target < 0 or target >= count:
			return _fail("navgraph_link_out_of_range")
		_graph.connect_points(source, target, (edges[index * 3 + 2] & TRAVEL_BIDIRECTIONAL) != 0)
	waypoint_count = count
	edge_count = links
	_finish_conditional()
	var profile := MovementSettingsLoader.profile()
	_body_size = Vector3(profile.body_width, profile.standing_height, profile.body_width)
	_probe_size = _body_size - Vector3.ONE * (PROBE_SHRINK * 2.0)
	_make_probe_shapes()
	_configured = count > 0
	if not _configured:
		return _fail("navgraph_empty")
	_label_components()
	# After the labels, which are over the permanent links only.
	if ladder_links:
		_apply_conditional()
	return ""


static func cache_path(for_map: String) -> String:
	return "%s/%s.navgraph" % [CACHE_DIRECTORY, for_map]


## Read-only views exposing nothing about actors, so a bot-facing adapter may publish them.
func point_ids() -> PackedInt64Array:
	return _graph.get_point_ids()


func builder_version() -> int:
	return int(header.get("builder_version", 0))


func point_position(point_id: int) -> Vector3:
	return _graph.get_point_position(point_id)


## For the offline engine check only. Links, islands and records stay; the column grid follows.
func move_point(point_id: int, feet: Vector3) -> void:
	if not _graph.has_point(point_id):
		return
	var before: Vector3 = _graph.get_point_position(point_id)
	_graph.set_point_position(point_id, feet)
	var old_key := _column_key(before.x, before.z)
	var new_key := _column_key(feet.x, feet.z)
	if old_key == new_key:
		return
	if _columns.has(old_key):
		var column: PackedInt32Array = _columns[old_key]
		var at: int = column.find(point_id)
		if at >= 0:
			column.remove_at(at)
		if column.is_empty():
			_columns.erase(old_key)
		else:
			_columns[old_key] = column
	var target: PackedInt32Array = _columns.get(new_key, PackedInt32Array())
	target.append(point_id)
	_columns[new_key] = target
	_index_ladders()


## Outgoing links only: a one-way drop is not in its destination's list.
func point_connections(point_id: int) -> PackedInt64Array:
	return _graph.get_point_connections(point_id)


func body_clear(feet: Vector3) -> bool:
	return _world != null and _body_clear(feet, false)


func floor_under(feet: Vector3) -> float:
	return _floor_under(feet, false) if _world != null else INF


## A body's own position, so a pressed start is allowed; a map place uses `nearest_place_point`.
func nearest_route_point(position: Vector3) -> int:
	return _nearest_route_point(position, false, true)


## Always the full probes, as a query's goal side, so a place read reachable is one a route ends at.
func nearest_place_point(position: Vector3) -> int:
	return _nearest_route_point(position, false, false)


func set_dynamic_obstacles(nodes: Array[Node3D]) -> void:
	_dynamic_exclude.clear()
	for node: Node3D in nodes:
		_collect_collision_rids(node)


func query(start: Vector3, goal: Vector3) -> Dictionary:
	sync_conditional()
	return _query(start, goal, false)


func query_static(start: Vector3, goal: Vector3) -> Dictionary:
	sync_conditional()
	return _query(start, goal, true)


## Strongly connected components over the permanent links; component c is `_label_order[_label_start[c]:_label_start[c + 1]]`.
var _label_of := PackedInt32Array()
var _label_order := PackedInt32Array()
var _label_start := PackedInt32Array()
var _label_links: Array[PackedInt32Array] = []
var _label_live: Array[PackedInt32Array] = []
var _label_signature: int = 0
var _label_reach: Dictionary = {}


## A waypoint a directed route from `from` reaches, at least `min_distance` away if twelve draws find one.
func roam_point(from: Vector3, random: RandomNumberGenerator, min_distance: float = 12.0) -> Vector3:
	sync_conditional()
	if not _configured or _label_of.is_empty():
		return Vector3.INF
	var start_id: int = _nearest_route_point(from, false, true) if _is_finite_vector(from) else -1
	if start_id < 0:
		if _is_finite_vector(from) and _nearest_route_point(from, true, true) >= 0:
			return from
		var reachable: int = _reachable_waypoint_near(from) if _is_finite_vector(from) else -1
		return _graph.get_point_position(reachable if reachable >= 0 else _graph.get_closest_point(from))
	_label_refresh()
	var reach: Array = _label_reach_of(_label_of[start_id])
	var components: PackedInt32Array = reach[0]
	var cumulative: PackedInt32Array = reach[1]
	var total: int = cumulative[cumulative.size() - 1]
	var best_id: int = start_id
	var best_distance: float = -1.0
	for _attempt: int in 12:
		var drawn: int = random.randi_range(0, total - 1)
		var slot: int = cumulative.bsearch(drawn, false)
		var component: int = components[slot]
		var candidate: int = _label_order[_label_start[component] + drawn - (cumulative[slot - 1] if slot > 0 else 0)]
		var point: Vector3 = _graph.get_point_position(candidate)
		var distance: float = Vector2(point.x - from.x, point.z - from.z).length()
		if distance >= min_distance:
			return point
		if distance > best_distance:
			best_id = candidate
			best_distance = distance
	return _graph.get_point_position(best_id)


## Iterative Tarjan; the pops come out grouped by component.
func _label_components() -> void:
	var count: int = _graph.get_point_count()
	var index := PackedInt32Array()
	index.resize(count)
	index.fill(-1)
	var low := PackedInt32Array()
	low.resize(count)
	var component := PackedInt32Array()
	component.resize(count)
	component.fill(-1)
	var stack := PackedInt32Array()
	var order := PackedInt32Array()
	var starts := PackedInt32Array()
	var frame_node := PackedInt32Array()
	var frame_edges: Array[PackedInt64Array] = []
	var frame_position := PackedInt32Array()
	var leaving := PackedInt32Array()
	var counter: int = 0
	var closed: int = 0
	for root_id: int in count:
		if index[root_id] != -1:
			continue
		index[root_id] = counter
		low[root_id] = counter
		counter += 1
		stack.append(root_id)
		frame_node.append(root_id)
		frame_edges.append(_graph.get_point_connections(root_id))
		frame_position.append(0)
		while not frame_node.is_empty():
			var top: int = frame_node.size() - 1
			var node: int = frame_node[top]
			var edges: PackedInt64Array = frame_edges[top]
			var position: int = frame_position[top]
			var edges_here: int = edges.size()
			var low_node: int = low[node]
			var descended: bool = false
			while position < edges_here:
				var next: int = edges[position]
				position += 1
				if index[next] == -1:
					low[node] = low_node
					frame_position[top] = position
					index[next] = counter
					low[next] = counter
					counter += 1
					stack.append(next)
					frame_node.append(next)
					frame_edges.append(_graph.get_point_connections(next))
					frame_position.append(0)
					descended = true
					break
				if component[next] != -1:
					leaving.append(node)
					leaving.append(next)
				elif index[next] < low_node:
					low_node = index[next]
			if descended:
				continue
			low[node] = low_node
			var closes: bool = low_node == index[node]
			if closes:
				starts.append(order.size())
				var member: int = -1
				while member != node:
					member = stack[stack.size() - 1]
					stack.resize(stack.size() - 1)
					component[member] = closed
					order.append(member)
				closed += 1
			frame_node.resize(top)
			frame_edges.resize(top)
			frame_position.resize(top)
			if top > 0:
				var parent: int = frame_node[top - 1]
				if closes:
					leaving.append(parent)
					leaving.append(node)
				elif low_node < low[parent]:
					low[parent] = low_node
	starts.append(order.size())
	var links: Array[PackedInt32Array] = []
	links.resize(closed)
	for slot: int in closed:
		links[slot] = PackedInt32Array()
	var seen: Dictionary = {}
	for pair: int in range(0, leaving.size(), 2):
		var source: int = component[leaving[pair]]
		var target: int = component[leaving[pair + 1]]
		var key: int = source * closed + target
		if not seen.has(key):
			seen[key] = true
			var row: PackedInt32Array = links[source]
			row.append(target)
			links[source] = row
	_label_of = component
	_label_order = order
	_label_start = starts
	_label_links = links
	_label_live = links
	_label_signature = _live_edges.hash()
	_label_reach.clear()


func _label_refresh() -> void:
	var signature: int = _live_edges.hash()
	if signature == _label_signature:
		return
	_label_signature = signature
	_label_reach.clear()
	_label_live = _label_links.duplicate()
	for key: int in _live_edges:
		var source: int = _label_of[key >> 32]
		var target: int = _label_of[key & 0xFFFFFFFF]
		if source != target:
			var row: PackedInt32Array = _label_live[source].duplicate()
			row.append(target)
			_label_live[source] = row


func _label_reach_of(component: int) -> Array:
	var cached: Variant = _label_reach.get(component)
	if cached != null:
		return cached as Array
	var seen := PackedByteArray()
	seen.resize(_label_links.size())
	seen[component] = 1
	var frontier := PackedInt32Array([component])
	var head: int = 0
	while head < frontier.size():
		for next: int in _label_live[frontier[head]]:
			if seen[next] == 0:
				seen[next] = 1
				frontier.append(next)
		head += 1
	var cumulative := PackedInt32Array()
	var total: int = 0
	for member: int in frontier:
		total += _label_start[member + 1] - _label_start[member]
		cumulative.append(total)
	var reach: Array = [frontier, cumulative]
	_label_reach[component] = reach
	return reach


## Recomputed rather than stored. The builder classed a drop exactly when the target is more than a step below.
func travel_between(from_point: Vector3, to_point: Vector3) -> int:
	if absf(to_point.y - from_point.y) > max_step_y and _ladder_record(from_point, to_point) >= 0:
		return TRAVEL_LADDER
	return TRAVEL_WALK_OFF_LEDGE if _drops(from_point, to_point) else TRAVEL_WALK


func _drops(from_point: Vector3, to_point: Vector3) -> bool:
	return to_point.y < from_point.y - max_step_y


func _query(start: Vector3, goal: Vector3, ignore_dynamic: bool) -> Dictionary:
	if not _configured:
		return _result(false, PackedVector3Array(), &"not_configured")
	if not _is_finite_vector(start):
		return _result(false, PackedVector3Array(), &"unsupported_start")
	if not _is_finite_vector(goal):
		return _result(false, PackedVector3Array(), &"unsupported_goal")
	FrameProfiler.begin(&"nav/endpoints")
	# The start is the caller's own body and may be pressed into a face (`pressed_start`); the goal never is.
	var start_id := _nearest_route_point(start, ignore_dynamic, true)
	var goal_id := _nearest_route_point(goal, ignore_dynamic)
	FrameProfiler.end(&"nav/endpoints")
	if start_id < 0:
		return _result(false, PackedVector3Array(), &"blocked_start")
	if goal_id < 0:
		return _result(false, PackedVector3Array(), &"blocked_goal")
	# Compare roots rather than file ids, because an enabled conditional link joins two islands.
	if _root_of(_island[start_id]) != _root_of(_island[goal_id]):
		return _result(false, PackedVector3Array(), &"unreachable")
	var ids := _graph.get_id_path(start_id, goal_id)
	if ids.is_empty():
		return _result(false, PackedVector3Array(), &"unreachable")
	var path := PackedVector3Array([start])
	for point_id: int in ids:
		var waypoint := _graph.get_point_position(point_id)
		if waypoint.distance_to(path[-1]) > 0.05:
			path.append(waypoint)
	if goal.distance_to(path[-1]) > 0.05:
		path.append(goal)
	if ignore_dynamic:
		return _result(true, path, &"ok")
	FrameProfiler.begin(&"nav/path_check")
	var checked: float = 0.0
	for index: int in range(path.size() - 1):
		if checked > LIVE_CHECK_DISTANCE:
			break
		checked += Vector2(path[index].x - path[index + 1].x, path[index].z - path[index + 1].z).length()
		# The builder never saw the two ends; an interior link was proved off-line.
		var interior := index > 0 and index + 2 < path.size()
		if _link_clear(path[index], path[index + 1], false) if interior else _segment_clear(path[index], path[index + 1], false, index == 0):
			continue
		FrameProfiler.end(&"nav/path_check")
		if index > 0:
			var approach := PackedVector3Array()
			for prefix_index: int in range(index + 1):
				approach.append(path[prefix_index])
			return {"reachable": true, "complete": false, "path": approach, "reason": "approach_dynamic_obstacle", "blocked_next": path[index + 1]}
		# When only a door blocks it, answer an approach: the host opens a door only for "approach_dynamic_obstacle".
		if _segment_clear(path[0], path[1], true, true):
			return {"reachable": true, "complete": false, "path": PackedVector3Array([path[0]]), "reason": "approach_dynamic_obstacle", "blocked_next": path[1]}
		return _result(false, PackedVector3Array(), &"dynamic_blocked")
	FrameProfiler.end(&"nav/path_check")
	var result := _result(true, path, &"ok")
	result["complete"] = true
	return result


## Discloses no actor or hidden target. Full probes, because the offline engine check walks links through it.
func segment_clear(start: Vector3, next_waypoint: Vector3) -> bool:
	return _segment_clear(start, next_waypoint, false)


func segment_clear_from_body(position: Vector3, next_waypoint: Vector3) -> bool:
	return _segment_clear(position, next_waypoint, false, true)


## Full probes first, so what they accept is unchanged; then the narrowed ones for a body start.
func _segment_clear(start: Vector3, next_waypoint: Vector3, ignore_dynamic: bool, body_start: bool = false) -> bool:
	if _segment_clear_with(start, next_waypoint, ignore_dynamic, false):
		return true
	return body_start and pressed_start and _segment_clear_with(start, next_waypoint, ignore_dynamic, true)


func _segment_clear_with(start: Vector3, next_waypoint: Vector3, ignore_dynamic: bool, pressed: bool) -> bool:
	var record: int = _ladder_record(start, next_waypoint)
	if record >= 0:
		return _ladder_clear(record, ignore_dynamic)
	return _walk_clear_with(start, next_waypoint, ignore_dynamic, pressed)


## Ignores ladders, because a body or a goal joins the graph on foot and the endpoint searches ask this.
func _walk_clear_with(start: Vector3, next_waypoint: Vector3, ignore_dynamic: bool, pressed: bool) -> bool:
	if _world == null or not _is_finite_vector(start) or not _is_finite_vector(next_waypoint):
		return false
	if _drops(start, next_waypoint):
		return _walk_link_clear(start, next_waypoint, ignore_dynamic, pressed)
	var distance := Vector2(start.x, start.z).distance_to(Vector2(next_waypoint.x, next_waypoint.z))
	var samples := maxi(1, ceili(distance / EDGE_SAMPLE_DISTANCE))
	var floor_y: float = NAN
	for index: int in range(samples + 1):
		floor_y = _walk_sample_floor(start.lerp(next_waypoint, float(index) / float(samples)), floor_y, ignore_dynamic, pressed and index == 0)
		if is_inf(floor_y):
			return false
	return true


## Stands each sample on the floor found there, since the mover rides the highest floor under its
## footprint; the lerped height refuses nearly every step link. `previous_floor` is NAN at first.
func _walk_sample_floor(point: Vector3, previous_floor: float, ignore_dynamic: bool, pressed: bool = false) -> float:
	var floor_y := _floor_drop(_pressed_cast_query, point, ignore_dynamic) if pressed else _floor_under(point, ignore_dynamic)
	if not is_finite(floor_y) or absf(floor_y - point.y) > max_step_y:
		return INF
	if is_finite(previous_floor) and floor_y - previous_floor > max_step_y:
		return INF
	var feet := Vector3(point.x, floor_y, point.z)
	if not (_body_fits(_pressed_body_query, feet, ignore_dynamic) if pressed else _body_clear(feet, ignore_dynamic)):
		return INF
	return floor_y


## A drop is checked at the source's height and again where it lands: its middle has no floor.
func _link_clear(start: Vector3, next_waypoint: Vector3, ignore_dynamic: bool, pressed: bool = false) -> bool:
	var record: int = _ladder_record(start, next_waypoint)
	if record >= 0:
		return _ladder_clear(record, ignore_dynamic)
	return _walk_link_clear(start, next_waypoint, ignore_dynamic, pressed)


func _walk_link_clear(start: Vector3, next_waypoint: Vector3, ignore_dynamic: bool, pressed: bool) -> bool:
	var dropping := _drops(start, next_waypoint)
	var over := Vector3(next_waypoint.x, start.y, next_waypoint.z) if dropping else next_waypoint
	var distance := Vector2(start.x, start.z).distance_to(Vector2(next_waypoint.x, next_waypoint.z))
	var samples := maxi(1, ceili(distance / maxf(0.1, _body_size.x)))
	var stepped := not dropping and absf(next_waypoint.y - start.y) >= LEVEL_LINK_EPSILON
	var floor_y: float = NAN
	for index: int in range(samples + 1):
		var point := start.lerp(over, float(index) / float(samples))
		var first_pressed: bool = pressed and index == 0
		if stepped:
			floor_y = _walk_sample_floor(point, floor_y, ignore_dynamic, first_pressed)
			if is_inf(floor_y):
				return false
		elif not (_body_fits(_pressed_body_query, point, ignore_dynamic) if first_pressed else _body_clear(point, ignore_dynamic)):
			return false
	return not dropping or _body_clear(next_waypoint, ignore_dynamic)


func _routable_from(point: Vector3) -> bool:
	return _is_finite_vector(point) and _nearest_route_point(point) >= 0


## Undirected, so it says nothing about a route; `roam_point` uses the directed components.
func _component_of(point_id: int) -> int:
	return _root_of(_island[point_id]) if point_id >= 0 and point_id < _island.size() else -1


func _root_of(island: int) -> int:
	return island if _island_root.is_empty() else int(_island_root.get(island, island))


## Ties go to the lower id. With `body_start`, the narrowed probes run only after every candidate
## fails the full ones: a nearer pressed candidate may lie across a drop.
func _nearest_route_point(endpoint: Vector3, ignore_dynamic: bool = false, body_start: bool = false) -> int:
	var candidates: Array[Vector3] = [] # (horizontal, file order, id)
	var column: int = roundi((endpoint.x - _grid_origin.x) / spacing)
	var row: int = roundi((endpoint.z - _grid_origin.y) / spacing)
	var reach: int = ceili(ENDPOINT_RADIUS / spacing) + 1
	var flat := Vector2(endpoint.x, endpoint.z)
	var nearest: float = INF
	for ring: int in range(reach + 1):
		for x_index: int in range(column - ring, column + ring + 1):
			for z_index: int in range(row - ring, row + ring + 1):
				if ring > 0 and absi(x_index - column) != ring and absi(z_index - row) != ring:
					continue
				var ids: Variant = _columns.get(_cell_index(x_index, z_index))
				if ids == null:
					continue
				for point_id: int in ids as PackedInt32Array:
					var point := _graph.get_point_position(point_id)
					var horizontal := Vector2(point.x, point.z).distance_to(flat)
					if horizontal > ENDPOINT_RADIUS or absf(point.y - endpoint.y) > ENDPOINT_HEIGHT:
						continue
					nearest = minf(nearest, horizontal)
					candidates.append(Vector3(horizontal, float(point_id), float(point_id)))
		# Every waypoint sits at its column's centre, so an unread one is at least this far.
		if nearest <= float(ring) * spacing:
			break
	candidates.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.x < b.x or (a.x == b.x and a.y < b.y))
	for attempt: int in (2 if body_start and pressed_start else 1):
		for candidate: Vector3 in candidates:
			if _walk_clear_with(endpoint, _graph.get_point_position(int(candidate.z)), ignore_dynamic, attempt == 1):
				return int(candidate.z)
	return -1


## Counts only waypoints a straight walk reaches, or a bot walks at an unclimbable ledge's nearest waypoint for ever.
func _reachable_waypoint_near(from: Vector3) -> int:
	var column: int = roundi((from.x - _grid_origin.x) / spacing)
	var row: int = roundi((from.z - _grid_origin.y) / spacing)
	var reach: int = ceili(REACHABLE_RADIUS / spacing) + 1
	var flat := Vector2(from.x, from.z)
	var limit: float = REACHABLE_RADIUS * REACHABLE_RADIUS
	var keys := PackedFloat64Array()
	for x_index: int in range(column - reach, column + reach + 1):
		for z_index: int in range(row - reach, row + reach + 1):
			var ids: Variant = _columns.get(_cell_index(x_index, z_index))
			if ids == null:
				continue
			for point_id: int in ids as PackedInt32Array:
				var point := _graph.get_point_position(point_id)
				var squared: float = flat.distance_squared_to(Vector2(point.x, point.z))
				if squared <= limit and point.y - from.y <= ENDPOINT_HEIGHT:
					keys.append(roundf(squared * 10000.0) * 2097152.0 + float(point_id))
	keys.sort()
	for attempt: int in (2 if pressed_start else 1):
		for slot: int in mini(keys.size(), REACHABLE_CANDIDATES):
			var candidate: int = int(keys[slot]) & 0x1FFFFF
			if _walk_clear_with(from, _graph.get_point_position(candidate), false, attempt == 1):
				return candidate
	return -1


## Drops a box, as the builder does, because a ray misreads a stair nosing. INF past a step.
func _floor_under(point: Vector3, ignore_dynamic: bool) -> float:
	return _floor_drop(_cast_query, point, ignore_dynamic)


func _floor_drop(query: PhysicsShapeQueryParameters3D, point: Vector3, ignore_dynamic: bool) -> float:
	query.collision_mask = STATIC_COLLISION_MASK
	query.exclude = _think_exclude(_dynamic_exclude) if ignore_dynamic else _no_exclude
	# Its underside starts PROBE_SHRINK above a step over `point`.
	var reach := max_step_y + PROBE_SHRINK
	query.transform = Transform3D(Basis.IDENTITY, point + Vector3.UP * (reach + FLOOR_PROBE_HEIGHT * 0.5))
	query.motion = Vector3.DOWN * (reach * 2.0)
	var result: PackedFloat32Array = _think_space(&"nav/floor").cast_motion(query)
	if result.size() < 2 or result[0] >= 1.0:
		return INF
	return point.y + reach - result[0] * reach * 2.0


func _body_clear(feet: Vector3, ignore_dynamic: bool) -> bool:
	return _body_fits(_body_query, feet, ignore_dynamic)


func _body_fits(query: PhysicsShapeQueryParameters3D, feet: Vector3, ignore_dynamic: bool) -> bool:
	query.collision_mask = STATIC_COLLISION_MASK
	query.exclude = _think_exclude(_dynamic_exclude) if ignore_dynamic else _no_exclude
	query.transform = Transform3D(Basis.IDENTITY, feet + Vector3.UP * (_body_size.y * 0.5))
	return _think_space(&"nav/body").intersect_shape(query, 1).is_empty()


## On the main thread, never on first use: a shape a think worker creates races the main
## thread's physics-server calls and has crashed the process.
func _make_probe_shapes() -> void:
	var cast_shape := BoxShape3D.new()
	cast_shape.size = Vector3(_probe_size.x, FLOOR_PROBE_HEIGHT, _probe_size.z)
	_cast_query.shape = cast_shape
	var body_shape := BoxShape3D.new()
	# Not the base's wider yawed diagonal, which refuses doorways the builder proved passable.
	body_shape.size = _probe_size
	_body_query.shape = body_shape
	var narrow := Vector3(PRESSED_START_TOLERANCE * 2.0, 0.0, PRESSED_START_TOLERANCE * 2.0)
	var pressed_cast_shape := BoxShape3D.new()
	pressed_cast_shape.size = Vector3(_probe_size.x, FLOOR_PROBE_HEIGHT, _probe_size.z) - narrow
	_pressed_cast_query.shape = pressed_cast_shape
	var pressed_body_shape := BoxShape3D.new()
	pressed_body_shape.size = _probe_size - narrow
	_pressed_body_query.shape = pressed_body_shape


func _init() -> void:
	_make_probe_shapes()


## A retuned movement profile invalidates every graph: its links may no longer be walkable.
func _check_movement(stored: Variant) -> String:
	if not stored is Dictionary:
		return "navgraph_movement_missing"
	var profile := MovementSettingsLoader.profile()
	var expected := {
		"step_height": profile.step_height * 32.0,
		"standing_height": profile.standing_height * 32.0,
		"crouching_height": profile.crouching_height * 32.0,
		"body_width": profile.body_width * 32.0,
		"jump_speed": profile.jump_speed * 32.0,
		"gravity": profile.gravity * 32.0,
		"max_walkable_normal_z": cos(deg_to_rad(profile.max_walkable_angle_degrees)),
	}
	for name: String in expected:
		if not (stored as Dictionary).has(name):
			return "navgraph_movement_missing_%s" % name
		if absf(float((stored as Dictionary)[name]) - float(expected[name])) > 0.001:
			return "navgraph_movement_changed_%s" % name
	return ""


func _column_key(x: float, z: float) -> int:
	return _cell_index(roundi((x - _grid_origin.x) / spacing), roundi((z - _grid_origin.y) / spacing))


func _cell_index(x_index: int, z_index: int) -> int:
	return (x_index + 0x8000) * 0x10000 + (z_index + 0x8000)


func _collect_collision_rids(node: Node) -> void:
	if node is CollisionObject3D:
		_dynamic_exclude.append((node as CollisionObject3D).get_rid())
	for child: Node in node.get_children():
		_collect_collision_rids(child)


func _fail(reason: String) -> String:
	load_error = reason
	_configured = false
	_clear_conditional()
	return reason


## World ids, `"<map_id>:<entity index>"`, the keys of the entity world's `states`.
func conditional_entity_ids() -> PackedStringArray:
	return _entity_ids


func conditional_entity_bounds(entity_id: String) -> AABB:
	var index: int = int(_entity_index.get(entity_id, -1))
	return _entity_bounds[index] if index >= 0 else AABB()


func conditional_entity_classname(entity_id: String) -> String:
	var index: int = int(_entity_index.get(entity_id, -1))
	return _entity_classnames[index] if index >= 0 else ""


func is_entity_broken(entity_id: String) -> bool:
	var index: int = int(_entity_index.get(entity_id, -1))
	return index >= 0 and _entity_broken[index] != 0


## For a probe with no match; on a bound entity it lasts only until the next `sync_conditional`.
func set_entity_broken(entity_id: String, broken: bool) -> bool:
	var index: int = int(_entity_index.get(entity_id, -1))
	if index < 0:
		return false
	var value: int = 1 if broken else 0
	if _entity_broken[index] != value:
		_entity_broken[index] = value
		_apply_conditional()
	return true


## A bound state that still says broken is read back at the next `sync_conditional`.
func reset_conditional() -> void:
	_entity_broken.fill(0)
	_apply_conditional()


## `states` is the entity world's id -> state; a door it does not know counts as closed.
func bind_entity_states(states: Dictionary) -> void:
	_bound_entities = PackedInt32Array()
	_bound_states = []
	for index: int in _entity_ids.size():
		var state: Variant = states.get(_entity_ids[index])
		if state != null:
			_bound_entities.append(index)
			_bound_states.append(state)
	_bound_doors = PackedInt32Array()
	_bound_door_states = []
	for index: int in _door_ids.size():
		var door: Variant = states.get(_door_ids[index])
		if door != null:
			_bound_doors.append(index)
			_bound_door_states.append(door)
	# So a door the new world does not know is not left disabling links from the old one.
	_door_code.fill(0)
	if not _swing_off_edges.is_empty():
		_apply_door_swings()
	sync_conditional()


## Called at the start of every query and roam. Returns how many breakables and doors changed.
func sync_conditional() -> int:
	var changed: int = 0
	for slot: int in _bound_entities.size():
		var index: int = _bound_entities[slot]
		var value: int = 1 if _bound_states[slot].broken else 0
		if _entity_broken[index] != value:
			_entity_broken[index] = value
			changed += 1
	if changed > 0:
		_apply_conditional()
	var doors_changed: int = _sync_door_swings()
	return changed + doors_changed


func point_is_conditional(point_id: int) -> bool:
	return _conditional_points.has(point_id)


func conditional_link_count() -> int:
	return _link_source.size()


func enabled_conditional_link_count() -> int:
	return _enabled_link_count


## Independent of the entities' state. `permanent[i]` bit 1 / bit 2: the forward / reverse edge
## is also permanent. `conditions[c]` lists the entity ids that must all be broken.
func conditional_links() -> Dictionary:
	var permanent := PackedByteArray()
	permanent.resize(_link_source.size())
	for link: int in _link_source.size():
		var flags: int = 0
		if _permanent_edges.has(_edge_key(_link_source[link], _link_target[link])):
			flags |= 1
		if _permanent_edges.has(_edge_key(_link_target[link], _link_source[link])):
			flags |= 2
		permanent[link] = flags
	var conditions: Array[PackedStringArray] = []
	for entities: PackedInt32Array in _condition_entities:
		var names := PackedStringArray()
		for entity: int in entities:
			names.append(_entity_ids[entity])
		conditions.append(names)
	return {
		"source": _link_source.duplicate(), "target": _link_target.duplicate(),
		"bidirectional": _link_bidirectional.duplicate(), "condition": _link_condition.duplicate(),
		"permanent": permanent, "conditions": conditions,
	}


## The one place a broken wall becomes a route; it also recomputes the island roots.
func _apply_conditional() -> void:
	for condition: int in _condition_entities.size():
		var met: int = 1
		for entity: int in _condition_entities[condition]:
			if _entity_broken[entity] == 0:
				met = 0
				break
		_condition_met[condition] = met
	# Directed, or a record would take down a permanent reverse or another record's direction.
	var wanted: Dictionary = {}
	var parent: Dictionary = {}
	_enabled_link_count = 0
	for link: int in _link_source.size():
		if _condition_met[_link_condition[link]] == 0:
			continue
		_enabled_link_count += 1
		var source: int = _link_source[link]
		var target: int = _link_target[link]
		wanted[_edge_key(source, target)] = true
		if _link_bidirectional[link] != 0:
			wanted[_edge_key(target, source)] = true
		_union_islands(parent, _island[source], _island[target])
	# A ladder edge waits on no entity and is not in `_enabled_link_count`.
	if ladder_links:
		for record: int in _ladder_source.size():
			wanted[_edge_key(_ladder_source[record], _ladder_target[record])] = true
			_union_islands(parent, _island[_ladder_source[record]], _island[_ladder_target[record]])
	for key: int in wanted:
		if not _live_edges.has(key) and not _permanent_edges.has(key):
			_graph.connect_points(key >> 32, key & 0xFFFFFFFF, false)
			_live_edges[key] = true
	for key: int in _live_edges.keys():
		if not wanted.has(key):
			_graph.disconnect_points(key >> 32, key & 0xFFFFFFFF, false)
			_live_edges.erase(key)
	var roots: Dictionary = {}
	for island: int in parent:
		roots[island] = _find_island(parent, island)
	_island_root = roots


func ladder_link_count() -> int:
	return _ladder_source.size()


func enabled_ladder_link_count() -> int:
	return _ladder_source.size() if ladder_links else 0


## {} when off or no record fits; else column, into_face, up, exit_y, source, target, ladder.
func ladder_between(from_point: Vector3, to_point: Vector3) -> Dictionary:
	var record: int = _ladder_record(from_point, to_point)
	return _ladder_answer(record) if record >= 0 else {}


## For a body on a ladder with no route: the target nearest it in height wins.
func ladder_near(position: Vector3) -> Dictionary:
	if not ladder_links or _ladder_source.is_empty() or not _is_finite_vector(position):
		return {}
	var flat := Vector2(position.x, position.z)
	var best: int = -1
	var best_flat: float = INF
	var best_height: float = INF
	for record: int in _ladder_source.size():
		var distance: float = _ladder_column[record].distance_to(flat)
		if distance > LADDER_NEAR_FLAT or distance > best_flat:
			continue
		var source_y: float = _graph.get_point_position(_ladder_source[record]).y
		var target_y: float = _graph.get_point_position(_ladder_target[record]).y
		if position.y < minf(source_y, target_y) - LADDER_NEAR_HEIGHT or position.y > maxf(source_y, target_y) + LADDER_NEAR_HEIGHT:
			continue
		var height: float = absf(target_y - position.y)
		if distance < best_flat or height < best_height:
			best = record
			best_flat = distance
			best_height = height
	return _ladder_answer(best) if best >= 0 else {}


## The nearest source wins, then the earlier record.
func _ladder_record(from_point: Vector3, to_point: Vector3) -> int:
	if not ladder_links or _ladder_source.is_empty():
		return -1
	if not _is_finite_vector(from_point) or not _is_finite_vector(to_point):
		return -1
	var low_x: int = roundi((to_point.x - LADDER_TARGET_TOLERANCE - _grid_origin.x) / spacing)
	var high_x: int = roundi((to_point.x + LADDER_TARGET_TOLERANCE - _grid_origin.x) / spacing)
	var low_z: int = roundi((to_point.z - LADDER_TARGET_TOLERANCE - _grid_origin.y) / spacing)
	var high_z: int = roundi((to_point.z + LADDER_TARGET_TOLERANCE - _grid_origin.y) / spacing)
	var flat := Vector2(from_point.x, from_point.z)
	var best: int = -1
	var best_distance: float = INF
	for x_index: int in range(low_x, high_x + 1):
		for z_index: int in range(low_z, high_z + 1):
			var records: Variant = _ladder_by_target.get(_cell_index(x_index, z_index))
			if records == null:
				continue
			for record: int in records as PackedInt32Array:
				if _graph.get_point_position(_ladder_target[record]).distance_to(to_point) > LADDER_TARGET_TOLERANCE:
					continue
				var source: Vector3 = _graph.get_point_position(_ladder_source[record])
				var along: float = Vector2(source.x, source.z).distance_to(flat)
				if along > LADDER_SOURCE_FLAT or absf(source.y - from_point.y) > LADDER_SOURCE_HEIGHT:
					continue
				var distance: float = source.distance_to(from_point)
				if distance < best_distance or (distance == best_distance and record < best):
					best = record
					best_distance = distance
	return best


func _ladder_answer(record: int) -> Dictionary:
	var source: Vector3 = _graph.get_point_position(_ladder_source[record])
	var target: Vector3 = _graph.get_point_position(_ladder_target[record])
	var column: Vector2 = _ladder_column[record]
	var into: Vector2 = _ladder_into[record]
	return {
		"column": Vector3(column.x, source.y, column.y), "into_face": Vector3(into.x, 0.0, into.y),
		"up": target.y > source.y, "exit_y": _ladder_exit_y[record],
		"source": source, "target": target, "ladder": _ladder_face[record],
	}


## Checks only the start, the column exit and the end, because a ladder has no floor to sample.
func _ladder_clear(record: int, ignore_dynamic: bool) -> bool:
	var column: Vector2 = _ladder_column[record]
	var source_y: float = _graph.get_point_position(_ladder_source[record]).y
	return _body_clear(_graph.get_point_position(_ladder_target[record]), ignore_dynamic) \
			and _body_clear(Vector3(column.x, source_y, column.y), ignore_dynamic) \
			and _body_clear(Vector3(column.x, _ladder_exit_y[record], column.y), ignore_dynamic)


func _index_ladders() -> void:
	_ladder_by_target = {}
	for record: int in _ladder_source.size():
		var target: Vector3 = _graph.get_point_position(_ladder_target[record])
		var key: int = _column_key(target.x, target.z)
		var row: PackedInt32Array = _ladder_by_target.get(key, PackedInt32Array())
		row.append(record)
		_ladder_by_target[key] = row


func door_swing_entity_ids() -> PackedStringArray:
	return _door_ids


func door_swing_link_count() -> int:
	return _swing_source.size()


func disabled_door_swing_link_count() -> int:
	var disabled: int = 0
	for record: int in _swing_source.size():
		if _swing_blocks(record):
			disabled += 1
	return disabled


func door_swing_links() -> Dictionary:
	return {
		"source": _swing_source.duplicate(), "target": _swing_target.duplicate(),
		"door": _swing_door.duplicate(), "swing": _swing_value.duplicate(),
		"doors": _door_ids.duplicate(),
	}


## The swing is the sign of `open_angles_source`, the side of the last opening; 0 if not rotating.
func _door_code_of(state: Variant) -> int:
	if state.status == "closed":
		return 0
	var angles: Vector3 = state.open_angles_source
	for axis: int in 3:
		if angles[axis] != 0.0:
			return 2 + (1 if angles[axis] > 0.0 else -1)
	return 2


func _swing_blocks(record: int) -> bool:
	var code: int = _door_code[_swing_door[record]]
	return code != 0 and (_swing_value[record] == 0 or code == 2 + _swing_value[record])


## Leaves islands alone, since a split island only makes the search exhaust the smaller side, never pass the link.
func _sync_door_swings() -> int:
	if _bound_doors.is_empty():
		return 0
	var changed: int = 0
	for slot: int in _bound_doors.size():
		var code: int = _door_code_of(_bound_door_states[slot])
		var door: int = _bound_doors[slot]
		if _door_code[door] != code:
			_door_code[door] = code
			changed += 1
	if changed > 0:
		_apply_door_swings()
	return changed


## Directed: a record over one direction of a two-way link must not take the other down.
func _apply_door_swings() -> void:
	var wanted: Dictionary = {}
	for record: int in _swing_source.size():
		if _swing_blocks(record):
			wanted[_edge_key(_swing_source[record], _swing_target[record])] = true
	for key: int in wanted:
		if not _swing_off_edges.has(key):
			_graph.disconnect_points(key >> 32, key & 0xFFFFFFFF, false)
			_swing_off_edges[key] = true
	for key: int in _swing_off_edges.keys():
		if not wanted.has(key):
			_graph.connect_points(key >> 32, key & 0xFFFFFFFF, false)
			_swing_off_edges.erase(key)


func _edge_key(source: int, target: int) -> int:
	return (source << 32) | target


func _find_island(parent: Dictionary, island: int) -> int:
	var root: int = island
	while parent.has(root):
		root = int(parent[root])
	return root


func _union_islands(parent: Dictionary, first: int, second: int) -> void:
	var first_root: int = _find_island(parent, first)
	var second_root: int = _find_island(parent, second)
	if first_root != second_root:
		parent[maxi(first_root, second_root)] = mini(first_root, second_root)


func _clear_conditional() -> void:
	_entity_ids = PackedStringArray()
	_entity_classnames = PackedStringArray()
	_entity_bounds = []
	_entity_broken = PackedByteArray()
	_entity_index = {}
	_condition_entities = []
	_condition_met = PackedByteArray()
	_conditional_points = {}
	_link_source = PackedInt32Array()
	_link_target = PackedInt32Array()
	_link_bidirectional = PackedByteArray()
	_link_condition = PackedInt32Array()
	_live_edges = {}
	_permanent_edges = {}
	_enabled_link_count = 0
	_island_root = {}
	_bound_entities = PackedInt32Array()
	_bound_states = []
	_door_ids = PackedStringArray()
	_swing_source = PackedInt32Array()
	_swing_target = PackedInt32Array()
	_swing_door = PackedInt32Array()
	_swing_value = PackedInt32Array()
	_door_code = PackedInt32Array()
	_swing_off_edges = {}
	_bound_doors = PackedInt32Array()
	_bound_door_states = []
	_ladder_source = PackedInt32Array()
	_ladder_target = PackedInt32Array()
	_ladder_face = PackedInt32Array()
	_ladder_column = PackedVector2Array()
	_ladder_into = PackedVector2Array()
	_ladder_exit_y = PackedFloat32Array()
	_ladder_by_target = {}


## After the permanent links, before any record edge, so a permanent one is never switched off.
func _finish_conditional() -> void:
	for link: int in _link_source.size():
		var source: int = _link_source[link]
		var target: int = _link_target[link]
		if _graph.are_points_connected(source, target, false):
			_permanent_edges[_edge_key(source, target)] = true
		if _link_bidirectional[link] != 0 and _graph.are_points_connected(target, source, false):
			_permanent_edges[_edge_key(target, source)] = true
	for record: int in _ladder_source.size():
		if _graph.are_points_connected(_ladder_source[record], _ladder_target[record], false):
			_permanent_edges[_edge_key(_ladder_source[record], _ladder_target[record])] = true
	_index_ladders()


func _bytes_left(file: FileAccess) -> int:
	return file.get_length() - file.get_position()


func _peek_magic(file: FileAccess) -> int:
	if _bytes_left(file) < 4:
		return 0
	var start: int = file.get_position()
	var magic: int = file.get_32()
	file.seek(start)
	return magic


## `SGNC`, `SGND`, `SGNL`, each optional, in that order, then nothing: skipping trailing bytes
## would accept a newer format unread. A stray section is refused by the name of the one it follows.
func _read_trailing_sections(file: FileAccess, count: int) -> String:
	var magic: int = _peek_magic(file)
	if magic != DOOR_SWING_MAGIC and magic != LADDER_MAGIC:
		var error := _read_conditional_section(file, count)
		if not error.is_empty() or _bytes_left(file) == 0:
			return error
		magic = _peek_magic(file)
		if magic != DOOR_SWING_MAGIC and magic != LADDER_MAGIC:
			return "navgraph_conditional_invalid"
	if magic == DOOR_SWING_MAGIC:
		file.get_32()
		var error := _read_door_swing_section(file, count)
		if not error.is_empty() or _bytes_left(file) == 0:
			return error
		if _peek_magic(file) != LADDER_MAGIC:
			return "navgraph_door_swing_invalid"
	file.get_32()
	return _read_ladder_section(file, count)


## The layout is in the design document. The costs are consumed and not used.
func _read_conditional_section(file: FileAccess, count: int) -> String:
	if _bytes_left(file) == 0:
		return ""
	if _bytes_left(file) < 4:
		return "navgraph_conditional_truncated"
	if not TaggedFile.read_tag(file, CONDITIONAL_MAGIC):
		return "navgraph_conditional_invalid"
	if _bytes_left(file) < 8:
		return "navgraph_conditional_truncated"
	if not TaggedFile.read_version(file, CONDITIONAL_VERSION):
		return "navgraph_conditional_invalid"
	var json_length: int = file.get_32()
	if json_length > _bytes_left(file):
		return "navgraph_conditional_truncated"
	# Not `parse_string`, which logs an engine error for every garbled section.
	var parser := JSON.new()
	if parser.parse(file.get_buffer(json_length).get_string_from_utf8()) != OK or not parser.data is Dictionary:
		return "navgraph_conditional_invalid"
	var json_error := _load_conditional_json(parser.data as Dictionary)
	if not json_error.is_empty():
		return json_error

	if _bytes_left(file) < 4:
		return "navgraph_conditional_truncated"
	var point_count: int = file.get_32()
	if point_count * 8 > _bytes_left(file):
		return "navgraph_conditional_truncated"
	var point_rows := file.get_buffer(point_count * 8).to_int32_array()
	for row: int in point_count:
		var waypoint: int = point_rows[row * 2]
		var condition: int = point_rows[row * 2 + 1]
		if waypoint < 0 or waypoint >= count or condition < 0 or condition >= _condition_entities.size():
			return "navgraph_conditional_invalid"
		_conditional_points[waypoint] = condition

	if _bytes_left(file) < 4:
		return "navgraph_conditional_truncated"
	var link_count: int = file.get_32()
	if link_count * 20 > _bytes_left(file):
		return "navgraph_conditional_truncated"
	var link_rows := file.get_buffer(link_count * 16).to_int32_array()
	file.get_buffer(link_count * 4)
	for row: int in link_count:
		var source: int = link_rows[row * 4]
		var target: int = link_rows[row * 4 + 1]
		var condition: int = link_rows[row * 4 + 3]
		if source < 0 or source >= count or target < 0 or target >= count \
				or condition < 0 or condition >= _condition_entities.size():
			return "navgraph_conditional_invalid"
		_link_source.append(source)
		_link_target.append(target)
		_link_bidirectional.append(1 if (link_rows[row * 4 + 2] & TRAVEL_BIDIRECTIONAL) != 0 else 0)
		_link_condition.append(condition)
	return ""


func _load_conditional_json(document: Dictionary) -> String:
	var entities: Variant = document.get("entities")
	var conditions: Variant = document.get("conditions")
	if not entities is Array or not conditions is Array:
		return "navgraph_conditional_invalid"
	for entry: Variant in entities as Array:
		if not entry is Dictionary:
			return "navgraph_conditional_invalid"
		var entity_id: Variant = (entry as Dictionary).get("id")
		if not entity_id is String or (entity_id as String).is_empty() or _entity_index.has(entity_id):
			return "navgraph_conditional_invalid"
		var box: Variant = (entry as Dictionary).get("aabb_godot")
		if not box is Array or (box as Array).size() != 2:
			return "navgraph_conditional_invalid"
		var corners: Array[Vector3] = []
		for corner: Variant in box as Array:
			if not corner is Array or (corner as Array).size() != 3:
				return "navgraph_conditional_invalid"
			for axis: Variant in corner as Array:
				if typeof(axis) != TYPE_FLOAT and typeof(axis) != TYPE_INT:
					return "navgraph_conditional_invalid"
			corners.append(Vector3(float((corner as Array)[0]), float((corner as Array)[1]), float((corner as Array)[2])))
		_entity_index[entity_id] = _entity_ids.size()
		_entity_ids.append(entity_id as String)
		_entity_classnames.append(str((entry as Dictionary).get("classname", "")))
		_entity_bounds.append(AABB(corners[0], corners[1] - corners[0]))
	_entity_broken.resize(_entity_ids.size())
	for condition: Variant in conditions as Array:
		if not condition is Array or (condition as Array).is_empty():
			return "navgraph_conditional_invalid"
		var members := PackedInt32Array()
		for member: Variant in condition as Array:
			if typeof(member) != TYPE_FLOAT and typeof(member) != TYPE_INT:
				return "navgraph_conditional_invalid"
			var member_index: int = int(member)
			if float(member_index) != float(member) or member_index < 0 or member_index >= _entity_ids.size():
				return "navgraph_conditional_invalid"
			members.append(member_index)
		_condition_entities.append(members)
	_condition_met.resize(_condition_entities.size())
	return ""


func _read_door_swing_section(file: FileAccess, count: int) -> String:
	if _bytes_left(file) < 8:
		return "navgraph_door_swing_truncated"
	if not TaggedFile.read_version(file, DOOR_SWING_VERSION):
		return "navgraph_door_swing_invalid"
	var json_length: int = file.get_32()
	if json_length > _bytes_left(file):
		return "navgraph_door_swing_truncated"
	var parser := JSON.new()
	if parser.parse(file.get_buffer(json_length).get_string_from_utf8()) != OK or not parser.data is Dictionary:
		return "navgraph_door_swing_invalid"
	var doors: Variant = (parser.data as Dictionary).get("doors")
	if not doors is Array:
		return "navgraph_door_swing_invalid"
	var seen: Dictionary = {}
	for entry: Variant in doors as Array:
		if not entry is String or (entry as String).is_empty() or seen.has(entry):
			return "navgraph_door_swing_invalid"
		seen[entry] = true
		_door_ids.append(entry as String)
	if _bytes_left(file) < 4:
		return "navgraph_door_swing_truncated"
	var record_count: int = file.get_32()
	if record_count * 16 > _bytes_left(file):
		return "navgraph_door_swing_truncated"
	var rows := file.get_buffer(record_count * 16).to_int32_array()
	for row: int in record_count:
		var source: int = rows[row * 4]
		var target: int = rows[row * 4 + 1]
		var door: int = rows[row * 4 + 2]
		var swing: int = rows[row * 4 + 3]
		if source < 0 or source >= count or target < 0 or target >= count \
				or door < 0 or door >= _door_ids.size() or swing < -1 or swing > 1:
			return "navgraph_door_swing_invalid"
		_swing_source.append(source)
		_swing_target.append(target)
		_swing_door.append(door)
		_swing_value.append(swing)
	_door_code.resize(_door_ids.size())
	return ""


func _read_ladder_section(file: FileAccess, count: int) -> String:
	if _bytes_left(file) < 8:
		return "navgraph_ladder_truncated"
	if not TaggedFile.read_version(file, LADDER_VERSION):
		return "navgraph_ladder_invalid"
	var record_count: int = file.get_32()
	if record_count * 32 > _bytes_left(file):
		return "navgraph_ladder_truncated"
	var bytes := file.get_buffer(record_count * 32)
	var ints := bytes.to_int32_array()
	var floats := bytes.to_float32_array()
	for row: int in record_count:
		var source: int = ints[row * 8]
		var target: int = ints[row * 8 + 1]
		var column := Vector2(floats[row * 8 + 3], floats[row * 8 + 4])
		var into := Vector2(floats[row * 8 + 5], floats[row * 8 + 6])
		var exit_y: float = floats[row * 8 + 7]
		if source < 0 or source >= count or target < 0 or target >= count or source == target or ints[row * 8 + 2] < 0 \
				or not column.is_finite() or not into.is_finite() or not is_finite(exit_y) \
				or absf(into.length() - 1.0) > 0.01:
			return "navgraph_ladder_invalid"
		_ladder_source.append(source)
		_ladder_target.append(target)
		_ladder_face.append(ints[row * 8 + 2])
		_ladder_column.append(column)
		_ladder_into.append(into)
		_ladder_exit_y.append(exit_y)
	if _bytes_left(file) != 0:
		return "navgraph_ladder_invalid"
	return ""
