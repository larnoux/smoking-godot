extends RefCounted
## Build one cover point per square on the main thread and share it read-only.
## Check door swings and conditional links against the live graph on every query.

## Must equal `NearbyPoints.MAX_HEIGHT_M`: a point this far above or below the origin is another floor.
const MAX_HEIGHT_M: float = 6.0
## A bounding box decides for its whole component only with this much to spare, so that a waypoint the
## reference's single-precision distance puts on the other side of a circle is always looked at one by one.
const EDGE_MARGIN_M: float = 0.001

## What the query has learnt about a component, per query.
const _UNKNOWN: int = 0
## Wholly inside the circle: reached whole.
const _INSIDE: int = 1
## Cut by the circle, a grid: its inside part reached whole.
const _CUT_GRID: int = 2
## Cut by the circle: reached waypoint by waypoint.
const _CUT: int = 3
const _OUTSIDE: int = 4
## Added to `_INSIDE` or `_CUT_GRID` once the component is queued.
const _QUEUED: int = 8

## The graph this was built from; a navigation whose `_graph` is another object needs a new build.
var graph: AStar3D = null
var cell_m: float = 2.5
var point_count: int = 0
var component_count: int = 0
## Components that are full grids.
var grid_count: int = 0
var square_count: int = 0
## Directed links named live (door swings and conditional records, both directions, present in the graph).
var live_link_count: int = 0
## Static links that leave their component, and the groups (one per component entered) they make.
var cross_link_count: int = 0
var out_group_count: int = 0
var build_usec: int = 0

var _navigation: Object = null
var _public: bool = false
## point id -> slot (index into the per-slot arrays), -1 for an id the graph does not have.
var _slot_of := PackedInt32Array()
## Per slot, in component order and, inside a component, in centre order.
var _slot_id := PackedInt64Array()
var _slot_position := PackedVector3Array()
var _slot_component := PackedInt32Array()
## Every static link of slot s is `_link_slot[_link_first[s] .. _link_first[s + 1] - 1]`.
var _link_first := PackedInt32Array()
var _link_slot := PackedInt32Array()
## The static links of slot s that leave its component: `_cross_slot[_cross_first[s] .. _cross_first[s + 1] - 1]`.
var _cross_first := PackedInt32Array()
var _cross_slot := PackedInt32Array()
## Every live link of slot s (its target slot) is `_live_slot[_live_first[s] .. _live_first[s + 1] - 1]`.
var _live_first := PackedInt32Array()
var _live_slot := PackedInt32Array()
## Per component: its slots `_component_first[c] .. _component_first[c + 1] - 1`, its square's index, its box as
## six numbers (min x, max x, min z, max z, min y, max y), and 1 when it is a full grid.
var _component_first := PackedInt32Array()
var _component_square := PackedInt32Array()
var _component_box := PackedFloat64Array()
var _component_grid := PackedByteArray()
## Per component: its static links out, grouped by the component entered (`_group_component`), each group's
## distinct entry slots `_entry_slot[_entry_first[g] .. _entry_first[g + 1] - 1]`.
var _group_first := PackedInt32Array()
var _group_component := PackedInt32Array()
var _entry_first := PackedInt32Array()
var _entry_slot := PackedInt32Array()
## Per component: its live links that leave it, as source and target slots.
var _out_live_first := PackedInt32Array()
var _out_live_source := PackedInt32Array()
var _out_live_target := PackedInt32Array()


## Builds the coarse graph of `navigation`'s `_graph` for squares of `square_m`. False, and nothing built, when
## the navigation has no populated `AStar3D` to read (the suites' public-API lattices: the caller then uses
## `NearbyPoints`).
func build(navigation: Object, square_m: float) -> bool:
	if navigation == null:
		return false
	var held: Variant = navigation.get("_graph")
	if not held is AStar3D or (held as AStar3D).get_point_count() == 0:
		return false
	var began: int = Time.get_ticks_usec()
	_build(navigation, held as AStar3D, square_m)
	build_usec = Time.get_ticks_usec() - began
	return true


func serves(navigation: Object) -> bool:
	return navigation != null and navigation == _navigation and navigation.get("_graph") == graph


