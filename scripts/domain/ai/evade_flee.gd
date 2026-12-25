extends RefCounted
## Where an Evading bot runs to, from reachable points the caller supplies (roam points, or explore
## cell anchors near the bot). A candidate is ranked by flat distance from the bot; "outside" and
## "clear path" are tested in 3D against each hazard's radius, as the Evade trigger does.

const ReflexTriggers = preload("res://scripts/domain/ai/reflex_triggers.gd")

## How far beyond the blast radius a flee point must lie.
const DEFAULT_MARGIN_M: float = 1.5


## The candidate nearest the bot that lies outside every hazard's radius + `margin_m`, preferring one
## whose straight segment from the bot crosses no hazard's radius. If no candidate has a clear path,
## the nearest one outside all the radii is taken. Each hazard is `{position: Vector3, radius_m: float, ...}`;
## one with no radius covers nothing. Returns `{point: Vector3, clear_path: bool}`, or `{}` when no candidate is
## outside. Equal flat distances go to the lower candidate index.
static func flee_point(bot: Vector3, hazards: Array[Dictionary], candidates: Array[Vector3], margin_m: float = DEFAULT_MARGIN_M) -> Dictionary:
	var best_clear: int = -1
	var best_clear_distance: float = INF
	var best_any: int = -1
	var best_any_distance: float = INF
	for index: int in candidates.size():
		var candidate: Vector3 = candidates[index]
		if not _outside(candidate, hazards, maxf(0.0, margin_m)):
			continue
		var distance: float = _flat_distance(bot, candidate)
		if distance < best_any_distance:
			best_any_distance = distance
			best_any = index
		if distance < best_clear_distance and _path_clear(bot, candidate, hazards):
			best_clear_distance = distance
			best_clear = index
	if best_clear >= 0:
		return {"point": candidates[best_clear], "clear_path": true}
	if best_any >= 0:
		return {"point": candidates[best_any], "clear_path": false}
	return {}


static func _outside(point: Vector3, hazards: Array[Dictionary], margin: float) -> bool:
	for hazard: Dictionary in hazards:
		var position: Variant = hazard.get("position", null)
		var radius: float = float(hazard.get("radius_m", 0.0))
		if radius > 0.0 and position is Vector3 and point.distance_to(position as Vector3) <= radius + margin:
			return false
	return true


static func _path_clear(bot: Vector3, point: Vector3, hazards: Array[Dictionary]) -> bool:
	for hazard: Dictionary in hazards:
		var position: Variant = hazard.get("position", null)
		var radius: float = float(hazard.get("radius_m", 0.0))
		if radius > 0.0 and position is Vector3 and ReflexTriggers.segment_distance(position as Vector3, bot, point) <= radius:
			return false
	return true


static func _flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()
