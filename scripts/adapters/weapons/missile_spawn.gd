# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a thrown or launched missile starts from: its id, the model it flies as, its rolled
## spawn data and its flight in Godot units. No node and no space.

const Flight = preload("res://scripts/domain/weapons/projectile_flight.gd")
const Launch = preload("res://scripts/domain/weapons/throw_launch.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")


## Stands in for the original's entity number: both ends can build it from the spawn record.
static func missile_id(actor_id: String, weapon_id: String, shot_id: int) -> String:
	return "%s:%s:%d" % [actor_id, weapon_id, shot_id]


## The Molotov flies as its own `missileModel` (cg_weapons.c:887-890), not the held bottle.
static func missile_source_id(weapon_id: String, recipe: Dictionary) -> String:
	if weapon_id == "wp_molotov":
		return "pkg:smokinguns/sg_pak0.pk3::models/weapons2/molotov/e_molotov_missile.md3"
	return str((recipe.get("world_model", {}) as Dictionary).get("source_id", ""))


static func launch_flight(launch: Dictionary, trajectory_gravity: float) -> Flight:
	var flight := Flight.new()
	var tr_type: String = str(launch.get("trType", Launch.TR_GRAVITY))
	flight.position = SourceSpace.godot_point(launch.get("trBase", Vector3.ZERO))
	flight.velocity = SourceSpace.godot_vector(launch.get("trDelta", Vector3.ZERO))
	flight.gravity = Launch.velocity_gravity(tr_type, trajectory_gravity) / SourceSpace.UNITS_PER_METRE
	flight.position_gravity = Launch.position_gravity(tr_type, trajectory_gravity) / SourceSpace.UNITS_PER_METRE
	flight.prestep_ms = int(launch.get("trTime_offset_ms", 0))
	return flight


## Draws from `random` only for the damage, splash and radius rolls, in that order.
static func launch_data(event: Dictionary, launch: Dictionary, random: RandomNumberGenerator, actor_id: String) -> Dictionary:
	var data := event.duplicate(true)
	data["launch"] = launch.duplicate(true)
	data["missile_id"] = missile_id(actor_id, str(event.weapon_id), int(event.get("shot_id", 0)))
	data["loop_channel"] = str(data.missile_id)
	if str(event.weapon_id) == "wp_dynamite" and bool(event.get("lit", false)) and int(event.get("fuseTimeMs", -1)) >= 0:
		# fire_dynamite stores the explosion time in apos.trDelta[0] once
		# (g_missile.c:1420); a later G_DynamiteDie does not move it.
		data["burnEndMs"] = int(event.fuseTimeMs)
	for pair: Array in [["baseDamage", "randomDamageExclusive"], ["splashDamage", "randomSplashDamageExclusive"], ["splashRadius", "randomSplashRadiusExclusive"]]:
		if int(data.get(pair[1], 0)) > 0:
			data[pair[0]] = int(data.get(pair[0], 0)) + random.randi_range(0, int(data[pair[1]]) - 1)
	return data


## BG_SetWhiskeyDrop: TR_GRAVITY_LOW2, position falling with 0.4*G*t^2 and velocity with
## G/1.5 (bg_misc.c:2612-2616, 2667-2671). `origin` and `normal` are Godot, the velocity legacy.
static func whiskey_drop_flight(origin: Vector3, normal: Vector3, velocity_legacy: Vector3, trajectory_gravity: float) -> Flight:
	var flight := Flight.new()
	flight.position = origin + normal * Launch.WHISKEY_DROP_OFFSET / SourceSpace.UNITS_PER_METRE
	flight.velocity = SourceSpace.godot_vector(velocity_legacy)
	flight.gravity = Launch.velocity_gravity(Launch.TR_GRAVITY_LOW2, trajectory_gravity) / SourceSpace.UNITS_PER_METRE
	flight.position_gravity = Launch.position_gravity(Launch.TR_GRAVITY_LOW2, trajectory_gravity) / SourceSpace.UNITS_PER_METRE
	return flight
