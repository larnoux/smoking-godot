# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c bg_weaponlist; code/game/bg_pmove.c
# PM_ReloadStart, PM_ReloadEnd, PM_WeaponAction and additional weapon functions.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL-2.0-or-later, WITHOUT ANY WARRANTY.
extends "res://scripts/domain/weapons/weapon_state_contract.gd"
## Read clips and WPS_PISTOL press and fan behaviour from bg_weaponlist. The registry
## row controls staged reloads, double barrels, scopes and empty-fire animation.
## Select these rules by data rather than weapon ID.

const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const STATE_KIND: String = "registered_firearm"
const PHASE_INITIAL: String = "initial"
const PHASE_INSERT: String = "insert"
const DRY_FIRE_MS: int = 500
const SHARPS_SCOPE_MS: int = 400

var loaded: int = 0
var reserve: int = 0
var reloading: bool = false
var cooldown_ms: int = 0
var shots_fired: int = 0
## The source's two scope numbers read out. `powerups[PW_SCOPE]`: 1 carried, 2 fitted, negative
## while changing. `stats[STAT_WP_MODE]`: 1 eye at the glass, 0 off, -3 taken by a reload, else
## negative during the 400 ms change (bg_pmove.c:2617-2626, 2657-2707, 3033-3036, 3110-3124).
var scope_available: bool = false
var scope_mounted: bool = false
var scope_mode: bool = false

var _id: String = ""
var _capacity: int = 0
var _initial_reserve: int = 0
var _primary_ms: int = 0
var _alternate_ms: int = 0
var _reload_ms: int = 0
var _insert_ms: int = 0
var _continuation_window_ms: int = 0
var _staged_reload: bool = false
var _pistol_edges: bool = false
var _double_barrel: bool = false
## Takes the carried scope: the Sharps.
var _scope: bool = false
## The clip the last primary round plays instead of FIRE, "" for FIRE.
var _empty_fire_animation: String = ""
var _reload_phase: String = ""
var _phase_duration_ms: int = 0
var _previous_primary: bool = false
var _previous_alternate: bool = false
## Which way a fitting is going (+1 on, -1 off, 0 none), and whether its second
## half -- the rifle coming back up -- is the clip now running.
var _scope_fit: int = 0
var _scope_raising: bool = false
## Which way the eye is going (+1 to the glass, -1 away, 0 none).
var _scope_zoom: int = 0
## STAT_WP_MODE -3: a reload has taken the eye off the glass and owes it back.
var _scope_suspended: bool = false
var _holdable: bool = false
var _previous_holdable: bool = false
var _special_ms: int = 0
var _special2_ms: int = 0


func _init(recipe: Dictionary = {}) -> void:
	_id = str(recipe.get("id", ""))
	# A recipe without its row is refused rather than played with default traits; release
	# builds drop the assert, and `rules_row` still reports it there.
	var row: Dictionary = WeaponTraits.rules_row(recipe)
	assert(WeaponTraits.declares(recipe, STATE_KIND), "Not a registered firearm recipe, or it carries no registry row: %s" % _id)
	var gameplay: Dictionary = recipe.get("gameplay", {})
	var animations: Dictionary = recipe.get("animations", {})
	_capacity = maxi(0, int(gameplay.get("clip_ammo", 0)))
	_initial_reserve = maxi(0, int(gameplay.get("max_ammo", 0)))
	_primary_ms = maxi(0, _animation_duration(animations, "FIRE") + int(gameplay.get("add_time", 0)))
	if _primary_ms == 0:
		_primary_ms = 800
	_alternate_ms = maxi(0, _animation_duration(animations, "ALT_FIRE"))
	_reload_ms = maxi(0, _animation_duration(animations, "RELOAD"))
	_insert_ms = maxi(0, _animation_duration(animations, "SPECIAL2"))
	_special_ms = maxi(0, _animation_duration(animations, "SPECIAL"))
	_special2_ms = _insert_ms
	# PM_ReloadStart's one-round-at-a-time guns (bg_pmove.c:2288-2289) are the ones with a
	# continuation window, which PM_ReloadEnd counts in RELOAD frames (2596-2606).
	var continuation_frames: int = maxi(0, int(row.get("reload_continuation_frames", 0)))
	_staged_reload = continuation_frames > 0
	_continuation_window_ms = continuation_frames * int(animations.get("RELOAD", {}).get("frame_lerp_ms", 0))
	# PM_WeaponAction asks `wp_sort == WPS_PISTOL` (bg_pmove.c:2785), which the table carries.
	_pistol_edges = str(gameplay.get("type", "")) == "WPS_PISTOL"
	_double_barrel = bool(row.get("double_barrel", false))
	_scope = bool(row.get("scope", false))
	_empty_fire_animation = str(row.get("empty_fire_animation", ""))
	reset()


