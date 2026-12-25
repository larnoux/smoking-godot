# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c WP_PEACEMAKER; code/game/bg_pmove.c
# PM_WeaponAction, PM_ReloadStart, PM_ReloadEnd and PM_AnimLength.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later.
# Distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/weapons/weapon_state_contract.gd"
## One Peacemaker, timed from an injected arsenal recipe.

const PHASE_INITIAL: String = "initial"
const PHASE_INSERT: String = "insert"
const DRY_FIRE_MS: int = 500

var loaded: int = 0
var reserve: int = 0
var reloading: bool = false
var cooldown_ms: int = 0
var shots_fired: int = 0

var _capacity: int = 0
var _initial_reserve: int = 0
var _primary_ms: int = 0
var _alternate_ms: int = 0
var _reload_ms: int = 0
var _insert_ms: int = 0
var _continuation_window_ms: int = 0
var _reload_phase: String = ""
var _phase_duration_ms: int = 0
var _previous_primary: bool = false
var _previous_alternate: bool = false


func _init(recipe: Dictionary = {}) -> void:
	var gameplay: Dictionary = recipe.get("gameplay", {})
	var animations: Dictionary = recipe.get("animations", {})
	_capacity = maxi(0, int(gameplay.get("clip_ammo", 0)))
	_initial_reserve = maxi(0, int(gameplay.get("max_ammo", 0)))
	_primary_ms = maxi(0, _animation_duration(animations, "FIRE") + int(gameplay.get("add_time", 0)))
	_alternate_ms = maxi(0, _animation_duration(animations, "ALT_FIRE"))
	_reload_ms = maxi(0, _animation_duration(animations, "RELOAD"))
	_insert_ms = maxi(0, _animation_duration(animations, "SPECIAL2"))
	var reload_animation: Dictionary = animations.get("RELOAD", {})
	_continuation_window_ms = 16 * maxi(0, int(reload_animation.get("frame_lerp_ms", 0)))
	reset()


func reset() -> void:
	loaded = _capacity
	reserve = _initial_reserve
	reloading = false
	cooldown_ms = 0
	shots_fired = 0
	_reload_phase = ""
	_phase_duration_ms = 0
	_previous_primary = false
	_previous_alternate = false


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events

	if cooldown_ms > 0:
		cooldown_ms -= elapsed_ms
	if reloading:
		_advance_reload(reload_held, events)

	# Reload is level-triggered and checked before fire: even an ineligible held
	# reload suppresses firing (PM_WeaponAction).
	if not reloading and reload_held and cooldown_ms <= 0:
		_start_reload(events)
		if not reloading:
			cooldown_ms = 0
	elif not reloading and not reload_held and cooldown_ms <= 0:
		_try_fire(primary, alternate, events)

	_previous_primary = primary
	_previous_alternate = alternate
	return events


func get_reload_phase() -> String:
	return _reload_phase if reloading else ""


func get_reload_progress() -> float:
	if not reloading or _phase_duration_ms <= 0:
		return 0.0
	return clampf(1.0 - float(cooldown_ms) / float(_phase_duration_ms), 0.0, 1.0)


## `_finish_reload`'s clearing, without its last cartridge.
func cancel_reload() -> void:
	if not reloading:
		return
	reloading = false
	_reload_phase = ""
	_phase_duration_ms = 0
	cooldown_ms = 0


func _advance_reload(reload_held: bool, events: Array[Dictionary]) -> void:
	# PM_WeaponAction: held in the last 16*RELOAD.frameLerp, another PM_ReloadStart is
	# tried; a continuation refused for the last slot or cartridge keeps the old timer.
	if reload_held and cooldown_ms <= _continuation_window_ms:
		if loaded + 1 < _capacity and reserve > 1:
			loaded += 1
			reserve -= 1
			_reload_phase = PHASE_INSERT
			_phase_duration_ms = _insert_ms
			cooldown_ms = _insert_ms
			events.append(_transfer_event(PHASE_INSERT))
			return
	if cooldown_ms <= 0:
		_finish_reload(events)


func _start_reload(events: Array[Dictionary]) -> void:
	if _capacity <= 0 or loaded >= _capacity or reserve <= 0:
		return
	reloading = true
	_reload_phase = PHASE_INITIAL
	_phase_duration_ms = _reload_ms
	cooldown_ms = _reload_ms
	events.append({"kind": "reload_started", "phase": _reload_phase, "duration_ms": cooldown_ms})
	if cooldown_ms <= 0:
		_finish_reload(events)


func _finish_reload(events: Array[Dictionary]) -> void:
	# PM_ReloadEnd inserts the last cartridge, also after a released SPECIAL2 whose
	# start already inserted one.
	if loaded < _capacity and reserve > 0:
		loaded += 1
		reserve -= 1
		events.append(_transfer_event("final"))
	reloading = false
	_reload_phase = ""
	_phase_duration_ms = 0
	cooldown_ms = 0
	events.append({"kind": "reload_completed"})


func _try_fire(primary: bool, alternate: bool, events: Array[Dictionary]) -> void:
	# The source's pistol hold guards run before fire selection, so holding either
	# attack also blocks a newly pressed opposite one.
	if (primary and _previous_primary) or (alternate and _previous_alternate):
		cooldown_ms = 0
		return
	var alternate_edge: bool = alternate and not _previous_alternate
	var primary_edge: bool = primary and not _previous_primary
	if not alternate_edge and not primary_edge:
		cooldown_ms = 0
		return
	var is_alternate: bool = alternate_edge # Alternate has source priority when both edges arrive.
	if loaded <= 0:
		cooldown_ms += DRY_FIRE_MS
		events.append({"kind": "dry_fire"})
		return
	loaded -= 1
	shots_fired += 1
	cooldown_ms += _alternate_ms if is_alternate else _primary_ms
	events.append({"kind": "shot", "alternate": is_alternate, "shot_id": shots_fired})


func _transfer_event(phase: String) -> Dictionary:
	return {"kind": "reload_inserted", "phase": phase, "transferred": 1, "loaded": loaded, "reserve": reserve}


func _animation_duration(animations: Dictionary, name: String) -> int:
	var animation: Dictionary = animations.get(name, {})
	return int(animation.get("duration_ms", 0))
