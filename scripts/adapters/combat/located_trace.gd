# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived port: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_weapon.c Bullet_Fire
# (671-760: the G_HitModelCheck retrace loop) and ShotgunPellet (986-1073).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## What a bullet or pellet line does once its trace has met a participant's box: when the
## line passes between the limbs (`G_HitModelCheck` -1) it traces on from the box entry,
## ignoring that body, until it strikes a body part, a wall or nothing, or runs out of damage.

const DamageModel = preload("res://scripts/domain/damage/damage_model.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")

## `count >= 100` prints, `count > 100` gives up.
const MAX_RETRACES: int = 100
## A retrace below this stops the bullet (`damage < 0.5f`, g_weapon.c:720/1047).
const FADE_LIMIT: float = 0.5
const UNITS_PER_METRE: float = SourceSpace.UNITS_PER_METRE


## `muzzle`, `end` and `shooter_origin` are Godot space; `base` and `falloff_range` legacy
## units. `locator(victim_id, body, muzzle, entry) -> int` is G_HitModelCheck. `base`, `pellet`
## and `distance_legacy` are what the damage model needs to compound as the source does.
static func follow(first_hit: Dictionary, first_victim: Dictionary, muzzle: Vector3, end: Vector3,
		shooter_origin: Vector3, base: float, falloff_range: float, pellet: bool,
		space: PhysicsDirectSpaceState3D, exclude: Array[RID], mask: int,
		target_for_collider: Callable, locator: Callable) -> Dictionary:
	var hit: Dictionary = first_hit
	var victim: Dictionary = first_victim
	var distance: float = _distance(shooter_origin, hit)
	var result := {"victim": victim, "location": -1, "hit": hit, "base": base, "pellet": pellet,
		"distance_legacy": distance, "passed": [] as Array[String], "stopped": "", "carried": 0.0}
	# `if (!damage)`: a line with nothing left never reaches the hit model.
	var carried: float = DamageModel.pellet_damage(base, falloff_range, distance) if pellet else DamageModel.bullet_falloff(base, falloff_range, distance)
	result.carried = carried
	if carried == 0.0:
		result.stopped = "faded"
		return result
	# Always the ORIGINAL muzzle with the new entry point, as the source's loop does.
	var location: int = int(locator.call(str(victim.get("id", "")), victim.get("body"), muzzle, hit.get("position", end)))
	var line_base: float = base
	var line_pellet: bool = pellet
	var excluded: Array[RID] = []
	excluded.assign(exclude)
	var passed: Array[String] = []
	var count: int = 0
	while location == -1:
		count += 1
		if count > MAX_RETRACES:
			result.victim = {}
			result.stopped = "cap"
			result.passed = passed
			return result
		passed.append(str(victim.get("id", "")))
		var body: Variant = victim.get("body")
		# Excludes every body passed, not only the last (port deviation): a Godot ray started
		# on a surface can meet it again, the source's trace from inside a box cannot.
		if body is CollisionObject3D:
			excluded.append((body as CollisionObject3D).get_rid())
		var from: Vector3 = hit.get("position", end)
		var ray := PhysicsRayQueryParameters3D.create(from, end, mask, excluded)
		hit = space.intersect_ray(ray)
		distance = _distance(shooter_origin, hit) if not hit.is_empty() else from.distance_to(end) * UNITS_PER_METRE
		# Every retrace re-applies the full bullet falloff to what was carried, from the attacker's
		# origin (`Modify_BulletDamage`); a pellet halves only its first falloff.
		line_base = carried
		line_pellet = false
		carried = DamageModel.bullet_falloff(carried, falloff_range, distance)
		result.carried = carried
		result.hit = hit
		result.passed = passed
		result.base = line_base
		result.pellet = false
		result.distance_legacy = distance
		if carried < FADE_LIMIT:
			result.victim = {}
			result.stopped = "faded"
			return result
		if hit.is_empty():
			result.victim = {}
			result.stopped = "clear"
			return result
		victim = target_for_collider.call(hit.get("collider"))
		# Anything but a participant ends the line: the source jumps to `wall` (g_weapon.c:733),
		# its impact mark and shoot-through (g_weapon.c:792), fed `carried`.
		if victim.is_empty():
			result.victim = {}
			result.stopped = "wall"
			return result
		location = int(locator.call(str(victim.get("id", "")), victim.get("body"), muzzle, hit.get("position", end)))
	result.victim = victim
	result.location = location
	result.base = line_base
	result.pellet = line_pellet
	return result


static func _distance(shooter_origin: Vector3, hit: Dictionary) -> float:
	var position: Vector3 = hit.get("position", shooter_origin)
	return shooter_origin.distance_to(position) * UNITS_PER_METRE
