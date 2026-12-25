extends RefCounted
## Where a Bank Robbery robber's goals are chosen, from the arguments only. The director supplies the facts, the
## islands and the routes.


## A pedestal target `{index, point, gap}`, `gap` the squared flat distance from `here`.
static func pedestal_target(index: int, point: Vector3, here: Vector3) -> Dictionary:
	return {"index": index, "point": point, "gap": Vector2(point.x - here.x, point.z - here.z).length_squared()}


static func sort_nearest_first(targets: Array[Dictionary]) -> void:
	targets.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.gap) < float(b.gap) or (float(a.gap) == float(b.gap) and int(a.index) < int(b.index)))


static func put_first(targets: Array[Dictionary], point: Vector3) -> void:
	for index: int in targets.size():
		if (targets[index].point as Vector3) == point:
			targets.push_front(targets.pop_at(index))
			return


## A key is the point offered, which a retry may have nudged by `nudge_m`.
static func is_blocked(blocked: Dictionary, point: Vector3, nudge_m: float) -> bool:
	if blocked.has(point):
		return true
	for key: Variant in blocked:
		if (key as Vector3).distance_to(point) <= nudge_m * 2.0:
			return true
	return false


static func open_points(points: Array[Vector3], blocked: Dictionary, nudge_m: float) -> Array[Vector3]:
	var open: Array[Vector3] = []
	for point: Vector3 in points:
		if not is_blocked(blocked, point, nudge_m):
			open.append(point)
	return open


## The open point of `points` nearest `here` on the flat, the first of equals; INF when none is open.
static func nearest_open(points: Array[Vector3], blocked: Dictionary, here: Vector3, nudge_m: float) -> Vector3:
	var best: Vector3 = Vector3.INF
	var best_gap: float = INF
	for point: Vector3 in points:
		if is_blocked(blocked, point, nudge_m):
			continue
		var gap: float = Vector2(point.x - here.x, point.z - here.z).length_squared()
		if gap < best_gap:
			best_gap = gap
			best = point
	return best


## `point`, moved `nudge_m` along x when it repeats `last`, the goal that is no longer offered.
static func nudged(point: Vector3, last: Vector3, offered: bool, nudge_m: float) -> Vector3:
	var at: Vector3 = point
	if last.is_finite() and at == last and not offered:
		at.x += nudge_m
	return at


## `point` moved onto the sphere of `keep_out_m` round `centre` when inside it, straight out on the flat (+x when
## `point` is above or below `centre`), at its own height.
static func out_of_blast(point: Vector3, centre: Vector3, keep_out_m: float) -> Vector3:
	if point.distance_to(centre) >= keep_out_m:
		return point
	var away: Vector3 = Vector3(point.x - centre.x, 0.0, point.z - centre.z)
	if away.length() < 0.01:
		away = Vector3.RIGHT
	var flat: float = sqrt(maxf(keep_out_m * keep_out_m - (point.y - centre.y) * (point.y - centre.y), 0.0))
	return Vector3(centre.x, point.y, centre.z) + away.normalized() * flat
