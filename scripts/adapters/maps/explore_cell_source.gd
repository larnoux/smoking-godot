extends RefCounted
## Cache one Explore node per cell and strongly connected island for the match.
## Cross cells within an island and gate breakable links until the entity breaks.

const ExploreCellGraph = preload("res://scripts/domain/ai/explore_cell_graph.gd")
const TaggedFile = preload("res://scripts/adapters/files/tagged_file.gd")

const CACHE_DIRECTORY: String = "user://explore_cells"
## Bump when the file layout or the meaning of a stored value changes.
const CACHE_VERSION: int = 3
## "XCG1", read first so a foreign file is refused before the engine parses it.
const CACHE_MAGIC: int = 0x31474358
## The most points the cache key reads.
const SAMPLE_LIMIT: int = 512

var graph: ExploreCellGraph = null
var cell_size: float = ExploreCellGraph.DEFAULT_CELL_SIZE
var loaded_from_cache: bool = false
## Cache hit or not.
var build_usec: int = 0
## Reading every point and link, which the cache key needs, so a cache hit pays it too.
var gather_usec: int = 0
var island_count: int = 0
var point_count: int = 0
var link_count: int = 0
var cache_key: String = ""
## island -> the larger island a walk from it reaches. An island not in it explores itself.
var _escape: Dictionary = {}
## gate -> the entity ids that must all be broken for it to open.
var _gates: Array[PackedStringArray] = []
## 0 on a cache hit.
var gated_link_count: int = 0
var error: String = ""


## Leaves the graph in `graph`. Returns "" or a reason. `use_cache` false always recomputes
## and never writes.
func build(
	navigation: RefCounted, requested_cell_size: float = ExploreCellGraph.DEFAULT_CELL_SIZE,
	identity: String = "", use_cache: bool = true
) -> String:
	var started: int = Time.get_ticks_usec()
	error = _build(navigation, requested_cell_size, identity, use_cache)
	build_usec = Time.get_ticks_usec() - started
	return error


## The island a bot standing at `position` explores: its nearest point's island, or the larger
## island it drops into. -1 when no point is in reach or `build` has not succeeded.
func island_of_position(navigation: RefCounted, position: Vector3) -> int:
	if graph == null or navigation == null:
		return -1
	var point: int = int(navigation.nearest_route_point(position))
	if point < 0:
		return -1
	var island: int = graph.island_of_point(point)
	return int(_escape.get(island, island))


func gate_count() -> int:
	return _gates.size()


## Empty for a gate that does not exist.
func gate_entities(gate: int) -> PackedStringArray:
	if gate < 0 or gate >= _gates.size():
		return PackedStringArray()
	return _gates[gate]


## One byte per gate: 1 when every entity of the gate is broken, the same test that switches
## the navigation graph's conditional links on, so a gate with no entity is open. All closed
## when the navigation object cannot say. Syncs the entity states first, as a route query does.
func open_gates(navigation: RefCounted) -> PackedByteArray:
	var open := PackedByteArray()
	open.resize(_gates.size())
	if navigation == null or _gates.is_empty() or not navigation.has_method("is_entity_broken"):
		return open
	if navigation.has_method("sync_conditional"):
		navigation.sync_conditional()
	for gate: int in _gates.size():
		var all_broken: bool = true
		for entity: String in _gates[gate]:
			if not navigation.is_entity_broken(entity):
				all_broken = false
				break
		open[gate] = 1 if all_broken else 0
	return open


