# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed cadence: Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, bg_pmove.c PM_Footsteps, which reaches its footstep
# and splash only while the player is standing on something.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## One stride per `STRIDE_METRES` of grounded horizontal travel, per actor. Simulation,
## not presentation: the server decides a stride once, and bot hearing reads the same decision.
extends RefCounted

const Hearing = preload("res://scripts/domain/ai/sound_perception.gd")

## Metres toward the next stride, by actor key.
var _progress: Dictionary = {}


## True when this travel completes a stride. Airborne travel, and a swimmer with nothing
## underfoot, count nothing, as in the source.
func advance(key: String, actor: CharacterBody3D, travelled: float) -> bool:
	if travelled <= 0.0 or not actor.is_on_floor():
		return false
	var progress: float = float(_progress.get(key, 0.0)) + travelled
	if progress < Hearing.STRIDE_METRES:
		_progress[key] = progress
		return false
	_progress[key] = fmod(progress, Hearing.STRIDE_METRES)
	return true


## No key forgets everyone's.
func reset(key: String = "") -> void:
	if key.is_empty():
		_progress.clear()
	else:
		_progress.erase(key)
