extends RefCounted
## DeathAnimRule.decide_falloff's box trace in source space (Quake units, Z up), answered by
## Godot physics as the trap_Trace fields the rule reads. A box that does not move is only
## asked whether it overlaps, all player_die asks of it. The victim is excluded, as the
## original zeroes its contents for the sweep.

const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")

## MASK_SHOT without the corpse layer: the fall-off check is a movement question, and
## MASK_PLAYERSOLID (bg_public.h:1339) has no CONTENTS_CORPSE, so a body on the ground never
## decides whether the next one has room to fall.
const SHOT_MASK: int = 7

var _space: PhysicsDirectSpaceState3D
var _exclude: Array[RID] = []
## For tests and the profiler.
var traces: int = 0


func _init(space: PhysicsDirectSpaceState3D, exclude: Array[RID] = []) -> void:
	_space = space
	_exclude.assign(exclude)


func as_callable() -> Callable:
	return Callable(self, "trace")


func trace(start: Vector3, end: Vector3, mins: Vector3, maxs: Vector3) -> Dictionary:
	traces += 1
	var box := BoxShape3D.new()
	var size: Vector3 = maxs - mins
	# Source (x, y, z) is Godot (-x, z, y); a size has no sign, so only y and z swap.
	box.size = Vector3(size.x, size.z, size.y) / SourceSpace.UNITS_PER_METRE
	box.margin = 0.001
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = box
	query.collision_mask = SHOT_MASK
	query.exclude = _exclude
	query.margin = 0.0
	var centre_offset: Vector3 = SourceSpace.godot_vector((mins + maxs) * 0.5)
	var from: Vector3 = SourceSpace.godot_point(start) + centre_offset
	query.transform = Transform3D(Basis.IDENTITY, from)
	var start_solid: bool = not _space.intersect_shape(query, 1).is_empty()
	if start == end:
		return {"fraction": 0.0 if start_solid else 1.0, "start_solid": start_solid, "all_solid": start_solid}
	if start_solid:
		return {"fraction": 0.0, "start_solid": true, "all_solid": true}
	query.motion = SourceSpace.godot_point(end) + centre_offset - from
	var fractions: PackedFloat32Array = _space.cast_motion(query)
	var fraction: float = 1.0 if fractions.is_empty() else float(fractions[0])
	return {"fraction": fraction, "start_solid": false, "all_solid": false}
