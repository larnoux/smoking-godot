# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_misc.c bg_weaponlist; code/game/bg_pmove.c
# PM_WeaponAction and additional weapon functions; code/game/g_weapon.c
# weapon_knife_fire/weapon_dynamite_fire/weapon_molotov_fire; code/game/g_missile.c
# fire_knife/fire_dynamite/fire_molotov.
# Original source notices: Copyright (C) 1999-2005 Id Software, Inc.;
# Copyright (C) 2000-2003 Iron Claw Interactive; Copyright (C) 2005-2012 Smokin' Guns.
# Distributed under GPL-2.0-or-later, WITHOUT ANY WARRANTY.
extends "res://scripts/domain/weapons/weapon_state_contract.gd"
## The knife, dynamite and the Molotov. A weapon plays the rules of its registry `throw_kind`,
## never its id. A second blade weapon is data only; a new kind of throw is a code change.

const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const STATE_KIND: String = "throwable"
## Each one code path here.
const THROW_BLADE: String = "blade"
const THROW_FUSE: String = "fuse"
const THROW_INCENDIARY: String = "incendiary"
## What each kind of throw puts in the world, as the projectile event names it: the speed
## (g_weapon.c:158, 1422, 1455), the damage and its random range, and the splash
## (g_missile.c:1276-1278 fire_knife, 1438-1440 fire_dynamite, 1474-1476 fire_molotov).
const PAYLOADS := {
	THROW_BLADE: {"speedLegacy": 1200, "baseDamage": 65, "randomDamageExclusive": 30},
	THROW_FUSE: {
		"speedLegacy": 700, "baseDamage": 900, "randomDamageExclusive": 200,
		"splashDamage": 600, "randomSplashDamageExclusive": 200,
		"splashRadius": 200, "randomSplashRadiusExclusive": 50,
	},
	THROW_INCENDIARY: {"speedLegacy": 700, "baseDamage": 7},
}
const IGNITE_SOUND: String = "sound/weapons/dyn_burn2.wav"
const FUSE_LOOP_SOUND: String = "sound/weapons/dyn_burn.wav"
const MODE_STAB: String = "stab"
const MODE_THROW: String = "throw"
const MODE_UNLIT: String = "unlit"
const MODE_BURNING: String = "burning"
## MOLOTOV_BURNTIME (bg_public.h:60): how long a lit incendiary stays in the hand.
const MOLOTOV_BURN_TIME_MS: int = 30000

var loaded: int = 0
var reserve: int = 0
var reloading: bool = false
var cooldown_ms: int = 0
var shots_fired: int = 0
var mode: String = ""
var pending_event: Dictionary = {}

var _id: String = ""
var _throw_kind: String = ""
var _melee_damage: int = 0
var _sound: String = ""
var _initial_ammo: int = 0
var _count_ms: int = 0
var _primary_ms: int = 0
var _alternate_ms: int = 0
var _special_ms: int = 0
var _special2_ms: int = 0
var _pending_release_ms: int = 0
var _pending_shot_id: int = 0
var _pending_animation: String = ""
var _burn_elapsed_ms: int = 0
var _trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY


func _init(recipe: Dictionary = {}) -> void:
	_id = str(recipe.get("id", ""))
	# A recipe without its row is refused rather than played as no kind; release builds
	# drop the assert, and `rules_row` still reports it there.
	var row: Dictionary = WeaponTraits.rules_row(recipe)
	assert(WeaponTraits.declares(recipe, STATE_KIND), "Not a throwable recipe, or it carries no registry row: %s" % _id)
	_throw_kind = str(row.get("throw_kind", ""))
	var world: Variant = recipe.get("world", {})
	if world is Dictionary and (world as Dictionary).has("trajectory_gravity"):
		_trajectory_gravity = float((world as Dictionary)["trajectory_gravity"])
	var gameplay: Dictionary = recipe.get("gameplay", {})
	var animations: Dictionary = recipe.get("animations", {})
	_melee_damage = int(gameplay.get("damage", 0))
	var sound: Variant = gameplay.get("snd_fire", "")
	_sound = sound if sound is String else ""
	_initial_ammo = maxi(0, int(gameplay.get("max_ammo", 0)))
	_count_ms = maxi(0, int(gameplay.get("count", 0)))
	_primary_ms = maxi(0, _animation_duration(animations, "FIRE") + int(gameplay.get("add_time", 0)))
	_alternate_ms = maxi(0, _animation_duration(animations, "ALT_FIRE"))
	_special_ms = maxi(0, _animation_duration(animations, "SPECIAL"))
	_special2_ms = maxi(0, _animation_duration(animations, "SPECIAL2"))
	reset()


