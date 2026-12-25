# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Reachability over the navigation's undirected islands (`_island`) and their roots as they are now (`_root_of`: an
## enabled conditional record merges two islands, so it counts a one-way drop as a join). A port invention.
## Every call is given the navigation, which the directors read afresh each time. See `nav_reach.gd`.

const Graph = preload("res://scripts/gameplay/directors/reach/conditional_link_graph.gd")

var settle_ms: int = 0
## Point key -> the island of a map place's nearest waypoint (-1 when unknown).
var islands: Dictionary = {}
## Point key -> the nearest waypoint (-1 for none), filled for the navigation `waypoints_nav_id` while its broken set
## was `waypoints_broken`; `waypoints_changed_frame` is the physics frame that set last changed at.
var waypoints: Dictionary = {}
var waypoints_nav_id: int = 0
var waypoints_broken := PackedByteArray()
var waypoints_changed_frame: int = -1000000
## The conditional graph over base islands (`Graph.build`), for the navigation whose instance id is `cond_nav_id`.
var cond_nav_id: int = 0
var cond_edges: Dictionary = {}
var cond_entities: Array[PackedStringArray] = []


func _init(settle: int = 0) -> void:
	settle_ms = settle


static func available(nav: Object) -> bool:
	return nav != null and nav.has_method(&"nearest_route_point") and nav.has_method(&"_root_of") and nav.get("_island") is PackedInt32Array


static func settle_frames(settle: int) -> int:
	return maxi(1, ceili(float(settle) * float(Engine.physics_ticks_per_second) / 1000.0))


static func point_key(point: Vector3) -> Vector3i:
	return Vector3i(roundi(point.x * 8.0), roundi(point.y * 8.0), roundi(point.z * 8.0))


## Takes over `other`'s caches, so that a switch of model alone forgets nothing.
func adopt(other: Object) -> void:
	islands = other.get("islands") as Dictionary
	waypoints = other.get("waypoints") as Dictionary
	waypoints_nav_id = int(other.get("waypoints_nav_id"))
	waypoints_broken = other.get("waypoints_broken") as PackedByteArray
	waypoints_changed_frame = int(other.get("waypoints_changed_frame"))
	cond_nav_id = int(other.get("cond_nav_id"))
	cond_edges = other.get("cond_edges") as Dictionary
	cond_entities = other.get("cond_entities") as Array[PackedStringArray]


## A new round. The island answers outlive it.
func forget_round() -> void:
	pass


## The points of `points` on the same island root as `from`, in order; every point when the navigation has no islands or
## `from` is off the graph.
func joined(nav: Object, from: Vector3, points: Array[Vector3]) -> Array[Vector3]:
	if nav == null or points.is_empty() or not available(nav):
		return points
	if nav.has_method(&"sync_conditional"):
		nav.call(&"sync_conditional")
	var here: int = island_at(nav, from, false)
	if here < 0:
		return points
	var out: Array[Vector3] = []
	for point: Vector3 in points:
		# A place the navigation cannot start a route from (a node inside a closet) is not one a bot can walk to.
		var there: int = island_at(nav, point, true)
		if there >= 0 and int(nav.call(&"_root_of", there)) == int(nav.call(&"_root_of", here)):
			out.append(point)
	return out


## The island of the waypoint nearest `point`, or -1. A map place (`keep`) is asked of `nearest_place_point` when the
## navigation has it and its answer is kept; the bot's own position is asked of `nearest_route_point`.
func island_at(nav: Object, point: Vector3, keep: bool) -> int:
	var key: Vector3i = point_key(point)
	if keep and islands.has(key):
		return int(islands[key])
	var out: int = -1
	var id: int = int(nav.call(&"nearest_place_point" if keep and nav.has_method(&"nearest_place_point") else &"nearest_route_point", point))
	var island_of: PackedInt32Array = nav.get("_island") as PackedInt32Array
	if id >= 0 and id < island_of.size():
		out = island_of[id]
	if keep:
		islands[key] = out
	return out


## The waypoint nearest `point` a route would start at, or -1, looked up as `island_at` does. A map place's answer is
## kept until the navigation's broken set changes; that lookup tests live collision, which may lag the broken flag, so a
## -1 read within `settle_ms` of the last change is not kept.
func waypoint_at(nav: Object, point: Vector3, keep: bool) -> int:
	_waypoints_refresh(nav)
	var key: Vector3i = point_key(point)
	if keep and waypoints.has(key):
		return int(waypoints[key])
	var id: int = int(nav.call(&"nearest_place_point" if keep and nav.has_method(&"nearest_place_point") else &"nearest_route_point", point))
	if keep and (id >= 0 or Engine.get_physics_frames() - waypoints_changed_frame >= settle_frames(settle_ms)):
		waypoints[key] = id
	return id


## Drops both point caches when they were filled for another navigation or under another broken set (`_entity_broken`,
## which changes exactly when a breakable the graph knows breaks, respawns or is put back by a round reset).
func _waypoints_refresh(nav: Object) -> void:
	var instance: int = nav.get_instance_id()
	var raw: Variant = nav.get("_entity_broken")
	var broken: PackedByteArray = raw as PackedByteArray if raw is PackedByteArray else PackedByteArray()
	if instance == waypoints_nav_id and broken == waypoints_broken:
		return
	if instance == waypoints_nav_id:
		waypoints_changed_frame = Engine.get_physics_frames()
	waypoints_nav_id = instance
	waypoints_broken = broken.duplicate()
	waypoints.clear()
	islands.clear()


