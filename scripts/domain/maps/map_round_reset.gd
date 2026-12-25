# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived round-boundary rules: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a. `ClearItems` is game/g_main.c:2089-2163
# with its two spawnflag defines at :2086-2087; its call sites are :2311 (Round
# Teamplay / Bank Robbery, immediately before `g_round++` at :2313) and :3225 (Duel).
# Supporting reads: game/g_mover.c:919-1005 (`InitMover`), :1223-1324 (`SP_func_door`),
# :1348-1429 (`SP_func_door_rotating`), :1433-1450 (`func_breakable_die`),
# :1505-1556 (`SP_func_breakable`); game/g_items.c:471-505 (`RespawnItem`);
# game/g_target.c:185-196 (`Use_Target_Speaker`); game/g_sg_utils.c:471-500
# (`LaunchGatling`); game/g_missile.c:141-168 (`G_InstantExplode`), :436-470
# (`SetWhiskeyPool`), :516-540 (`BottleBreak`), :1258-1290 (`fire_knife`),
# :1385-1450 (`fire_dynamite`), :1456-1480 (`fire_molotov`); game/g_utils.c:478-489
# (`G_FreeEntity`); game/bg_public.h:199-222 (gametype_t), :458-500 (EF_*), :615
# (WP_MOLOTOV), :1194 (MOD_DYNAMITE), :1350-1380 (entityType_t);
# game/g_local.h:50-65 (FL_*), :130 (`gentity_t::flags`).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## What a round boundary (`ClearItems`, `g_main.c:2089-2163`) does to one entity: narrower
## than a match restart's `map_entity_rules.reset`, and a `DOOR_RETURN` door stays put.

const LEAVE_ALONE: int = 0
const FREE: int = 1
const RESPAWN: int = 2
const RESPAWN_IN_PLACE: int = 3
const RESTORE_AND_RESPAWN: int = 4
const RESTART_SOUND: int = 5

const RESTORE_NONE: int = 0
const RESTORE_ORIGIN: int = 1
const RESTORE_ANGLES: int = 2

# Port-local `s.eType` tags compared only for equality, not `entityType_t` ordinals. Sources:
# `g_missile.c:151` (placed dynamite too), `g_sg_utils.c:494` (`LaunchGatling`), `g_mover.c:1545`.
## Includes doors (`ET_MOVER`): their branches select on classname.
const ET_OTHER: int = 0
const ET_MISSILE: int = 1
const ET_TURRET: int = 2
const ET_BREAKABLE: int = 3

# `ClearItems` tests all four on `ent->flags` (`g_local.h:130`): `g_local.h:55`, `g_local.h:60`,
# `bg_public.h:491`, `bg_public.h:492`.
const FL_DROPPED_ITEM: int = 0x00001000
const FL_THROWN_ITEM: int = 0x00010000
## An `EF_*` bit, but `func_breakable_die` also sets it on `ent->flags` (`g_mover.c:1440`).
const EF_BROKEN: int = 0x00400000
const EF_SOUNDOFF: int = 0x00800000

# `g_mover.c:1279`, `g_mover.c:1330`, then `g_main.c:2086` = `g_mover.c:30`, `g_main.c:2087` =
# `g_mover.c:31`. `START_OPEN` on a re-spawn is not modelled: no shipped `func_door` sets it.
const START_OPEN: int = 1
const CRUSHER: int = 4
const DOOR_RETURN: int = 8
const TRIGGER_DOOR: int = 16

# Matched case-insensitively, as `Q_stricmp` does: shipped maps author mixed case.
const CLASS_DOOR: String = "func_door"
const CLASS_DOOR_ROTATING: String = "func_door_rotating"
## Only `SetWhiskeyPool` makes one (`g_missile.c:436`), `ET_OTHER`: its classname clears it.
const CLASS_WHISKEY_POOL: String = "whiskey_pool"
const CLASS_DEATHMATCH_SPAWN: String = "info_player_deathmatch"

# `bg_public.h:199-222` ordinals, the same as `gametype.gd`'s, restated to avoid a preload.
const GT_DUEL: int = 1
const GT_RTP: int = 4
const GT_BR: int = 5

# Port-local tags like `ET_*`: a caller maps its own weapon and means-of-death ids onto them.
const WP_NONE: int = 0
const WP_KNIFE: int = 1
const WP_DYNAMITE: int = 2
const WP_MOLOTOV: int = 3

const MOD_UNKNOWN: int = 0
const MOD_KNIFE: int = 1
const MOD_DYNAMITE: int = 2
const MOD_MOLOTOV: int = 3

## Sent first, to every client (`g_main.c:2093-2095`); the session decides how it travels.
const BROADCAST_ROUND_START: StringName = &"EV_ROUND_START"


static func round_start_broadcast() -> StringName:
	return BROADCAST_ROUND_START