## One point per square that `NearbyPoints.around(navigation, origin, min_flat_m, max_flat_m, cell_m, <no cap>)`
## keeps a point in, nearest first. Empty when `origin` has no start on the graph.
func around(origin: Vector3, min_flat_m: float, max_flat_m: float) -> Array[Vector3]:
	var result: Array[Vector3] = []
	var start: int = -1
	if _public:
		start = int(_navigation.call("nearest_route_point", origin))
	else:
		start = graph.get_closest_point(origin)
	if start < 0 or start >= _slot_of.size() or _slot_of[start] < 0:
		return result
	var first: int = _slot_of[start]
	var start_position: Vector3 = _slot_position[first]
	if Vector2(start_position.x - origin.x, start_position.z - origin.z).length() > max_flat_m:
		# The reference sees the start, keeps nothing (it is beyond the circle) and expands nothing.
		return result
	var state := PackedByteArray()
	state.resize(component_count)
	state.fill(_UNKNOWN)
	var seen := PackedByteArray()
	seen.resize(point_count)
	seen.fill(0)
	var taken := PackedInt32Array()
	taken.resize(square_count)
	taken.fill(-1)
	var kept_slot := PackedInt32Array()
	var kept_component := PackedInt32Array()
	# A queued component c is -(c + 1); a queued waypoint (of a component the circle cuts) is its slot.
	var queue := PackedInt32Array()
	# The waypoints the item in hand links to, entered after it (see below).
	var pending := PackedInt32Array()
	var head: int = 0
	var walked: int = 0
	var scanned: int = 0
	pending.append(first)
	while true:
		# Enter every pending waypoint: queue its component whole, or the waypoint itself, or nothing.
		for target: int in pending:
			var entered: int = _slot_component[target]
			var known: int = state[entered]
			if known == _UNKNOWN:
				known = _classify(entered, origin, max_flat_m)
				state[entered] = known
			if known == _INSIDE:
				state[entered] = _INSIDE + _QUEUED
				queue.append(-(entered + 1))
			elif known == _CUT_GRID or (known == _CUT and seen[target] == 0):
				var at: Vector3 = _slot_position[target]
				if Vector2(at.x - origin.x, at.z - origin.z).length() <= max_flat_m:
					if known == _CUT_GRID:
						state[entered] = _CUT_GRID + _QUEUED
						queue.append(-(entered + 1))
					else:
						seen[target] = 1
						queue.append(target)
		pending.clear()
		if head >= queue.size():
			break
		var item: int = queue[head]
		head += 1
		if item >= 0:
			# One waypoint of a component the circle cuts; it is inside the circle (checked when it was entered).
			var slot: int = item
			scanned += 1
			var position: Vector3 = _slot_position[slot]
			if Vector2(position.x - origin.x, position.z - origin.z).length() >= min_flat_m and absf(position.y - origin.y) <= MAX_HEIGHT_M:
				var component: int = _slot_component[slot]
				var square: int = _component_square[component]
				var kept: int = taken[square]
				if kept < 0:
					taken[square] = kept_slot.size()
					kept_slot.append(slot)
					kept_component.append(component)
				elif kept_component[kept] == component and slot < kept_slot[kept]:
					kept_slot[kept] = slot
			for link: int in range(_link_first[slot], _link_first[slot + 1]):
				pending.append(_link_slot[link])
			for link: int in range(_live_first[slot], _live_first[slot + 1]):
				if graph.are_points_connected(_slot_id[slot], _slot_id[_live_slot[link]], false):
					pending.append(_live_slot[link])
			continue
		var component: int = -item - 1
		walked += 1
		var square: int = _component_square[component]
		if state[component] == _CUT_GRID + _QUEUED:
			# A grid the circle cuts: its waypoints inside the circle, all reached.
			for slot: int in range(_component_first[component], _component_first[component + 1]):
				var position: Vector3 = _slot_position[slot]
				var flat: float = Vector2(position.x - origin.x, position.z - origin.z).length()
				if flat > max_flat_m:
					continue
				scanned += 1
				if taken[square] < 0 and flat >= min_flat_m and absf(position.y - origin.y) <= MAX_HEIGHT_M:
					taken[square] = kept_slot.size()
					kept_slot.append(slot)
					kept_component.append(component)
				for link: int in range(_cross_first[slot], _cross_first[slot + 1]):
					pending.append(_cross_slot[link])
				for link: int in range(_live_first[slot], _live_first[slot + 1]):
					if graph.are_points_connected(_slot_id[slot], _slot_id[_live_slot[link]], false):
						pending.append(_live_slot[link])
			continue
		# A whole component, every waypoint of it inside the circle.
		if taken[square] < 0:
			var keep: int = _first_passing(component, origin, min_flat_m, max_flat_m)
			if keep >= 0:
				taken[square] = kept_slot.size()
				kept_slot.append(keep)
				kept_component.append(component)
		for group: int in range(_group_first[component], _group_first[component + 1]):
			var entered: int = _group_component[group]
			var known: int = state[entered]
			if known == _UNKNOWN:
				known = _classify(entered, origin, max_flat_m)
				state[entered] = known
			if known == _INSIDE:
				state[entered] = _INSIDE + _QUEUED
				queue.append(-(entered + 1))
			elif known == _CUT_GRID or known == _CUT:
				for entry: int in range(_entry_first[group], _entry_first[group + 1]):
					pending.append(_entry_slot[entry])
		for link: int in range(_out_live_first[component], _out_live_first[component + 1]):
			var target: int = _out_live_target[link]
			if graph.are_points_connected(_slot_id[_out_live_source[link]], _slot_id[target], false):
				pending.append(target)
	# Nearest first: (flat distance, order taken) pairs sort as Vector2s, in the engine.
	var order: Array = []
	order.resize(kept_slot.size())
	for index: int in kept_slot.size():
		var position: Vector3 = _slot_position[kept_slot[index]]
		order[index] = Vector2(Vector2(position.x - origin.x, position.z - origin.z).length(), float(index))
	order.sort()
	result.resize(order.size())
	for index: int in order.size():
		result[index] = _slot_position[kept_slot[int((order[index] as Vector2).y)]]
	FrameProfiler.count(&"cover components walked", walked)
	FrameProfiler.count(&"cover nodes scanned", scanned)
	FrameProfiler.count(&"cover points kept", result.size())
	return result


