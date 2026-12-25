# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived damage constants/falloff/rounding: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, g_weapon.c Modify_BulletDamage
# and g_combat.c G_LocationDamage/G_Damage.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later; WITHOUT ANY
# WARRANTY, including implied MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See docs/PROVENANCE.md for unresolved obligations.
extends RefCounted
## Original target setup: one unarmored torso plate, 100 HP. Not model hit parity.

const MAX_HEALTH: int = 100
var health: int = MAX_HEALTH
var death_count: int = 0


func reset() -> void:
	health = MAX_HEALTH
	death_count = 0


func is_alive() -> bool:
	return health > 0


func apply_remington_hit(distance_legacy_units: float) -> Dictionary:
	return apply_source_chest_hit(23.0, 600.0, distance_legacy_units)


func apply_winchester_hit(distance_legacy_units: float) -> Dictionary:
	return apply_source_chest_hit(44.0, 1050.0, distance_legacy_units)


func apply_source_chest_hit(base_damage: float, falloff_start_legacy_units: float, distance_legacy_units: float) -> Dictionary:
	if not is_alive():
		return {"damage": 0, "killed": false, "health": health}
	var damage: float = base_damage
	if distance_legacy_units > falloff_start_legacy_units:
		damage = maxf(0.0, damage - 2.0 * sqrt(distance_legacy_units / falloff_start_legacy_units))
	if damage <= 0.0:
		return {"damage": 0, "killed": false, "health": health}
	# Source min-1 damage precedes the unarmored chest multiplier and rounding.
	var rounded_damage: int = int(maxf(1.0, damage) * 2.6 + 0.5)
	health = maxi(0, health - rounded_damage)
	var killed: bool = health == 0
	if killed:
		death_count += 1
	return {"damage": rounded_damage, "killed": killed, "health": health}

## Writes back a DamageResult; the model never mutates the victim itself.
func apply_resolved(result: RefCounted) -> Dictionary:
	if not is_alive() or not bool(result.get("delivered")):
		return {"damage": 0, "killed": false, "health": health}
	health = clampi(int(result.get("health_after")), 0, health)
	var killed: bool = health == 0
	if killed:
		death_count += 1
	return {"damage": int(result.get("damage")), "killed": killed, "health": health}


func apply_raw_damage(damage: int) -> Dictionary:
	# Non-directional range effects (source radial/fire damage) bypass chest location.
	if not is_alive() or damage <= 0:
		return {"damage": 0, "killed": false, "health": health}
	health = maxi(0, health - damage)
	var killed: bool = health == 0
	if killed:
		death_count += 1
	return {"damage": damage, "killed": killed, "health": health}
