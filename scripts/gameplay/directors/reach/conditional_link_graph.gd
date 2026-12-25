# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## A navigation's conditional records as a graph between parts (base islands, or directed components): part ->
## Array[Vector2i] (x the part a record leads to, y its condition), deduplicated, sorted by `edge_before`, a record whose
## two ends share a part left out. `entities[condition]` are the entity ids that must ALL be broken for it.


## `part_of`: waypoint -> part. Both ways for a bidirectional record; with `honour_permanent` a direction the permanent
## links already hold is left out, being a free move.
static func build(nav: Object, part_of: PackedInt32Array, honour_permanent: bool) -> Dictionary:
	var edges: Dictionary = {}
	var entities: Array[PackedStringArray] = []
	var out: Dictionary = {"edges": edges, "entities": entities}
	if not nav.has_method(&"conditional_links"):
		return out
	var links: Dictionary = nav.call(&"conditional_links") as Dictionary
	for names: Variant in links.get("conditions", []) as Array:
		entities.append(PackedStringArray(names))
	var source: PackedInt32Array = links.get("source", PackedInt32Array()) as PackedInt32Array
	var target: PackedInt32Array = links.get("target", PackedInt32Array()) as PackedInt32Array
	var both: PackedByteArray = links.get("bidirectional", PackedByteArray()) as PackedByteArray
	var condition: PackedInt32Array = links.get("condition", PackedInt32Array()) as PackedInt32Array
	var permanent: PackedByteArray = links.get("permanent", PackedByteArray()) as PackedByteArray if honour_permanent else PackedByteArray()
	var seen: Dictionary = {}
	for record: int in mini(mini(source.size(), target.size()), mini(both.size(), condition.size())):
		var a: int = source[record]
		var b: int = target[record]
		var c: int = condition[record]
		if a < 0 or b < 0 or a >= part_of.size() or b >= part_of.size() or c < 0 or c >= entities.size():
			continue
		var flags: int = permanent[record] if record < permanent.size() else 0
		if (flags & 1) == 0:
			_add(edges, part_of[a], part_of[b], c, seen)
		if both[record] != 0 and (flags & 2) == 0:
			_add(edges, part_of[b], part_of[a], c, seen)
	for part: Variant in edges:
		(edges[part] as Array[Vector2i]).sort_custom(edge_before)
	return out


## By the part led to, then by condition.
static func edge_before(a: Vector2i, b: Vector2i) -> bool:
	return a.x < b.x or (a.x == b.x and a.y < b.y)


static func _add(edges: Dictionary, from: int, to: int, condition: int, seen: Dictionary) -> void:
	if from == to:
		return
	var key := Vector3i(from, to, condition)
	if seen.has(key):
		return
	seen[key] = true
	if not edges.has(from):
		edges[from] = [] as Array[Vector2i]
	(edges[from] as Array[Vector2i]).append(Vector2i(to, condition))
