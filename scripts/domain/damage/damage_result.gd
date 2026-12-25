# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived outputs of G_Damage / G_LocationDamage: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, game/g_combat.c.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later; WITHOUT ANY
# WARRANTY.
extends RefCounted
## What one hit did. The caller writes `health_after` and `armor_after` back.

## `(int)(take+.5)` (g_combat.c:1910).
var damage: int = 0
var take: float = 0.0
var health_before: int = 0
var health_after: int = 0
var killed: bool = false

## STAT_ARMOR. `boiler_plate`: the plate swallowed the hit (MOD_BOILER, g_combat.c:1327/1348).
var armor_before: int = 0
var armor_after: int = 0
var boiler_plate: bool = false

## False when falloff left nothing (g_weapon.c:671/994) or the victim was already dead.
var delivered: bool = false
## G_LocationDamage ran.
var located: bool = false
var location: int = -1
## LOCATION_FRONT / LOCATION_BACK (bg_public.h:1440), 0 when not located.
var direction: int = 0
## Before the final 0.8.
var multiplier: float = 1.0

## A bullet in a dynamite holder's right hand: the stick explodes (G_InstantExplode,
## g_combat.c:1296) and the bullet does 0.
var dynamite_explodes: bool = false
var explode_point: Vector3 = Vector3.ZERO
## Leg or foot hit: `ps.speed *= 0.75` at g_speed (g_combat.c:1360/1368); the caller owns
## the speed.
var slows_movement: bool = false
## STAT_KNOCKTIME: -1 lower body (velocity cleared), 1 upper (velocity x0.6), 0 none
## (g_combat.c:1822-1828).
var knock: int = 0
## g_combat.c:1642-1660; the speed is units/s along the damage direction, mass 200 (:1846-1869).
var knockback: int = 0
var knockback_speed: float = 0.0
## PMF_TIME_KNOCKBACK's pm_time, `knockback * 2` clamped to 50..200 ms (g_combat.c:1874-1886),
## 0 when nothing was pushed. The source takes it only when no pm_time is running, so the
## caller (`movement_rules.apply_knock`) owns that test.
var knockback_time_ms: int = 0