func _build(navigation: RefCounted, requested_cell_size: float, identity: String, use_cache: bool) -> String:
	graph = null
	_escape = {}
	_gates = []
	gated_link_count = 0
	loaded_from_cache = false
	cache_key = ""
	if navigation == null or not navigation.has_method("point_ids"):
		return "no_navigation_graph"
	cell_size = maxf(1.0, requested_cell_size)
	var ids: PackedInt64Array = navigation.point_ids()
	point_count = ids.size()
	if ids.is_empty():
		return "empty_graph"
	if ids.size() >= (1 << 24):
		return "too_many_points"
	var conditional: Dictionary = _conditional_records(navigation)
	cache_key = _cache_key(navigation, identity, ids, conditional)
	if use_cache:
		var cached: ExploreCellGraph = _load(cache_key)
		if cached != null:
			graph = cached
			loaded_from_cache = true
			island_count = graph.island_count()
			link_count = _reported_links(navigation)
			return ""
	var largest: int = 0
	for id: int in ids:
		largest = maxi(largest, id)
	# Flat arrays, so the later passes never ask the navigation object again.
	var positions := PackedVector3Array()
	positions.resize(largest + 1)
	var link_from := PackedInt32Array()
	var link_to := PackedInt32Array()
	var present := PackedByteArray()
	present.resize(largest + 1)
	for id: int in ids:
		present[id] = 1
	# A conditional link switched on right now is left out here and comes back gated, so the
	# graph is the same whatever is broken when it is built.
	var live_only: Dictionary = {}
	if not conditional.is_empty() and navigation.has_method("enabled_conditional_link_count") 			and int(navigation.enabled_conditional_link_count()) > 0:
		live_only = _record_only_edges(conditional)
	var leave_out_live: bool = not live_only.is_empty()
	var gather_started: int = Time.get_ticks_usec()
	for id: int in ids:
		positions[id] = navigation.point_position(id)
		var others: PackedInt64Array = navigation.point_connections(id)
		for other: int in others:
			# A link to an id that is not a point leads nowhere a bot can stand.
			if other < 0 or other > largest or present[other] == 0:
				continue
			if leave_out_live and live_only.has((id << 32) | other):
				continue
			link_from.append(id)
			link_to.append(other)
	link_count = link_from.size()
	_gates = _gate_table(conditional)
	var gated := PackedInt32Array()
	gated_link_count = _gated_links(conditional, present, gated)
	gather_usec = Time.get_ticks_usec() - gather_started
	# Islands and the escape table come from the permanent links alone.
	var components: Array[PackedInt32Array] = _strong_components(ids, link_from, link_to, largest)
	var island_of: PackedInt32Array = components[0]
	var data: Dictionary = _compute(ids, positions, link_from, link_to, gated, island_of, largest)
	data["escape"] = _escapes(link_from, link_to, island_of, components[1], PackedInt32Array(data["islands"]))
	data["gates"] = _gates.duplicate()
	var built := ExploreCellGraph.new()
	var reason: String = _configure(built, data)
	if not reason.is_empty():
		return reason
	graph = built
	_escape = _escape_table(PackedInt32Array(data["escape"]))
	island_count = graph.island_count()
	if use_cache:
		_save(cache_key, data)
	return ""


## Approximates the fine route length.
static func _crossing_cost(
	anchors: PackedVector3Array, positions: PackedVector3Array, from_id: int, to_id: int,
	node_a: int, node_b: int
) -> float:
	var from_point: Vector3 = positions[from_id]
	var to_point: Vector3 = positions[to_id]
	return anchors[node_a].distance_to(from_point) + from_point.distance_to(to_point) \
			+ to_point.distance_to(anchors[node_b])


