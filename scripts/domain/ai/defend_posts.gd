extends RefCounted
## Choose defensive posts for the port's Bank Robbery bots. Use only the supplied map
## points, sight results and team assignments. Enemy positions must stay unknown.

const DestroyBehaviour = preload("res://scripts/domain/ai/behaviours/destroy_behaviour.gd")

## Flat metres from the bag. `POST_DY_MAX_M` bounds the height difference: another floor is another room.
const BAG_POST_MIN_M: float = 4.0
const BAG_POST_MAX_M: float = 12.0
const BAG_POST_IDEAL_M: float = 7.0
const EXIT_POST_MIN_M: float = 0.0
const EXIT_POST_MAX_M: float = 10.0
const EXIT_POST_IDEAL_M: float = 5.0
const POST_DY_MAX_M: float = 3.0
const MAX_POSTS: int = 3
const POST_GAP_M: float = 4.0
## Out of the blast of a stick an enemy throws at an intact breakable by the bag; such posts come first.
const BLAST_SAFE_M: float = DestroyBehaviour.BLAST_RADIUS_M + DestroyBehaviour.TEAMMATE_MARGIN_M

## The openings: at most this many watch points; links leaving the zone more than this far apart in bearing are
## different openings; a run wider than `OPENING_SPLIT_RAD` is split while there is room.
const MAX_WATCH: int = 4
const OPENING_GAP_RAD: float = deg_to_rad(20.0)
const OPENING_SPLIT_RAD: float = deg_to_rad(100.0)


## `{posts: Array[Vector3], safe: bool, considered: int}`: up to `count` posts at least `gap` apart in the annulus,
## nearest `ideal` first. `candidates` are the graph points that see what is guarded; `blockers` the intact
## breakables that enclose the bag. With every candidate inside their blast, `safe` is false and the nearest are taken.
static func choose_posts(candidates: Array[Vector3], centre: Vector3, r_min: float, r_max: float, ideal: float, blockers: Array[Vector3], count: int = MAX_POSTS, gap: float = POST_GAP_M) -> Dictionary:
	var pool: Array[Dictionary] = []
	for point: Vector3 in candidates:
		var distance: float = Vector2(point.x - centre.x, point.z - centre.z).length()
		if distance < r_min or distance > r_max or absf(point.y - centre.y) > POST_DY_MAX_M:
			continue
		var blast: float = INF
		for blocker: Vector3 in blockers:
			blast = minf(blast, Vector2(point.x - blocker.x, point.z - blocker.z).length())
		pool.append({"point": point, "distance": distance, "blast": blast})
	var out: Dictionary = {"posts": [] as Array[Vector3], "safe": true, "considered": pool.size()}
	if pool.is_empty():
		return out
	var by_ideal: bool = true
	if not blockers.is_empty():
		var clear: Array[Dictionary] = []
		for entry: Dictionary in pool:
			if float(entry.blast) >= BLAST_SAFE_M:
				clear.append(entry)
		if clear.is_empty():
			out["safe"] = false
			by_ideal = false
		else:
			pool = clear
	pool.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ka: float = absf(float(a.distance) - ideal) if by_ideal else float(a.distance)
		var kb: float = absf(float(b.distance) - ideal) if by_ideal else float(b.distance)
		if not is_equal_approx(ka, kb):
			return ka < kb
		var pa: Vector3 = a.point
		var pb: Vector3 = b.point
		return pa.x < pb.x or (pa.x == pb.x and pa.z < pb.z))
	var posts: Array[Vector3] = []
	for entry: Dictionary in pool:
		if posts.size() >= count:
			break
		var point: Vector3 = entry.point
		var spread: bool = true
		for kept: Vector3 in posts:
			if Vector2(point.x - kept.x, point.z - kept.z).length() < gap:
				spread = false
				break
		if spread:
			posts.append(point)
	out["posts"] = posts
	return out