func reset() -> void:
	loaded = _initial_ammo
	reserve = 0
	reloading = false
	cooldown_ms = 0
	shots_fired = 0
	mode = MODE_STAB if _throw_kind == THROW_BLADE else MODE_UNLIT
	_pending_release_ms = 0
	_pending_shot_id = 0
	_pending_animation = ""
	_burn_elapsed_ms = 0
	pending_event = {}


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0:
		return events
	if cooldown_ms > 0:
		cooldown_ms -= elapsed_ms

	# STAT_DELAY_TIME runs first and returns from PM_Weapon: the ammo is spent, but the
	# projectile exists only once it expires.
	if _pending_release_ms > 0:
		_pending_release_ms -= elapsed_ms
		pending_event["due_in_ms"] = maxi(0, _pending_release_ms)
		if _pending_release_ms <= 0:
			_pending_release_ms = 0
			events.append(_projectile_event(_pending_shot_id, _pending_animation, _count_ms))
			_pending_shot_id = 0
			_pending_animation = ""
			pending_event = {}
			if _throw_kind != THROW_BLADE:
				mode = MODE_UNLIT
				_burn_elapsed_ms = 0
		return events

	if mode == MODE_BURNING:
		_burn_elapsed_ms += elapsed_ms
		if _burn_elapsed_ms >= _auto_throw_ms() and loaded > 0:
			loaded -= 1
			shots_fired += 1
			events.append(_projectile_event(shots_fired, "SPECIAL", 0))
			mode = MODE_UNLIT
			_burn_elapsed_ms = 0
			return events

	# The source forces throw mode off once only the non-throwable last knife
	# remains, on the first command after a delayed release has completed.
	if _throw_kind == THROW_BLADE and mode == MODE_THROW and loaded == 1:
		mode = MODE_STAB
		cooldown_ms += _special2_ms
		events.append({"kind": "mode_changed", "mode": mode, "animation": "SPECIAL", "duration_ms": _special2_ms})
		return events

	# No reload exists here, but a held reload still suppresses firing (PM_WeaponAction).
	if reload_held or cooldown_ms > 0:
		return events

	if alternate:
		if _throw_kind == THROW_BLADE:
			_toggle_knife_mode(events)
		elif mode == MODE_UNLIT and loaded > 0:
			mode = MODE_BURNING
			_burn_elapsed_ms = 1
			cooldown_ms = _alternate_ms
			events.append({"kind": "ignite", "animation": "ALT_FIRE", "duration_ms": _alternate_ms, "sound_event": IGNITE_SOUND})
		return events

	if not primary:
		return events
	if loaded <= 0:
		# Every weapon but a fused one dry-fires empty (bg_pmove.c:2888).
		if _throw_kind != THROW_FUSE:
			cooldown_ms = 500
			events.append({"kind": "dry_fire", "animation": ""})
		return events
	if _throw_kind == THROW_BLADE and mode == MODE_STAB:
		shots_fired += 1
		cooldown_ms = _primary_ms if _primary_ms > 0 else 800
		events.append({"kind": "melee", "shot_id": shots_fired, "animation": "FIRE", "baseDamage": _melee_damage, "sound_event": _sound})
		return events

	_start_throw(events)
	return events


func get_reload_phase() -> String:
	return ""


func get_reload_progress() -> float:
	return 0.0


## A throwable never reloads; this keeps the contract should the flag be set.
func cancel_reload() -> void:
	if not reloading:
		return
	reloading = false
	cooldown_ms = 0