func reset() -> void:
	loaded = _capacity
	reserve = _initial_reserve
	reloading = false
	cooldown_ms = 0
	shots_fired = 0
	scope_available = false
	scope_mounted = false
	scope_mode = false
	_reload_phase = ""
	_phase_duration_ms = 0
	_previous_primary = false
	_previous_alternate = false
	_scope_fit = 0
	_scope_raising = false
	_scope_zoom = 0
	_scope_suspended = false
	_holdable = false
	_previous_holdable = false


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events
	if cooldown_ms > 0:
		cooldown_ms -= elapsed_ms
	# PM_Weapon finishes a scope change, and PM_WeaponAction starts a fitting,
	# before either reaches the fire and reload rules.
	_advance_scope(events)
	_try_scope_fit(events)
	_previous_holdable = _holdable
	if reloading:
		_advance_reload(reload_held, events)
	if not reloading and reload_held and cooldown_ms <= 0:
		_start_reload(events)
		if not reloading:
			cooldown_ms = 0
	elif not reloading and not reload_held and cooldown_ms <= 0:
		_try_action(primary, alternate, events)
	_previous_primary = primary
	_previous_alternate = alternate
	return events


## `powerups[PW_SCOPE]` non-zero. Only a `scope` rifle takes one, and losing it takes the
## glass off the rifle too (bg_pmove.c:3033-3036).
func set_scope_available(value: bool) -> void:
	scope_available = value if _scope else false
	if not scope_available:
		scope_mounted = false
		_scope_fit = 0
		_scope_raising = false
		_clear_zoom()


## BUTTON_USE_HOLDABLE, fed every command; the state takes its own edge, as
## `PM_WeaponAction` reads `oldbuttons`.
func set_holdable_held(value: bool) -> void:
	_holdable = value


func is_scoped() -> bool:
	return _scope and scope_mounted and scope_mode


## The glass is on the rifle, whether or not the eye is at it. The shot is worse
## for it while the eye is off (g_weapon.c:2053-2058).
func is_scope_fitted() -> bool:
	return _scope and scope_mounted


## The drawn rifle follows this; nothing about the shot does.
func scope_transition() -> String:
	if _scope_fit != 0:
		return "fitting" if _scope_fit > 0 else "removing"
	if _scope_zoom != 0:
		return "raising" if _scope_zoom > 0 else "lowering"
	return ""


## PM_WeaponAction's two-clip scope change (bg_pmove.c:2684-2707) and the 400 ms
## eye move (2617-2626). Both only move on with the weapon idle, which is what
## `weaponTime` means here.
func _advance_scope(events: Array[Dictionary]) -> void:
	if not _scope or cooldown_ms > 0:
		return
	if _scope_fit != 0:
		if _scope_raising:
			_scope_fit = 0
			_scope_raising = false
			return
		# "finish scope action": the sign flips, so the glass is on (or off) the
		# moment the rifle starts coming back up.
		scope_mounted = _scope_fit > 0
		if not scope_mounted:
			_clear_zoom()
		_scope_raising = true
		cooldown_ms = _special2_ms
		events.append({
			"kind": "scope_fitted" if scope_mounted else "scope_removed",
			"mounted": scope_mounted, "animation": "SPECIAL2", "duration_ms": _special2_ms,
		})
		return
	if _scope_zoom != 0:
		scope_mode = _scope_zoom > 0
		_scope_zoom = 0


func _try_scope_fit(events: Array[Dictionary]) -> void:
	if not _scope or not scope_available or cooldown_ms > 0 or reloading:
		return
	if not (_holdable and not _previous_holdable) or _scope_fit != 0:
		return
	# The rifle comes down (SPECIAL) while the glass goes on or comes off. Until it
	# is up again the scope counts as gone, so the eye cannot be at it.
	_scope_fit = -1 if scope_mounted else 1
	_scope_raising = false
	_clear_zoom()
	cooldown_ms = _special_ms
	events.append({
		"kind": "scope_put", "mounting": _scope_fit > 0, "animation": "SPECIAL",
		"duration_ms": _special_ms, "sound_event": "sound/weapons/scope.wav",
	})


func _clear_zoom() -> void:
	scope_mode = false
	_scope_zoom = 0
	_scope_suspended = false


func get_reload_phase() -> String:
	return _reload_phase if reloading else ""


func get_reload_progress() -> float:
	if not reloading or _phase_duration_ms <= 0:
		return 0.0
	return clampf(1.0 - float(cooldown_ms) / float(_phase_duration_ms), 0.0, 1.0)


func _advance_reload(reload_held: bool, events: Array[Dictionary]) -> void:
	if _staged_reload and reload_held and cooldown_ms <= _continuation_window_ms:
		if loaded + 1 < _capacity and reserve > 1:
			loaded += 1
			reserve -= 1
			_reload_phase = PHASE_INSERT
			_phase_duration_ms = _insert_ms
			cooldown_ms = _insert_ms
			events.append(_transfer_event(PHASE_INSERT, "SPECIAL2"))
			return
	if cooldown_ms <= 0:
		_finish_reload(events)


