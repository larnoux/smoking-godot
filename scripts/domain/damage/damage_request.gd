# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived inputs of G_Damage / G_LocationDamage: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, game/g_combat.c and game/g_weapon.c.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later; WITHOUT ANY
# WARRANTY.
extends RefCounted
## One hit, as the damage model needs it. Positions are in source space: Quake units, Z up.

## The source cares whether the inflictor is the attacking client, a missile or the world
## (G_Damage:1818 `inflictor->client`).
const MEANS_BULLET := 0      ## Bullet_Fire trace (g_weapon.c:587).
const MEANS_PELLET := 1      ## ShotgunPellet trace (g_weapon.c:936): averaged falloff.
const MEANS_MELEE := 2       ## CheckKnifeAttack stab (g_weapon.c:227).
const MEANS_PROJECTILE := 3  ## Missile impact: thrown knife, bottle (g_missile.c:623).
const MEANS_RADIUS := 4      ## Explosion or fire, inflictor is a missile/pool.
const MEANS_WORLD := 5       ## Falling, drowning, lava, trigger_hurt: no attacker.

var means: int = MEANS_BULLET

## The attacker's HELD weapon (`ps.weapon`). Every source weapon test reads this, not the
## means of death: sharps through plate (g_combat.c:1244), knife (:1246), location
## exclusion (:1832), shotgun knockback (:1644).
var weapon_id: String = ""
## The means of death's weapon when it differs, as for a thrown dynamite's blast. Only
## MOD_DYNAMITE is read (knockback cap, g_combat.c:1650). Empty means `weapon_id`.
var mod_weapon_id: String = ""

## Already scaled by the game-type rules FireWeapon applies (Duel Peacemaker x0.9,
## g_weapon.c:1959).
var base_damage: float = 0.0
## `bg_weaponlist[weapon].range`; <= 0 disables falloff.
var falloff_range: float = 0.0
## From the attacker's ORIGIN, not the muzzle (g_weapon.c:500).
var distance: float = 0.0

## Source `hit_locations` order, or -1 for none.
var location: int = -1
## `tr.endpos`, snapped towards the muzzle.
var hit_point: Vector3 = Vector3.ZERO
var victim_origin: Vector3 = Vector3.ZERO
## Degrees.
var victim_view_yaw: float = 0.0
var victim_holds_dynamite: bool = false
## `lasthurt_part` before this hit. A located hit sets it first (g_weapon.c:749/1070); a
## stab does not (g_weapon.c:302), so its knock reads what the last hit left.
var victim_last_part: int = 0

## `STAT_MAX_HEALTH`, the handicap.
var attacker_max_health: int = 100
## False for molotov fire (g_missile.c:371) and the world: no knockback.
var has_direction: bool = true
## No handicap scaling (g_combat.c:1614).
var self_inflicted: bool = false


func mod_weapon() -> String:
	return weapon_id if mod_weapon_id.is_empty() else mod_weapon_id
