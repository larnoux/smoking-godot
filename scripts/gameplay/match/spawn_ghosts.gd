# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from pinned SG v1.1 633725a6276cf2ab1be878d37fde0c953e79668a g_client.c:2296-2315,
# g_utils.c:539-577 and g_active.c:1706-1745.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## The collision half of the Telefrag case: the ghost a body arrives as when its box is taken,
## the re-check that makes it solid again, and the only place a spawned body's layers are written.
## The table is the lifecycle's `telefrag`, handed in; the cadence is `spawn_telefrag.gd`'s.

const SpawnTelefrag = preload("res://scripts/domain/maps/spawn_telefrag.gd")

const SOLID_LAYER: int = 2
const SOLID_MASK: int = 7


## `G_KillBox` on the spawn path never damages: the arriver is non-solid until their box clears.
## True when they arrived as a ghost.
static func on_spawn(table: Dictionary, id: String, actor: CharacterBody3D, occupied: bool) -> bool:
	var state: Dictionary = SpawnTelefrag.on_spawn(occupied)
	table[id] = state
	var ghosted: bool = bool(state["ghosted"])
	if ghosted:
		actor.collision_layer = SpawnTelefrag.GHOST_LAYER
		actor.collision_mask = SpawnTelefrag.GHOST_MASK
	else:
		_make_solid(actor)
	return ghosted


## The 500 ms re-check of every ghost in roster order; answers (releases, expiries) this tick.
## Nothing forces a body solid when the 15 s cap passes, as in the original: two overlapped
## capsules made solid push one of them into a brush it cannot leave.
static func tick(table: Dictionary, ids: Array[String], match_state: RefCounted, actors: Dictionary, elapsed_ms: int,
		occupied: Callable) -> Vector2i:
	var counted := Vector2i.ZERO
	if table.is_empty() or elapsed_ms <= 0:
		return counted
	for id: String in ids:
		var state: Variant = table.get(id)
		if state == null or not bool((state as Dictionary).get("ghosted", false)):
			continue
		if not match_state.alive[id]:
			table.erase(id)
			continue
		var actor: CharacterBody3D = actors[id]
		if not is_instance_valid(actor):
			continue
		var was_expired: bool = SpawnTelefrag.expired(state as Dictionary)
		var result: Dictionary = SpawnTelefrag.tick(state as Dictionary, elapsed_ms,
			func() -> bool: return occupied.call(id, actor.global_position))
		table[id] = result["state"]
		if bool(result["released"]):
			counted.x += 1
			_make_solid(actor)
		if bool(result["expired"]) and not was_expired:
			counted.y += 1
	return counted


static func is_ghosted(table: Dictionary, id: String) -> bool:
	return bool((table.get(id, {}) as Dictionary).get("ghosted", false))


static func _make_solid(actor: CharacterBody3D) -> void:
	actor.collision_layer = SOLID_LAYER
	actor.collision_mask = SOLID_MASK
