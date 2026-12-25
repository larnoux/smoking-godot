# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/g_weapon.c:1954-1968 (FireWeapon's gametype block).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## FireWeapon scales spread by 0.8 except the Duel Peacemaker, which scales damage by 0.9.
## Outside Duel, non-shotguns also scale spread by 0.55. weapon_supershotgun_fire and
## ShotgunPattern ignore spread scaling and read the raw table.

## Deathmatch is every gametype but GT_DUEL.
const PROFILE_DEATHMATCH: int = 0
const PROFILE_DUEL: int = 1
## For the id-keyed forms the bespoke Remington and Winchester helpers use. Recipe-driven code
## asks the `_for` forms with the registry's `duel_penalty`.
const PEACEMAKER_ID: String = "wp_peacemaker"
const SHOTGUN_IDS: PackedStringArray = ["wp_remington_gauge", "wp_sawedoff", "wp_winch97"]


## Applied after the movement factors.
static func spread_factor(profile: int, weapon_id: String, shotgun: bool = false) -> float:
	return spread_factor_for(profile, "damage" if weapon_id == PEACEMAKER_ID else "spread", shotgun)


static func damage_factor(profile: int, weapon_id: String) -> float:
	return damage_factor_for(profile, "damage" if weapon_id == PEACEMAKER_ID else "spread")


static func spread_factor_for(profile: int, duel_penalty: String, shotgun: bool = false) -> float:
	if profile == PROFILE_DUEL:
		return 1.0 if duel_penalty == "damage" else 0.8
	return 0.8 if shotgun else 0.8 * 0.55


static func damage_factor_for(profile: int, duel_penalty: String) -> float:
	return 0.9 if profile == PROFILE_DUEL and duel_penalty == "damage" else 1.0


static func is_shotgun(weapon_id: String) -> bool:
	return weapon_id in SHOTGUN_IDS
