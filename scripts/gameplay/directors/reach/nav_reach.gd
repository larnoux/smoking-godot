# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Answers reachability for robbery and destruction. Without island data all points join.
## Escape and exit queries always use directed labels, even under the island model.

const IslandReach = preload("res://scripts/gameplay/directors/reach/island_reach.gd")
const DirectedReach = preload("res://scripts/gameplay/directors/reach/directed_reach.gd")


static func make(directed: bool, settle_ms: int) -> IslandReach:
	return DirectedReach.new(settle_ms) if directed else IslandReach.new(settle_ms)


static func has_labels(nav: Object) -> bool:
	return DirectedReach.has_labels(nav)


## Brings the live reach up to the conditional links enabled now.
static func refresh_labels(nav: Object) -> void:
	nav.call(&"_label_refresh")


## The directed component of waypoint `point_id`, or -1 when it has none.
static func label_of_point(nav: Object, point_id: int) -> int:
	var labels: PackedInt32Array = nav.get("_label_of") as PackedInt32Array
	return labels[point_id] if point_id >= 0 and point_id < labels.size() else -1


## The components of `point_ids` below the label count, as a set.
static func labels_of(nav: Object, point_ids: PackedInt32Array) -> Dictionary:
	var labels: PackedInt32Array = nav.get("_label_of") as PackedInt32Array
	var out: Dictionary = {}
	for id: int in point_ids:
		if id < labels.size():
			out[labels[id]] = true
	return out


## The components the component of waypoint `point_id` reaches, itself first, over the live links as last refreshed.
static func reach_of_point(nav: Object, point_id: int) -> PackedInt32Array:
	return (nav.call(&"_label_reach_of", label_of_point(nav, point_id)) as Array)[0] as PackedInt32Array


## For each of `point_ids`, 1 when it lies in the graph's largest directed component (over the permanent links), else 0;
## empty when the navigation keeps no labels.
static func main_component_flags(nav: Object, point_ids: PackedInt32Array) -> PackedByteArray:
	var out := PackedByteArray()
	var labels: Variant = nav.get("_label_of") if nav != null else null
	var starts: Variant = nav.get("_label_start") if nav != null else null
	if labels is PackedInt32Array and starts is PackedInt32Array and not (labels as PackedInt32Array).is_empty():
		var of: PackedInt32Array = labels
		var start: PackedInt32Array = starts
		var main: int = -1
		var most: int = 0
		for label: int in start.size() - 1:
			if start[label + 1] - start[label] > most:
				most = start[label + 1] - start[label]
				main = label
		for id: int in point_ids:
			out.append(1 if id >= 0 and id < of.size() and of[id] == main else 0)
	return out


## The island-root lookup of a navigation, or null when it keeps no islands.
static func island_parts(nav: Object) -> IslandParts:
	return IslandParts.new(nav) if IslandReach.available(nav) else null


class IslandParts:
	extends RefCounted
	var _nav: Object
	var _islands: PackedInt32Array
	var _roots: Dictionary = {}

	func _init(nav: Object) -> void:
		_nav = nav
		_islands = nav.get("_island") as PackedInt32Array

	## The island root of waypoint `point_id`, or -1 when it has no island.
	func of_point(point_id: int) -> int:
		if point_id < 0 or point_id >= _islands.size():
			return -1
		var island: int = _islands[point_id]
		if not _roots.has(island):
			_roots[island] = int(_nav.call(&"_root_of", island))
		return int(_roots[island])