func _compute(
	ids: PackedInt64Array, positions: PackedVector3Array, link_from: PackedInt32Array,
	link_to: PackedInt32Array, gated: PackedInt32Array, island_of: PackedInt32Array, largest: int
) -> Dictionary:
	var point_island := PackedInt32Array()
	point_island.resize(largest + 1)
	point_island.fill(-1)
	var point_node := PackedInt32Array()
	point_node.resize(largest + 1)
	point_node.fill(-1)
	# Nodes in the order their first point appears, ids ascending: a deterministic layout.
	var node_of: Dictionary = {}
	var keys := PackedInt32Array()
	var islands := PackedInt32Array()
	var sums := PackedVector3Array()
	var counts := PackedInt32Array()
	for id: int in ids:
		var island: int = island_of[id]
		point_island[id] = island
		var point: Vector3 = positions[id]
		var cell: Vector2i = ExploreCellGraph.cell_key_for(point, cell_size)
		var node_key := Vector3i(cell.x, cell.y, island)
		var node: int = int(node_of.get(node_key, -1))
		if node < 0:
			node = islands.size()
			node_of[node_key] = node
			keys.append(cell.x)
			keys.append(cell.y)
			islands.append(island)
			sums.append(Vector3.ZERO)
			counts.append(0)
		point_node[id] = node
		sums[node] += point
		counts[node] += 1
	# Single precision exactly as `LabCells` computes it, so the lab's anchor and the one Explore
	# walks to are the same point even where two are equally near.
	var count: int = islands.size()
	var centroids := PackedVector3Array()
	centroids.resize(count)
	for node: int in count:
		centroids[node] = sums[node] / float(counts[node])
	var anchor_id := PackedInt32Array()
	anchor_id.resize(count)
	anchor_id.fill(-1)
	var anchor_gap := PackedFloat64Array()
	anchor_gap.resize(count)
	anchor_gap.fill(INF)
	for id: int in ids:
		var node: int = point_node[id]
		var point: Vector3 = positions[id]
		var gap: float = Vector2(point.x - centroids[node].x, point.z - centroids[node].z).length_squared()
		if gap < anchor_gap[node]:
			anchor_gap[node] = gap
			anchor_id[node] = id
	var anchors := PackedVector3Array()
	anchors.resize(count)
	for node: int in count:
		anchors[node] = positions[anchor_id[node]]
	# One edge per ordered node pair and gate, at the cheapest crossing link. The key packs
	# the gate plus one (0 for permanent) over the two node indices.
	var best: Dictionary = {}
	for link: int in link_from.size():
		var from_id: int = link_from[link]
		var to_id: int = link_to[link]
		var node_a: int = point_node[from_id]
		var node_b: int = point_node[to_id]
		# A link out of an island (a drop) is not an edge: nothing that walks it can come back.
		if node_a == node_b or point_island[from_id] != point_island[to_id] or point_island[to_id] < 0:
			continue
		var from_point: Vector3 = positions[from_id]
		var to_point: Vector3 = positions[to_id]
		var cost: float = anchors[node_a].distance_to(from_point) + from_point.distance_to(to_point) \
				+ to_point.distance_to(anchors[node_b])
		var pair: int = (node_a << 24) | node_b
		if not best.has(pair) or float(best[pair]) > cost:
			best[pair] = cost
	# A gated link may join two islands: the way into a vault no permanent link reaches.
	for row: int in gated.size() / 3:
		var from_id: int = gated[row * 3]
		var to_id: int = gated[row * 3 + 1]
		var node_a: int = point_node[from_id]
		var node_b: int = point_node[to_id]
		if node_a == node_b:
			continue
		var cost: float = _crossing_cost(anchors, positions, from_id, to_id, node_a, node_b)
		var pair: int = ((gated[row * 3 + 2] + 1) << 48) | (node_a << 24) | node_b
		if not best.has(pair) or float(best[pair]) > cost:
			best[pair] = cost
	var edge_from := PackedInt32Array()
	var edge_to := PackedInt32Array()
	var edge_cost := PackedFloat64Array()
	var edge_gate := PackedInt32Array()
	for key: Variant in best:
		var pair: int = int(key) & 0xFFFFFFFFFFFF
		# A gated edge no cheaper than the permanent one is never the one to take.
		if (int(key) >> 48) > 0 and best.has(pair) and float(best[pair]) <= float(best[key]):
			continue
		edge_from.append(pair >> 24)
		edge_to.append(pair & 0xFFFFFF)
		edge_cost.append(float(best[key]))
		edge_gate.append((int(key) >> 48) - 1)
	return {
		"cell_size": cell_size, "keys": keys, "islands": islands, "anchors": anchors,
		"edge_from": edge_from, "edge_to": edge_to, "edge_cost": edge_cost,
		"edge_gate": edge_gate, "point_island": point_island,
	}


