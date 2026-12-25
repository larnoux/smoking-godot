# SPDX-License-Identifier: GPL-2.0-or-later
# SG v1.1 bg_public.h:1338-1347 (MASK_SOLID, MASK_SHOT), game/g_missile.c fire_knife,
# fire_dynamite, fire_molotov (clipmask = MASK_SHOT), game/g_missile.c:489-495 (SprotzThink,
# CONTENTS_SOLID), qcommon/cm_trace.c (a trace tests the brushes whose contents it asks for).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## Godot cannot exclude one shape from a body query. Share solid world shapes and metadata
## on a separate layer so missiles and blasts ignore player clips and ladders while
## movement still sees them. Entity bodies remain unchanged.

## A layer no other body uses (1 world and entities, 2 bodies, 4 liquid and the Gatling,
## 8 corpses, 1<<7 ragdoll pieces, 1<<19 sun occluders, 1<<20 sun-only casters).
const LAYER: int = 1 << 21
## The one content MASK_SOLID asks for and MASK_SHOT starts from.
const CONTENTS_SOLID: int = 1
const BODY_NAME := "MissileWorld"


## The direct StaticBody3D child with the most shapes: the reader puts every BSP brush into one.
static func world_body_of(geometry: Node) -> StaticBody3D:
	var best: StaticBody3D = null
	var best_count := 0
	for child: Node in geometry.get_children():
		if not child is StaticBody3D or child.has_meta("map_entity_id"):
			continue
		var count := 0
		for shape: Node in child.get_children():
			if shape is CollisionShape3D:
				count += 1
		if count > best_count:
			best_count = count
			best = child as StaticBody3D
	return best


## A shape whose metadata says no contents is kept: only what the BSP says is not solid is removed.
static func is_missile_solid(shape_node: CollisionShape3D) -> bool:
	var contents := -1
	if shape_node.has_meta("planes"):
		var planes: Variant = shape_node.get_meta("planes")
		if planes is Dictionary:
			for side: Variant in (planes as Dictionary).values():
				if side is Dictionary and (side as Dictionary).has("content_flags"):
					contents = maxi(contents, 0) | int((side as Dictionary)["content_flags"])
	elif shape_node.has_meta("patch"):
		var patch: Variant = shape_node.get_meta("patch")
		if patch is Dictionary and (patch as Dictionary).has("content_flags"):
			contents = int((patch as Dictionary)["content_flags"])
	return contents < 0 or (contents & CONTENTS_SOLID) != 0


## Not yet in the tree.
static func build(source: StaticBody3D) -> StaticBody3D:
	var copy := StaticBody3D.new()
	copy.name = BODY_NAME
	copy.collision_layer = LAYER
	copy.collision_mask = 0
	copy.physics_material_override = source.physics_material_override
	var kept := 0
	var dropped := 0
	for child: Node in source.get_children():
		if not child is CollisionShape3D:
			continue
		var node := child as CollisionShape3D
		if not is_missile_solid(node):
			dropped += 1
			continue
		var twin := CollisionShape3D.new()
		twin.shape = node.shape
		twin.transform = node.transform
		twin.disabled = node.disabled
		for key: StringName in node.get_meta_list():
			twin.set_meta(key, node.get_meta(key))
		copy.add_child(twin)
		kept += 1
	copy.set_meta("kept", kept)
	copy.set_meta("dropped", dropped)
	return copy
