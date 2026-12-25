# SPDX-License-Identifier: GPL-2.0-or-later
# Presentation-only adaptation of Smokin' Guns 1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: cg_ents.c CG_Missile (471-665) and
# CG_CalcEntityLerpPositions (1186-1215).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Render ET_MISSILE from server state. Use the match clock for the fuse so clients
## agree on burn-down (cg_ents.c:594-611).

const Projectiles = preload("res://scripts/presentation/weapons/range_projectiles.gd")

## Never advanced, with no target registry or damage callback: it traces nothing
## and hurts nobody, and is used only to build and free the models.
var world: Node3D = null
## `ArsenalCatalogue.recipes()`.
var recipes: Array[Dictionary] = []

var counters: Dictionary = {"spawned": 0, "refused": 0, "moved": 0, "rested": 0, "stray_segments": 0, "removed": 0,
	"pools": 0, "pools_ignited": 0, "pool_refused": 0}

## missile_id -> the same item dictionary `world.active` holds, not a copy.
var _missiles: Dictionary = {}
var _random := RandomNumberGenerator.new()


func _init() -> void:
	# Only damage ranges use it, and this world does none; a fixed seed keeps a
	# drawn missile off every other random sequence.
	_random.seed = 5813


func _ready() -> void:
	world = Projectiles.new()
	world.name = "DrawnMissiles"
	world.shootable_missiles = false
	add_child(world)


## A record without a launch builds nothing rather than guessing a trajectory.
func present_spawn(record: Dictionary) -> bool:
	if world == null:
		return false
	var launch: Variant = record.get("launch")
	var weapon_id: String = str(record.get("weapon_id", ""))
	if not launch is Dictionary or (launch as Dictionary).is_empty() or weapon_id.is_empty():
		counters.refused = int(counters.refused) + 1
		return false
	var id: String = Projectiles.missile_id(str(record.get("actor_id", "")), weapon_id, int(record.get("shot_id", 0)))
	if _missiles.has(id):
		# The server's copy of a throw this host already drew: one entity, one stick.
		return false
	# Sent on the record: a client has no weapon state of the thrower's to ask.
	var event: Dictionary = {
		"kind": "projectile_spawn", "weapon_id": weapon_id,
		"shot_id": int(record.get("shot_id", 0)),
		"lit": bool(record.get("lit", false)),
		"fuseTimeMs": int(record.get("fuseTimeMs", -1)),
		"loop_sound_event": str(record.get("loop_sound_event", "")),
	}
	world.spawn_launched(event, launch as Dictionary, _random,
		Projectiles.missile_source_id(weapon_id, _recipe_for(weapon_id)),
		str(record.get("actor_id", "")))
	if (world.active as Array).is_empty():
		counters.refused = int(counters.refused) + 1
		return false
	var item: Dictionary = (world.active as Array[Dictionary]).back()
	# Unlike `CG_Missile`'s absolute explosion time, the throw and the fuse are
	# kept apart, so a stick with no fuse still has an age for its animation.
	item.data["thrown_at_ms"] = int(record.get("time_ms", 0))
	_missiles[id] = item
	counters.spawned = int(counters.spawned) + 1
	return true


## One server tick of one missile's travel. The trajectory is reseated at the
## *start* of the step, so the drawn stick runs one step behind the server's and
## is never drawn where the server has not put it (not through the wall it just
## bounced off). The start velocity is the step's average less half a step of
## gravity. See the design document.
func present_segment(segment: Dictionary) -> void:
	var id: String = str(segment.get("missile_id", ""))
	var item: Variant = _missiles.get(id)
	if not item is Dictionary:
		counters.stray_segments = int(counters.stray_segments) + 1
		return
	var to: Variant = segment.get("to")
	var from: Variant = segment.get("from")
	if not to is Vector3:
		return
	var record: Dictionary = item
	var flight: RefCounted = record.flight
	# The server has already held MISSILE_PRESTEP_TIME by the time it sends a
	# segment (g_missile.c:1446, trTime = level.time + 50).
	flight.prestep_ms = 0
	var step_ms: int = maxi(1, int(segment.get("step_ms", 0)))
	if from is Vector3:
		var step: float = float(step_ms) / 1000.0
		flight.position = from
		flight.velocity = ((to as Vector3) - (from as Vector3)) / step + flight.up_axis * flight.gravity * step * 0.5
	else:
		flight.position = to
	# One step of travel and no more: a rested stick sends no more segments, and
	# would otherwise go on falling through the floor.
	record.data["lead_ms"] = step_ms
	# Moving again: a rested stick can be bounced off a wall by the server.
	(record.flight as RefCounted).settled = false
	(record.visual as Node3D).position = flight.position
	world.call("pose_missile", record)
	counters.moved = int(counters.moved) + 1


## `projectile_impact` with `settled`. The pose is not sent: both ends run
## `range_projectiles.pose_missile` over the same stick.
func present_rest(id: String, position: Variant) -> void:
	var item: Variant = _missiles.get(id)
	if not item is Dictionary:
		return
	var record: Dictionary = item
	var flight: RefCounted = record.flight
	if position is Vector3:
		flight.position = position
	flight.velocity = Vector3.ZERO
	flight.gravity = 0.0
	flight.settled = true
	record.data["lead_ms"] = 0
	(record.visual as Node3D).position = flight.position
	world.call("pose_missile", record)
	counters.rested = int(counters.rested) + 1


