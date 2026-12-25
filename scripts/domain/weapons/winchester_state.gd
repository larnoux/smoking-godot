# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c WP_WINCHESTER66; code/game/bg_pmove.c
# PM_WeaponAction, PM_ReloadStart, PM_ReloadEnd and PM_AnimLength.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later.
# Distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/weapons/weapon_state_contract.gd"
## Winchester 1866 fire and dry-fire timer. The reload, its transfers and progress, is
## StagedReloadState's.

const CAPACITY: int = 12
const PRIMARY_MS: int = 880
const DRY_FIRE_MS: int = 500
const INITIAL_RESERVE: int = 12 # A fixture value, not the source's inventory.

const StagedReloadState = preload("res://scripts/domain/weapons/staged_reload_state.gd")

var loaded: int = CAPACITY
var reserve: int = INITIAL_RESERVE
var cooldown_ms: int = 0
var reloading: bool = false
var shots_fired: int = 0

var _reload: RefCounted


func _init() -> void:
	_reload = StagedReloadState.new(_reload_config())
	reset()


func reset() -> void:
	loaded = CAPACITY
	reserve = INITIAL_RESERVE
	cooldown_ms = 0
	reloading = false
	shots_fired = 0
	_reload = StagedReloadState.new(_reload_config())


func step(elapsed_ms: int, primary_held: bool, _alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events

	if reloading:
		_sync_reload_inputs()
		events = _reload.step(elapsed_ms, reload_held)
		_sync_from_reload()
		return events

	if cooldown_ms > 0:
		cooldown_ms = maxi(0, cooldown_ms - elapsed_ms)

	# A held reload suppresses firing even with a full magazine or no reserve.
	if reload_held and cooldown_ms == 0:
		_sync_reload_inputs()
		events = _reload.step(0, true)
		_sync_from_reload()
		return events
	if reload_held or cooldown_ms > 0:
		return events

	if not primary_held:
		return events
	if loaded <= 0:
		cooldown_ms = DRY_FIRE_MS
		events.append({"kind": "dry_fire"})
		return events

	loaded -= 1
	shots_fired += 1
	cooldown_ms = PRIMARY_MS
	events.append({"kind": "shot", "alternate": false, "shot_id": shots_fired})
	return events


func get_reload_progress() -> float:
	return _reload.get_reload_progress() if reloading else 0.0


func get_reload_phase() -> String:
	return str(_reload.phase) if reloading else ""


## Switching away mid-reload cancels it here, rather than locking the switch until it ends.
func can_cancel_reload() -> bool:
	return true


## Replaces the staged reload: its phase, timer and transfer would otherwise carry into
## the next reload press.
func cancel_reload() -> void:
	if not reloading:
		return
	reloading = false
	cooldown_ms = 0
	_reload = StagedReloadState.new(_reload_config())


func _reload_config() -> Dictionary:
	return {
		"capacity": CAPACITY,
		"loaded": loaded,
		"reserve": reserve,
		"initial_duration_ms": 1240,
		"continuation_window_ms": 240,
		"insert_duration_ms": 1080,
		"insert_transfer_timing": "start",
		"final_transfer_timing": "completion",
		"continue_requires_reload_held": true,
		"continuation_reserves_final_transfer": true,
	}


func _sync_reload_inputs() -> void:
	_reload.loaded = clampi(loaded, 0, CAPACITY)
	_reload.reserve = maxi(0, reserve)
	_reload.cooldown_ms = maxi(0, cooldown_ms)


func _sync_from_reload() -> void:
	loaded = _reload.loaded
	reserve = _reload.reserve
	cooldown_ms = _reload.cooldown_ms
	reloading = _reload.reloading