## As `NearbyPoints` computes it.
func square_of(position: Vector3) -> Vector2i:
	var cell: float = maxf(0.1, cell_m)
	return Vector2i(floori(position.x / cell), floori(position.z / cell))


## `_INSIDE`, `_CUT_GRID`, `_CUT` or `_OUTSIDE`: where `component`'s box lies against the circle of `max_flat_m`
## round `origin`, with `EDGE_MARGIN_M` to spare either way.
func _classify(component: int, origin: Vector3, max_flat_m: float) -> int:
	var box: int = component * 6
	var min_x: float = _component_box[box]
	var max_x: float = _component_box[box + 1]
	var min_z: float = _component_box[box + 2]
	var max_z: float = _component_box[box + 3]
	var near_x: float = maxf(0.0, maxf(min_x - origin.x, origin.x - max_x))
	var near_z: float = maxf(0.0, maxf(min_z - origin.z, origin.z - max_z))
	if near_x * near_x + near_z * near_z > (max_flat_m + EDGE_MARGIN_M) * (max_flat_m + EDGE_MARGIN_M):
		return _OUTSIDE
	var far_x: float = maxf(absf(min_x - origin.x), absf(max_x - origin.x))
	var far_z: float = maxf(absf(min_z - origin.z), absf(max_z - origin.z))
	var inner: float = maxf(0.0, max_flat_m - EDGE_MARGIN_M)
	if far_x * far_x + far_z * far_z <= inner * inner:
		return _INSIDE
	return _CUT_GRID if _component_grid[component] != 0 else _CUT


