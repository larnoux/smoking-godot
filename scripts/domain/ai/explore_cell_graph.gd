extends RefCounted
## Rank Explore targets by directed cost in metres. A 5 m cell merges floors on the
## same island. Only open gated links can cross islands.

const DEFAULT_CELL_SIZE: float = 5.0
const NO_CELL: Vector2i = Vector2i(-2147483648, -2147483648)

## Metres, the size the keys were made with.
var cell_size: float = DEFAULT_CELL_SIZE

var _keys: Array[Vector2i] = []
var _islands: PackedInt32Array = PackedInt32Array()
var _anchors: PackedVector3Array = PackedVector3Array()
## Vector3i(cell.x, cell.y, island) -> node index.
var _node_of: Dictionary = {}
## island -> Array[Vector2i], each island's cells sorted by (x, y).
var _cells_by_island: Dictionary = {}
## Compressed adjacency: node n's outgoing edges are `_adj_to[_adj_start[n]:_adj_start[n + 1]]`.
var _adj_start: PackedInt32Array = PackedInt32Array()
var _adj_to: PackedInt32Array = PackedInt32Array()
var _adj_cost: PackedFloat64Array = PackedFloat64Array()
## The gate of each edge slot, parallel to `_adj_to`: -1 for a permanent edge.
var _adj_gate: PackedInt32Array = PackedInt32Array()
var _gate_count: int = 0
## navigation point id -> island, -1 for an id that is not a point.
var _point_island: PackedInt32Array = PackedInt32Array()
var _built: bool = false

## How many nodes the last `distances_from` expanded: with a correct heap, the size of the result.
## A heap that pops in the wrong order still finds the right distances, only by expanding nodes again.
var last_expansions: int = 0
## cell -> island, for the cells the last `distances_from` reached on an island other than the one
## it started on, by way of an open gate. Empty on a graph without gated edges, and whenever no gate
## was open.
var last_reach_islands: Dictionary = {}

# Search scratch, reused so a search allocates no arrays.
var _dist: PackedFloat64Array = PackedFloat64Array()
var _touched: PackedInt32Array = PackedInt32Array()
var _heap_cost: PackedFloat64Array = PackedFloat64Array()
var _heap_node: PackedInt32Array = PackedInt32Array()


## The key of the cell that holds `position` on a grid of `size` metres: squares on x and z,
## so stacked floors share a key.
static func cell_key_for(position: Vector3, size: float) -> Vector2i:
	return Vector2i(int(floor(position.x / size)), int(floor(position.z / size)))


## Builds the graph from parallel arrays. Returns "" or a reason, and leaves the graph
## empty on a reason.
##
## - `keys[i]`, `islands[i]`, `anchors[i]` describe node i. A (key, island) pair must not
##   repeat.
## - `edge_from[j]`, `edge_to[j]`, `edge_cost[j]` are directed edges between node indices, the
##   cost in metres and not negative. A one-way drop is one edge; a two-way link is two.
##   Two edges between the same pair are legal: the search takes the cheaper.
## - `point_island[id]` is the island of navigation point `id` (-1 for none), what
##   `island_of_point` answers. It may be empty when the caller never asks.
## - `size` is the cell width the keys were made with, in metres.
## - `edge_gate[j]` is the gate edge j waits on, -1 for none. Empty means every edge is
##   permanent; otherwise it is as long as `edge_from`.
func configure(
	keys: Array[Vector2i], islands: PackedInt32Array, anchors: PackedVector3Array,
	edge_from: PackedInt32Array, edge_to: PackedInt32Array, edge_cost: PackedFloat64Array,
	point_island: PackedInt32Array = PackedInt32Array(), size: float = 5.0,
	edge_gate: PackedInt32Array = PackedInt32Array()
) -> String:
	_clear()
	var count: int = keys.size()
	if islands.size() != count or anchors.size() != count:
		return "node_arrays_differ_in_length"
	if edge_to.size() != edge_from.size() or edge_cost.size() != edge_from.size():
		return "edge_arrays_differ_in_length"
	if size <= 0.0:
		return "cell_size_not_positive"
	if not edge_gate.is_empty() and edge_gate.size() != edge_from.size():
		return "edge_arrays_differ_in_length"
	var gates: int = 0
	var node_of: Dictionary = {}
	for index: int in count:
		var id := Vector3i(keys[index].x, keys[index].y, islands[index])
		if node_of.has(id):
			return "duplicate_cell_on_island"
		node_of[id] = index
	# Count each node's outgoing edges, then lay the edges out node by node.
	var start := PackedInt32Array()
	start.resize(count + 1)
	for edge: int in edge_from.size():
		var from: int = edge_from[edge]
		var to: int = edge_to[edge]
		if from < 0 or from >= count or to < 0 or to >= count:
			return "edge_endpoint_out_of_range"
		var gate: int = edge_gate[edge] if not edge_gate.is_empty() else -1
		if gate < -1:
			return "edge_gate_invalid"
		# Only an edge that waits on a gate may leave its island.
		if islands[from] != islands[to] and gate < 0:
			return "edge_joins_two_islands"
		if edge_cost[edge] < 0.0 or is_nan(edge_cost[edge]):
			return "edge_cost_negative"
		gates = maxi(gates, gate + 1)
		start[from + 1] += 1
	for index: int in count:
		start[index + 1] += start[index]
	var fill := start.duplicate()
	var to_array := PackedInt32Array()
	to_array.resize(edge_from.size())
	var cost_array := PackedFloat64Array()
	cost_array.resize(edge_from.size())
	var gate_array := PackedInt32Array()
	gate_array.resize(edge_from.size())
	gate_array.fill(-1)
	for edge: int in edge_from.size():
		var slot: int = fill[edge_from[edge]]
		fill[edge_from[edge]] = slot + 1
		to_array[slot] = edge_to[edge]
		cost_array[slot] = edge_cost[edge]
		if not edge_gate.is_empty():
			gate_array[slot] = edge_gate[edge]
	_keys = keys.duplicate()
	_islands = islands.duplicate()
	_anchors = anchors.duplicate()
	_node_of = node_of
	_adj_start = start
	_adj_to = to_array
	_adj_cost = cost_array
	_adj_gate = gate_array
	_gate_count = gates
	_point_island = point_island.duplicate()
	cell_size = size
	for index: int in count:
		var island: int = _islands[index]
		if not _cells_by_island.has(island):
			_cells_by_island[island] = [] as Array[Vector2i]
		(_cells_by_island[island] as Array[Vector2i]).append(_keys[index])
	for island: Variant in _cells_by_island:
		(_cells_by_island[island] as Array[Vector2i]).sort_custom(_cell_before)
	_dist.resize(count)
	_dist.fill(INF)
	_built = true
	return ""