## Frees first, the dead sound test last: items `g_main.c:2101-2108`, missiles `g_main.c:2111-2117`,
## turrets `g_main.c:2130-2132`, doors `g_main.c:2136-2139` (`pos1` re-baselined at `g_mover.c:1246`),
## breakables `g_main.c:2148-2151`, sound `g_main.c:2124-2127`. `spawnflags` is raw; `is_pickup_item`
## is `ent->item != NULL` (`g_main.c:2101`), not `ET_ITEM`.
static func disposition_for(
	entity_type: int,
	classname: String,
	spawnflags: int,
	entity_flags: int,
	is_pickup_item: bool,
	method_of_death: int = MOD_UNKNOWN,
	weapon: int = WP_NONE
) -> int:
	if _same_class(classname, CLASS_WHISKEY_POOL):
		return FREE
	if is_pickup_item:
		if (entity_flags & FL_DROPPED_ITEM) != 0 or (entity_flags & FL_THROWN_ITEM) != 0:
			return FREE
		return RESPAWN
	if entity_type == ET_MISSILE:
		if missile_is_freed(method_of_death, weapon):
			return FREE
		return LEAVE_ALONE
	if entity_type == ET_TURRET:
		return FREE
	if _same_class(classname, CLASS_DOOR):
		return RESPAWN_IN_PLACE if door_is_respawned(classname, spawnflags) else LEAVE_ALONE
	if _same_class(classname, CLASS_DOOR_ROTATING):
		return RESTORE_AND_RESPAWN if door_is_respawned(classname, spawnflags) else LEAVE_ALONE
	if (entity_flags & EF_BROKEN) != 0:
		return RESTORE_AND_RESPAWN
	if (entity_flags & EF_SOUNDOFF) != 0:
		return RESTART_SOUND
	return LEAVE_ALONE


## `g_main.c:2136-2145`: re-spawned only without `DOOR_RETURN`. Never substitute
## `map_entity_rules.gd`'s `automatic_return`, which a `TRIGGER_DOOR` alone also sets.
static func door_is_respawned(classname: String, spawnflags: int) -> bool:
	if not _is_door(classname):
		return false
	return (spawnflags & DOOR_RETURN) == 0


## Origin for the breakable (`g_main.c:2149`). Angles for the rotating door, though the source
## line copies `pos1`: `InitMover` overwrites that dead write (`g_mover.c:984`).
static func restore_field_for(disposition: int, classname: String) -> int:
	if disposition != RESTORE_AND_RESPAWN:
		return RESTORE_NONE
	if _same_class(classname, CLASS_DOOR_ROTATING):
		return RESTORE_ANGLES
	return RESTORE_ORIGIN


## `g_main.c:2113-2116` names only dynamite and the molotov, so a thrown knife
## (`g_missile.c:1269`, `:1279`) crosses the round boundary still flying.
static func missile_is_freed(method_of_death: int, weapon: int) -> bool:
	if method_of_death == MOD_DYNAMITE:
		return true
	return weapon == WP_MOLOTOV


## Dead at the pin: `g_main.c:2124` tests `ent->flags`, where `EF_SOUNDOFF` is never set
## (`g_target.c:193`). `read_state_flags` reads `s.eFlags`, a deviation off by default.
static func restores_loop_sound(entity_flags: int, state_flags: int, read_state_flags: bool = false) -> bool:
	if read_state_flags:
		return (state_flags & EF_SOUNDOFF) != 0
	return (entity_flags & EF_SOUNDOFF) != 0


## `g_main.c:2152-2155`: current health becomes the authored one while `g_round` is 0. Valid
## only before anyone can shoot; later, a damaged breakable's health would stick.
static func caches_breakable_health(entity_type: int, round_index: int) -> bool:
	return round_index == 0 and entity_type == ET_BREAKABLE


## `g_main.c:2157-2161`, the clear at `g_main.c:2159`: Duel only, never Round Teamplay or Bank Robbery.
static func clears_spawn_point_used(classname: String, gametype: int) -> bool:
	if gametype != GT_DUEL:
		return false
	return _same_class(classname, CLASS_DEATHMATCH_SPAWN)


static func disposition_name(disposition: int) -> String:
	match disposition:
		LEAVE_ALONE:
			return "LEAVE_ALONE"
		FREE:
			return "FREE"
		RESPAWN:
			return "RESPAWN"
		RESPAWN_IN_PLACE:
			return "RESPAWN_IN_PLACE"
		RESTORE_AND_RESPAWN:
			return "RESTORE_AND_RESPAWN"
		RESTART_SOUND:
			return "RESTART_SOUND"
	return "UNKNOWN(%d)" % disposition


static func restore_field_name(restore_field: int) -> String:
	match restore_field:
		RESTORE_NONE:
			return "RESTORE_NONE"
		RESTORE_ORIGIN:
			return "RESTORE_ORIGIN"
		RESTORE_ANGLES:
			return "RESTORE_ANGLES"
	return "UNKNOWN(%d)" % restore_field


static func _is_door(classname: String) -> bool:
	return _same_class(classname, CLASS_DOOR) or _same_class(classname, CLASS_DOOR_ROTATING)


static func _same_class(classname: String, expected: String) -> bool:
	return classname.nocasecmp_to(expected) == 0
