# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Physics-only V2 firearm query. All geometry comes from the frozen request.

const AimContracts = preload("res://scripts/domain/aim/aim_contracts.gd")

const ORIGIN_TOLERANCE_M := 0.00001
const UNIT_TOLERANCE := 0.0001
const GUARD_MASK := 1
const MUZZLE_RADIUS_M := 0.01


## `collision_mask`/`exclude` serve the pellets, `guard_mask` the eye-to-muzzle guard. A map world
## passes all three through `shot_world.gd` (MASK_SHOT has no CONTENTS_PLAYERCLIP, bg_public.h:1346).
static func cast(request: Dictionary, rays: Array[Dictionary], space: PhysicsDirectSpaceState3D, exclude: Array[RID], collision_mask: int = 7, guard_mask: int = GUARD_MASK) -> Dictionary:
	if space == null or not AimContracts.rigid_transform(request.get("eye_world")):
		return {"ok": false, "error": "missing space or rigid eye_world"}
	var accepted_distance: Variant = request.get("max_distance_m", null)
	if not (accepted_distance is float) or not is_finite(accepted_distance) or accepted_distance <= 0.0:
		return {"ok": false, "error": "invalid request range"}
	var emitters_value: Variant = request.get("emitters")
	if not emitters_value is Array or (emitters_value as Array).is_empty():
		return {"ok": false, "error": "missing emitters"}
	if rays.is_empty():
		return {"ok": false, "error": "missing rays"}
	var emitters: Dictionary = {}
	for entry: Variant in emitters_value:
		if not entry is Dictionary or not AimContracts.rigid_transform(entry.get("bore_world")) or not entry.get("barrel_index") is int:
			return {"ok": false, "error": "invalid emitter"}
		var index: int = entry["barrel_index"]
		if index < 0 or emitters.has(index):
			return {"ok": false, "error": "duplicate or invalid emitter index"}
		emitters[index] = entry["bore_world"]
	var used_pellet_indices: Dictionary = {}
	for ray: Dictionary in rays:
		if not ray.get("pellet_index") is int or not ray.get("barrel_index") is int or not ray.get("origin") is Vector3 or not ray.get("direction") is Vector3 or not ray.get("max_distance_m") is float:
			return {"ok": false, "error": "invalid ray schema"}
		var pellet_index: int = ray["pellet_index"]
		var barrel_index: int = ray["barrel_index"]
		if pellet_index < 0 or used_pellet_indices.has(pellet_index) or not emitters.has(barrel_index):
			return {"ok": false, "error": "unknown emitter or duplicate pellet"}
		used_pellet_indices[pellet_index] = true
		var origin: Vector3 = ray["origin"]
		var direction: Vector3 = ray["direction"]
		var length: float = ray["max_distance_m"]
		if not _finite_vector(origin) or not _finite_vector(direction) or not is_finite(length) or length <= 0.0 or length > float(accepted_distance) + ORIGIN_TOLERANCE_M or absf(direction.length() - 1.0) > UNIT_TOLERANCE or origin.distance_to((emitters[barrel_index] as Transform3D).origin) > ORIGIN_TOLERANCE_M:
			return {"ok": false, "error": "ray origin/direction/distance mismatch"}
	var guards: Array[Dictionary] = []
	var guard_by_index: Dictionary = {}
	var eye: Vector3 = (request["eye_world"] as Transform3D).origin
	for index: int in emitters:
		var bore: Transform3D = emitters[index]
		var origin: Vector3 = bore.origin
		if not _finite_vector(origin) or not _finite_vector(eye):
			return {"ok": false, "error": "nonfinite emitter or eye"}
		var contact: Dictionary = {}
		if eye.distance_to(origin) > ORIGIN_TOLERANCE_M:
			contact = space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, origin, guard_mask, exclude))
		var overlap_query := PhysicsShapeQueryParameters3D.new()
		var muzzle_shape := SphereShape3D.new()
		muzzle_shape.radius = MUZZLE_RADIUS_M
		overlap_query.shape = muzzle_shape
		overlap_query.transform = Transform3D(Basis.IDENTITY, origin)
		overlap_query.collision_mask = guard_mask
		overlap_query.exclude = exclude
		var overlaps: Array[Dictionary] = space.intersect_shape(overlap_query, 1)
		var blocked: bool = not contact.is_empty() or not overlaps.is_empty()
		var guard: Dictionary = {"barrel_index": index, "origin": origin, "eye": eye, "muzzle_obstructed": blocked, "guard_contact": contact.duplicate(true), "muzzle_overlap": overlaps.duplicate(true)}
		guards.append(guard)
		guard_by_index[index] = guard
	var pellets: Array[Dictionary] = []
	for ray: Dictionary in rays:
		var pellet_index: int = ray["pellet_index"]
		var barrel_index: int = ray["barrel_index"]
		var origin: Vector3 = ray["origin"]
		var direction: Vector3 = ray["direction"]
		var length: float = ray["max_distance_m"]
		var guard: Dictionary = guard_by_index[barrel_index]
		var unobstructed_end: Vector3 = origin + direction * length
		var hit: Dictionary = {}
		var endpoint: Vector3 = unobstructed_end
		if bool(guard["muzzle_obstructed"]):
			# Never cast: a zero-length segment on the bore, apart from the guard's contact.
			endpoint = origin
		else:
			hit = space.intersect_ray(PhysicsRayQueryParameters3D.create(origin, unobstructed_end, collision_mask, exclude))
			endpoint = hit.get("position", unobstructed_end)
		pellets.append({"pellet_index": pellet_index, "barrel_index": barrel_index, "origin": origin, "direction": direction, "max_distance_m": length, "ray_end": unobstructed_end, "endpoint": endpoint, "end": endpoint, "hit": hit.duplicate(true), "muzzle_obstructed": bool(guard["muzzle_obstructed"])})
	return {"ok": true, "request": request.duplicate(true), "pellets": pellets, "guards": guards}


static func _finite_vector(value: Vector3) -> bool:
	return is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
