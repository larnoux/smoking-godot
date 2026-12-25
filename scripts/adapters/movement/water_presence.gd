# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed ordering from Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, bg_pmove.c PmoveSingle (PM_SetWaterLevel before the
# move dispatch, PM_WaterEvents after it).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive; 2005-2010 Smokin'
# Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## The water half of a moving body: how deep it is, whether it swims, and the events
## that produces. It reads the body and the world and never moves anything.
extends RefCounted

const WaterMovementRules = preload("res://scripts/domain/movement/water_movement_rules.gd")
const WaterQuery = preload("res://scripts/adapters/movement/water_query.gd")

## This step takes PM_WaterMove. A running water jump counts: the source also keeps it
## off the ground and ladder paths until it expires.
var swimming: bool = false

var _rules := WaterMovementRules.new()
## Movement never applies these; the owner of sound, HUD or health does.
var _events: Array[Dictionary] = []


## PM_SetWaterLevel plus the PM_WaterEvents comparison. The source samples before and
## after the move; one sample after the previous move is that second sample, so comparing
## consecutive steps gives the same transitions for half the queries.
func sample(body: CharacterBody3D, state: RefCounted, eye_height: float) -> void:
	if not body.is_inside_tree() or not WaterQuery.world_has_liquid():
		return
	var classified := WaterMovementRules.classify(WaterQuery.sample_contents(
		body.get_world_3d().direct_space_state, body.global_position, eye_height
	))
	state.previous_water_level = state.water_level
	state.water_level = int(classified.level)
	state.water_type = int(classified.type)
	_events.append_array(_rules.water_events(state.previous_water_level, state.water_level))


## After `sample`. PM_WaterMove comes ahead of the ladder, so the ladder asks this first.
func update_swimming(state: RefCounted) -> bool:
	swimming = WaterMovementRules.is_swimming(state.water_level) or state.water_jump_time_ms > 0
	return swimming


## PM_WaterMove. The view vectors stay pitched, unflattened as in the source, which lets
## a swimmer dive by looking down.
func advance(
	body: CharacterBody3D,
	state: RefCounted,
	command: RefCounted,
	profile: RefCounted,
	view_forward: Vector3,
	view_right: Vector3,
	delta: float
) -> void:
	_events.append_array(_rules.advance(
		state,
		command,
		profile,
		view_forward,
		view_right,
		body.get_floor_normal() if body.is_on_floor() else Vector3.ZERO,
		_jump_observation(body, state, view_forward),
		delta
	))


## P_WorldEffects' air clock for a step that did not swim: it refills, or keeps drowning
## a body standing on the bottom with its head under.
func advance_air(state: RefCounted, delta: float) -> void:
	_events.append_array(_rules.advance_air(state, roundi(delta * 1000.0)))


func consume_events() -> Array[Dictionary]:
	var events := _events
	_events = []
	return events


func reset() -> void:
	swimming = false
	_events = []


func _jump_observation(body: CharacterBody3D, state: RefCounted, view_forward: Vector3) -> Dictionary:
	if not body.is_inside_tree() or state.water_level != 2:
		return {"barrier": false, "clear_above": false}
	return WaterQuery.water_jump_observation(
		body.get_world_3d().direct_space_state,
		body.global_position,
		view_forward,
		[body.get_rid()],
		body.collision_mask
	)