## The slot of the first waypoint of `component` (wholly inside the circle), in centre order, that passes the
## reference's filter; its first slot without a look when the box passes whole; -1 when none does.
func _first_passing(component: int, origin: Vector3, min_flat_m: float, max_flat_m: float) -> int:
	var box: int = component * 6
	var near_x: float = maxf(0.0, maxf(_component_box[box] - origin.x, origin.x - _component_box[box + 1]))
	var near_z: float = maxf(0.0, maxf(_component_box[box + 2] - origin.z, origin.z - _component_box[box + 3]))
	var far_x: float = maxf(absf(_component_box[box] - origin.x), absf(_component_box[box + 1] - origin.x))
	var far_z: float = maxf(absf(_component_box[box + 2] - origin.z), absf(_component_box[box + 3] - origin.z))
	var low: float = _component_box[box + 4] - origin.y
	var high: float = _component_box[box + 5] - origin.y
	var outer: float = min_flat_m - EDGE_MARGIN_M
	if outer > 0.0 and far_x * far_x + far_z * far_z < outer * outer or low > MAX_HEIGHT_M + EDGE_MARGIN_M or high < -MAX_HEIGHT_M - EDGE_MARGIN_M:
		return -1
	var near_needed: float = min_flat_m + EDGE_MARGIN_M
	if (min_flat_m <= 0.0 or near_x * near_x + near_z * near_z >= near_needed * near_needed) and low >= -MAX_HEIGHT_M + EDGE_MARGIN_M and high <= MAX_HEIGHT_M - EDGE_MARGIN_M:
		return _component_first[component]
	for slot: int in range(_component_first[component], _component_first[component + 1]):
		var position: Vector3 = _slot_position[slot]
		var flat: float = Vector2(position.x - origin.x, position.z - origin.z).length()
		if flat >= min_flat_m and flat <= max_flat_m and absf(position.y - origin.y) <= MAX_HEIGHT_M:
			return slot
	return -1


