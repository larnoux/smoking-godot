# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived port of the Smokin' Guns 1.1 damage path: commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, game/g_weapon.c Modify_BulletDamage
# (:462-528), Bullet_Fire (:587-775), ShotgunPellet (:936-1110), and
# game/g_combat.c G_Damage (:1546-1990) with G_LocationDamage (:1230-1446).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later; WITHOUT ANY
# WARRANTY.
extends RefCounted
## From a hit to what it did; never touches a node or the victim. PROFILE_SOURCE is the
## original: falloff, handicap, min-1, location factors with boiler plate and dynamite hand,
## the final 0.8 and `(int)(take+.5)`, in C float32. PROFILE_PORT_CHEST is the port's older
## rule, kept number for number so switching to the source is a separate, A/B-able step:
## every shot, stab and thrown hit is an unarmoured-or-plated chest x2.6, no 0.8, doubles.

const DamageRequest = preload("res://scripts/domain/damage/damage_request.gd")
const DamageResult = preload("res://scripts/domain/damage/damage_result.gd")
const LocationDamage = preload("res://scripts/domain/damage/location_damage.gd")

const PROFILE_SOURCE := 0
const PROFILE_PORT_CHEST := 1

## g_combat.c:1644-1646 (knockback x6) and :1857-1864 (knockback value).
const SHOTGUN_IDS: PackedStringArray = ["wp_remington_gauge", "wp_sawedoff", "wp_winch97"]
## g_combat.c:1832-1834: no location damage while the attacker holds these.
const LOCATION_EXEMPT_IDS: PackedStringArray = ["wp_dynamite", "wp_molotov", "wp_knife"]
## g_main.c:298 g_knockback default, g_combat.c:1853 mass, :1650 cap.
const KNOCKBACK_VALUE := 1000.0
const KNOCKBACK_SHOTGUN_LETHAL := 500.0
const KNOCKBACK_SHOTGUN := 300.0
const KNOCKBACK_DYNAMITE := 300.0
const KNOCKBACK_MASS := 200.0
const KNOCKBACK_CAP := 200
## g_combat.c:1876-1883: the bounds `t = knockback * 2` is clamped to.
const KNOCKBACK_TIME_MIN_MS := 50
const KNOCKBACK_TIME_MAX_MS := 200
## PROFILE_PORT_CHEST only.
const PORT_CHEST_FACTOR := 2.6


static func resolve(request: DamageRequest, health: int, armor: int, profile: int = PROFILE_SOURCE) -> DamageResult:
	var result := DamageResult.new()
	result.health_before = health
	result.health_after = health
	result.armor_before = armor
	result.armor_after = armor
	result.location = request.location
	if health <= 0:
		return result
	if profile == PROFILE_PORT_CHEST:
		return _resolve_port_chest(request, health, armor, result)
	return _resolve_source(request, health, armor, result)


## Modify_BulletDamage with the default g_bulletDamageMode 0 (g_main.c:392):
## beyond `range`, lose `(1/sqrt(range/distance))*2` (LegacyDamageReduction,
## g_weapon.c:462-465), floored at 0 (:527). float32 like the source.
static func bullet_falloff(damage: float, falloff_range: float, distance: float) -> float:
	var d: float = LocationDamage.f32(damage)
	var dist: float = LocationDamage.f32(distance)
	var rng: float = LocationDamage.f32(falloff_range)
	if rng <= 0.0 or dist <= rng:
		return d
	var reduction: float = LocationDamage.f32((1.0 / sqrt(LocationDamage.f32(rng / dist))) * 2.0)
	d = LocationDamage.f32(d - reduction)
	return d if d > 0.0 else 0.0


## ShotgunPellet (g_weapon.c:988-999): a pellet loses only HALF its falloff, and one whose
## falloff reaches 0 does nothing at all (:994).
static func pellet_damage(damage: float, falloff_range: float, distance: float) -> float:
	var reduced: float = bullet_falloff(damage, falloff_range, distance)
	if reduced == 0.0:
		return 0.0
	return LocationDamage.f32((reduced + LocationDamage.f32(damage)) / 2.0)


