extends RefCounted
## Where a side's members stand, as the team planner's snapshot gives them: by id, alive, near a point, their middle,
## and the flat (x, z) distances every choice is made on. It reads only its arguments.


static func anyone_near(members: Array, at: Vector3, radius: float) -> bool:
	for entry: Dictionary in members:
		if bool(entry.get("alive", false)) and bool(entry.get("has_position", false)) and flat(entry.position as Vector3, at) <= radius:
			return true
	return false


static func member(members: Array, id: String) -> Dictionary:
	for entry: Dictionary in members:
		if str(entry.get("id", "")) == id:
			return entry
	return {}


static func alive(members: Array, id: String) -> bool:
	return bool(member(members, id).get("alive", false))


## The id of whichever of `runners` is nearer `bot`, the first of them when the team cannot place one or the other.
static func nearest_of(runners: Array, bot: Dictionary) -> String:
	var best: String = ""
	var best_gap: float = INF
	for runner: Dictionary in runners:
		var gap: float = INF
		if bool(runner.get("has_position", false)) and bool(bot.get("has_position", false)):
			gap = flat(runner.position as Vector3, bot.position as Vector3)
		if best.is_empty() or gap < best_gap:
			best = str(runner.id)
			best_gap = gap
	return best


## The middle of the living members the team has heard from, null when it has heard from none.
static func middle_of_known(members: Array) -> Variant:
	var total := Vector3.ZERO
	var count: int = 0
	for entry: Dictionary in members:
		if bool(entry.get("alive", false)) and bool(entry.get("has_position", false)):
			total += entry.position as Vector3
			count += 1
	return total / float(count) if count > 0 else null


## The position of the sighting nearest the carrier's way to the zone, null with none or with no zone. Sightings come
## sorted by enemy id, so a tie gives the lower id.
static func sighting_on_the_way(sightings: Array, from: Vector3, zone_at: Variant) -> Variant:
	if zone_at == null:
		return null
	var best: Variant = null
	var best_gap: float = INF
	for sighting: Dictionary in sightings:
		var at: Vector3 = sighting.position as Vector3
		var gap: float = gap_to_segment(at, from, zone_at as Vector3)
		if gap < best_gap:
			best_gap = gap
			best = at
	return best


static func flat(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


static func gap_to_segment(point: Vector3, from: Vector3, to: Vector3) -> float:
	var start := Vector2(from.x, from.z)
	var along := Vector2(to.x, to.z) - start
	var there := Vector2(point.x, point.z)
	var span: float = along.length_squared()
	if span < 0.0001:
		return there.distance_to(start)
	var share: float = clampf((there - start).dot(along) / span, 0.0, 1.0)
	return there.distance_to(start + along * share)
