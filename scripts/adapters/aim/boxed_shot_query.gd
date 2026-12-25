extends RefCounted
## Legacy V1/mounted compatibility query. V2 firearms never call it; they cast a frozen
## simulation bore through WeaponBoreQuery.

const Ballistics = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")


static func cast_from_actor(actor: CharacterBody3D, offset: Vector2, collision_mask: int) -> Dictionary:
	# A host bound to V2 must never resolve a shot from a presentation muzzle.
	if actor.has_method("is_authoritative_aim_enabled") and bool(actor.call("is_authoritative_aim_enabled")):
		push_error("Legacy boxed query cannot resolve a bound V2 discharge")
		return {"ok": false, "error": "authoritative request required", "origin": Vector3.ZERO, "end": Vector3.ZERO, "hit": {}, "distance_legacy": INF}
	var muzzle: Transform3D = actor.call("get_boxed_muzzle_transform")
	var origin: Vector3 = muzzle.origin
	var basis: Basis = muzzle.basis
	var end: Vector3 = origin - basis.z * Ballistics.FORWARD_DISTANCE + basis.x * offset.x + basis.y * offset.y
	var space := actor.get_world_3d().direct_space_state
	# The view-model muzzle can poke through nearby cover; the eye-to-muzzle world
	# trace keeps a shot from starting beyond the wall.
	var eye: Vector3 = actor.call("eye_global_origin")
	var blocked: Dictionary = space.intersect_ray(ShotWorld.ray(actor.get_world_3d(), eye, origin, 1, [actor.get_rid()] as Array[RID]))
	if not blocked.is_empty():
		var blocked_position: Vector3 = blocked.get("position", eye)
		return {
			"origin": eye,
			"end": blocked_position,
			"hit": blocked,
			"distance_legacy": (actor.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(blocked_position) * 32.0,
			"muzzle_obstructed": true,
		}
	var hit: Dictionary = space.intersect_ray(ShotWorld.ray(actor.get_world_3d(), origin, end, collision_mask, [actor.get_rid()] as Array[RID]))
	return {
		"origin": origin,
		"end": end,
		"hit": hit,
		"distance_legacy": (actor.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(hit.get("position", end)) * 32.0,
	}