## The watch points of a zone. `crossings` is `[{bearing: float (radians, from the zone's centre), point: Vector3}]`,
## one for each graph link that leaves the zone. Links whose bearings lie within `OPENING_GAP_RAD` of the next
## belong to one opening; an opening's watch point is the mean of its links' points. More than `max_count` openings
## are merged, the closest pairs first; a wide opening is split in two while there is room. Ordered by bearing from
## just after the widest empty arc, so the same crossings give the same points. Empty for no crossings.
static func openings(crossings: Array[Dictionary], max_count: int = MAX_WATCH) -> Array[Vector3]:
	var out: Array[Vector3] = []
	if crossings.is_empty() or max_count <= 0:
		return out
	var sorted: Array[Dictionary] = crossings.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ba: float = fposmod(float(a.bearing), TAU)
		var bb: float = fposmod(float(b.bearing), TAU)
		if ba != bb:
			return ba < bb
		var pa: Vector3 = a.point
		var pb: Vector3 = b.point
		return pa.x < pb.x or (pa.x == pb.x and pa.z < pb.z))
	var count: int = sorted.size()
	# Rotate the circle so that it starts after its widest gap: a run never wraps the end of the list.
	var widest: float = -1.0
	var start: int = 0
	for index: int in count:
		var here: float = fposmod(float(sorted[index].bearing), TAU)
		var next: float = fposmod(float(sorted[(index + 1) % count].bearing), TAU)
		var gap: float = fposmod(next - here, TAU) if count > 1 else TAU
		if gap > widest:
			widest = gap
			start = (index + 1) % count
	var runs: Array[Array] = []
	var run: Array[Dictionary] = []
	var previous: float = 0.0
	for step: int in count:
		var entry: Dictionary = sorted[(start + step) % count]
		var bearing: float = fposmod(float(entry.bearing), TAU)
		if step > 0 and fposmod(bearing - previous, TAU) > OPENING_GAP_RAD:
			runs.append(run)
			run = []
		run.append(entry)
		previous = bearing
	runs.append(run)
	# Too many: merge the two neighbouring runs with the narrowest gap between them (the last and the first too).
	while runs.size() > max_count:
		var best: int = 0
		var best_gap: float = INF
		for index: int in runs.size():
			var gap: float = _gap_between(runs[index], runs[(index + 1) % runs.size()])
			if gap < best_gap:
				best_gap = gap
				best = index
		var next_index: int = (best + 1) % runs.size()
		var merged: Array = (runs[best] as Array).duplicate()
		merged.append_array(runs[next_index])
		runs[best] = merged
		runs.remove_at(next_index)
	# Too wide, and room to spare: split the widest run by count.
	var guard: int = 8
	while runs.size() < max_count and guard > 0:
		guard -= 1
		var widest_index: int = -1
		var widest_span: float = OPENING_SPLIT_RAD
		for index: int in runs.size():
			var span: float = _span_of(runs[index])
			if span > widest_span and (runs[index] as Array).size() >= 2:
				widest_span = span
				widest_index = index
		if widest_index < 0:
			break
		var whole: Array = runs[widest_index]
		var half: int = whole.size() >> 1
		runs[widest_index] = whole.slice(0, half)
		runs.insert(widest_index + 1, whole.slice(half))
	for each: Array in runs:
		var total := Vector3.ZERO
		for entry: Dictionary in each:
			total += entry.point as Vector3
		out.append(total / float(each.size()))
	return out


## The angle from the end of run `a` to the start of run `b` (the bearings of their last and first links).
static func _gap_between(a: Array, b: Array) -> float:
	var from: float = fposmod(float((a[a.size() - 1] as Dictionary).bearing), TAU)
	var to: float = fposmod(float((b[0] as Dictionary).bearing), TAU)
	return fposmod(to - from, TAU)


## The angle a run covers, first link to last.
static func _span_of(run: Array) -> float:
	var from: float = fposmod(float((run[0] as Dictionary).bearing), TAU)
	var to: float = fposmod(float((run[run.size() - 1] as Dictionary).bearing), TAU)
	return fposmod(to - from, TAU)


## Which exit each of `holders` (bot ids, the guard_exit bots) takes: `{id: exit index}`. A holder in `current`
## (id -> exit) keeps its exit; each other, in id order, takes an exit with the fewest holders so far. One
## `rng.randi()` per assignment, tie or not (`randi_range(0, 0)` would draw nothing), so the stream moves by the
## same amount whatever the roster.
static func assign_exits(holders: Array[String], current: Dictionary, exit_count: int, rng: RandomNumberGenerator) -> Dictionary:
	var out: Dictionary = {}
	if exit_count <= 0:
		return out
	var counts: Array[int] = []
	counts.resize(exit_count)
	counts.fill(0)
	var ids: Array[String] = holders.duplicate()
	ids.sort()
	for id: String in ids:
		if current.has(id) and int(current[id]) >= 0 and int(current[id]) < exit_count:
			out[id] = int(current[id])
			counts[int(current[id])] += 1
	for id: String in ids:
		if out.has(id):
			continue
		var fewest: int = counts[0]
		for count: int in counts:
			fewest = mini(fewest, count)
		var tied: Array[int] = []
		for exit_index: int in exit_count:
			if counts[exit_index] == fewest:
				tied.append(exit_index)
		var picked: int = tied[int(rng.randi() % tied.size())]
		out[id] = picked
		counts[picked] += 1
	return out