func _configure(target: ExploreCellGraph, data: Dictionary) -> String:
	var keys := PackedInt32Array(data["keys"])
	var cells: Array[Vector2i] = []
	for index: int in keys.size() >> 1:
		cells.append(Vector2i(keys[index * 2], keys[index * 2 + 1]))
	return target.configure(
		cells, PackedInt32Array(data["islands"]), PackedVector3Array(data["anchors"]),
		PackedInt32Array(data["edge_from"]), PackedInt32Array(data["edge_to"]),
		PackedFloat64Array(data["edge_cost"]), PackedInt32Array(data["point_island"]),
		float(data["cell_size"]), PackedInt32Array(data["edge_gate"])
	)


## Cheap, because a hit must not pass over every link. It samples up to SAMPLE_LIMIT
## points, so it misses a change that keeps every count, the header and every sampled point;
## a re-bake changes the header, which carries the baker's timings.
func _cache_key(navigation: RefCounted, identity: String, ids: PackedInt64Array, conditional: Dictionary) -> String:
	var stride: int = maxi(1, ceili(float(ids.size()) / float(SAMPLE_LIMIT)))
	var digest: int = ids.size()
	for index: int in range(0, ids.size(), stride):
		var id: int = ids[index]
		var point: Vector3 = navigation.point_position(id)
		var others: PackedInt64Array = navigation.point_connections(id)
		digest = (digest * 31 + id) & 0x7FFFFFFF
		digest = (digest * 31 + int(point.x * 16.0)) & 0x7FFFFFFF
		digest = (digest * 31 + int(point.z * 16.0)) & 0x7FFFFFFF
		digest = (digest * 31 + int(point.y * 16.0)) & 0x7FFFFFFF
		digest = (digest * 31 + others.size()) & 0x7FFFFFFF
		if not others.is_empty():
			digest = (digest * 31 + others[0]) & 0x7FFFFFFF
	var links: int = _reported_links(navigation)
	var header: Variant = navigation.get("header")
	var header_hash: int = JSON.stringify(header, "", true).hash() if header is Dictionary else 0
	var label: String = identity
	if label.is_empty():
		label = str(navigation.get("map_id"))
	if label.is_empty() or label == "<null>":
		label = "map"
	return "v%d-%s-c%d-p%d-l%d-h%d-d%d-g%d" % [
		CACHE_VERSION, label.validate_filename(), int(cell_size * 100.0), ids.size(), links,
		header_hash, digest, _conditional_digest(conditional),
	]


static func _conditional_records(navigation: RefCounted) -> Dictionary:
	if not navigation.has_method("conditional_links"):
		return {}
	var records: Dictionary = navigation.conditional_links()
	if (records.get("source", PackedInt32Array()) as PackedInt32Array).is_empty():
		return {}
	return records


## Entities are hashed by name, so a map whose safe is another entity gets another key.
static func _conditional_digest(conditional: Dictionary) -> int:
	if conditional.is_empty():
		return 0
	var digest: int = 17
	for field: String in ["source", "target", "bidirectional", "condition", "permanent"]:
		digest = (digest * 31 + hash(conditional[field])) & 0x7FFFFFFF
	for entities: Variant in conditional["conditions"] as Array:
		digest = (digest * 31 + "|".join(entities as PackedStringArray).hash()) & 0x7FFFFFFF
	return digest


static func _gate_table(conditional: Dictionary) -> Array[PackedStringArray]:
	var table: Array[PackedStringArray] = []
	if conditional.is_empty():
		return table
	for entities: Variant in conditional["conditions"] as Array:
		table.append(PackedStringArray(entities as PackedStringArray))
	return table


## The directed edges a record gives that are not also permanent, keyed source << 32 | target.
static func _record_only_edges(conditional: Dictionary) -> Dictionary:
	var only: Dictionary = {}
	var source := PackedInt32Array(conditional["source"])
	var target := PackedInt32Array(conditional["target"])
	var both := PackedByteArray(conditional["bidirectional"])
	var permanent := PackedByteArray(conditional["permanent"])
	for row: int in source.size():
		if (permanent[row] & 1) == 0:
			only[(source[row] << 32) | target[row]] = true
		if both[row] != 0 and (permanent[row] & 2) == 0:
			only[(target[row] << 32) | source[row]] = true
	return only


