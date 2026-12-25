# SPDX-License-Identifier: GPL-2.0-or-later
# SG v1.1 bg_public.h:1338-1347 (MASK_SOLID, MASK_SHOT); game/g_weapon.c:56-64 (Weapon_Trace,
# MASK_SHOT at :63), :227-300 (CheckKnifeAttack: the box at :263 is MASK_SHOT, the 32-unit wall
# line at :276 is Weapon_Trace), :587 Bullet_Fire (Weapon_Trace at :639 and :708, the exit-face
# trace at :807 asks MASK_SOLID|CONTENTS_BODY), :936 ShotgunPellet (Weapon_Trace at :960 and
# :1030); game/bg_misc.c:3137-3202 (BG_ShootThruWall, MASK_SHOT at :3177-3202).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## MASK_SHOT excludes CONTENTS_PLAYERCLIP. Substitute the missiles' solid world copy to
## ignore clip, botclip and ladder brushes while retaining other layer 1 entities.
## Without a registered copy, preserve the original mask and exclusions.

const WorldShapes = preload("res://scripts/adapters/weapons/missile_world_shapes.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const WORLD_LAYER: int = CollisionLayers.WORLD_LAYER
const META: StringName = &"shot_world"


## Both must be in the tree. A later call replaces an earlier one.
static func register(copy: StaticBody3D, source: StaticBody3D) -> void:
	if copy == null or source == null or not copy.is_inside_tree():
		return
	copy.get_world_3d().set_meta(META, {"copy": copy.get_instance_id(), "source": source.get_instance_id(), "source_rid": source.get_rid()})


## Only if `copy` is the one registered there.
static func unregister(copy: StaticBody3D) -> void:
	if copy == null or not is_instance_valid(copy) or not copy.is_inside_tree():
		return
	var world: World3D = copy.get_world_3d()
	if world.has_meta(META) and int((world.get_meta(META) as Dictionary).get("copy", 0)) == copy.get_instance_id():
		world.remove_meta(META)


## Invalid when no copy is in force: none registered, or the copy or source is gone or out of the tree.
static func source_rid(world: World3D) -> RID:
	if world == null or not world.has_meta(META):
		return RID()
	var entry: Dictionary = world.get_meta(META)
	var copy: Object = instance_from_id(int(entry.get("copy", 0)))
	var source: Object = instance_from_id(int(entry.get("source", 0)))
	if not copy is Node or not source is Node or not (copy as Node).is_inside_tree() or not (source as Node).is_inside_tree():
		return RID()
	return entry.get("source_rid", RID()) as RID


## The think mirror holds a counterpart, so a MASK_SHOT trace in the mirror asks the same copy.
static func copy_of(world: World3D) -> StaticBody3D:
	if not source_rid(world).is_valid():
		return null
	return instance_from_id(int((world.get_meta(META) as Dictionary).get("copy", 0))) as StaticBody3D


static func mask(world: World3D, collision_mask: int) -> int:
	if (collision_mask & WORLD_LAYER) != 0 and source_rid(world).is_valid():
		return collision_mask | WorldShapes.LAYER
	return collision_mask


static func exclude(world: World3D, rids: Array[RID]) -> Array[RID]:
	var rid: RID = source_rid(world)
	if not rid.is_valid():
		return rids
	var out: Array[RID] = rids.duplicate()
	out.append(rid)
	return out


static func ray(world: World3D, from: Vector3, to: Vector3, collision_mask: int, rids: Array[RID]) -> PhysicsRayQueryParameters3D:
	return PhysicsRayQueryParameters3D.create(from, to, mask(world, collision_mask), exclude(world, rids))
