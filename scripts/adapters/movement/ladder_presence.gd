# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed dispatch from Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, bg_pmove.c PmoveSingle (PM_WaterMove ahead of
# PM_LadderMove) and PM_LadderMove.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive; 2005-2010 Smokin'
# Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## The ladder half of a moving body: the contact the map reported for this step, kept
## for that step only, and the ladder rules that run while it holds.
extends RefCounted

const MapLadderRules = preload("res://scripts/domain/maps/map_ladder_rules.gd")

const _NO_CONTACT := {"contact": false, "ground_below": false}

## This step takes PM_LadderMove.
var active: bool = false

var _rules := MapLadderRules.new()
var _pending: Dictionary = _NO_CONTACT.duplicate()
var _ground_below: bool = false


## Contact and ground within 20 units below, for the next step only.
func set_observation(observation: Dictionary) -> void:
	_pending = {
		"contact": bool(observation.get("contact", false)),
		"ground_below": bool(observation.get("ground_below", false)),
	}


## A swimmer never climbs: the source dispatches PM_WaterMove first. Deviation: taking hold
## needs a command that asks to move (`PM_CmdScale`), where `CheckLadder` needs only contact.
## A grip already held stays while the command asks to move or nothing is below to stand on.
func begin_step(swimming: bool, command: RefCounted) -> bool:
	var observation := _pending
	_pending = _NO_CONTACT.duplicate()
	_ground_below = bool(observation.get("ground_below", false))
	if not bool(observation.get("contact", false)) or swimming:
		active = false
		return false
	if not MapLadderRules.asks_to_move(command) and (not active or _ground_below):
		active = false
		return false
	active = true
	return true


## PM_LadderMove on flattened body-facing vectors; the climb is a fraction of the profile's
## run speed.
func advance(
	velocity: Vector3,
	command: RefCounted,
	profile: RefCounted,
	forward: Vector3,
	right: Vector3,
	delta: float
) -> Vector3:
	return _rules.advance(velocity, command, profile, forward, right, _ground_below, delta)


func reset() -> void:
	active = false
	_pending = _NO_CONTACT.duplicate()
	_ground_below = false
