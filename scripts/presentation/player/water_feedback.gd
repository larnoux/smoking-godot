# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed cue routing: Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_active.c P_WorldEffects
# (the lethal drowning voice against a gurgle), code/cgame/cg_view.c CG_CalcFovs
# (the underwater wobble) and cg_main.c (the local EV_UNDERWATER loop).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns.
## Drive water sounds and wobble from replica depth and server events, including lethality.
## Keep one instance per presenter because the base field of view persists for the
## life of the instance.
extends RefCounted

const UnderwaterView = preload("res://scripts/presentation/player/underwater_view.gd")
const WaterStep = preload("res://scripts/gameplay/movement/water_step.gd")

## Captured at each dive, so the sights' and scope's FOV between dives is what the wobble
## is measured from.
var _base_fov: float = 0.0
## While false the FOV is left alone: writing it every frame would hold the sights open.
var _wobbling: bool = false
var _step := WaterStep.new()


## Both halves in one process. The depth is presented before collecting: a lethal tick
## settles the death at once, and presenting after would restart the loop for the drowned.
func advance(
	actor: CharacterBody3D,
	key: String,
	listening: bool,
	audio: Node3D,
	elapsed_ms: int,
	lethal_for: Callable
) -> Array:
	var level: int = int(actor.call("get_water_level"))
	present_depth(key, level, listening, audio, _camera_of(actor, listening), elapsed_ms)
	var events := _step.collect(actor, key, lethal_for)
	present_events(events, actor.global_position, audio)
	return events


## `camera` may be null unless `listening`.
func present_depth(
	key: String, level: int, listening: bool, audio: Node3D, camera: Camera3D, elapsed_ms: int
) -> void:
	if is_instance_valid(audio):
		audio.call("set_submerged", key, level, listening)
	if listening:
		apply_view(camera, level, elapsed_ms)


func present_events(events: Array, at: Vector3, audio: Node3D) -> void:
	if events.is_empty() or not is_instance_valid(audio):
		return
	audio.call("present_events", events, at)


## For a death or a reset: the tick loop skips a dead actor, so its loop would keep running.
func settle(actor: CharacterBody3D, key: String, listening: bool, audio: Node3D, elapsed_ms: int) -> void:
	present_depth(key, 0, listening, audio, _camera_of(actor, listening), elapsed_ms)


## Runs every rendered frame; the base FOV is written back once on the way out, never while
## dry, since the sights and scope narrow the same camera.
func apply_view(camera: Camera3D, level: int, elapsed_ms: int) -> void:
	if camera == null or not is_instance_valid(camera):
		return
	var submerged: bool = level == 3
	if not submerged:
		if not _wobbling:
			return
		_wobbling = false
		UnderwaterView.apply(camera, _base_fov, elapsed_ms, false)
		_base_fov = 0.0
		return
	if not _wobbling:
		_base_fov = camera.fov
		_wobbling = true
	UnderwaterView.apply(camera, _base_fov, elapsed_ms, true)


func _camera_of(actor: CharacterBody3D, listening: bool) -> Camera3D:
	if not listening or not is_instance_valid(actor):
		return null
	return actor.call("get_camera") as Camera3D