func is_built() -> bool:
	return _built


func node_count() -> int:
	return _keys.size()


func edge_count() -> int:
	return _adj_to.size()


func gated_edge_count() -> int:
	var gated: int = 0
	for gate: int in _adj_gate:
		if gate >= 0:
			gated += 1
	return gated


## One more than the highest gate any edge names, 0 when every edge is permanent.
func gate_count() -> int:
	return _gate_count


func island_count() -> int:
	return _cells_by_island.size()


func island_ids() -> Array[int]:
	var result: Array[int] = []
	for island: Variant in _cells_by_island:
		result.append(int(island))
	result.sort()
	return result


## The island of navigation point `point_id`, or -1 for an id that is not a point.
func island_of_point(point_id: int) -> int:
	if point_id < 0 or point_id >= _point_island.size():
		return -1
	return _point_island[point_id]


## The cells of `island`, sorted by x then y, so any walk over them is deterministic.
## This is the stored array, not a copy: callers must not change it. An island the graph
## does not know has no cells.
func cells_on_island(island: int) -> Array[Vector2i]:
	if not _cells_by_island.has(island):
		return [] as Array[Vector2i]
	return _cells_by_island[island]


func has_cell(cell: Vector2i, island: int) -> bool:
	return _node_of.has(Vector3i(cell.x, cell.y, island))


## The anchor of `cell` on `island`: a navigation point of that island inside the cell.
## `Vector3(INF, INF, INF)` when the graph has no such node (test with `has_cell`).
func anchor(cell: Vector2i, island: int) -> Vector3:
	var node: int = int(_node_of.get(Vector3i(cell.x, cell.y, island), -1))
	if node < 0:
		return Vector3(INF, INF, INF)
	return _anchors[node]


## The cell of `island` a bot standing at `position` counts as being in: the cell holding
## the position when the island has one there, else the island's cell whose anchor is nearest
## on the flat. A bot at the edge of a walkway can stand in a cell where the island has no
## point at all. `NO_CELL` when the island has no cells.
func resolve_cell(island: int, position: Vector3) -> Vector2i:
	var own := Vector2i(int(floor(position.x / cell_size)), int(floor(position.z / cell_size)))
	if has_cell(own, island):
		return own
	var best: Vector2i = NO_CELL
	var best_distance: float = INF
	for cell: Vector2i in cells_on_island(island):
		var at: Vector3 = anchor(cell, island)
		var flat: float = Vector2(at.x - position.x, at.z - position.z).length_squared()
		if flat < best_distance:
			best_distance = flat
			best = cell
	return best


## The outgoing edges of a node as {cell: cost in metres}. When two edges lead to the same
## cell, the cheaper. Empty for an unknown node. A gated edge is listed only when its gate is
## open in `open_gates` (see `distances_from`); `gated_neighbours` lists them all.
func neighbours(cell: Vector2i, island: int, open_gates: PackedByteArray = PackedByteArray()) -> Dictionary:
	return _neighbours(cell, island, open_gates, false)


## `neighbours` with every gated edge counted, whichever gate is open.
func gated_neighbours(cell: Vector2i, island: int) -> Dictionary:
	return _neighbours(cell, island, PackedByteArray(), true)


