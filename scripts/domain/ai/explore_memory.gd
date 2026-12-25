extends RefCounted
## Track each bot's last visit and sighting per cell in match milliseconds.
## Visiting also marks a cell seen, so seen coverage must never fall below visited coverage.

## This script by its own path, so `merge` can name its argument's type without a `class_name`.
const ExploreMemory = preload("res://scripts/domain/ai/explore_memory.gd")
const VisibilityProvider = preload("res://scripts/domain/ai/visibility_provider.gd")

## -1 rather than INF so it survives JSON and integer comparisons; every real age is >= 0.
const NEVER: int = -1
## The reach of a bot's eyes for coverage, in metres.
const DEFAULT_RANGE_M: float = 25.0

var _visit_ms: Dictionary = {}
var _seen_ms: Dictionary = {}


## Also marks the cell seen. A mark older than the one held is ignored, so a late report
## cannot make a cell look staler than it is.
func mark_visit(cell: Vector2i, time_ms: int) -> void:
	_visit_ms[cell] = maxi(int(_visit_ms.get(cell, NEVER)), time_ms)
	_seen_ms[cell] = maxi(int(_seen_ms.get(cell, NEVER)), time_ms)


func mark_seen(cells: Array, time_ms: int) -> void:
	for cell: Variant in cells:
		_seen_ms[cell] = maxi(int(_seen_ms.get(cell, NEVER)), time_ms)


func last_visit_ms(cell: Vector2i) -> int:
	return int(_visit_ms.get(cell, NEVER))


func last_seen_ms(cell: Vector2i) -> int:
	return int(_seen_ms.get(cell, NEVER))


## The seen age, or NEVER. Never negative otherwise, even if `now_ms` is behind the mark.
func age_ms(cell: Vector2i, now_ms: int) -> int:
	return _age(_seen_ms, cell, now_ms)


func visit_age_ms(cell: Vector2i, now_ms: int) -> int:
	return _age(_visit_ms, cell, now_ms)


func visited_count() -> int:
	return _visit_ms.size()


func seen_count() -> int:
	return _seen_ms.size()


## {total, visited, seen, visited_fraction, seen_fraction} over `candidate_cells` (a cell listed
## twice counts twice). With `window_ms` >= 0 only marks of age <= window count; negative is "ever".
func coverage(candidate_cells: Array, now_ms: int, window_ms: int = -1) -> Dictionary:
	var visited: int = 0
	var seen: int = 0
	for cell: Variant in candidate_cells:
		var visit_age: int = _age(_visit_ms, cell, now_ms)
		var seen_age: int = _age(_seen_ms, cell, now_ms)
		if visit_age != NEVER and (window_ms < 0 or visit_age <= window_ms):
			visited += 1
		if seen_age != NEVER and (window_ms < 0 or seen_age <= window_ms):
			seen += 1
	var total: int = candidate_cells.size()
	return {
		"total": total, "visited": visited, "seen": seen,
		"visited_fraction": float(visited) / float(total) if total > 0 else 0.0,
		"seen_fraction": float(seen) / float(total) if total > 0 else 0.0,
	}


## Takes in everything `other` remembers, the newer mark winning per cell; `other` is left as it
## was. `gossip` sharing has two teammates merge each other. The seen-contains-visited rule holds
## for the result, and merging a memory into itself, or the same one twice, changes nothing.
func merge(other: ExploreMemory) -> void:
	if other == null or other == self:
		return
	for cell: Variant in other._visit_ms:
		_visit_ms[cell] = maxi(int(_visit_ms.get(cell, NEVER)), int(other._visit_ms[cell]))
	for cell: Variant in other._seen_ms:
		_seen_ms[cell] = maxi(int(_seen_ms.get(cell, NEVER)), int(other._seen_ms[cell]))


## Forgets everything, as a round mode does at round setup.
func reset() -> void:
	_visit_ms.clear()
	_seen_ms.clear()


