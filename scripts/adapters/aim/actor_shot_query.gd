# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived eye/shot adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# bg_misc.c BG_ModifyEyeAngles; g_weapon.c CalcMuzzlePointOrigin/Bullet_Fire/CheckKnifeAttack.
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2000-2003 Iron Claw Interactive;
# Copyright (C) 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
# See docs/PROVENANCE.md for unresolved obligations.
extends RefCounted
## Shot, stab and wall-continuation casts from an actor's pivoted eye.

const Ballistics = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const BoxedShotQuery = preload("res://scripts/adapters/aim/boxed_shot_query.gd")
const EyePivot = preload("res://scripts/adapters/aim/eye_pivot.gd")
const WeaponBoreQuery = preload("res://scripts/adapters/aim/weapon_bore_query.gd")
## Every MASK_SHOT trace takes its mask and exclusion from it: MASK_SHOT has no
## CONTENTS_PLAYERCLIP (bg_public.h:1346), so clip brushes are no wall to a shot.
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")
## MASK_SHOT (bg_public.h:1346): world 1, living bodies 2, a built gatling's column 4 and
## a queued corpse 8 (CONTENTS_CORPSE, which MASK_PLAYERSOLID, bg_public.h:1339, lacks).
const SHOT_MASK: int = 15
const WORLD_MASK: int = 1
# Knife stab, g_weapon.c CheckKnifeAttack: BOX 20, VectorMA(muzzle, 10, ...), and
# the 32-unit second trace for a box that starts inside the world.
const MELEE_BOX_HALF_LEGACY: float = 20.0
const MELEE_REACH_LEGACY: float = 10.0
const MELEE_WALL_LINE_LEGACY: float = 32.0


func cast_from_actor(actor: CharacterBody3D, aim: Vector2, offset: Vector2) -> Dictionary:
	if actor.has_method("is_boxed_aim_enabled") and bool(actor.call("is_boxed_aim_enabled")):
		return BoxedShotQuery.cast_from_actor(actor, offset, SHOT_MASK)
	return cast_vanilla_from_actor(actor, aim, offset)


