extends RefCounted
## Rank cover farthest from the threat first. Raycast at eye height from both feet
## positions in metres. Prefer cover that also blocks both sidesteps and fall back to
## the first point that blocks the direct ray.

const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const SIGHT_MASK: int = CollisionLayers.SIGHT_MASK
const MAX_CANDIDATES: int = 8
const SIDESTEP_M: float = 1.0
const RAYS_PER_CANDIDATE: int = 3
const MAX_RAYS: int = MAX_CANDIDATES * RAYS_PER_CANDIDATE
## Flat distance from the bot at which a candidate counts as "far".
const FAR_MIN_M: float = 8.0


## Indices into `points` in test order. Far candidates first by descending gain (flat
## distance to the threat minus the bot's), then near ones by descending distance from the
## bot; ties to the earlier index. No physics.
static func rank(bot: Vector3, threat: Vector3, points: Array[Vector3], far_min_m: float = FAR_MIN_M) -> Array[int]:
	var threat_to_bot: float = _flat_distance(bot, threat)
	var far: Array[int] = []
	var near: Array[int] = []
	var gains: Dictionary = {}
	for index: int in points.size():
		if _flat_distance(bot, points[index]) >= far_min_m:
			gains[index] = _flat_distance(points[index], threat) - threat_to_bot
			far.append(index)
		else:
			near.append(index)
	# Descending gain puts every candidate that does not bring the bot nearer the threat (gain >= 0) before any that does.
	far.sort_custom(func(a: int, b: int) -> bool:
		return float(gains[a]) > float(gains[b]) or (float(gains[a]) == float(gains[b]) and a < b))
	near.sort_custom(func(a: int, b: int) -> bool:
		var da: float = _flat_distance(bot, points[a])
		var db: float = _flat_distance(bot, points[b])
		return da > db or (da == db and a < b))
	var order: Array[int] = []
	for group: Array[int] in [far, near]:
		for index: int in group:
			if order.size() >= MAX_CANDIDATES:
				return order
			order.append(index)
	return order


## `{point, robust, rays}`, or `{rays}` when no candidate is cover. `rays` never exceeds
## `MAX_RAYS`. Pass the bot's and the threat's bodies in `exclude`.
static func find(space: PhysicsDirectSpaceState3D, eye_height_m: float, bot: Vector3, threat: Vector3, points: Array[Vector3], collision_mask: int, exclude: Array[RID] = [], far_min_m: float = FAR_MIN_M) -> Dictionary:
	var from: Vector3 = threat + Vector3.UP * eye_height_m
	var rays: int = 0
	var fallback: Variant = null
	for index: int in rank(bot, threat, points, far_min_m):
		var to: Vector3 = points[index] + Vector3.UP * eye_height_m
		rays += 1
		if space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, collision_mask, exclude)).is_empty():
			continue
		if fallback == null:
			fallback = points[index]
		# A thin post hides the bot from one eye but not from a step to either side.
		var along := Vector3(to.x - from.x, 0.0, to.z - from.z)
		var robust: bool = true
		if along.length_squared() > 0.0001:
			var side: Vector3 = Vector3(-along.z, 0.0, along.x).normalized() * SIDESTEP_M
			for way: float in [-1.0, 1.0]:
				rays += 1
				if space.intersect_ray(PhysicsRayQueryParameters3D.create(from + side * way, to, collision_mask, exclude)).is_empty():
					robust = false
					break
		if robust:
			return {"point": points[index], "robust": true, "rays": rays}
	if fallback != null:
		return {"point": fallback as Vector3, "robust": false, "rays": rays}
	return {"rays": rays}


static func _flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()
