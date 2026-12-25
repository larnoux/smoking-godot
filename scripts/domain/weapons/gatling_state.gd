# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c WP_GATLING; code/game/bg_pmove.c
# PM_PlanarCheck, PM_ReloadStart, PM_ReloadEnd and PM_WeaponAction;
# code/game/g_sg_utils.c Gatling_Think.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later.
# Distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/weapons/weapon_state_contract.gd"
## Gatling deployment, firing and magazine state. The adapter runs the source's placement
## queries and hands the answer to `set_can_deploy`.

## The loadout finds its mount weapon by this registry state_kind.
const STATE_KIND: String = "gatling"
const PHASE_MAGAZINE: String = "magazine"
const DEFAULT_DEPLOY_MS: int = 2750
const DRY_FIRE_MS: int = 500

var loaded: int = 0
var reserve: int = 0 # Complete magazines/clips, not loose cartridges.
var reloading: bool = false
var cooldown_ms: int = 0
var shots_fired: int = 0
var deployed: bool = false
var deploying: bool = false
var undeploying: bool = false

var _capacity: int = 0
var _initial_reserve: int = 0
var _primary_ms: int = 0
var _reload_ms: int = 0
var _deploy_ms: int = DEFAULT_DEPLOY_MS
var _can_deploy: bool = false
var _deploy_rejection: String = "placement_unchecked"
var _can_undeploy: bool = true
var _undeploy_rejection: String = "secondary_weapon_conflict"
var _previous_primary: bool = false
var _previous_alternate: bool = false
var _phase_duration_ms: int = 0


func _init(recipe: Dictionary = {}) -> void:
	var gameplay: Dictionary = recipe.get("gameplay", {})
	var animations: Dictionary = recipe.get("animations", {})
	_capacity = maxi(0, int(gameplay.get("clip_ammo", 0)))
	_initial_reserve = maxi(0, int(gameplay.get("max_ammo", 0)))
	_primary_ms = maxi(0, _animation_duration(animations, "FIRE") + int(gameplay.get("add_time", 0)))
	_reload_ms = maxi(0, _animation_duration(animations, "RELOAD"))
	_deploy_ms = maxi(0, int(gameplay.get("deploy_time_ms", DEFAULT_DEPLOY_MS)))
	reset()


func reset() -> void:
	loaded = _capacity
	reserve = _initial_reserve
	reloading = false
	cooldown_ms = 0
	shots_fired = 0
	deployed = false
	deploying = false
	undeploying = false
	_previous_primary = false
	_previous_alternate = false
	_phase_duration_ms = 0


## Takes over a gun standing in the world (g_active.c:344-385): deployed at once, with its
## rounds and the new gunner's clips. Held buttons count as already down, so the press that
## took it over neither fires nor packs it.
func mount(rounds: int, clips: int, primary_down: bool, alternate_down: bool) -> void:
	reset()
	loaded = clampi(rounds, 0, _capacity)
	reserve = maxi(0, clips)
	deployed = true
	_previous_primary = primary_down
	_previous_alternate = alternate_down


func set_can_deploy(value: bool, rejection_reason: String = "") -> void:
	_can_deploy = value
	_deploy_rejection = rejection_reason if not rejection_reason.is_empty() else "placement_rejected"


