extends RefCounted
## The arithmetic of a Destroy throwing-spot search: which points a throw reaches, the order they are tested in, and
## the records its trace keeps. It reads only its arguments; the director asks the graph and the physics.

const ThrowArc = preload("res://scripts/domain/ai/throw_arc.gd")


## The points `min_m` to `max_m` flat from `centre` that a stick thrown from `eye_height` above them reaches with a
## metre to spare.
static func in_band(candidates: Array[Vector3], centre: Vector3, eye_height: float, gravity: float, min_m: float, max_m: float) -> Array[Vector3]:
	var usable: Array[Vector3] = []
	for point: Vector3 in candidates:
		var range_m: float = Vector2(point.x - centre.x, point.z - centre.z).length()
		var height: float = centre.y - (point.y + eye_height)
		if range_m >= min_m and range_m <= minf(max_m, ThrowArc.max_range_m(height, gravity) - 1.0):
			usable.append(point)
	return usable


## Indices of `points`, nearest `here` first, equal distances in index order so the answer is deterministic.
static func nearest_order(here: Vector3, points: Array[Vector3]) -> Array[int]:
	var order: Array[int] = []
	for index: int in points.size():
		order.append(index)
	order.sort_custom(func(a: int, b: int) -> bool:
		var da: float = here.distance_squared_to(points[a])
		var db: float = here.distance_squared_to(points[b])
		return da < db or (da == db and a < b))
	return order


## How many of `points` are not in `known`; a point repeated in `points` counts each time.
static func count_new(points: Array[Vector3], known: Array[Vector3]) -> int:
	var seen: Dictionary = {}
	for point: Vector3 in known:
		seen[point] = true
	var added: int = 0
	for point: Vector3 in points:
		if not seen.has(point):
			added += 1
	return added


static func failure(point: Vector3, high: bool, solved: bool, why: Dictionary) -> Dictionary:
	var out: Dictionary = {"point": snap(point), "high": high, "why": "blocked" if solved else "no_solution"}
	if solved and why.has("hit"):
		out["hit"] = snap(why.hit as Vector3)
		out["segment"] = int(why.segment)
	if solved and why.has("strict"):
		out["reason"] = str(why.strict)
	return out


static func snap(point: Vector3) -> Vector3:
	return Vector3(snappedf(point.x, 0.1), snappedf(point.y, 0.1), snappedf(point.z, 0.1))
