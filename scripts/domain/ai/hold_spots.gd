extends RefCounted
## The arithmetic of a hold draw: an island's busiest junctions, a map item's cell, and the spot picked among the
## nearest by route cost. It reads only its arguments; the plan director asks the graph and the items.

const HOLD_NEAREST: int = 5
## The share of an island's cells, by out-degree, that are busy junctions.
const HOLD_HUB_FRACTION: float = 0.10


## {cell: true}: the first `HOLD_HUB_FRACTION` of `ranked` ([out-degree, cell]), at least one, once sorted by degree
## down, then x, then y. Sorts `ranked` in place.
static func hubs(ranked: Array) -> Dictionary:
	ranked.sort_custom(func(a: Array, b: Array) -> bool:
		if int(a[0]) != int(b[0]):
			return int(a[0]) > int(b[0])
		var ca: Vector2i = a[1]
		var cb: Vector2i = b[1]
		return ca.x < cb.x or (ca.x == cb.x and ca.y < cb.y))
	var keep: int = mini(ranked.size(), maxi(1, ceili(float(ranked.size()) * HOLD_HUB_FRACTION)))
	var out: Dictionary = {}
	for index: int in keep:
		out[(ranked[index] as Array)[1]] = true
	return out


## `at` in Godot metres.
static func item_cell(at: Vector3, cell_size: float) -> Vector2i:
	return Vector2i(int(floor(at.x / cell_size)), int(floor(at.z / cell_size)))


## `list` of [route cost, cell]: cheapest first; costs equal by `is_equal_approx` by x, then y.
static func sort_nearest_first(list: Array) -> void:
	list.sort_custom(func(a: Array, b: Array) -> bool:
		if not is_equal_approx(float(a[0]), float(b[0])):
			return float(a[0]) < float(b[0])
		var ca: Vector2i = a[1]
		var cb: Vector2i = b[1]
		return ca.x < cb.x or (ca.x == cb.x and ca.y < cb.y))


## The cell that `roll` in [0, 1) picks uniformly among the first `HOLD_NEAREST` of a sorted, non-empty `list`.
static func pick(list: Array, roll: float) -> Vector2i:
	var pool: int = mini(HOLD_NEAREST, list.size())
	return (list[mini(int(roll * float(pool)), pool - 1)] as Array)[1]
