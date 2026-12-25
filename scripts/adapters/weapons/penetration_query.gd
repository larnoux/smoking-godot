# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived adaptation of `BG_ShootThruWall`: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/bg_misc.c:3136-3228.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later.
extends RefCounted
## Use a point query for Q3 startsolid and sweep a cube of side 2 * CHECK with cast_motion
## for point and box penetration traces. The domain computes the result.

const Rules = preload("res://scripts/domain/weapons/surface_penetration.gd")

const SCALE: float = 1.0 / 32.0

## Wide enough to meet the face the trace landed on, narrow enough to miss the next surface.
const FACE_PROBE_UNITS: float = 0.5


## `impact` and `muzzle` in Godot metres, `damage` the source damage reaching the wall; the
## crossed distance comes back in source units.
static func resolve(
	space: PhysicsDirectSpaceState3D,
	impact: Vector3,
	muzzle: Vector3,
	surface_flags: int,
	damage: float,
	collision_mask: int = 1,
	exclude: Array[RID] = [],
) -> Dictionary:
	var stopped := {"penetrated": false, "material": Rules.material_name(surface_flags)}
	if space == null or damage <= 0.0 or not Rules.penetrable_surface(surface_flags):
		return stopped
	var separation := impact - muzzle
	if separation.length_squared() <= 0.0:
		return stopped
	var direction := separation.normalized()
	# The source walks forward one wall thickness at a time and takes the first
	# probe whose start is no longer inside solid.
	for index: int in range(1, Rules.MAX_PROBES + 1):
		var span := Rules.probe_span(surface_flags, index)
		var probe_start := impact + direction * (span.x * SCALE)
		var probe_end := impact + direction * (span.y * SCALE)
		if _point_solid(space, probe_start, collision_mask, exclude):
			continue
		# "trace into the direction and look if the level has ended after that
		# wall": an open probe with nothing beyond it means the bullet would
		# leave the map, and the source refuses to penetrate.
		var beyond := _box_sweep(space, probe_end, impact + direction * (Rules.BEYOND_DISTANCE * SCALE), collision_mask, exclude)
		if bool(beyond["start_solid"]) or not bool(beyond["hit"]):
			return stopped
		# "get exact endpoint (shoot into the other direction)".
		var backward := _box_sweep(space, probe_end, impact - direction * (Rules.BACK_TRACE_DISTANCE * SCALE), collision_mask, exclude)
		# An empty backward trace hands back a point behind the shooter (the source too,
		# bg_misc.c:3186). Face gone: a pane this bullet broke (g_mover.c:1438-1450), resume at
		# the impact. Face present: no licence to cross.
		var exit_point: Vector3 = backward["position"]
		if not bool(backward["hit"]):
			if _face_present(space, impact, direction, collision_mask, exclude):
				return stopped
			exit_point = impact
		var distance := impact.distance_to(exit_point) / SCALE
		if not Rules.distance_allows(damage, distance):
			# Both source distance rules `break` out of the probe loop.
			break
		var crossing := {
			"penetrated": true,
			"material": Rules.material_name(surface_flags),
			"exit": exit_point,
			"damage": Rules.damage_after(damage, distance),
			"distance_source": distance,
		}
		crossing.merge(_exit_surface(space, exit_point, impact, collision_mask, exclude))
		return crossing
	return stopped


## The far face, for the second `EV_BULLET_HIT_WALL`. Stops at the entry point, not the muzzle as
## `Bullet_Fire` does, so a just-destroyed breakable does not mark an unrelated surface.
static func _exit_surface(space: PhysicsDirectSpaceState3D, exit_point: Vector3, impact: Vector3, collision_mask: int, exclude: Array[RID]) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(exit_point, impact, collision_mask, exclude)
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		return {}
	return {"exit_position": hit["position"], "exit_normal": hit["normal"]}


## A ray, because it sees a face it starts flush against where a swept shape does not.
static func _face_present(space: PhysicsDirectSpaceState3D, impact: Vector3, direction: Vector3, collision_mask: int, exclude: Array[RID]) -> bool:
	var reach := direction * (FACE_PROBE_UNITS * SCALE)
	var query := PhysicsRayQueryParameters3D.create(impact - reach, impact + reach, collision_mask, exclude)
	return not space.intersect_ray(query).is_empty()


static func _point_solid(space: PhysicsDirectSpaceState3D, point: Vector3, collision_mask: int, exclude: Array[RID]) -> bool:
	var query := PhysicsPointQueryParameters3D.new()
	query.position = point
	query.collision_mask = collision_mask
	query.exclude = exclude
	return not space.intersect_point(query, 1).is_empty()


## A sweep that begins inside solid is Q3's `startsolid`.
static func _box_sweep(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, collision_mask: int, exclude: Array[RID]) -> Dictionary:
	var motion := to - from
	if motion.length_squared() <= 0.0:
		return {"hit": false, "start_solid": false, "position": from}
	var box := BoxShape3D.new()
	box.size = Vector3.ONE * (2.0 * Rules.PROBE_HALF_EXTENT * SCALE)
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = box
	query.transform = Transform3D(Basis.IDENTITY, from)
	query.motion = motion
	query.margin = 0.0
	query.collision_mask = collision_mask
	query.exclude = exclude
	if not space.intersect_shape(query, 1).is_empty():
		return {"hit": true, "start_solid": true, "position": from}
	var fractions: PackedFloat32Array = space.cast_motion(query)
	if fractions[0] >= 1.0:
		return {"hit": false, "start_solid": false, "position": to}
	return {"hit": true, "start_solid": false, "position": from + motion * fractions[0]}
