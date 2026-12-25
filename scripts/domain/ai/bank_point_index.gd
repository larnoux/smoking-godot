extends RefCounted
## The flat cell index of graph points the Bank Robbery facts read, and the orders its answers come in. It reads only
## its arguments: `cells` maps a Vector2i cell to its points, `cell_ids` to their graph ids in the same order.

const INDEX_CELL_M: float = 2.0


static func add_point(cells: Dictionary, cell_ids: Dictionary, id: int, feet: Vector3) -> void:
	var key := Vector2i(floori(feet.x / INDEX_CELL_M), floori(feet.z / INDEX_CELL_M))
	var cell: Variant = cells.get(key)
	if cell == null:
		cell = [] as Array[Vector3]
		cells[key] = cell
		cell_ids[key] = [] as Array[int]
	(cell as Array[Vector3]).append(feet)
	(cell_ids[key] as Array[int]).append(id)


## A superset of the graph points inside the flat window: every point of the cells it touches.
static func points_in(cells: Dictionary, x0: float, x1: float, z0: float, z1: float) -> Array[Vector3]:
	var out: Array[Vector3] = []
	var low := Vector2i(floori(x0 / INDEX_CELL_M), floori(z0 / INDEX_CELL_M))
	var high := Vector2i(floori(x1 / INDEX_CELL_M), floori(z1 / INDEX_CELL_M))
	for cx: int in range(low.x, high.x + 1):
		for cz: int in range(low.y, high.y + 1):
			var cell: Variant = cells.get(Vector2i(cx, cz))
			if cell != null:
				out.append_array(cell as Array[Vector3])
	return out


## -1 where the index does not hold `feet`.
static func point_id(cells: Dictionary, cell_ids: Dictionary, feet: Vector3) -> int:
	var key := Vector2i(floori(feet.x / INDEX_CELL_M), floori(feet.z / INDEX_CELL_M))
	var points: Variant = cells.get(key)
	var slot: int = (points as Array[Vector3]).find(feet) if points != null else -1
	return int((cell_ids[key] as Array[int])[slot]) if slot >= 0 else -1


## Flat distance to `centre`, then x, then z.
static func sort_flat_nearest(points: Array[Vector3], centre: Vector3) -> void:
	points.sort_custom(func(a: Vector3, b: Vector3) -> bool:
		var da: float = Vector2(a.x - centre.x, a.z - centre.z).length_squared()
		var db: float = Vector2(b.x - centre.x, b.z - centre.z).length_squared()
		return da < db or (da == db and (a.x < b.x or (a.x == b.x and a.z < b.z))))


## Distance to `bag`, then x, then z.
static func sort_nearest(points: Array[Vector3], bag: Vector3) -> void:
	points.sort_custom(func(a: Vector3, b: Vector3) -> bool:
		var da: float = a.distance_squared_to(bag)
		var db: float = b.distance_squared_to(bag)
		return da < db or (da == db and (a.x < b.x or (a.x == b.x and a.z < b.z))))


## Per cell, the point `r_min` to `r_max` flat from `centre` and within `dy` of its height whose distance is nearest
## `ideal`; the first found wins a tie. In cell order, x then z.
static func best_per_cell(cells: Dictionary, centre: Vector3, r_min: float, r_max: float, ideal: float, dy: float) -> Array[Vector3]:
	var best: Dictionary = {}
	for feet: Vector3 in points_in(cells, centre.x - r_max, centre.x + r_max, centre.z - r_max, centre.z + r_max):
		var distance: float = Vector2(feet.x - centre.x, feet.z - centre.z).length()
		if distance < r_min or distance > r_max or absf(feet.y - centre.y) > dy:
			continue
		var key := Vector2i(floori(feet.x / INDEX_CELL_M), floori(feet.z / INDEX_CELL_M))
		var kept: Variant = best.get(key)
		var gap: float = absf(distance - ideal)
		if kept == null or gap < float((kept as Dictionary).gap):
			best[key] = {"gap": gap, "point": feet}
	var keys: Array = best.keys()
	keys.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.x < b.x or (a.x == b.x and a.y < b.y))
	var out: Array[Vector3] = []
	for key: Variant in keys:
		out.append((best[key] as Dictionary).point)
	return out


static func boundary_columns(centre: Vector3, radius: float) -> int:
	return floori((centre.x + radius) / INDEX_CELL_M) - floori((centre.x - radius) / INDEX_CELL_M) + 1