## The breakables a bot at `from` should break first so that one of `stands` (none joined to it) comes onto its part,
## or []. `why` gets the trace's `conditional` outcome ("named", "no_islands", "no_links", "bot_off_graph",
## "stands_off_graph", "destroy_missing", "no_path") when it has a "trace" key.
func blockers(nav: Object, from: Vector3, stands: Array[Vector3], destroy: Object, why: Dictionary) -> Array[String]:
	if not available(nav):
		var none: Array[String] = []
		note(why, "no_islands", none)
		return none
	return _island_blockers(nav, from, stands, destroy, why)


## Breadth first over the island roots as they are now, from the bot's root along the conditional records in the
## graph's order, to the first root that holds a stand; the answer is the condition of the FIRST hop, the one on the
## bot's side. A record whose condition already holds has merged its islands and is a self-loop here.
func _island_blockers(nav: Object, from: Vector3, stands: Array[Vector3], destroy: Object, why: Dictionary) -> Array[String]:
	var out: Array[String] = []
	_island_graph(nav)
	if cond_edges.is_empty():
		note(why, "no_links", out)
		return out
	var here: int = island_at(nav, from, false)
	if here < 0:
		note(why, "bot_off_graph", out)
		return out
	var start: int = int(nav.call(&"_root_of", here))
	var goals: Dictionary = {}
	for stand: Vector3 in stands:
		var there: int = island_at(nav, stand, true)
		if there >= 0:
			goals[int(nav.call(&"_root_of", there))] = true
	goals.erase(start)
	if goals.is_empty():
		note(why, "stands_off_graph", out)
		return out
	if destroy == null:
		note(why, "destroy_missing", out)
		return out
	var roots: Dictionary = {}
	var adjacency: Dictionary = {}
	for island: Variant in cond_edges:
		var root_from: int = _root(nav, int(island), roots)
		for edge: Vector2i in cond_edges[island] as Array[Vector2i]:
			var root_to: int = _root(nav, edge.x, roots)
			if root_to == root_from:
				continue
			if not adjacency.has(root_from):
				adjacency[root_from] = [] as Array[Vector2i]
			(adjacency[root_from] as Array[Vector2i]).append(Vector2i(root_to, edge.y))
	for root: Variant in adjacency:
		(adjacency[root] as Array[Vector2i]).sort_custom(Graph.edge_before)
	# `parent[root]` is (the root it was reached from, the condition of that hop).
	var named: Dictionary = {}
	var parent: Dictionary = {start: Vector2i(-1, -1)}
	var queue: Array[int] = [start]
	var head: int = 0
	var found: int = -1
	while head < queue.size() and found < 0:
		var at: int = queue[head]
		head += 1
		for edge: Vector2i in adjacency.get(at, [] as Array[Vector2i]) as Array[Vector2i]:
			if parent.has(edge.x) or named_by(nav, destroy, edge.y, named).is_empty():
				continue
			parent[edge.x] = Vector2i(at, edge.y)
			if goals.has(edge.x):
				found = edge.x
				break
			queue.append(edge.x)
	if found < 0:
		note(why, "no_path", out)
		return out
	var hop: Vector2i = parent[found]
	while hop.x != start:
		hop = parent[hop.x]
	out = (named_by(nav, destroy, hop.y, named) as Array[String]).duplicate()
	note(why, "named", out)
	return out


## Built once per navigation object: the records do not depend on which entities are broken.
func _island_graph(nav: Object) -> void:
	var instance: int = nav.get_instance_id()
	if instance == cond_nav_id:
		return
	cond_nav_id = instance
	var built: Dictionary = Graph.build(nav, nav.get("_island") as PackedInt32Array, false)
	cond_edges = built.edges as Dictionary
	cond_entities = built.entities as Array[PackedStringArray]


func _root(nav: Object, island: int, roots: Dictionary) -> int:
	if not roots.has(island):
		roots[island] = int(nav.call(&"_root_of", island))
	return int(roots[island])


## The entities of `condition` Destroy is to break, kept in `named` for the call: those still standing, or [] when the
## condition cannot be opened (an entity still standing that `target_info` does not know, or none left).
func named_by(nav: Object, destroy: Object, condition: int, named: Dictionary) -> Array[String]:
	if named.has(condition):
		return named[condition] as Array[String]
	var out: Array[String] = []
	var asks_nav: bool = nav.has_method(&"is_entity_broken")
	for entity: String in cond_entities[condition]:
		if asks_nav and bool(nav.call(&"is_entity_broken", entity)):
			continue
		var info: Dictionary = destroy.call("target_info", entity) as Dictionary
		if info.is_empty():
			out = []
			break
		if bool(info.get("broken", false)):
			continue
		out.append(entity)
	named[condition] = out
	return out


static func note(why: Dictionary, outcome: String, named: Array[String]) -> void:
	if not why.has("trace"):
		return
	why["conditional"] = outcome
	if not named.is_empty():
		why["blockers_from"] = "conditional"
		why["conditional_blockers"] = named.duplicate()
