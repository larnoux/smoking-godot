# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item pose: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/cgame/cg_ents.c CG_Item,
# g_sg_utils.c G_SetItemBox.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive.
# Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## How a weapon model lies on the ground, shared by a dropped item and a rested stick.

## cg_ents.c.
const WEAPON_SCALE: float = 1.5
## cg_ents.c, on top of the weapon scale.
const DYNAMITE_SHRINK: float = 0.7
## G_SetItemBox lays every weapon but the knife on its side; the GLBs' forward axis is +X.
const LYING_ROLL_DEGREES: float = 90.0


static func lying_dynamite_pose(visual: Node3D, turn: float) -> Transform3D:
	var lying := Basis(Vector3.UP, deg_to_rad(turn)) * Basis(Vector3.RIGHT, deg_to_rad(LYING_ROLL_DEGREES))
	var bounds: AABB = bounds_of(visual)
	# CG_Item takes the midpoint off through the shrunk axes and scales the drawn
	# model up afterwards, so the offset carries the shrink and not the 1.5.
	var offset: Vector3 = Vector3.ZERO if bounds.size.is_zero_approx() else lying * (-bounds.get_center() * DYNAMITE_SHRINK / 32.0)
	return Transform3D(lying.scaled(Vector3.ONE * DYNAMITE_SHRINK * WEAPON_SCALE / 32.0), offset)


## In `root`'s own space, read without the tree so a view can be posed before it is shown.
static func bounds_of(root: Node3D) -> AABB:
	var bounds := AABB()
	var started := false
	for box: AABB in mesh_boxes(root, Transform3D.IDENTITY):
		if started:
			bounds = bounds.merge(box)
		else:
			bounds = box
			started = true
	return bounds


static func mesh_boxes(node: Node, to_root: Transform3D) -> Array[AABB]:
	var found: Array[AABB] = []
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		found.append(to_root * (node as MeshInstance3D).get_aabb())
	for child: Node in node.get_children():
		var reached := to_root
		if child is Node3D:
			reached = to_root * (child as Node3D).transform
		found.append_array(mesh_boxes(child, reached))
	return found
