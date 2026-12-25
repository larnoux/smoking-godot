extends RefCounted
## Rank by visit age with route and turn-back penalties. Looking down a corridor does
## not count as walking it. The caller finds the route to the chosen anchor.

const ExploreMemory = preload("res://scripts/domain/ai/explore_memory.gd")
const ExploreCellGraph = preload("res://scripts/domain/ai/explore_cell_graph.gd")

## The session writes `blocked[cell] = now_ms + UNREACHABLE_BLOCK_MS` for a cell it could not
## route to; `choose` only reads it.
const UNREACHABLE_BLOCK_MS: int = 30000
## Metres of cell-graph route beyond which a visited cell is taken only when no visited cell is
## nearer. Never applies to a never-visited cell, so the cap never stops exploration.
const MAX_ROUTE_M: float = 120.0
## Must stay above AGE_CAP_S * AGE_WEIGHT_PER_S + NEVER_SEEN_BONUS + the two penalties' caps, so
## unvisited cells come strictly first.
const NEVER_VISITED_BONUS: float = 10000.0
const NEVER_SEEN_BONUS: float = 60.0
const AGE_WEIGHT_PER_S: float = 1.0
const AGE_CAP_S: float = 900.0
## At 0.5, walking 100 m costs as much as 50 s of staleness.
const ROUTE_PENALTY_PER_M: float = 0.5
const ROUTE_PENALTY_CAP_M: float = 400.0
## For a target directly behind the direction of travel; one at right angles loses half.
const TURN_BACK_PENALTY: float = 40.0
## Scores closer than this are a tie, broken by the rng alone.
const TIE_EPSILON: float = 0.0001

const REASON_NEVER_VISITED: String = "never_visited"
const REASON_OLDEST_VISIT: String = "oldest_visit"
## No visited cell within MAX_ROUTE_M, so the best beyond it was taken.
const REASON_BEYOND_RANGE: String = "beyond_range"


## Chooses the next cell for a bot on `island` standing in `from_cell`. Returns
## `{cell: Vector2i, anchor: Vector3, score: float, reason: String, route_m: float}`, or `{}`
## when there is nothing to choose: `from_cell` is not a node of `island` (pass
## `graph.resolve_cell` when the bot's own cell may hold no point of its island), or every
## other reachable cell is blocked.
##
## - `travel_dir` is the flat direction of travel as Vector2(x, z); zero switches the turn-back
##   penalty off.
## - `rng` breaks exact ties and nothing else, so the same seed and memory give the same choice.
## - `blocked` maps a cell to the ms until which it is not a candidate.
## - `open_gates[g]` is 1 when gate g is open (`ExploreCellGraph.distances_from`); empty closes all.
## Candidates are the island's cells, then the cells an open gate leads to on another island, in
## (x, y) order. A cell the gated search cannot reach is not taken in any tier.
static func choose(
	graph: ExploreCellGraph, island: int, from_cell: Vector2i, travel_dir: Vector2,
	memory: ExploreMemory, now_ms: int, rng: RandomNumberGenerator, blocked: Dictionary,
	open_gates: PackedByteArray = PackedByteArray()
) -> Dictionary:
	if graph == null or memory == null or not graph.has_cell(from_cell, island):
		return {}
	var distances: Dictionary = graph.distances_from(from_cell, island, INF, open_gates)
	var elsewhere: Dictionary = graph.last_reach_islands
	var candidates: Array[Vector2i] = graph.cells_on_island(island)
	if not elsewhere.is_empty():
		candidates = candidates.duplicate()
		var more: Array[Vector2i] = []
		for reached: Variant in elsewhere:
			if not graph.has_cell(reached as Vector2i, island):
				more.append(reached as Vector2i)
		more.sort_custom(_cell_before)
		candidates.append_array(more)
	var from_anchor: Vector3 = graph.anchor(from_cell, island)
	var flat_from := Vector2(from_anchor.x, from_anchor.z)
	var travelling: bool = travel_dir.length_squared() > 0.000001
	var heading: Vector2 = travel_dir.normalized() if travelling else Vector2.ZERO
	var unvisited := _Pick.new()
	var near_visited := _Pick.new()
	var far_visited := _Pick.new()
	for cell: Vector2i in candidates:
		if cell == from_cell or not distances.has(cell):
			continue
		if blocked.has(cell) and int(blocked[cell]) > now_ms:
			continue
		var route_m: float = float(distances[cell])
		var score: float = _age_score(memory, cell, now_ms)
		score -= ROUTE_PENALTY_PER_M * minf(route_m, ROUTE_PENALTY_CAP_M)
		var cell_island: int = int(elsewhere.get(cell, island))
		if travelling:
			var target: Vector3 = graph.anchor(cell, cell_island)
			var offset := Vector2(target.x, target.z) - flat_from
			if offset.length_squared() > 0.000001:
				var cosine: float = clampf(heading.dot(offset.normalized()), -1.0, 1.0)
				score -= TURN_BACK_PENALTY * acos(cosine) / PI
		if memory.visit_age_ms(cell, now_ms) == ExploreMemory.NEVER:
			unvisited.offer(cell, score, route_m, rng, cell_island)
		elif route_m <= MAX_ROUTE_M:
			near_visited.offer(cell, score, route_m, rng, cell_island)
		else:
			far_visited.offer(cell, score, route_m, rng, cell_island)
	var pick: _Pick = unvisited
	var reason: String = REASON_NEVER_VISITED
	if unvisited.ties == 0:
		pick = near_visited
		reason = REASON_OLDEST_VISIT
		if near_visited.ties == 0:
			pick = far_visited
			reason = REASON_BEYOND_RANGE
	if pick.ties == 0:
		return {}
	return {
		"cell": pick.cell, "anchor": graph.anchor(pick.cell, pick.island),
		"score": pick.score, "reason": reason, "route_m": pick.route_m,
	}


static func _cell_before(a: Vector2i, b: Vector2i) -> bool:
	return a.x < b.x or (a.x == b.x and a.y < b.y)


static func _age_score(memory: ExploreMemory, cell: Vector2i, now_ms: int) -> float:
	var visit_age: int = memory.visit_age_ms(cell, now_ms)
	if visit_age == ExploreMemory.NEVER:
		var score: float = NEVER_VISITED_BONUS
		if memory.age_ms(cell, now_ms) == ExploreMemory.NEVER:
			score += NEVER_SEEN_BONUS
		return score
	return minf(float(visit_age) / 1000.0, AGE_CAP_S) * AGE_WEIGHT_PER_S


## Keeps the best offer of a pass, and among exact ties one chosen by the rng alone: each
## tied offer replaces the kept one with probability 1 / (ties so far), which is uniform and
## needs no list. The rng is only asked when there is a tie to break.
class _Pick:
	var cell: Vector2i = Vector2i.ZERO
	var score: float = -INF
	var route_m: float = 0.0
	## The search's start island, unless an open gate led onto another.
	var island: int = 0
	var ties: int = 0

	func offer(candidate: Vector2i, candidate_score: float, candidate_route_m: float, rng: RandomNumberGenerator, candidate_island: int) -> void:
		if ties == 0 or candidate_score > score + TIE_EPSILON:
			cell = candidate
			score = candidate_score
			route_m = candidate_route_m
			island = candidate_island
			ties = 1
		elif candidate_score >= score - TIE_EPSILON:
			ties += 1
			if rng.randi_range(1, ties) == 1:
				cell = candidate
				score = maxf(score, candidate_score)
				route_m = candidate_route_m
				island = candidate_island
