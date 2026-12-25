extends RefCounted
## The Bank Robbery robbers' nearest-first picks on plain points, built from the arguments only.

const TeamPositions = preload("res://scripts/domain/ai/team_positions.gd")


## Flat gaps; a tie goes to the lesser id, so the pick does not hang on the candidates' order.
static func nearest_teammate(candidates: Array[String], positions: TeamPositions, target: Vector3) -> String:
	var best: String = ""
	var best_gap: float = INF
	for other: String in candidates:
		var seen: Dictionary = positions.latest(other)
		if seen.is_empty():
			continue
		var at: Vector3 = seen.position
		var gap: float = Vector2(at.x - target.x, at.z - target.z).length()
		if gap < best_gap or (is_equal_approx(gap, best_gap) and other < best):
			best_gap = gap
			best = other
	return best


## The first node of the least flat gap, -1 for none.
static func nearest_node(nodes: Array[Vector3], here: Vector3) -> int:
	var nearest: float = INF
	var at: int = -1
	for index: int in nodes.size():
		var node: Vector3 = nodes[index]
		var gap: float = Vector2(node.x - here.x, node.z - here.z).length_squared()
		if gap < nearest:
			nearest = gap
			at = index
	return at


## The first `count` nodes, or `centre` alone for a zone with none.
static func zone_candidates(nodes: Array[Vector3], centre: Vector3, count: int) -> Array[Vector3]:
	var candidates: Array[Vector3] = []
	for index: int in mini(count, nodes.size()):
		candidates.append(nodes[index])
	if candidates.is_empty():
		candidates.append(centre)
	return candidates


## `[{goal, key}]`, sorted in place, to the goals, least key first.
static func goals_by_key(ranked: Array[Dictionary]) -> Array[Vector3]:
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.key) < float(b.key))
	var out: Array[Vector3] = []
	for entry: Dictionary in ranked:
		out.append(entry.goal as Vector3)
	return out
