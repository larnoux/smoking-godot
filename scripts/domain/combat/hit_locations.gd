# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived hit location order, mesh names, fore/back names and body parts:
# Smokin' Guns v1.1 commit 633725a6276cf2ab1be878d37fde0c953e79668a,
# game/bg_public.h hit_locations and PART_* (1470-1512), game/bg_misc.c hit_info
# (3411-3434).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The original's 19 body hit locations. An index is the `hit_locations` enum value that
## `G_HitModelCheck` returns and `lasthurt_location` stores. The ids match the body damage
## lab's region ids, so both name a location with the same key.

const COUNT: int = 19
const NONE: int = -1

const HEAD: int = 0
const NECK: int = 1
const SHOULDER_R: int = 2
const UPPER_ARM_R: int = 3
const LOWER_ARM_R: int = 4
const HAND_R: int = 5
const SHOULDER_L: int = 6
const UPPER_ARM_L: int = 7
const LOWER_ARM_L: int = 8
const HAND_L: int = 9
const CHEST: int = 10
const STOMACH: int = 11
const UPPER_LEG_R: int = 12
const LOWER_LEG_R: int = 13
const FOOT_R: int = 14
const UPPER_LEG_L: int = 15
const LOWER_LEG_L: int = 16
const FOOT_L: int = 17
const PELVIS: int = 18

## `PART_*`. `PART_NONE` is what the original stores for a hurt with no location.
const PART_NONE: int = 0
const PART_HEAD: int = 1
const PART_UPPER: int = 2
const PART_LOWER: int = 3

const IDS: Array[StringName] = [
	&"head",
	&"neck",
	&"shoulder_r",
	&"upper_arm_r",
	&"lower_arm_r",
	&"hand_r",
	&"shoulder_l",
	&"upper_arm_l",
	&"lower_arm_l",
	&"hand_l",
	&"chest",
	&"stomach",
	&"upper_leg_r",
	&"lower_leg_r",
	&"foot_r",
	&"upper_leg_l",
	&"lower_leg_l",
	&"foot_l",
	&"pelvis",
]

## `hit_info[].meshname`: the mesh name inside the `.hit` files.
const MESH_NAMES: Array[String] = [
	"hit_h_head",
	"hit_u_neck",
	"hit_u_shoulder_r",
	"hit_u_upper_arm_r",
	"hit_u_lower_arm_r",
	"hit_u_hand_r",
	"hit_u_shoulder_l",
	"hit_u_upper_arm_l",
	"hit_u_lower_arm_l",
	"hit_u_hand_l",
	"hit_u_chest",
	"hit_u_stomach",
	"hit_l_upper_leg_r",
	"hit_l_lower_leg_r",
	"hit_l_foot_r",
	"hit_l_upper_leg_l",
	"hit_l_lower_leg_l",
	"hit_l_foot_l",
	"hit_l_pelvis",
]

## `hit_info[].forename`, for a hit from the front.
const FORE_NAMES: Array[String] = [
	"head", "neck", "shoulder", "arm", "arm", "hand", "shoulder", "arm", "arm", "hand",
	"chest", "stomach", "leg", "leg", "foot", "leg", "leg", "foot", "groin",
]

## `hit_info[].backname`.
const BACK_NAMES: Array[String] = [
	"head", "neck", "shoulder", "arm", "arm", "hand", "shoulder", "arm", "arm", "hand",
	"back", "back", "leg", "leg", "foot", "leg", "leg", "foot", "butt",
]

## `hit_info[].hit_part`: the `.hit` file and pose transform of a location.
const PARTS: PackedInt32Array = [
	PART_HEAD,
	PART_UPPER, PART_UPPER, PART_UPPER, PART_UPPER, PART_UPPER, PART_UPPER,
	PART_UPPER, PART_UPPER, PART_UPPER, PART_UPPER, PART_UPPER,
	PART_LOWER, PART_LOWER, PART_LOWER, PART_LOWER, PART_LOWER, PART_LOWER, PART_LOWER,
]


static func is_valid(location: int) -> bool:
	return location >= 0 and location < COUNT


static func id_of(location: int) -> StringName:
	return IDS[location] if is_valid(location) else &""


static func index_of(id: StringName) -> int:
	return IDS.find(id)


static func part_of(location: int) -> int:
	return PARTS[location] if is_valid(location) else PART_NONE


static func mesh_name(location: int) -> String:
	return MESH_NAMES[location] if is_valid(location) else ""


static func fore_name(location: int) -> String:
	return FORE_NAMES[location] if is_valid(location) else ""


static func back_name(location: int) -> String:
	return BACK_NAMES[location] if is_valid(location) else ""


## `G_ParseHitFile`'s lookup: only the file's own part, exact name.
static func index_for_mesh(part: int, name: String) -> int:
	for location: int in range(COUNT):
		if PARTS[location] == part and MESH_NAMES[location] == name:
			return location
	return NONE