func _build(navigation: Object, astar: AStar3D, square_m: float) -> void:
	_navigation = navigation
	graph = astar
	cell_m = square_m
	_public = navigation.has_method("point_connections") and navigation.has_method("point_position") and navigation.has_method("nearest_route_point")
	var cell: float = maxf(0.1, cell_m)
	var ids: PackedInt64Array = astar.get_point_ids()
	var count: int = ids.size()
	point_count = count
	var top_id: int = 0
	for id: int in ids:
		top_id = maxi(top_id, id)
	# Point order: index i is ids[i]. `index_of` maps an id to it.
	var index_of := PackedInt32Array()
	index_of.resize(top_id + 1)
	index_of.fill(-1)
	var positions := PackedVector3Array()
	positions.resize(count)
	var key_x := PackedInt32Array()
	key_x.resize(count)
	var key_z := PackedInt32Array()
	key_z.resize(count)
	for index: int in count:
		index_of[ids[index]] = index
		var position: Vector3 = astar.get_point_position(ids[index])
		positions[index] = position
		key_x[index] = floori(position.x / cell)
		key_z[index] = floori(position.z / cell)
	var live: Dictionary = _live_keys(navigation, astar)
	live_link_count = live.size()
	# 1 for a point some live link starts at: only its links are looked up in `live`.
	var live_source := PackedByteArray()
	live_source.resize(count)
	live_source.fill(0)
	for key: int in live:
		live_source[index_of[key >> 32]] = 1
	# Every link the graph lists now, by point index; live ones are set apart below.
	var all_first := PackedInt32Array()
	all_first.resize(count + 1)
	var all_target := PackedInt32Array()
	var parent := PackedInt32Array()
	parent.resize(count)
	for index: int in count:
		parent[index] = index
	for index: int in count:
		all_first[index] = all_target.size()
		var id: int = ids[index]
		for link: int in astar.get_point_connections(id):
			var other: int = index_of[link]
			all_target.append(other)
			if other <= index or key_x[other] != key_x[index] or key_z[other] != key_z[index]:
				continue
			if (live_source[index] != 0 and live.has(_edge_key(id, link))) or not astar.are_points_connected(link, id, false):
				continue
			# Same square, both ways, static: one component.
			var first_root: int = _root(parent, index)
			var second_root: int = _root(parent, other)
			if first_root != second_root:
				parent[maxi(first_root, second_root)] = mini(first_root, second_root)
	all_first[count] = all_target.size()
	# Components numbered in order of their lowest point index; squares in order of first appearance.
	var component_of := PackedInt32Array()
	component_of.resize(count)
	var number_of_root: Dictionary = {}
	var square_index: Dictionary = {}
	var component_square_list := PackedInt32Array()
	for index: int in count:
		var root: int = _root(parent, index)
		parent[index] = root
		if not number_of_root.has(root):
			number_of_root[root] = number_of_root.size()
			var square := Vector2i(key_x[index], key_z[index])
			if not square_index.has(square):
				square_index[square] = square_index.size()
			component_square_list.append(int(square_index[square]))
		component_of[index] = int(number_of_root[root])
	component_count = number_of_root.size()
	square_count = square_index.size()
	_component_square = component_square_list
	# Slots: by component, then by flat distance to the square's centre, then by point index; one engine sort.
	var order: Array = []
	order.resize(count)
	for index: int in count:
		var centre_x: float = (float(key_x[index]) + 0.5) * cell
		var centre_z: float = (float(key_z[index]) + 0.5) * cell
		var position: Vector3 = positions[index]
		order[index] = Vector3(float(component_of[index]), Vector2(position.x - centre_x, position.z - centre_z).length(), float(index))
	order.sort()
	_slot_of = PackedInt32Array()
	_slot_of.resize(top_id + 1)
	_slot_of.fill(-1)
	_slot_id.resize(count)
	_slot_position.resize(count)
	_slot_component.resize(count)
	var index_of_slot := PackedInt32Array()
	index_of_slot.resize(count)
	_component_first = PackedInt32Array()
	_component_first.resize(component_count + 1)
	_component_box = PackedFloat64Array()
	_component_box.resize(component_count * 6)
	var previous: int = -1
	for slot: int in count:
		var index: int = int((order[slot] as Vector3).z)
		var component: int = component_of[index]
		index_of_slot[slot] = index
		_slot_of[ids[index]] = slot
		_slot_id[slot] = ids[index]
		var position: Vector3 = positions[index]
		_slot_position[slot] = position
		_slot_component[slot] = component
		var box: int = component * 6
		if component != previous:
			_component_first[component] = slot
			previous = component
			_component_box[box] = position.x
			_component_box[box + 1] = position.x
			_component_box[box + 2] = position.z
			_component_box[box + 3] = position.z
			_component_box[box + 4] = position.y
			_component_box[box + 5] = position.y
		else:
			_component_box[box] = minf(_component_box[box], position.x)
			_component_box[box + 1] = maxf(_component_box[box + 1], position.x)
			_component_box[box + 2] = minf(_component_box[box + 2], position.z)
			_component_box[box + 3] = maxf(_component_box[box + 3], position.z)
			_component_box[box + 4] = minf(_component_box[box + 4], position.y)
			_component_box[box + 5] = maxf(_component_box[box + 5], position.y)
	_component_first[component_count] = count
	# Per slot: static links (every link listed now that is not live), those of them that leave the component,
	# and live links (from the records).
	var live_by_source: Dictionary = {}
	for key: int in live:
		var source: int = key >> 32
		var target: int = key & 0xFFFFFFFF
		var targets: PackedInt32Array = live_by_source.get(_slot_of[source], PackedInt32Array())
		targets.append(_slot_of[target])
		live_by_source[_slot_of[source]] = targets
	_link_first.resize(count + 1)
	_cross_first.resize(count + 1)
	_live_first.resize(count + 1)
	_link_slot = PackedInt32Array()
	_cross_slot = PackedInt32Array()
	_live_slot = PackedInt32Array()
	for slot: int in count:
		_link_first[slot] = _link_slot.size()
		_cross_first[slot] = _cross_slot.size()
		_live_first[slot] = _live_slot.size()
		var index: int = index_of_slot[slot]
		var id: int = ids[index]
		var maybe_live: bool = live_source[index] != 0
		for at: int in range(all_first[index], all_first[index + 1]):
			var other: int = all_target[at]
			if maybe_live and live.has(_edge_key(id, ids[other])):
				continue
			var target: int = _slot_of[ids[other]]
			_link_slot.append(target)
			if _slot_component[target] != _slot_component[slot]:
				_cross_slot.append(target)
		if live_by_source.has(slot):
			_live_slot.append_array(live_by_source[slot] as PackedInt32Array)
	_link_first[count] = _link_slot.size()
	_cross_first[count] = _cross_slot.size()
	_live_first[count] = _live_slot.size()
	cross_link_count = _cross_slot.size()
	_build_groups()
	_build_grids(astar, live)


