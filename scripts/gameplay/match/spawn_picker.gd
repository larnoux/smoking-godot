# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from pinned SG v1.1 633725a6276cf2ab1be878d37fde0c953e79668a g_client.c:264-290,
# :333-338, :2054-2098 and g_team.c:1071-1077, :1215-1220.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## Where a player stands up and which way they face. Duel's part spawns come first; otherwise the
## local human's flagged first start, then the mode's spawn class, then the pool. Static: the
## lifecycle that asks keeps its tables and its arena, and hands over what each source reads.

const DuelParts = preload("res://scripts/domain/modes/duel_parts.gd")


class Choice extends RefCounted:
	var feet: Vector3
	var duel_point: int

	func _init(at: Vector3, point: int = DuelParts.NO_SPAWN) -> void:
		feet = at
		duel_point = point


## Null when nobody may be placed now; the caller retries on a later tick. `arena_now` answers
## the arena as it stands, and is asked at each use. `bodies_for_spawn(id, initial, with_corpses)`
## and `initial_start(id)` are the lifecycle's.
static func pick(id: String, initial: bool, mode: RefCounted, actor: CharacterBody3D, arena_now: Callable,
		bodies_for_spawn: Callable, initial_start: Callable) -> Choice:
	if mode.duel_schedule != null:
		return _duel_part(id, mode)
	var spawn_class: String = mode.round_spawn_class(id)
	var living: Array[CharacterBody3D] = bodies_for_spawn.call(id, initial, spawn_class.is_empty())
	# `SelectInitialSpawnPoint` only in the arms `GT_TEAM` and free-for-all fall to.
	var feet: Vector3 = initial_start.call(id) if initial and spawn_class.is_empty() else Vector3.INF
	if not feet.is_finite():
		feet = _class_spawn(spawn_class, actor, living, arena_now) if _draws_by_class(spawn_class, arena_now) \
				else _pool_spawn(actor, living, arena_now)
	return Choice.new(feet) if feet.is_finite() else null


## The facing the chosen point gives: a Duel point's own, which `duel_parts` resolved
## target-else-angle and which the arena's pool may not hold, else the arena's.
static func aim(choice: Choice, mode: RefCounted, arena_now: Callable) -> Vector2:
	if choice.duel_point != DuelParts.NO_SPAWN:
		return Vector2(mode.duel_spawn_yaw[choice.duel_point], mode.duel_spawn_pitch[choice.duel_point])
	return arena_now.call().spawn_aim(choice.feet)


## The first unused point of the duellist's part in entity order: no distance term, no draw, and no
## telefrag test. An exhausted part spawns nobody, which the original calls a bug.
static func _duel_part(id: String, mode: RefCounted) -> Choice:
	var actor_index: int = int(mode.duel_actor_index.get(id, -1))
	var point: int = mode.duel_parts.claim_spawn(mode.duel_schedule.part_of(actor_index), mode.duel_schedule.is_trio(actor_index))
	if point == DuelParts.NO_SPAWN:
		return null
	return Choice.new(mode.duel_spawn_feet[point], point)


## A round mode draws over its `team_CTF_*` class; an arena without the duck-typed seam is the
## source's class with no points, and falls through to the pool.
static func _draws_by_class(spawn_class: String, arena_now: Callable) -> bool:
	if spawn_class.is_empty():
		return false
	var arena: RefCounted = arena_now.call()
	return arena.has_method(&"choose_team_spawn")


static func _class_spawn(spawn_class: String, actor: CharacterBody3D, living: Array[CharacterBody3D], arena_now: Callable) -> Vector3:
	return arena_now.call().choose_team_spawn(spawn_class, actor, living)


static func _pool_spawn(actor: CharacterBody3D, living: Array[CharacterBody3D], arena_now: Callable) -> Vector3:
	return arena_now.call().choose_spawn(actor, living)