## Which cells a bot at `from`, facing `yaw`, has in view. Pure: no physics, no nodes.
## - `yaw`: facing is -Basis(UP, yaw).z, so yaw 0 looks down -Z.
## - `half_angle_deg`: either side of the facing, horizontal only; an anchor on the edge is in.
## - `max_range`: flat metres, inclusive.
## - `anchors`: cell key -> the Vector3 the cell is judged by, only for cells worth asking about.
## - `may_see`: `func(from: Vector3, to: Vector3) -> bool`, handed the points as they are; a caller
##   that judges at another height lifts them inside it. A cell it refuses is left out.
## The cell holding `from` is always in view, whatever the facing.
static func cells_in_view(
	from: Vector3, yaw: float, half_angle_deg: float, max_range: float,
	cell_size: float, anchors: Dictionary, may_see: Callable
) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if cell_size <= 0.0 or max_range < 0.0:
		return result
	var home := Vector2i(int(floor(from.x / cell_size)), int(floor(from.z / cell_size)))
	var facing := Vector2(-sin(yaw), -cos(yaw))
	var cos_half: float = cos(deg_to_rad(clampf(half_angle_deg, 0.0, 180.0)))
	var reach: int = int(ceil(max_range / cell_size)) + 1
	var flat_from := Vector2(from.x, from.z)
	for dx: int in range(-reach, reach + 1):
		for dz: int in range(-reach, reach + 1):
			var cell := Vector2i(home.x + dx, home.y + dz)
			if cell == home:
				result.append(cell)
				continue
			if not anchors.has(cell):
				continue
			var anchor: Vector3 = anchors[cell]
			var offset := Vector2(anchor.x, anchor.z) - flat_from
			var distance: float = offset.length()
			if distance > max_range:
				continue
			if distance > 0.000001 and facing.dot(offset / distance) < cos_half:
				continue
			if may_see.is_valid() and not bool(may_see.call(from, anchor)):
				continue
			result.append(cell)
	return result


## `cells_in_view` with a built provider's `may_see` as the filter, the same cells in the same
## order, for one `relation` per cell in place of two `locate`s and a `relation`. `from_handle`
## and `anchor_handles` are the caller's handles, located at the height it chooses; `from` is
## used only for the cone and the range. A cell is left out only on `NO`; one with no handle is kept.
static func cells_in_view_by_handle(
	from: Vector3, yaw: float, half_angle_deg: float, max_range: float,
	cell_size: float, anchors: Dictionary, provider: VisibilityProvider,
	from_handle: int, anchor_handles: Dictionary
) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if cell_size <= 0.0 or max_range < 0.0:
		return result
	var home := Vector2i(int(floor(from.x / cell_size)), int(floor(from.z / cell_size)))
	var facing := Vector2(-sin(yaw), -cos(yaw))
	var cos_half: float = cos(deg_to_rad(clampf(half_angle_deg, 0.0, 180.0)))
	var reach: int = int(ceil(max_range / cell_size)) + 1
	var flat_from := Vector2(from.x, from.z)
	for dx: int in range(-reach, reach + 1):
		for dz: int in range(-reach, reach + 1):
			var cell := Vector2i(home.x + dx, home.y + dz)
			if cell == home:
				result.append(cell)
				continue
			if not anchors.has(cell):
				continue
			var anchor: Vector3 = anchors[cell]
			var offset := Vector2(anchor.x, anchor.z) - flat_from
			var distance: float = offset.length()
			if distance > max_range:
				continue
			if distance > 0.000001 and facing.dot(offset / distance) < cos_half:
				continue
			if provider.relation(from_handle, int(anchor_handles.get(cell, VisibilityProvider.UNKNOWN))) == VisibilityProvider.NO:
				continue
			result.append(cell)
	return result


func _age(marks: Dictionary, cell: Vector2i, now_ms: int) -> int:
	var marked: int = int(marks.get(cell, NEVER))
	if marked == NEVER:
		return NEVER
	return maxi(0, now_ms - marked)
