# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived shoot-through-wall rules: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/bg_misc.c:3119-3228
# (`prefixInfo` and `BG_ShootThruWall`), code/game/g_weapon.c:762-830
# (`Bullet_Fire`'s penetration loop), code/qcommon/surfaceflags.h:74-112.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends RefCounted
## `BG_ShootThruWall` arithmetic in source units: the material table, the probe geometry and
## the distance and damage rules. The trace is an adapter's.

const SURF_METAL: int = 0x1000
const SURF_WOOD: int = 0x80000
const SURF_CLOTH: int = 0x100000
const SURF_DIRT: int = 0x200000
const SURF_GLASS: int = 0x400000
const SURF_PLANT: int = 0x800000
const SURF_SAND: int = 0x1000000
const SURF_SNOW: int = 0x2000000
const SURF_STONE: int = 0x4000000
const SURF_WATER: int = 0x8000000
const SURF_GRASS: int = 0x10000000

## `prefixInfo` order: the first matching row wins. `radius`, `weight` and `particles` are
## what `CG_LaunchImpactParticle` reads (cg_sg_utils.c:780-800); `fallingfactor` is 1 for
## every row and read nowhere, so it is not carried.
const MATERIALS: Array[Dictionary] = [
	{"name": "metal", "flag": SURF_METAL, "thickness": 0.1, "radius": 1.9, "weight": 1.2, "particles": 7},
	{"name": "wood", "flag": SURF_WOOD, "thickness": 1.0, "radius": 1.6, "weight": 1.0, "particles": 10},
	{"name": "cloth", "flag": SURF_CLOTH, "thickness": 0.2, "radius": 1.0, "weight": 0.75, "particles": 7},
	{"name": "dirt", "flag": SURF_DIRT, "thickness": 0.7, "radius": 4.0, "weight": 1.0, "particles": 15},
	{"name": "glass", "flag": SURF_GLASS, "thickness": 0.5, "radius": 0.6, "weight": 1.2, "particles": 5},
	{"name": "plant", "flag": SURF_PLANT, "thickness": 2.0, "radius": 4.0, "weight": 1.0, "particles": 7},
	{"name": "sand", "flag": SURF_SAND, "thickness": 0.3, "radius": 0.6, "weight": 0.85, "particles": 25},
	{"name": "snow", "flag": SURF_SNOW, "thickness": 0.4, "radius": 4.0, "weight": 0.85, "particles": 15},
	{"name": "stone", "flag": SURF_STONE, "thickness": 0.3, "radius": 4.0, "weight": 1.0, "particles": 15},
	{"name": "water", "flag": SURF_WATER, "thickness": 1.0, "radius": 0.6, "weight": 1.0, "particles": 15},
	{"name": "grass", "flag": SURF_GRASS, "thickness": 2.0, "radius": 7.0, "weight": 0.9, "particles": 7},
]

## `prefixInfo`'s last row, flag 0. Kept out of the table, where it would make every
## unflagged face penetrable; the impact lookup falls back to it, as the source's
## `|| !prefixInfo[i].surfaceFlags` does (bg_misc.c:3133, cg_sg_utils.c:782-783).
const OTHER_MATERIAL: Dictionary = {"name": "other", "flag": 0, "thickness": 0.5, "radius": 0.8, "weight": 1.0, "particles": 10}

## `factor *= 2.5f` in BG_ShootThruWall; the shipped step does not depend on damage.
const STRENGTH: float = 2.5
## `for(i = 1; i < 10; i++)`: nine forward probes, one step apart.
const MAX_PROBES: int = 9
## `#define CHECK 2.0f`, the half-extent of the box used past the wall.
const PROBE_HALF_EXTENT: float = 2.0
## `#define MAX_DISTANCE 300`.
const MAX_DISTANCE: float = 300.0
## `VectorMA(start, 10000, dir, trend)` looks for anything beyond the wall.
const BEYOND_DISTANCE: float = 10000.0
## `VectorMA(start, -100, dir, trend)` walks back to the exact exit surface.
const BACK_TRACE_DISTANCE: float = 100.0
## `Bullet_Fire` re-enters `pistolfire` while `++shootcount < 10`.
const MAX_SEGMENTS: int = 10
## `if(distance > *damage*6.0f) break;`
const DAMAGE_REACH: float = 6.0


## "" when no row matches, and the bullet cannot pass.
static func material_name(surface_flags: int) -> String:
	for material: Dictionary in MATERIALS:
		if surface_flags & int(material["flag"]):
			return str(material["name"])
	return ""


## The "other" row when no material matches.
static func impact_material(surface_flags: int) -> Dictionary:
	for material: Dictionary in MATERIALS:
		if surface_flags & int(material["flag"]):
			return material
	return OTHER_MATERIAL


## 0.0 for a surface with no material flag.
static func thickness_for(surface_flags: int) -> float:
	for material: Dictionary in MATERIALS:
		if surface_flags & int(material["flag"]):
			return float(material["thickness"])
	return 0.0


static func penetrable_surface(surface_flags: int) -> bool:
	return thickness_for(surface_flags) > 0.0


static func probe_step(surface_flags: int) -> float:
	return thickness_for(surface_flags) * STRENGTH


## `index` is 1-based, as in the source loop; offsets run forward from the impact point.
static func probe_span(surface_flags: int, index: int) -> Vector2:
	var step := probe_step(surface_flags)
	return Vector2(float(index) * step, float(index + 1) * step)


## Both source rules are breaks: a wall past either limit stops the bullet rather than
## weakening it.
static func distance_allows(damage: float, distance: float) -> bool:
	if distance > damage * DAMAGE_REACH:
		return false
	return distance <= MAX_DISTANCE


## `*damage *= 0.5f*sqrt((MAX_DISTANCE-distance)/MAX_DISTANCE);`
static func damage_after(damage: float, distance: float) -> float:
	return damage * 0.5 * sqrt((MAX_DISTANCE - distance) / MAX_DISTANCE)
