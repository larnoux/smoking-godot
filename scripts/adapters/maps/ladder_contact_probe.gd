# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed ladder contact: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# bg_pmove.c (CheckLadder) and qcommon/cm_trace.c. Copyright 1999-2005 Id Software;
# 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends RefCounted
## Each sweep starts `SWEEP_BACKOFF` behind its pose and runs that much further plus the inset,
## because `cast_motion` skips a body the shape already touches. The
## inset is the original's own resting distance off a plane (`CM_TraceThroughBrush`,
## cm_trace.c:548-559), so a resting or pressing body touches nothing at the start; a box
## wholly inside a brush grips nothing, as `startsolid` carries no surface flags.

const SURF_LADDER := 8
## 0.125 units, `SURFACE_CLIP_EPSILON` (qcommon/cm_local.h:135).
const SURFACE_CLIP_EPSILON: float = 0.125 / 32.0
## More than Jolt's `penetration_slop` of 2 cm: at exactly two a box 2 cm into a surface is
## flush again after backing off, and blind.
const SWEEP_BACKOFF: float = 0.03
## 0.02 units past the safe fraction, absolute so the back-off does not deepen it: a deeper poke
## can reach a second surface behind the one that carries the flags.
const SWEEP_POKE: float = 0.02 / 32.0
var _kernel := ScriptKernel.new()


## `flags_of(collider: Object, shape_index: int, normal: Vector3) -> int` reads a surface's flags.
func observe(space: PhysicsDirectSpaceState3D, sweep_box: BoxShape3D, transform: Transform3D,
		actor_rid: RID, forward: Vector3, flags_of: Callable) -> Dictionary:
	if _kernel != null:
		var observation: Dictionary = _kernel.observe(space, sweep_box, transform, actor_rid, forward)
		var rest: Dictionary = observation.rest
		var flags := 0
		if not rest.is_empty():
			flags = flags_of.call(instance_from_id(int(rest.collider_id)), int(rest.shape), rest.normal)
		return {"contact": bool(observation.forward_hit) and (flags & SURF_LADDER) != 0, "ground_below": bool(observation.ground_below)}
	var down30 := sweep(space, sweep_box, transform, actor_rid, Vector3.ZERO, Vector3.DOWN * (30.0 / 32.0), flags_of)
	var ground20 := bool(sweep(space, sweep_box, transform, actor_rid, Vector3.ZERO, Vector3.DOWN * (20.0 / 32.0), flags_of).get("hit", false))
	var offset := Vector3.DOWN * (20.0 / 32.0) if not bool(down30.get("hit", false)) else Vector3.ZERO
	var ahead := sweep(space, sweep_box, transform, actor_rid, offset, forward * (2.0 / 32.0), flags_of)
	return {"contact": bool(ahead.get("hit", false)) and (int(ahead.get("flags", 0)) & SURF_LADDER) != 0, "ground_below": ground20}


## One trace as a fresh swept query: `{hit}`, and `flags` of the nearest contact on a hit.
static func sweep(space: PhysicsDirectSpaceState3D, sweep_box: BoxShape3D, transform: Transform3D,
		actor_rid: RID, offset: Vector3, motion: Vector3, flags_of: Callable) -> Dictionary:
	var back: Vector3 = motion.normalized() * SWEEP_BACKOFF
	var inset: Vector3 = motion.normalized() * SURFACE_CLIP_EPSILON
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = sweep_box
	query.transform = transform
	query.transform.origin += offset - back
	query.motion = motion + inset + back
	query.margin = 0.001
	query.collision_mask = 1
	query.exclude = [actor_rid]
	var fractions := space.cast_motion(query)
	if fractions[0] >= 1.0: return {"hit": false}
	var travel: float = maxf(query.motion.length(), SWEEP_POKE)
	query.transform.origin += query.motion * minf(1.0, fractions[1] + SWEEP_POKE / travel)
	query.motion = Vector3.ZERO
	var rest := space.get_rest_info(query)
	var flags := 0
	if not rest.is_empty(): flags = flags_of.call(instance_from_id(int(rest.collider_id)), int(rest.shape), rest.normal)
	return {"hit": true, "flags": flags}


class ScriptKernel extends RefCounted:
	var _query := PhysicsShapeQueryParameters3D.new()
	var _excluded: Array[RID] = [RID()]

	func _init() -> void:
		_query.margin = 0.001
		_query.collision_mask = 1

	func observe(space: PhysicsDirectSpaceState3D, shape: BoxShape3D, transform: Transform3D,
			actor_rid: RID, forward: Vector3) -> Dictionary:
		_query.shape_rid = shape.get_rid()
		_excluded[0] = actor_rid
		_query.exclude = _excluded
		var down30 := _cast(space, transform, Vector3.ZERO, Vector3.DOWN * (30.0 / 32.0))
		var down20 := _cast(space, transform, Vector3.ZERO, Vector3.DOWN * (20.0 / 32.0))
		var offset := Vector3.DOWN * (20.0 / 32.0) if down30[0] >= 1.0 else Vector3.ZERO
		var ahead := _cast(space, transform, offset, forward * (2.0 / 32.0))
		var forward_hit := not (ahead[0] >= 1.0)
		var rest := {}
		if forward_hit:
			var motion := _query.motion
			var travel := maxf(motion.length(), SWEEP_POKE)
			_query.transform.origin += motion * minf(1.0, ahead[1] + SWEEP_POKE / travel)
			_query.motion = Vector3.ZERO
			rest = space.get_rest_info(_query)
		return {"ground_below": not (down20[0] >= 1.0), "forward_hit": forward_hit, "rest": rest}

	func _cast(space: PhysicsDirectSpaceState3D, transform: Transform3D, offset: Vector3,
			motion: Vector3) -> PackedFloat32Array:
		var direction := motion.normalized()
		var back := direction * SWEEP_BACKOFF
		var inset := direction * SURFACE_CLIP_EPSILON
		transform.origin += offset - back
		_query.transform = transform
		_query.motion = motion + inset + back
		return space.cast_motion(_query)
