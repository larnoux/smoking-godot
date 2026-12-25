# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived eye/shot adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# bg_misc.c BG_ModifyEyeAngles; g_weapon.c CalcMuzzlePointOrigin/Bullet_Fire.
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2000-2003 Iron Claw Interactive;
# Copyright (C) 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
# See docs/PROVENANCE.md for unresolved obligations.
extends RefCounted
## Godot query adapter. Legacy integer snapping and trace-solver parity are unproven.

const Ballistics = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const BoxedShotQuery = preload("res://scripts/adapters/aim/boxed_shot_query.gd")
const EyePivot = preload("res://scripts/adapters/aim/eye_pivot.gd")

func cast_from_player(player: CharacterBody3D, aim: Vector2, offset: Vector2) -> Dictionary:
	if player.has_method("is_boxed_aim_enabled") and bool(player.call("is_boxed_aim_enabled")):
		return BoxedShotQuery.cast_from_actor(player, offset, 3)
	var space := player.get_world_3d().direct_space_state
	var exclude: Array[RID] = [player.get_rid()]
	var origin: Vector3 = EyePivot.pivoted(space, _eye_of(player), aim, exclude)
	var basis: Basis = Ballistics.aim_basis(aim)
	var end: Vector3 = origin - basis.z * Ballistics.FORWARD_DISTANCE + basis.x * offset.x + basis.y * offset.y
	var ray := PhysicsRayQueryParameters3D.create(origin, end, 3, [player.get_rid()])
	var hit: Dictionary = space.intersect_ray(ray)
	return {
		"origin": origin,
		"end": end,
		"hit": hit,
		"distance_legacy": (player.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(hit.get("position", end)) * 32.0,
	}


## `Bullet_Fire` after `BG_ShootThruWall`: from the wall's far side to the original end.
func cast_continuation(player: CharacterBody3D, muzzle: Vector3, end: Vector3) -> Dictionary:
	var space := player.get_world_3d().direct_space_state
	var hit: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(muzzle, end, 3, [player.get_rid()]))
	return {
		"origin": muzzle,
		"end": end,
		"hit": hit,
		"distance_legacy": (player.global_position + Vector3.UP * (24.0 / 32.0)).distance_to(hit.get("position", end)) * 32.0,
	}


## A leaning actor shoots from its leaned head; one that cannot lean from the upright eye.
static func _eye_of(actor: CharacterBody3D) -> Vector3:
	if actor.has_method("eye_position"):
		return actor.call("eye_position") as Vector3
	return actor.global_position + Vector3.UP * float(actor.call("get_eye_height"))
