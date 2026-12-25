extends RefCounted
## When a bot's reflexes start, and their order: evade, then retreat, then fight. Distances are 3D
## metres from the bot's feet to the resting hazard. `evade_threat` trusts its list, so the caller
## must leave out hazards the bot cannot perceive.

## A reload counts as "under fire" when an enemy is visible this close.
const RELOAD_CLOSE_M: float = 12.0
## The hurt threshold runs from 40 for a timid bot to 15 for the boldest (`hurt_threshold`).
const HURT_BASE: float = 40.0
const HURT_AGGRESSION_SPAN: float = 25.0
## The urgency of a fire: lower than any stick's fuse, so a fire is always "now".
const FIRE_URGENCY: int = -1


## The most urgent hazard whose radius covers the bot, or covers any point of the segment from the bot
## to `next_waypoint` (the route it is about to walk), or `{}` when none does.
##
## Each hazard is `{kind: "stick" | "fire", position: Vector3, radius_m: float, fuse_left_ms: int}`,
## `radius_m` its own blast or pool radius, never a constant here; one with no radius or position covers
## nothing. Urgency is the fuse left, smallest first, and a fire beats any stick; equal urgencies go to
## the earlier hazard. The answer is a copy of that hazard plus `reach`: "bot", or "route" when only the
## segment to the next waypoint crosses it.
static func evade_threat(bot: Vector3, next_waypoint: Vector3, hazards: Array[Dictionary]) -> Dictionary:
	var best: Dictionary = {}
	var best_urgency: int = 0
	for hazard: Dictionary in hazards:
		var radius: float = float(hazard.get("radius_m", 0.0))
		var position: Variant = hazard.get("position", null)
		if radius <= 0.0 or not position is Vector3:
			continue
		var centre: Vector3 = position
		var reach: String = ""
		if bot.distance_to(centre) <= radius:
			reach = "bot"
		elif segment_distance(centre, bot, next_waypoint) <= radius:
			reach = "route"
		if reach == "":
			continue
		var urgency: int = _urgency(hazard)
		if best.is_empty() or urgency < best_urgency:
			best = hazard.duplicate()
			best["reach"] = reach
			best_urgency = urgency
	return best


## "out_of_ammo", "reload_under_fire", "hurt", or "" for no retreat. `inputs` (a missing key reads as the
## default given): `loaded` (0), `reserve` (0), `any_gun_has_ammo` (false), `reload_due` (false),
## `enemy_visible` (false), `enemy_distance_m` (INF), `health` (100.0), `aggression` (0.5), `carrying_bag`
## (false). The bag carrier never retreats: its plan already walks it away. Rounds in a gun the bot can
## switch to are not "out of ammo".
static func retreat_reason(inputs: Dictionary) -> String:
	if bool(inputs.get("carrying_bag", false)):
		return ""
	var loaded: int = int(inputs.get("loaded", 0))
	var reserve: int = int(inputs.get("reserve", 0))
	if loaded <= 0 and reserve <= 0 and not bool(inputs.get("any_gun_has_ammo", false)):
		return "out_of_ammo"
	if bool(inputs.get("reload_due", false)) and bool(inputs.get("enemy_visible", false)) \
			and float(inputs.get("enemy_distance_m", INF)) <= RELOAD_CLOSE_M:
		return "reload_under_fire"
	if float(inputs.get("health", 100.0)) < hurt_threshold(float(inputs.get("aggression", 0.5))):
		return "hurt"
	return ""


static func hurt_threshold(aggression: float) -> float:
	return HURT_BASE - HURT_AGGRESSION_SPAN * clampf(aggression, 0.0, 1.0)


## Which reflex runs: "evade", "retreat", "fight", or "" when none is, and only then a plan. Retreat beats
## Fight because with Fight first, "hurt" and "reload under fire" could trigger only while the bot
## could not shoot anyway. The parameters stay in the order (evade, fight, retreat).
static func order(evade: bool, fight: bool, retreat: bool) -> String:
	if evade:
		return "evade"
	if retreat:
		return "retreat"
	if fight:
		return "fight"
	return ""


## The distance from `point` to the segment `a`-`b` (3D). A zero-length segment is the point `a`.
static func segment_distance(point: Vector3, a: Vector3, b: Vector3) -> float:
	var along: Vector3 = b - a
	var length_squared: float = along.length_squared()
	if length_squared <= 0.0:
		return point.distance_to(a)
	var t: float = clampf((point - a).dot(along) / length_squared, 0.0, 1.0)
	return point.distance_to(a + along * t)


static func _urgency(hazard: Dictionary) -> int:
	if str(hazard.get("kind", "")) == "fire":
		return FIRE_URGENCY
	return maxi(0, int(hazard.get("fuse_left_ms", 0)))
