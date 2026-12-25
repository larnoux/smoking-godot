extends RefCounted
## Which zone a Bank Robbery defender may hold, from the arguments only. The defend director supplies the facts
## and its bots.

const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")
const DefendPosts = preload("res://scripts/domain/ai/defend_posts.gd")

const GUARD_BAG: String = "guard_bag"
const GUARD_EXIT: String = "guard_exit"
const ZONE_BAG: String = "bag"
const ZONE_LOOSE: String = "loose"
const ZONE_EXIT: String = "exit"


## Whether `role` holds a zone of `zone_kind` for what `bag` says; a loose zone needs `loose_still_there` too.
static func role_holds(role: String, zone_kind: String, zone_index: int, bag: TeamBagKnowledge, hold_bag_first: bool) -> bool:
	if role != GUARD_BAG and role != GUARD_EXIT:
		return false
	var state: String = bag.state()
	match zone_kind:
		ZONE_EXIT:
			if role == GUARD_EXIT:
				return true
			# A guard_bag at an exit holds it because the bag is gone, and goes back to the bag's if it is found.
			return state != TeamBagKnowledge.HOME and state != TeamBagKnowledge.DROPPED
		ZONE_BAG:
			# A guard_exit is at the bag only until the team believes it is gone (it never comes back from its exit).
			if role == GUARD_EXIT:
				return hold_bag_first and state == TeamBagKnowledge.HOME and not bag.known_empty(zone_index)
			return state == TeamBagKnowledge.HOME and not bag.known_empty(zone_index)
		ZONE_LOOSE:
			return (role == GUARD_BAG or (role == GUARD_EXIT and hold_bag_first)) and state == TeamBagKnowledge.DROPPED
	return false


## The bag believed from `post` is within `same_m` of `centre` on the flat.
static func loose_still_there(bag: TeamBagKnowledge, centre: Vector3, post: Vector3, same_m: float) -> bool:
	var at: Vector3 = bag.believed_position(post)
	return at.is_finite() and Vector2(at.x - centre.x, at.z - centre.z).length() <= same_m


## The index of `points` nearest `here` on the flat and not known empty, the first of equals; -1 when none.
static func nearest_pedestal(points: PackedVector3Array, bag: TeamBagKnowledge, here: Vector3) -> int:
	var best: int = -1
	var best_gap: float = INF
	for index: int in points.size():
		if bag.known_empty(index):
			continue
		var point: Vector3 = points[index]
		var gap: float = Vector2(point.x - here.x, point.z - here.z).length_squared()
		if gap < best_gap:
			best_gap = gap
			best = index
	return best


## Every exit zone choice, from `first` round to the one before it.
static func exit_ring(first: int, exits: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for step: int in exits:
		out.append({"kind": ZONE_EXIT, "index": (first + step) % exits, "centre": Vector3.INF})
	return out


## The indices of `counts`, non-empty, that hold its smallest value, in order.
static func fewest(counts: Array[int]) -> Array[int]:
	var least: int = counts[0]
	for count: int in counts:
		least = mini(least, count)
	var tied: Array[int] = []
	for index: int in counts.size():
		if counts[index] == least:
			tied.append(index)
	return tied


## A team is fixed for a round, so the count is too.
static func bag_post_count(team_size: int, hold_bag_first: bool, cap: int) -> int:
	if not hold_bag_first:
		return DefendPosts.MAX_POSTS
	return clampi(team_size, DefendPosts.MAX_POSTS, cap)