func _start_reload(events: Array[Dictionary]) -> void:
	if _capacity <= 0 or loaded >= _capacity or reserve <= 0:
		return
	# A reload takes the eye off the glass and owes it back (STAT_WP_MODE -3,
	# bg_pmove.c:2657-2661 and 2677-2681).
	if _scope and (scope_mode or _scope_zoom > 0):
		_clear_zoom()
		_scope_suspended = true
	reloading = true
	_reload_phase = PHASE_INITIAL
	_phase_duration_ms = _reload_ms
	cooldown_ms = _reload_ms
	var animation: String = "SPECIAL2" if _double_barrel and loaded == 1 else "RELOAD"
	events.append({"kind": "reload_started", "phase": PHASE_INITIAL, "duration_ms": cooldown_ms, "animation": animation})
	if cooldown_ms <= 0:
		_finish_reload(events)


func _finish_reload(events: Array[Dictionary]) -> void:
	if _staged_reload:
		if loaded < _capacity and reserve > 0:
			loaded += 1
			reserve -= 1
			events.append(_transfer_event("final", ""))
	else:
		var amount: int = mini(_capacity - loaded, reserve)
		loaded += amount
		reserve -= amount
		if amount > 0:
			events.append({"kind": "reload_inserted", "phase": "final", "transferred": amount, "loaded": loaded, "reserve": reserve, "animation": ""})
	reloading = false
	_reload_phase = ""
	_phase_duration_ms = 0
	cooldown_ms = 0
	_return_suspended_scope()
	events.append({"kind": "reload_completed"})


## `_finish_reload` without its cartridges or its event. The eye returns to the glass, as
## the server's Sharps is scoped again whether it finished the reload or never started it.
func cancel_reload() -> void:
	if not reloading:
		return
	reloading = false
	_reload_phase = ""
	_phase_duration_ms = 0
	cooldown_ms = 0
	_return_suspended_scope()


func _return_suspended_scope() -> void:
	if _scope_suspended and scope_mounted:
		# PM_ReloadEnd hands the eye straight back to the glass, with no second
		# 400 ms change.
		scope_mode = true
	_scope_suspended = false


func _try_action(primary: bool, alternate: bool, events: Array[Dictionary]) -> void:
	var alternate_edge: bool = alternate and not _previous_alternate
	var primary_edge: bool = primary and not _previous_primary
	if _scope and alternate_edge:
		# PM_Weapon's WP_SHARPS alternate (bg_pmove.c:3110-3124): only with the glass
		# fitted, and the eye takes SCOPE_TIME. The event names the destination;
		# `scope_mode` follows when the change completes.
		if scope_mounted and _scope_zoom == 0:
			_scope_zoom = -1 if scope_mode else 1
			cooldown_ms = SHARPS_SCOPE_MS
			events.append({"kind": "scope_mode_changed", "enabled": _scope_zoom > 0, "duration_ms": SHARPS_SCOPE_MS})
		return
	if _pistol_edges and ((primary and _previous_primary) or (alternate and _previous_alternate)):
		cooldown_ms = 0
		return
	var wants_alternate: bool = (_double_barrel or _pistol_edges) and alternate
	var wants_primary: bool = primary
	if _pistol_edges:
		wants_alternate = alternate_edge
		wants_primary = primary_edge
	if not wants_alternate and not wants_primary:
		cooldown_ms = 0
		return
	var spent: int = 2 if wants_alternate and _double_barrel else 1
	if loaded < spent:
		cooldown_ms += DRY_FIRE_MS
		events.append({"kind": "dry_fire", "alternate": wants_alternate})
		return
	loaded -= spent
	shots_fired += 1
	cooldown_ms += _alternate_ms if wants_alternate else _primary_ms
	var animation: String = "ALT_FIRE" if wants_alternate else "FIRE"
	# The Remington Gauge's empty-fire clip (bg_pmove.c:2930-2931).
	if not _empty_fire_animation.is_empty() and not wants_alternate and loaded == 0:
		animation = _empty_fire_animation
	var shot := {"kind": "shot", "alternate": wants_alternate, "shot_id": shots_fired, "shells": spent, "animation": animation}
	if _scope:
		# FireWeapon reads the shooter's scope at the moment of the shot, not the
		# resolver's idea of it (g_weapon.c:2053-2058), so the shot carries it.
		shot["scoped"] = is_scoped()
		shot["scope_fitted"] = is_scope_fitted()
	events.append(shot)


func _transfer_event(phase: String, animation: String) -> Dictionary:
	return {"kind": "reload_inserted", "phase": phase, "transferred": 1, "loaded": loaded, "reserve": reserve, "animation": animation}


func _animation_duration(animations: Dictionary, name: String) -> int:
	return int(animations.get(name, {}).get("duration_ms", 0))