static func _resolve_source(request: DamageRequest, health: int, armor: int, result: DamageResult) -> DamageResult:
	var means: int = request.means
	var damage: float = LocationDamage.f32(request.base_damage)
	if means == DamageRequest.MEANS_BULLET:
		damage = bullet_falloff(damage, request.falloff_range, request.distance)
	elif means == DamageRequest.MEANS_PELLET:
		damage = pellet_damage(damage, request.falloff_range, request.distance)
	# g_weapon.c:671/994: a trace whose damage fell to 0 never calls G_Damage.
	if (means == DamageRequest.MEANS_BULLET or means == DamageRequest.MEANS_PELLET) and damage == 0.0:
		return result
	result.delivered = true
	var world: bool = means == DamageRequest.MEANS_WORLD
	# G_Damage:1614-1622 the attacker's handicap (STAT_MAX_HEALTH / 100).
	if not world and not request.self_inflicted:
		damage = LocationDamage.f32(LocationDamage.f32(damage * float(request.attacker_max_health)) / 100.0)
	# G_Damage:1642-1660 knockback from the damage before min-1. No direction
	# (world damage, molotov fire) means DAMAGE_NO_KNOCKBACK (:1632, :1657).
	var knockback: int = int(damage / 1.5)
	if not world and request.weapon_id in SHOTGUN_IDS:
		knockback *= 6
	if knockback > KNOCKBACK_CAP and request.mod_weapon() != "wp_dynamite":
		knockback = KNOCKBACK_CAP
	if world or not request.has_direction:
		knockback = 0
	# G_Damage:1756-1759 min-1, BEFORE any location factor.
	if damage < 1.0:
		damage = 1.0
	var take: float = damage
	# G_Damage:1818-1839: only when the inflictor is the attacking client itself.
	var client_inflicted: bool = means == DamageRequest.MEANS_BULLET or means == DamageRequest.MEANS_PELLET or means == DamageRequest.MEANS_MELEE
	if client_inflicted and health > 0:
		# :1821-1828 STAT_KNOCKTIME from lasthurt_part for every hit, the knife included,
		# before its exemption from the location factor. An unlocated hit (the stab)
		# reads the part the victim's last hit left.
		var part: int = LocationDamage.part(request.location) if LocationDamage.is_valid(request.location) else request.victim_last_part
		result.knock = -1 if part == LocationDamage.PART_LOWER else 1
		if LocationDamage.is_valid(request.location) and not (request.weapon_id in LOCATION_EXEMPT_IDS):
			take = LocationDamage.apply(take, request, armor, result)
	result.take = take
	# :1846-1869 knockback speed. G_LocationDamage may have turned mod into
	# MOD_BOILER, which is none of the special cases.
	if knockback > 0:
		var value: float = KNOCKBACK_VALUE
		var mod: String = request.mod_weapon()
		if not result.boiler_plate and mod in SHOTGUN_IDS:
			value = KNOCKBACK_SHOTGUN_LETHAL if float(health) - take <= 0.0 else KNOCKBACK_SHOTGUN
		elif not result.boiler_plate and mod == "wp_dynamite":
			value = KNOCKBACK_DYNAMITE
		result.knockback = knockback
		result.knockback_speed = LocationDamage.f32(value * float(knockback) / KNOCKBACK_MASS)
		# :1874-1886. The source writes it only when no pm_time is running, which the
		# victim's state decides, so the applier tests that.
		result.knockback_time_ms = clampi(knockback * 2, KNOCKBACK_TIME_MIN_MS, KNOCKBACK_TIME_MAX_MS)
	# :1891 `if (take)`, :1910 `health - (int)(take+.5)`, :1951 floor at 0.
	if take != 0.0:
		result.damage = int(take + 0.5)
		result.health_after = maxi(0, health - result.damage)
		result.killed = result.health_after <= 0
	return result


static func _resolve_port_chest(request: DamageRequest, health: int, armor: int, result: DamageResult) -> DamageResult:
	var means: int = request.means
	if means == DamageRequest.MEANS_RADIUS or means == DamageRequest.MEANS_WORLD:
		var raw: int = int(request.base_damage)
		if raw <= 0:
			return result
		result.delivered = true
		result.take = float(raw)
		result.damage = raw
		result.health_after = maxi(0, health - raw)
		result.killed = result.health_after == 0
		return result
	var incoming: float = request.base_damage
	if request.falloff_range > 0.0 and request.distance > request.falloff_range:
		incoming = maxf(0.0, incoming - 2.0 * sqrt(request.distance / request.falloff_range))
	var shot: bool = means == DamageRequest.MEANS_BULLET or means == DamageRequest.MEANS_PELLET
	if shot and armor > 0 and incoming > 0.0 and request.weapon_id != "wp_sharps":
		result.delivered = true
		result.boiler_plate = true
		result.armor_after = maxi(0, int(float(armor) - maxf(1.0, incoming) * 4.0))
		return result
	if incoming <= 0.0:
		return result
	result.delivered = true
	result.take = maxf(1.0, incoming) * PORT_CHEST_FACTOR
	result.multiplier = PORT_CHEST_FACTOR
	result.damage = int(result.take + 0.5)
	result.health_after = maxi(0, health - result.damage)
	result.killed = result.health_after == 0
	return result