func present_gone(id: String) -> void:
	if world == null or not _missiles.has(id):
		return
	_missiles.erase(id)
	if bool(world.call("remove_missile", id)):
		counters.removed = int(counters.removed) + 1


func present_pool(impact: Dictionary) -> bool:
	var position: Variant = impact.get("position")
	if world == null or not position is Vector3 or not (position as Vector3).is_finite():
		counters.pool_refused = int(counters.pool_refused) + 1
		return false
	var normal: Variant = impact.get("normal")
	world.call("present_pool", position, bool(impact.get("lit", false)), normal if normal is Vector3 else Vector3.UP)
	counters.pools = int(counters.pools) + 1
	return true


## `whiskey_ignited`. False when this host drew no such pool unlit.
func present_pool_ignited(position: Variant) -> bool:
	if world == null or not position is Vector3:
		return false
	var lit: bool = bool(world.call("present_pool_ignited", position))
	if lit:
		counters.pools_ignited = int(counters.pools_ignited) + 1
	return lit


## The presenter advances this view only while it is true.
func is_drawing() -> bool:
	return not _missiles.is_empty() or (world != null and not (world.call("drawn_pools") as Array).is_empty())


func drawn_pools() -> Array[Node3D]:
	if world == null:
		return [] as Array[Node3D]
	return world.call("drawn_pools")


## `match_elapsed_ms` is the match clock last heard from the server; it drives the fuse.
func advance_visual(elapsed_ms: int, match_elapsed_ms: int) -> void:
	if elapsed_ms <= 0:
		return
	# Pools outlive the bottle: the fire burns 15-20 s, the marks stay 60
	# (cg_localents.c:510-555).
	if world != null and not (world.call("drawn_pools") as Array).is_empty():
		world.call("advance_drawn_pools", elapsed_ms)
	if _missiles.is_empty():
		return
	for id: String in _missiles:
		var item: Dictionary = _missiles[id]
		var visual: Node3D = item.visual
		if not is_instance_valid(visual):
			continue
		# Along the last segment's trajectory, as `CG_Missile` draws from `s.pos`
		# at `cg.time` (cg_ents.c:1208-1209), until the step's budget runs out.
		var lead: int = mini(elapsed_ms, int((item.data as Dictionary).get("lead_ms", 0)))
		if lead > 0:
			(item.data as Dictionary)["lead_ms"] = int((item.data as Dictionary).get("lead_ms", 0)) - lead
			visual.position = (item.flight as RefCounted).advance(lead)
			# It rolls along the arc; a stick already laid down keeps its pose.
			world.call("pose_missile", item)
		if visual.has_method("advance_visual"):
			visual.call("advance_visual", elapsed_ms)
		for flame_name: String in ["MolotovWick", "DynamiteSparks"]:
			var flame: Node = visual.find_child(flame_name, true, false)
			if flame != null:
				flame.call("advance_visual", elapsed_ms)
		var burn_end: int = int((item.data as Dictionary).get("burnEndMs", -1))
		if burn_end >= 0:
			(item.data as Dictionary)["burn_frame"] = Projectiles.sample_burning_dynamite(
				visual, _fuse_age_ms(item, match_elapsed_ms), burn_end)


func reset_missiles() -> void:
	_missiles.clear()
	if world != null:
		world.call("reset_projectiles")


func missiles_in_flight() -> int:
	return _missiles.size()


## `Vector3.INF` for a missile this host has never heard of.
func missile_position(id: String) -> Vector3:
	var item: Variant = _missiles.get(id)
	if not item is Dictionary:
		return Vector3.INF
	return ((item as Dictionary).visual as Node3D).position


## For a laid-down stick, the server's own pose arrived at independently.
func missile_pose(id: String) -> Transform3D:
	var item: Variant = _missiles.get(id)
	if not item is Dictionary:
		return Transform3D()
	return ((item as Dictionary).visual as Node3D).transform


## -1 with no fuse lit. A function of the match clock only, so every client
## answers the same however lagged.
func fuse_remaining_ms(id: String, match_elapsed_ms: int) -> int:
	var item: Variant = _missiles.get(id)
	if not item is Dictionary:
		return -1
	var burn_end: int = int(((item as Dictionary).data as Dictionary).get("burnEndMs", -1))
	if burn_end < 0:
		return -1
	return burn_end - _fuse_age_ms(item as Dictionary, match_elapsed_ms)


## As `sample_burning_dynamite` last returned it; 0.0 for a stick with no fuse.
func burn_frame(id: String) -> float:
	var item: Variant = _missiles.get(id)
	if not item is Dictionary:
		return 0.0
	return float(((item as Dictionary).data as Dictionary).get("burn_frame", 0.0))


func _fuse_age_ms(item: Dictionary, match_elapsed_ms: int) -> int:
	return maxi(0, match_elapsed_ms - int((item.data as Dictionary).get("thrown_at_ms", 0)))


func get_diagnostics() -> Dictionary:
	var drawn: Array[String] = []
	for id: String in _missiles:
		drawn.append(id)
	var result: Dictionary = counters.duplicate()
	result["in_flight"] = _missiles.size()
	result["drawn"] = drawn
	return result


func _recipe_for(weapon_id: String) -> Dictionary:
	for recipe: Dictionary in recipes:
		if str(recipe.get("id", "")) == weapon_id:
			return recipe
	return {}