## Appends the links only a condition gives to `rows` as (source, target, gate) and returns
## how many.
static func _gated_links(conditional: Dictionary, present: PackedByteArray, rows: PackedInt32Array) -> int:
	if conditional.is_empty():
		return 0
	var source := PackedInt32Array(conditional["source"])
	var target := PackedInt32Array(conditional["target"])
	var both := PackedByteArray(conditional["bidirectional"])
	var condition := PackedInt32Array(conditional["condition"])
	var permanent := PackedByteArray(conditional["permanent"])
	var added: int = 0
	for row: int in source.size():
		var from_id: int = source[row]
		var to_id: int = target[row]
		if from_id < 0 or to_id < 0 or from_id >= present.size() or to_id >= present.size() \
				or present[from_id] == 0 or present[to_id] == 0:
			continue
		if (permanent[row] & 1) == 0:
			rows.append(from_id)
			rows.append(to_id)
			rows.append(condition[row])
			added += 1
		if both[row] != 0 and (permanent[row] & 2) == 0:
			rows.append(to_id)
			rows.append(from_id)
			rows.append(condition[row])
			added += 1
	return added


static func _reported_links(navigation: RefCounted) -> int:
	var reported: Variant = navigation.get("edge_count")
	return int(reported) if reported != null else 0


func _cache_path(key: String) -> String:
	return "%s/%s.dat" % [CACHE_DIRECTORY, key]