## The gate of the cheapest edge from `from_cell` to `to_cell` on `island`, -1 when that edge is
## permanent, and -2 when there is no such edge at all. Where a permanent and a gated edge join the
## same pair, the cheaper decides, and a permanent one wins a tie.
func gate_of_edge(from_cell: Vector2i, to_cell: Vector2i, island: int) -> int:
	var node: int = int(_node_of.get(Vector3i(from_cell.x, from_cell.y, island), -1))
	if node < 0:
		return -2
	var best: float = INF
	var gate: int = -2
	for slot: int in range(_adj_start[node], _adj_start[node + 1]):
		if _keys[_adj_to[slot]] != to_cell:
			continue
		if _adj_cost[slot] < best or (_adj_cost[slot] == best and _adj_gate[slot] < 0):
			best = _adj_cost[slot]
			gate = _adj_gate[slot]
	return gate


func _neighbours(cell: Vector2i, island: int, open_gates: PackedByteArray, every_gate: bool) -> Dictionary:
	var result: Dictionary = {}
	var node: int = int(_node_of.get(Vector3i(cell.x, cell.y, island), -1))
	if node < 0:
		return result
	for slot: int in range(_adj_start[node], _adj_start[node + 1]):
		var gate: int = _adj_gate[slot]
		if not every_gate and gate >= 0 and (gate >= open_gates.size() or open_gates[gate] != 1):
			continue
		var target: Vector2i = _keys[_adj_to[slot]]
		if not result.has(target) or float(result[target]) > _adj_cost[slot]:
			result[target] = _adj_cost[slot]
	return result


## Dijkstra from `cell` on `island`: {cell: cost in metres} for every cell reachable at `max_cost` or
## less, `cell` itself at 0.0, respecting edge direction. A cell that is not a node gives {}.
## `open_gates[g]` is 1 when gate g is open; a gate the array does not cover is closed. Only an open
## gated edge leaves `island`: `last_reach_islands` names the island of each cell reached that way,
## and where two islands share a key the nearer node names it. Allocates only the result.
func distances_from(cell: Vector2i, island: int, max_cost: float = INF, open_gates: PackedByteArray = PackedByteArray()) -> Dictionary:
	var result: Dictionary = {}
	var start: int = int(_node_of.get(Vector3i(cell.x, cell.y, island), -1))
	if start < 0 or max_cost < 0.0:
		return result
	_heap_cost.clear()
	_heap_node.clear()
	_touched.clear()
	last_expansions = 0
	last_reach_islands = {}
	_dist[start] = 0.0
	_touched.append(start)
	_heap_push(0.0, start)
	while not _heap_node.is_empty():
		var node: int = _heap_node[0]
		var cost: float = _heap_cost[0]
		_heap_pop()
		if cost > _dist[node]:
			continue
		if not result.has(_keys[node]):
			result[_keys[node]] = cost
			if _islands[node] != island:
				last_reach_islands[_keys[node]] = _islands[node]
		last_expansions += 1
		for slot: int in range(_adj_start[node], _adj_start[node + 1]):
			var gate: int = _adj_gate[slot]
			if gate >= 0 and (gate >= open_gates.size() or open_gates[gate] != 1):
				continue
			var target: int = _adj_to[slot]
			var through: float = cost + _adj_cost[slot]
			if through > max_cost or through >= _dist[target]:
				continue
			if is_inf(_dist[target]):
				_touched.append(target)
			_dist[target] = through
			_heap_push(through, target)
	for node: int in _touched:
		_dist[node] = INF
	return result


func _clear() -> void:
	_built = false
	_keys = []
	_islands = PackedInt32Array()
	_anchors = PackedVector3Array()
	_node_of = {}
	_cells_by_island = {}
	_adj_start = PackedInt32Array()
	_adj_to = PackedInt32Array()
	_adj_cost = PackedFloat64Array()
	_adj_gate = PackedInt32Array()
	_gate_count = 0
	_point_island = PackedInt32Array()
	_dist = PackedFloat64Array()
	_touched = PackedInt32Array()
	_heap_cost = PackedFloat64Array()
	_heap_node = PackedInt32Array()


static func _cell_before(a: Vector2i, b: Vector2i) -> bool:
	return a.x < b.x or (a.x == b.x and a.y < b.y)


func _heap_push(cost: float, node: int) -> void:
	var index: int = _heap_cost.size()
	_heap_cost.append(cost)
	_heap_node.append(node)
	while index > 0:
		var parent: int = (index - 1) >> 1
		if _heap_cost[parent] <= cost:
			break
		_heap_cost[index] = _heap_cost[parent]
		_heap_node[index] = _heap_node[parent]
		index = parent
	_heap_cost[index] = cost
	_heap_node[index] = node


func _heap_pop() -> void:
	var last: int = _heap_cost.size() - 1
	var cost: float = _heap_cost[last]
	var node: int = _heap_node[last]
	_heap_cost.resize(last)
	_heap_node.resize(last)
	if last == 0:
		return
	var index: int = 0
	while true:
		var child: int = index * 2 + 1
		if child >= last:
			break
		if child + 1 < last and _heap_cost[child + 1] < _heap_cost[child]:
			child += 1
		if _heap_cost[child] >= cost:
			break
		_heap_cost[index] = _heap_cost[child]
		_heap_node[index] = _heap_node[child]
		index = child
	_heap_cost[index] = cost
	_heap_node[index] = node