## Per component: static links out grouped by the component entered, and live links out.
func _build_groups() -> void:
	_group_first.resize(component_count + 1)
	_out_live_first.resize(component_count + 1)
	_group_component = PackedInt32Array()
	_entry_first = PackedInt32Array()
	_entry_slot = PackedInt32Array()
	_out_live_source = PackedInt32Array()
	_out_live_target = PackedInt32Array()
	for component: int in component_count:
		_group_first[component] = _group_component.size()
		_out_live_first[component] = _out_live_source.size()
		var groups: Dictionary = {}
		for slot: int in range(_component_first[component], _component_first[component + 1]):
			for link: int in range(_cross_first[slot], _cross_first[slot + 1]):
				var target: int = _cross_slot[link]
				var entered: int = _slot_component[target]
				if not groups.has(entered):
					groups[entered] = {}
				(groups[entered] as Dictionary)[target] = true
			for link: int in range(_live_first[slot], _live_first[slot + 1]):
				var target: int = _live_slot[link]
				if _slot_component[target] == component:
					continue
				_out_live_source.append(slot)
				_out_live_target.append(target)
		for entered: int in groups:
			_group_component.append(entered)
			_entry_first.append(_entry_slot.size())
			for target: int in groups[entered]:
				_entry_slot.append(target)
	_group_first[component_count] = _group_component.size()
	_out_live_first[component_count] = _out_live_source.size()
	_entry_first.append(_entry_slot.size())
	out_group_count = _group_component.size()


## Marks the components that are full grids: one waypoint for every pair of its distinct x and
## z values, and a static link both ways between each waypoint and its next neighbour along x and along z.
func _build_grids(astar: AStar3D, live: Dictionary) -> void:
	_component_grid = PackedByteArray()
	_component_grid.resize(component_count)
	_component_grid.fill(0)
	grid_count = 0
	for component: int in component_count:
		var from: int = _component_first[component]
		var to: int = _component_first[component + 1]
		var xs: Dictionary = {}
		var zs: Dictionary = {}
		for slot: int in range(from, to):
			xs[_slot_position[slot].x] = true
			zs[_slot_position[slot].z] = true
		if xs.size() * zs.size() != to - from:
			continue
		var x_values: Array = xs.keys()
		x_values.sort()
		var z_values: Array = zs.keys()
		z_values.sort()
		var column_of: Dictionary = {}
		for column: int in x_values.size():
			column_of[x_values[column]] = column
		var row_of: Dictionary = {}
		for row: int in z_values.size():
			row_of[z_values[row]] = row
		var at_cell: Dictionary = {}
		for slot: int in range(from, to):
			at_cell[Vector2i(int(column_of[_slot_position[slot].x]), int(row_of[_slot_position[slot].z]))] = slot
		if at_cell.size() != to - from:
			continue
		var full: bool = true
		for cell_key: Vector2i in at_cell:
			var id: int = _slot_id[int(at_cell[cell_key])]
			for step: Vector2i in [Vector2i(1, 0), Vector2i(0, 1)]:
				var next: Variant = at_cell.get(cell_key + step)
				if next == null:
					continue
				var other: int = _slot_id[int(next)]
				if live.has(_edge_key(id, other)) or not astar.are_points_connected(id, other, false) or not astar.are_points_connected(other, id, false):
					full = false
					break
			if not full:
				break
		if full:
			_component_grid[component] = 1
			grid_count += 1


## Both directions of every link a door-swing record or a conditional record names, as directed edge keys,
## whether connected now or not and whatever the record's own direction: those are the only edges a loaded
## graph ever has switched. Only links between points the graph has.
static func _live_keys(navigation: Object, astar: AStar3D) -> Dictionary:
	var live: Dictionary = {}
	for method: StringName in [&"door_swing_links", &"conditional_links"]:
		if not navigation.has_method(method):
			continue
		var records: Dictionary = navigation.call(method) as Dictionary
		var sources: PackedInt32Array = records.get("source", PackedInt32Array())
		var targets: PackedInt32Array = records.get("target", PackedInt32Array())
		for record: int in mini(sources.size(), targets.size()):
			var source: int = sources[record]
			var target: int = targets[record]
			if not astar.has_point(source) or not astar.has_point(target):
				continue
			live[_edge_key(source, target)] = true
			live[_edge_key(target, source)] = true
	return live


static func _edge_key(source: int, target: int) -> int:
	return (source << 32) | target


static func _root(parent: PackedInt32Array, index: int) -> int:
	var root: int = index
	while parent[root] != root:
		root = parent[root]
	return root
