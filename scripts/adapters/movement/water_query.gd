## The source's `pointcontents` for `PM_SetWaterLevel` and `PM_CheckWaterJump`, answered
## from the `WaterVolume` liquid areas, the only content bits in the port. Observations only.
extends RefCounted

const WaterVolume = preload("res://scripts/adapters/maps/water_volume.gd")
const WaterMovementRules = preload("res://scripts/domain/movement/water_movement_rules.gd")


## Lets a dry scene skip sampling.
static func world_has_liquid() -> bool:
	return WaterVolume.live_count > 0


## A liquid built from a curved patch is a triangle mesh with no interior, so it reads dry.
static func contents_at(space: PhysicsDirectSpaceState3D, point: Vector3) -> int:
	if WaterVolume.rejects(point):
		return 0
	var query := PhysicsPointQueryParameters3D.new()
	query.position = point
	query.collision_mask = WaterVolume.LIQUID_LAYER
	query.collide_with_bodies = false
	query.collide_with_areas = true
	FrameProfiler.count(&"space queries")
	var contents := 0
	for hit: Dictionary in space.intersect_point(query, 8):
		var collider: Object = hit.get("collider")
		if collider is Area3D and collider.get("contents") != null:
			contents |= int(collider.get("contents"))
	return contents


## The three `PM_SetWaterLevel` samples above a feet-origin body position.
static func sample_contents(
	space: PhysicsDirectSpaceState3D, feet: Vector3, eye_height: float
) -> PackedInt32Array:
	var samples := PackedInt32Array()
	for height: float in WaterMovementRules.sample_heights(eye_height):
		samples.append(contents_at(space, feet + Vector3.UP * height))
	return samples


## `PM_CheckWaterJump`'s two probes. "Empty" above the ledge also rejects liquid, as the
## source's every-content test does, so a submerged ledge cannot be climbed.
static func water_jump_observation(
	space: PhysicsDirectSpaceState3D,
	feet: Vector3,
	forward: Vector3,
	exclude: Array[RID],
	solid_mask: int = 1
) -> Dictionary:
	var flat := Vector3(forward.x, 0.0, forward.z)
	if flat.length() <= 0.0:
		return {"barrier": false, "clear_above": false}
	var ahead := feet + flat.normalized() * WaterMovementRules.WATER_JUMP_REACH
	var barrier := ahead + Vector3.UP * WaterMovementRules.WATER_JUMP_BARRIER_HEIGHT
	var above := ahead + Vector3.UP * WaterMovementRules.WATER_JUMP_CLEAR_HEIGHT
	return {
		"barrier": _solid_at(space, barrier, exclude, solid_mask),
		"clear_above": (
			not _solid_at(space, above, exclude, solid_mask)
			and contents_at(space, above) == 0
		),
	}


static func _solid_at(
	space: PhysicsDirectSpaceState3D, point: Vector3, exclude: Array[RID], solid_mask: int
) -> bool:
	var query := PhysicsPointQueryParameters3D.new()
	query.position = point
	query.collision_mask = solid_mask
	query.collide_with_areas = false
	query.exclude = exclude
	FrameProfiler.count(&"space queries")
	return not space.intersect_point(query, 1).is_empty()