## A throw still leaving the hand, then a lit one burning in it.
func busy_reason() -> String:
	if _pending_release_ms > 0 or not pending_event.is_empty():
		return "throw_pending"
	if mode == MODE_BURNING:
		return "burning"
	return ""


func get_burn_elapsed_ms() -> int:
	return _burn_elapsed_ms


func get_release_remaining_ms() -> int:
	return _pending_release_ms


func get_pending_event() -> Dictionary:
	return pending_event.duplicate(true)


func _toggle_knife_mode(events: Array[Dictionary]) -> void:
	if loaded == 1:
		return
	mode = MODE_STAB if mode == MODE_THROW else MODE_THROW
	var animation: String = "SPECIAL" if mode == MODE_STAB else "SPECIAL2"
	cooldown_ms = _special_ms if mode == MODE_STAB else _special2_ms
	events.append({"kind": "mode_changed", "mode": mode, "animation": animation, "duration_ms": cooldown_ms})


func _start_throw(events: Array[Dictionary]) -> void:
	loaded -= 1
	shots_fired += 1
	_pending_shot_id = shots_fired
	_pending_release_ms = _count_ms
	_pending_animation = "ALT_FIRE" if _throw_kind == THROW_BLADE else ("RELOAD" if loaded == 0 else "FIRE")
	pending_event = {
		"kind": "projectile_spawn", "weapon_id": _id, "shot_id": shots_fired,
		"due_in_ms": _count_ms, "at_count_ms": _count_ms,
	}
	cooldown_ms = _alternate_ms if _throw_kind == THROW_BLADE else _primary_ms
	if cooldown_ms <= 0:
		cooldown_ms = 800
	events.append({"kind": "shot", "shot_id": shots_fired, "animation": _pending_animation, "release_delay_ms": _count_ms})
	if _pending_release_ms == 0:
		events.append(_projectile_event(_pending_shot_id, _pending_animation, 0))
		_pending_shot_id = 0
		_pending_animation = ""
		pending_event = {}
		if _throw_kind != THROW_BLADE:
			mode = MODE_UNLIT
			_burn_elapsed_ms = 0


func _projectile_event(shot_id: int, animation: String, at_count_ms: int) -> Dictionary:
	var event: Dictionary = {
		"kind": "projectile_spawn", "weapon_id": _id, "shot_id": shot_id,
		"animation": animation, "at_count_ms": at_count_ms,
		"gravityLegacy": _gravity_legacy(), "trajectoryLegacy": "TR_GRAVITY", "splashDamage": 0,
		"splashRadius": 0, "fuseTimeMs": -1,
		"sound_event": _sound,
	}
	event.merge(PAYLOADS.get(_throw_kind, {}), true)
	match _throw_kind:
		THROW_FUSE:
			event.merge({
				"fuseTimeMs": maxi(0, _fuse_ms() - _burn_elapsed_ms) if mode == MODE_BURNING else -1,
				"lit": mode == MODE_BURNING, "loop_sound_event": FUSE_LOOP_SOUND if mode == MODE_BURNING else "",
			}, true)
		THROW_INCENDIARY:
			event.merge({"lit": mode == MODE_BURNING, "burnElapsedMs": _burn_elapsed_ms}, true)
	return event


## DEFAULT_GRAVITY is a whole number of units and is carried as an int; a setting that is
## not whole (the file allows 450.5) stays a float.
func _gravity_legacy() -> Variant:
	if _trajectory_gravity == floorf(_trajectory_gravity):
		return int(_trajectory_gravity)
	return _trajectory_gravity


## How long a lit weapon stays in the hand before it leaves on its own: a fuse burns for its
## lighting and its SPECIAL clip (bg_pmove.c:3069-3073), an incendiary for MOLOTOV_BURNTIME.
func _auto_throw_ms() -> int:
	return _fuse_ms() if _throw_kind == THROW_FUSE else MOLOTOV_BURN_TIME_MS


func _fuse_ms() -> int:
	return _alternate_ms + _special_ms


func _animation_duration(animations: Dictionary, name: String) -> int:
	return int(animations.get(name, {}).get("duration_ms", 0))
