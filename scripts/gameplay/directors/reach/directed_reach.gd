# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/gameplay/directors/reach/island_reach.gd"
## Port-specific navigation follows permanent directed components plus currently enabled
## links. A one-way drop cannot establish a return path. Without component labels,
## use cached island roots.

## The conditional graph over directed components, for the navigation whose instance id is `dcond_nav_id`.
var dcond_nav_id: int = 0
var dcond_edges: Dictionary = {}


static func has_labels(nav: Object) -> bool:
	if nav == null or not nav.has_method(&"_label_refresh") or not nav.has_method(&"_label_reach_of") or not nav.get("_label_live") is Array:
		return false
	var labels: Variant = nav.get("_label_of")
	return labels is PackedInt32Array and not (labels as PackedInt32Array).is_empty()


## No answer read in the last round outlives it: the round reset puts every breakable back.
func forget_round() -> void:
	islands.clear()
	waypoints.clear()


## The points of `points` whose nearest waypoint's component lies in the live reach of the bot's, in order. The bot's
## way back is not asked. A bot off the graph keeps every point.
func joined(nav: Object, from: Vector3, points: Array[Vector3]) -> Array[Vector3]:
	if nav == null or points.is_empty() or not available(nav):
		return points
	if nav.has_method(&"sync_conditional"):
		nav.call(&"sync_conditional")
	var here: int = waypoint_at(nav, from, false)
	var out: Array[Vector3] = []
	if not has_labels(nav):
		var island_of: PackedInt32Array = nav.get("_island") as PackedInt32Array
		if here < 0 or here >= island_of.size():
			return points
		var home: int = int(nav.call(&"_root_of", island_of[here]))
		for point: Vector3 in points:
			var there: int = island_at(nav, point, true)
			if there >= 0 and int(nav.call(&"_root_of", there)) == home:
				out.append(point)
		return out
	var labels: PackedInt32Array = nav.get("_label_of") as PackedInt32Array
	if here < 0 or here >= labels.size():
		return points
	nav.call(&"_label_refresh")
	var reach: PackedInt32Array = (nav.call(&"_label_reach_of", labels[here]) as Array)[0] as PackedInt32Array
	for point: Vector3 in points:
		var id: int = waypoint_at(nav, point, true)
		if id >= 0 and id < labels.size() and reach.has(labels[id]):
			out.append(point)
	return out


func island_at(nav: Object, point: Vector3, keep: bool) -> int:
	var at: int = waypoint_at(nav, point, keep)
	var island_of: PackedInt32Array = nav.get("_island") as PackedInt32Array
	return island_of[at] if at >= 0 and at < island_of.size() else -1


func blockers(nav: Object, from: Vector3, stands: Array[Vector3], destroy: Object, why: Dictionary) -> Array[String]:
	if available(nav) and has_labels(nav):
		return _directed_blockers(nav, from, stands, destroy, why)
	return super(nav, from, stands, destroy, why)


## The island search's answers and `why` reasons, over directed components, layer by layer from the bot's: a layer is
## first closed under the free moves (`_label_live`: the permanent links and the conditional links enabled now) in the
## order they are met, and looked in for a stand's component (not layer 0, which `joined` has refused); then every costed
## move out of it (a conditional record `named_by` can open) to a component not met yet makes the next layer. The answer
## is the condition of the first costed hop on the way to the first stand met. A pocket only left by links is in no layer.
func _directed_blockers(nav: Object, from: Vector3, stands: Array[Vector3], destroy: Object, why: Dictionary) -> Array[String]:
	var out: Array[String] = []
	if nav.has_method(&"sync_conditional"):
		nav.call(&"sync_conditional")
	_island_graph(nav)
	_directed_graph(nav)
	if dcond_edges.is_empty():
		note(why, "no_links", out)
		return out
	var labels: PackedInt32Array = nav.get("_label_of") as PackedInt32Array
	var here: int = waypoint_at(nav, from, false)
	if here < 0 or here >= labels.size():
		note(why, "bot_off_graph", out)
		return out
	var start: int = labels[here]
	var goals: Dictionary = {}
	for stand: Vector3 in stands:
		var id: int = waypoint_at(nav, stand, true)
		if id >= 0 and id < labels.size():
			goals[labels[id]] = true
	goals.erase(start)
	if goals.is_empty():
		note(why, "stands_off_graph", out)
		return out
	if destroy == null:
		note(why, "destroy_missing", out)
		return out
	nav.call(&"_label_refresh")
	var live: Array = nav.get("_label_live") as Array
	# level[c]: the costed moves to component c (-1 not met); first[c]: the condition of the first of them.
	var level := PackedInt32Array()
	level.resize(live.size())
	level.fill(-1)
	var first := PackedInt32Array()
	first.resize(live.size())
	first.fill(-1)
	level[start] = 0
	var layer := PackedInt32Array([start])
	var depth: int = 0
	var found: int = -1
	var named: Dictionary = {}
	while not layer.is_empty():
		var head: int = 0
		while head < layer.size():
			var at: int = layer[head]
			head += 1
			for next: int in live[at] as PackedInt32Array:
				if level[next] < 0:
					level[next] = depth
					first[next] = first[at]
					layer.append(next)
		if depth > 0:
			for component: int in layer:
				if goals.has(component):
					found = component
					break
			if found >= 0:
				break
		var costed := PackedInt32Array()
		for at: int in layer:
			for edge: Vector2i in dcond_edges.get(at, [] as Array[Vector2i]) as Array[Vector2i]:
				if level[edge.x] >= 0 or named_by(nav, destroy, edge.y, named).is_empty():
					continue
				level[edge.x] = depth + 1
				first[edge.x] = edge.y if depth == 0 else first[at]
				costed.append(edge.x)
		layer = costed
		depth += 1
	if found < 0:
		note(why, "no_path", out)
		return out
	out = (named_by(nav, destroy, first[found], named) as Array[String]).duplicate()
	note(why, "named", out)
	return out


func _directed_graph(nav: Object) -> void:
	var instance: int = nav.get_instance_id()
	if instance == dcond_nav_id:
		return
	dcond_nav_id = instance
	dcond_edges = Graph.build(nav, nav.get("_label_of") as PackedInt32Array, true).edges as Dictionary
