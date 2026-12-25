extends RefCounted
## The arithmetic of the Bank Robbery push: the ring candidates round the bag, where a walk to a goal is guessed or
## read to stop, and the lattice of exact points. The director asks the routes and the sight gate.

const Go = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")

## A ring of this many azimuths at each distance (metres).
const PUSH_AZIMUTHS: int = 8
const PUSH_RINGS_M: Array[float] = [0.6, 1.2, 1.8, 2.4]
## The end of a route is read over this last stretch (metres) and in these steps.
const TAIL_M: float = 8.0
const TAIL_STEP_M: float = 0.1
## The bot looks at its arrival once a think, about this far (metres) further along than the first point that counts.
const OVERSHOOT_M: float = 0.5
## Flat metres an exact point lies inside the band, so that the bot stopping this much short still takes the bag.
const EXACT_INSET_M: float = Go.EXACT_ARRIVAL_METRES
const EXACT_STEP_M: float = 0.2
const EXACT_SPAN_M: float = 1.6


## On the flat, at `point`'s height.
static func toward(point: Vector3, here: Vector3, metres: float) -> Vector3:
	var back := Vector2(here.x - point.x, here.z - point.z)
	if back.length_squared() <= 0.0:
		return point
	back = back.normalized() * metres
	return Vector3(point.x + back.x, point.y, point.z + back.y)


static func ring_candidates(target: Vector3, level: float) -> Array[Vector3]:
	var candidates: Array[Vector3] = []
	for ring: float in PUSH_RINGS_M:
		for step: int in PUSH_AZIMUTHS:
			var angle: float = TAU * float(step) / float(PUSH_AZIMUTHS)
			candidates.append(Vector3(target.x + cos(angle) * ring, level, target.z + sin(angle) * ring))
	return candidates


## Where a bot coming from `here` is guessed to stop for `goal`, read as `stops` reads a real route.
static func estimate(here: Vector3, goal: Vector3) -> Vector3:
	var back := Vector2(here.x - goal.x, here.z - goal.z)
	if back.length() <= Go.ARRIVAL_METRES - OVERSHOOT_M:
		return Vector3(here.x, goal.y, here.z)
	var stop: Vector2 = Vector2(goal.x, goal.z) + back.normalized() * (Go.ARRIVAL_METRES - OVERSHOOT_M)
	return Vector3(stop.x, goal.y, stop.y)


## Where a bot walking `path` to `goal` stops, and the point `OVERSHOOT_M` on, since it checks only once a think.
## Empty when the route's tail never comes within arrival distance.
static func stops(path: PackedVector3Array, goal: Vector3) -> Array[Vector3]:
	var out: Array[Vector3] = []
	if path.size() < 2:
		return out
	var first: int = path.size() - 1
	var back: float = 0.0
	while first > 0 and back < TAIL_M:
		back += path[first].distance_to(path[first - 1])
		first -= 1
	var samples: Array[Vector3] = [path[first]]
	for index: int in range(first, path.size() - 1):
		var from: Vector3 = path[index]
		var to: Vector3 = path[index + 1]
		var length: float = from.distance_to(to)
		var steps: int = maxi(1, int(ceilf(length / TAIL_STEP_M)))
		for step: int in range(1, steps + 1):
			samples.append(from.lerp(to, float(step) / float(steps)))
	var at: int = -1
	for index: int in samples.size():
		var sample: Vector3 = samples[index]
		if Vector2(sample.x - goal.x, sample.z - goal.z).length() <= Go.ARRIVAL_METRES:
			at = index
			break
	if at < 0:
		return out
	out.append(samples[at])
	out.append(samples[mini(samples.size() - 1, at + int(OVERSHOOT_M / TAIL_STEP_M))])
	return out


## `gap` is flat metres from `here`.
static func lattice(target: Vector3, level: float, here: Vector3, tried: Dictionary) -> Array[Dictionary]:
	var steps: int = int(roundf(EXACT_SPAN_M / EXACT_STEP_M))
	var out: Array[Dictionary] = []
	for ix: int in range(-steps, steps + 1):
		for iz: int in range(-steps, steps + 1):
			var point := Vector3(target.x + float(ix) * EXACT_STEP_M, level, target.z + float(iz) * EXACT_STEP_M)
			if tried.has(point):
				continue
			var gap: float = Vector2(point.x - here.x, point.z - here.z).length()
			if gap > Go.EXACT_DIRECT_METRES or gap <= EXACT_INSET_M:
				continue
			out.append({"point": point, "gap": gap})
	return out


## Equal gaps by x, then z, so the order never depends on the sort.
static func sort_nearest_first(ranked: Array[Dictionary]) -> void:
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa: Vector3 = a.point
		var pb: Vector3 = b.point
		return float(a.gap) < float(b.gap) or (float(a.gap) == float(b.gap) and (pa.x < pb.x or (pa.x == pb.x and pa.z < pb.z))))