func set_can_undeploy(value: bool, rejection_reason: String = "") -> void:
	_can_undeploy = value
	_undeploy_rejection = rejection_reason if not rejection_reason.is_empty() else "secondary_weapon_conflict"


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events

	if cooldown_ms > 0:
		cooldown_ms = maxi(0, cooldown_ms - elapsed_ms)

	if deploying and cooldown_ms == 0:
		deploying = false
		deployed = true
		events.append({"kind": "deploy_completed"})
	elif undeploying and cooldown_ms == 0:
		undeploying = false
		deployed = false
		events.append({"kind": "undeploy_completed"})
		_store_buttons(primary, alternate)
		return events

	if deploying or undeploying:
		_store_buttons(primary, alternate)
		return events

	if reloading and cooldown_ms == 0:
		_finish_reload(events)

	var primary_edge: bool = primary and not _previous_primary
	var alternate_edge: bool = alternate and not _previous_alternate

	if not deployed:
		if primary_edge:
			_request_deploy(events)
		_store_buttons(primary, alternate)
		return events

	# Alternate's rising edge packs the gun, whatever the weapon is doing, even between
	# shots or mid-reload (Gatling_Think, g_sg_utils.c:424-437). Port choice: a reload it
	# interrupts is abandoned with no clip spent. A refused pack lets the tick go on.
	if alternate_edge:
		if _request_undeploy(events):
			reloading = false
			_phase_duration_ms = 0
			_store_buttons(primary, alternate)
			return events

	# Even an ineligible held reload suppresses primary for this step.
	if reload_held:
		if not reloading and cooldown_ms == 0:
			_start_reload(events)
		_store_buttons(primary, alternate)
		return events

	if not reloading and cooldown_ms == 0 and primary:
		_fire(events)

	_store_buttons(primary, alternate)
	return events


## The edge that packs a gun in use. Read-only: the next `step` still sees it.
func alternate_edge(alternate: bool) -> bool:
	return deployed and not deploying and not undeploying and alternate and not _previous_alternate


func get_reload_phase() -> String:
	return PHASE_MAGAZINE if reloading else ""


func get_reload_progress() -> float:
	if not reloading or _phase_duration_ms <= 0:
		return 0.0
	return clampf(1.0 - float(cooldown_ms) / float(_phase_duration_ms), 0.0, 1.0)


## A gun cannot be put away until it is packed.
func busy_reason() -> String:
	if deploying:
		return "deploying"
	if undeploying:
		return "undeploying"
	if deployed:
		return "deployed"
	return ""


## No clip is spent, as when a pack interrupts the reload.
func cancel_reload() -> void:
	if not reloading:
		return
	reloading = false
	_phase_duration_ms = 0
	cooldown_ms = 0


func _request_deploy(events: Array[Dictionary]) -> void:
	if not _can_deploy:
		events.append({"kind": "deploy_rejected", "reason": _deploy_rejection})
		return
	deploying = true
	cooldown_ms = _deploy_ms
	events.append({"kind": "deploy_started", "duration_ms": _deploy_ms})
	if cooldown_ms == 0:
		deploying = false
		deployed = true
		events.append({"kind": "deploy_completed"})


func _request_undeploy(events: Array[Dictionary]) -> bool:
	if not _can_undeploy:
		events.append({"kind": "undeploy_rejected", "reason": _undeploy_rejection})
		return false
	undeploying = true
	cooldown_ms = _deploy_ms
	events.append({"kind": "undeploy_started", "duration_ms": _deploy_ms})
	if cooldown_ms == 0:
		undeploying = false
		deployed = false
		events.append({"kind": "undeploy_completed"})
	return true


func _start_reload(events: Array[Dictionary]) -> void:
	if loaded >= _capacity or reserve <= 0:
		return
	reloading = true
	_phase_duration_ms = _reload_ms
	cooldown_ms = _reload_ms
	events.append({"kind": "reload_started", "phase": PHASE_MAGAZINE, "duration_ms": _reload_ms})
	if cooldown_ms == 0:
		_finish_reload(events)


func _finish_reload(events: Array[Dictionary]) -> void:
	loaded = _capacity
	reserve -= 1
	reloading = false
	_phase_duration_ms = 0
	cooldown_ms = 0
	events.append({"kind": "reload_completed", "loaded": loaded, "reserve": reserve, "clips_consumed": 1})


func _fire(events: Array[Dictionary]) -> void:
	if loaded <= 0:
		cooldown_ms = DRY_FIRE_MS
		events.append({"kind": "dry_fire"})
		return
	loaded -= 1
	shots_fired += 1
	cooldown_ms = _primary_ms
	events.append({"kind": "shot", "alternate": false, "shot_id": shots_fired})


func _store_buttons(primary: bool, alternate: bool) -> void:
	_previous_primary = primary
	_previous_alternate = alternate


func _animation_duration(animations: Dictionary, name: String) -> int:
	var animation: Dictionary = animations.get(name, {})
	return int(animation.get("duration_ms", 0))
