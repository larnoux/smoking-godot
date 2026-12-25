# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c WP_REM58; bg_pmove.c PM_WeaponAction,
# PM_ReloadStart, PM_ReloadEnd, PM_AnimLength. Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even implied MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends "res://scripts/domain/weapons/weapon_state_contract.gd"
## Single-wield. Each `step` is one command; unlike the source's event ring, no event is lost.

const CAPACITY: int = 6
const PRIMARY_MS: int = 570
const ALTERNATE_MS: int = 266
const RELOAD_MS: int = 3570
const DRY_FIRE_MS: int = 500

var loaded: int = CAPACITY
var reserve: int = 24
var cooldown_ms: int = 0
var reloading: bool = false
var previous_primary: bool = false
var previous_alternate: bool = false
var shots_fired: int = 0


func reset() -> void:
	loaded = CAPACITY
	reserve = 24
	cooldown_ms = 0
	reloading = false
	previous_primary = false
	previous_alternate = false
	shots_fired = 0


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events
	var held_primary: bool = primary and previous_primary
	var held_alternate: bool = alternate and previous_alternate
	previous_primary = primary
	previous_alternate = alternate
	if cooldown_ms > 0:
		cooldown_ms -= elapsed_ms
	if cooldown_ms > 0:
		return events
	if reload_held and not reloading and reserve > 0 and loaded < CAPACITY:
		reloading = true
		cooldown_ms = RELOAD_MS
		events.append({"kind": "reload_started"})
		return events
	if reloading:
		var transfer: int = mini(CAPACITY - loaded, reserve)
		loaded += transfer
		reserve -= transfer
		reloading = false
		events.append({"kind": "reload_completed", "transferred": transfer})
	if reload_held or not (primary or alternate) or held_primary or held_alternate:
		cooldown_ms = 0
		return events
	if loaded == 0:
		cooldown_ms += DRY_FIRE_MS
		events.append({"kind": "dry_fire"})
		return events
	loaded -= 1
	shots_fired += 1
	cooldown_ms += ALTERNATE_MS if alternate else PRIMARY_MS
	events.append({"kind": "shot", "alternate": alternate, "shot_id": shots_fired})
	return events


func get_reload_progress() -> float:
	if not reloading:
		return 0.0
	return clampf(1.0 - float(cooldown_ms) / float(RELOAD_MS), 0.0, 1.0)


## Switching away mid-reload cancels it here, rather than locking the switch until it ends.
func can_cancel_reload() -> bool:
	return true


func cancel_reload() -> void:
	if not reloading:
		return
	reloading = false
	cooldown_ms = 0
