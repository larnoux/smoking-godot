# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived reload transaction shape: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c WP_WINCHESTER66 reload descriptors;
# code/game/bg_pmove.c PM_ReloadStart, PM_ReloadEnd, PM_AnimLength and the
# repeated SPECIAL2 reload action. The source-derived timing/ordering is kept
# data-driven here; this class contains no weapon-specific constants.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation; version 2 or later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL.
extends RefCounted
## A staged, cartridge-by-cartridge reload, timed and ordered by its config.

const PHASE_INITIAL: String = "initial"
const PHASE_INSERT: String = "insert"
const TRANSFER_START: String = "start"
const TRANSFER_COMPLETION: String = "completion"

var capacity: int = 0
var loaded: int = 0
var reserve: int = 0
var cooldown_ms: int = 0
var reloading: bool = false
var phase: String = ""
var phase_remaining_ms: int = 0
var _phase_transfer_done: bool = false
var _config: Dictionary = {}


func _init(reload_config: Dictionary = {}) -> void:
	_config = reload_config.duplicate(true)
	capacity = maxi(0, int(_config.get("capacity", 0)))
	loaded = clampi(int(_config.get("loaded", 0)), 0, capacity)
	reserve = maxi(0, int(_config.get("reserve", 0)))
	cooldown_ms = maxi(0, int(_config.get("cooldown_ms", 0)))


func step(elapsed_ms: int, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events

	# A positive cooldown blocks starting a new reload, but time still advances.
	if not reloading and cooldown_ms > 0:
		cooldown_ms = maxi(0, cooldown_ms - elapsed_ms)
		if cooldown_ms > 0:
			return events

	if not reloading:
		if reload_held:
			_start_initial(events)
		return events

	var remaining: int = elapsed_ms
	while reloading:
		# Held in the final window, the phase becomes the next insert without completing:
		# the initial phase has not transferred yet; an insert phase already has.
		var continuation_window: int = maxi(0, int(_config.get("continuation_window_ms", 0)))
		if reload_held and phase_remaining_ms > 0 and phase_remaining_ms <= continuation_window:
			_continue_or_finish(events)
			continue

		if remaining < phase_remaining_ms:
			phase_remaining_ms -= remaining
			cooldown_ms = phase_remaining_ms
			if reload_held and phase_remaining_ms > 0 and phase_remaining_ms <= continuation_window:
				_continue_or_finish(events)
			break

		remaining -= phase_remaining_ms
		phase_remaining_ms = 0
		_complete_phase(events)
		if not reloading or remaining == 0:
			break

	return events


func _start_initial(events: Array[Dictionary]) -> void:
	if loaded >= capacity or reserve <= 0 or cooldown_ms > 0:
		return
	reloading = true
	phase = PHASE_INITIAL
	phase_remaining_ms = maxi(0, int(_config.get("initial_duration_ms", 0)))
	_phase_transfer_done = false
	cooldown_ms = phase_remaining_ms
	events.append({"kind": "reload_started", "phase": phase, "duration_ms": phase_remaining_ms})
	if phase_remaining_ms == 0:
		_complete_phase(events)


func _begin_insert(events: Array[Dictionary]) -> void:
	if loaded >= capacity or reserve <= 0:
		_complete_reload(events)
		return
	phase = PHASE_INSERT
	phase_remaining_ms = maxi(0, int(_config.get("insert_duration_ms", 0)))
	_phase_transfer_done = false
	reloading = true
	cooldown_ms = phase_remaining_ms
	if str(_config.get("insert_transfer_timing", TRANSFER_START)) == TRANSFER_START:
		_transfer_one(events, "reload_inserted")
	if phase_remaining_ms == 0:
		_complete_phase(events)


func _continue_or_finish(events: Array[Dictionary]) -> void:
	# Winchester's PM_ReloadStart reserves its last open tube slot and last
	# reserve cartridge for PM_ReloadEnd. Other staged reloads may opt out.
	if _can_continue_insert():
		_begin_insert(events)
		return
	phase_remaining_ms = 0
	_complete_phase(events)


func _can_continue_insert() -> bool:
	if loaded >= capacity or reserve <= 0:
		return false
	if not bool(_config.get("continuation_reserves_final_transfer", false)):
		return true
	return loaded + 1 < capacity and reserve > 1


func _complete_phase(events: Array[Dictionary]) -> void:
	if phase == PHASE_INITIAL and not _phase_transfer_done:
		_transfer_one(events, "reload_inserted")
	elif phase == PHASE_INSERT and str(_config.get("insert_transfer_timing", TRANSFER_START)) == TRANSFER_COMPLETION and not _phase_transfer_done:
		_transfer_one(events, "reload_inserted")

	if loaded >= capacity or reserve <= 0:
		_complete_reload(events)
		return
	# A released continuation completes the current transaction. A held input
	# may only continue during the final window, handled before this method.
	_complete_reload(events)


func _complete_reload(events: Array[Dictionary]) -> void:
	reloading = false
	phase = ""
	phase_remaining_ms = 0
	cooldown_ms = 0
	_phase_transfer_done = false
	events.append({"kind": "reload_completed", "transferred": 0})


func _transfer_one(events: Array[Dictionary], event_kind: String) -> void:
	if _phase_transfer_done or loaded >= capacity or reserve <= 0:
		return
	loaded += 1
	reserve -= 1
	_phase_transfer_done = true
	events.append({"kind": event_kind, "phase": phase, "transferred": 1, "loaded": loaded, "reserve": reserve})


func get_reload_progress() -> float:
	if not reloading:
		return 0.0
	var duration: int = int(_config.get("initial_duration_ms", 0)) if phase == PHASE_INITIAL else int(_config.get("insert_duration_ms", 0))
	if duration <= 0:
		return 1.0
	return clampf(1.0 - float(phase_remaining_ms) / float(duration), 0.0, 1.0)


func to_dictionary() -> Dictionary:
	return {"capacity": capacity, "loaded": loaded, "reserve": reserve, "cooldown_ms": cooldown_ms, "reloading": reloading, "phase": phase, "phase_remaining_ms": phase_remaining_ms}