func _save(key: String, data: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(CACHE_DIRECTORY)
	var file := FileAccess.open(_cache_path(key), FileAccess.WRITE)
	if file == null:
		push_warning("explore cell cache could not be written: %d" % FileAccess.get_open_error())
		return
	TaggedFile.write_header(file, CACHE_MAGIC, CACHE_VERSION)
	file.store_var(data, false)
	file.close()


func _load(key: String) -> ExploreCellGraph:
	if not FileAccess.file_exists(_cache_path(key)):
		return null
	var file := FileAccess.open(_cache_path(key), FileAccess.READ)
	if file == null:
		return null
	if not str(TaggedFile.read_header(file, CACHE_MAGIC, CACHE_VERSION)["refusal"]).is_empty():
		file.close()
		return null
	var stored: Variant = file.get_var(false)
	file.close()
	if not stored is Dictionary:
		return null
	var data: Dictionary = stored
	for field: String in ["cell_size", "keys", "islands", "anchors", "edge_from", "edge_to", "edge_cost", "edge_gate", "point_island", "escape", "gates"]:
		if not data.has(field):
			return null
	var loaded := ExploreCellGraph.new()
	if not _configure(loaded, data).is_empty():
		return null
	if not data["gates"] is Array:
		return null
	var gates: Array[PackedStringArray] = []
	for entities: Variant in data["gates"] as Array:
		if not entities is PackedStringArray:
			return null
		gates.append(entities as PackedStringArray)
	_gates = gates
	_escape = _escape_table(PackedInt32Array(data["escape"]))
	return loaded


## Tarjan, iterative: the graphs run to 80 000 points, too deep for recursion. Returns per
## point id the lowest id of its component (-1 for a non-point), and the component's completion
## rank; a link between two components always runs from the higher rank to the lower.
static func _strong_components(
	ids: PackedInt64Array, link_from: PackedInt32Array, link_to: PackedInt32Array, largest: int
) -> Array[PackedInt32Array]:
	var size: int = largest + 1
	var start := PackedInt32Array()
	start.resize(size + 1)
	for link: int in link_from.size():
		start[link_from[link] + 1] += 1
	for index: int in size:
		start[index + 1] += start[index]
	var fill: PackedInt32Array = start.duplicate()
	var targets := PackedInt32Array()
	targets.resize(link_to.size())
	for link: int in link_from.size():
		var slot: int = fill[link_from[link]]
		fill[link_from[link]] = slot + 1
		targets[slot] = link_to[link]
	# order: the visit number of a point, -1 before it is reached. low: the lowest visit number
	# reachable from its subtree. cursor: the next link of a point still to be read.
	var order := PackedInt32Array()
	order.resize(size)
	order.fill(-1)
	var low := PackedInt32Array()
	low.resize(size)
	var cursor: PackedInt32Array = start.duplicate()
	var on_stack := PackedByteArray()
	on_stack.resize(size)
	var label := PackedInt32Array()
	label.resize(size)
	label.fill(-1)
	var rank := PackedInt32Array()
	rank.resize(size)
	var completed: int = 0
	var stack := PackedInt32Array()
	var walk := PackedInt32Array()
	var visits: int = 0
	for root: int in ids:
		if order[root] >= 0:
			continue
		order[root] = visits
		low[root] = visits
		visits += 1
		stack.append(root)
		on_stack[root] = 1
		walk.append(root)
		while not walk.is_empty():
			var point: int = walk[walk.size() - 1]
			if cursor[point] < start[point + 1]:
				var other: int = targets[cursor[point]]
				cursor[point] += 1
				if order[other] < 0:
					order[other] = visits
					low[other] = visits
					visits += 1
					stack.append(other)
					on_stack[other] = 1
					walk.append(other)
				elif on_stack[other] == 1:
					low[point] = mini(low[point], order[other])
				continue
			walk.resize(walk.size() - 1)
			if not walk.is_empty():
				var parent: int = walk[walk.size() - 1]
				low[parent] = mini(low[parent], low[point])
			if low[point] != order[point]:
				continue
			# `point` is the root of a component: it and everything above it on the stack.
			var first: int = stack.size() - 1
			while stack[first] != point:
				first -= 1
			var lowest: int = point
			for slot: int in range(first, stack.size()):
				lowest = mini(lowest, stack[slot])
			for slot: int in range(first, stack.size()):
				label[stack[slot]] = lowest
				rank[stack[slot]] = completed
				on_stack[stack[slot]] = 0
			completed += 1
			stack.resize(first)
	var result: Array[PackedInt32Array] = [label, rank]
	return result


## Flat pairs (island, the largest island reachable from it), for islands with a strictly larger
## one. Links are read in completion rank, so every island a link leads to has its answer first.
## Permanent links only: a link that waits on a safe is no way out until it breaks.
static func _escapes(
	link_from: PackedInt32Array, link_to: PackedInt32Array, island_of: PackedInt32Array,
	rank: PackedInt32Array, node_islands: PackedInt32Array
) -> PackedInt32Array:
	var cells: Dictionary = {}
	for island: int in node_islands:
		cells[island] = int(cells.get(island, 0)) + 1
	var order := PackedInt64Array()
	for link: int in link_from.size():
		if island_of[link_from[link]] != island_of[link_to[link]]:
			order.append((int(rank[link_from[link]]) << 32) | link)
	order.sort()
	var best: Dictionary = {}
	for key: int in order:
		var link: int = key & 0xFFFFFFFF
		var from_island: int = island_of[link_from[link]]
		var to_island: int = island_of[link_to[link]]
		var candidate: int = int(best.get(to_island, to_island))
		var current: int = int(best.get(from_island, from_island))
		if int(cells.get(candidate, 0)) > int(cells.get(current, 0)):
			best[from_island] = candidate
	var pairs := PackedInt32Array()
	var islands: Array = best.keys()
	islands.sort()
	for island: Variant in islands:
		pairs.append(int(island))
		pairs.append(int(best[island]))
	return pairs


static func _escape_table(pairs: PackedInt32Array) -> Dictionary:
	var table: Dictionary = {}
	for index: int in pairs.size() >> 1:
		table[pairs[index * 2]] = pairs[index * 2 + 1]
	return table