func cast_vanilla_from_actor(actor: CharacterBody3D, aim: Vector2, offset: Vector2) -> Dictionary:
	var origin: Vector3 = corrected_origin(actor, aim)
	var space := actor.get_world_3d().direct_space_state
	var basis: Basis = Ballistics.aim_basis(aim)
	var end: Vector3 = origin - basis.z * Ballistics.FORWARD_DISTANCE + basis.x * offset.x + basis.y * offset.y
	var ray := ShotWorld.ray(actor.get_world_3d(), origin, end, SHOT_MASK, [actor.get_rid()] as Array[RID])
	FrameProfiler.count(&"space queries")
	var hit: Dictionary = space.intersect_ray(ray)
	return {
		"origin": origin,
		"end": end,
		"hit": hit,
		"distance_legacy": (actor.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(hit.get("position", end)) * 32.0,
	}


## A mounted Gatling's Free/Dynamic aim shot: the vanilla line, but from `muzzle` (the bottom
## barrel's opening) under the bore guard. World between the eye (pivoted for `view`) and the
## muzzle, or around the muzzle, casts nothing: the line ends at the muzzle.
func cast_from_muzzle(actor: CharacterBody3D, muzzle: Vector3, aim: Vector2, offset: Vector2, view: Vector2) -> Dictionary:
	var world: World3D = actor.get_world_3d()
	var basis: Basis = Ballistics.aim_basis(aim)
	var end: Vector3 = muzzle - basis.z * Ballistics.FORWARD_DISTANCE + basis.x * offset.x + basis.y * offset.y
	var length: float = muzzle.distance_to(end)
	var eye: Vector3 = corrected_origin(actor, view)
	var request := {"eye_world": Transform3D(Basis.IDENTITY, eye), "max_distance_m": length,
		"emitters": [{"barrel_index": 0, "bore_world": Transform3D(basis, muzzle)}]}
	var rays: Array[Dictionary] = [{"pellet_index": 0, "barrel_index": 0, "origin": muzzle, "direction": (end - muzzle) / length, "max_distance_m": length}]
	FrameProfiler.count(&"space queries", 3)
	var resolved: Dictionary = WeaponBoreQuery.cast(request, rays, world.direct_space_state, ShotWorld.exclude(world, [actor.get_rid()] as Array[RID]),
		ShotWorld.mask(world, SHOT_MASK), ShotWorld.mask(world, WeaponBoreQuery.GUARD_MASK))
	if not bool(resolved.get("ok", false)):
		push_error("mounted muzzle cast rejected: " + str(resolved.get("error", "unknown")))
		return {"origin": muzzle, "end": muzzle, "hit": {}, "distance_legacy": 0.0, "muzzle_obstructed": true, "guard_contact": {}}
	var pellet: Dictionary = (resolved.pellets as Array)[0]
	var guard: Dictionary = (resolved.guards as Array)[0]
	var hit: Dictionary = pellet.hit
	var reached: Vector3 = hit.get("position", end)
	return {
		"origin": muzzle,
		"end": muzzle if bool(pellet.muzzle_obstructed) else end,
		"hit": hit,
		"distance_legacy": (actor.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(muzzle if bool(pellet.muzzle_obstructed) else reached) * 32.0,
		"muzzle_obstructed": bool(pellet.muzzle_obstructed),
		"guard_contact": guard.guard_contact,
	}


## `CheckKnifeAttack` (g_weapon.c): the first thing the swept box meets takes the stab; a box
## starting inside the world stabs again as a 32-unit line. Port approximations: bodies and
## world sweep separately, a tie goes to the body, SURF_NOIMPACT is not modelled.
func cast_melee_from_actor(actor: CharacterBody3D, aim: Vector2) -> Dictionary:
	var origin: Vector3 = corrected_origin(actor, aim)
	var direction: Vector3 = -Ballistics.aim_basis(aim).z
	var motion: Vector3 = direction * (MELEE_REACH_LEGACY / 32.0)
	var space := actor.get_world_3d().direct_space_state
	var query := PhysicsShapeQueryParameters3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3.ONE * (2.0 * MELEE_BOX_HALF_LEGACY / 32.0)
	query.shape = box
	query.transform = Transform3D(Basis.IDENTITY, origin)
	query.motion = motion
	query.margin = 0.0
	# MASK_SHOT (g_weapon.c:263): a clip brush is no wall, even one the box starts in.
	var world: World3D = actor.get_world_3d()
	query.exclude = ShotWorld.exclude(world, [actor.get_rid()] as Array[RID])
	var world_mask: int = ShotWorld.mask(world, WORLD_MASK)
	# cast_motion ignores a shape the box already overlaps, so startsolid is asked
	# separately and reads as fraction zero.
	var world_fraction: float = _sweep_fraction(space, query, world_mask)
	var body_fraction: float = _sweep_fraction(space, query, SHOT_MASK & ~WORLD_MASK)
	var hit: Dictionary = {}
	var end: Vector3 = origin + motion
	if world_fraction <= 0.0:
		end = origin + direction * (MELEE_WALL_LINE_LEGACY / 32.0)
		var line := ShotWorld.ray(world, origin, end, SHOT_MASK, [actor.get_rid()] as Array[RID])
		FrameProfiler.count(&"space queries")
		hit = space.intersect_ray(line)
	elif body_fraction < 1.0 and body_fraction <= world_fraction:
		hit = _box_contact(space, query, origin + motion * body_fraction, SHOT_MASK & ~WORLD_MASK, -direction)
	elif world_fraction < 1.0:
		hit = _box_contact(space, query, origin + motion * world_fraction, world_mask, -direction)
	return {
		"origin": origin,
		"end": hit.get("position", end),
		"hit": hit,
		"melee_box_half_legacy": MELEE_BOX_HALF_LEGACY,
		"distance_legacy": origin.distance_to(hit.get("position", end)) * 32.0,
	}


func _sweep_fraction(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D, mask: int) -> float:
	query.collision_mask = mask
	FrameProfiler.count(&"space queries")
	if not space.intersect_shape(query, 1).is_empty():
		return 0.0
	FrameProfiler.count(&"space queries")
	var travel: PackedFloat32Array = space.cast_motion(query)
	return travel[1] if travel.size() == 2 else 1.0


## The swept box's contact, shaped as an intersect_ray answer.
func _box_contact(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D, at: Vector3, mask: int, facing: Vector3) -> Dictionary:
	var probe := PhysicsShapeQueryParameters3D.new()
	probe.shape = query.shape
	probe.transform = Transform3D(Basis.IDENTITY, at)
	# A hair of margin: the unsafe fraction can leave the box only just touching.
	probe.margin = 0.004
	probe.exclude = query.exclude
	probe.collision_mask = mask
	FrameProfiler.count(&"space queries")
	var rest: Dictionary = space.get_rest_info(probe)
	if rest.is_empty():
		FrameProfiler.count(&"space queries")
		var touching: Array[Dictionary] = space.intersect_shape(probe, 1)
		if touching.is_empty():
			return {}
		var body: Object = touching[0].get("collider")
		return {"position": at, "normal": facing, "collider_id": int(touching[0].get("collider_id", 0)), "collider": body, "shape": int(touching[0].get("shape", 0)), "rid": touching[0].get("rid")}
	var collider: Object = instance_from_id(int(rest.get("collider_id", 0)))
	return {"position": rest.get("point", at), "normal": rest.get("normal", Vector3.ZERO), "collider_id": int(rest.get("collider_id", 0)), "collider": collider, "shape": int(rest.get("shape", 0)), "rid": rest.get("rid")}


## `Bullet_Fire` after `BG_ShootThruWall`: from the wall's far side to the original end.
## `passent` is not reproduced: Q3 clips the world regardless, so it only skipped a brush
## entity, and the back-trace already leaves the exit clear of the crossed face.
func cast_continuation(actor: CharacterBody3D, muzzle: Vector3, end: Vector3) -> Dictionary:
	var space := actor.get_world_3d().direct_space_state
	var ray := ShotWorld.ray(actor.get_world_3d(), muzzle, end, SHOT_MASK, [actor.get_rid()] as Array[RID])
	FrameProfiler.count(&"space queries")
	var hit: Dictionary = space.intersect_ray(ray)
	return {
		"origin": muzzle,
		"end": end,
		"hit": hit,
		"distance_legacy": (actor.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(hit.get("position", end)) * 32.0,
	}


func corrected_origin(actor: CharacterBody3D, aim: Vector2) -> Vector3:
	# The camera takes the same pivot, or the bullet misses the crosshair. Only world
	# solids constrain it.
	var exclude: Array[RID] = [actor.get_rid()]
	return EyePivot.pivoted(
		actor.get_world_3d().direct_space_state, _eye_of(actor), aim, exclude)


## A leaning actor shoots from its leaned head past the corner; an actor that cannot
## lean (a bot, a fixture) from the upright eye.
static func _eye_of(actor: CharacterBody3D) -> Vector3:
	if actor.has_method("eye_position"):
		return actor.call("eye_position") as Vector3
	return actor.global_position + Vector3.UP * float(actor.call("get_eye_height"))
