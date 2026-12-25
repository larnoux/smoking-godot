# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Tracks weaponTime from PM_BeginWeaponChange to PM_FinishWeaponChange for each player.
## PM_WeaponAction skips firing and reloading throughout the drop and raise
## (bg_pmove.c:2612, :2665-2668). Presentation must use the same clock.
extends RefCounted

const WeaponSwitch = preload("res://scripts/domain/weapons/weapon_switch_animation.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")

## Source weapon id -> {drop_ms, change_ms}.
var _clips: Dictionary = {}
## Maps a loadout weapon name (`remington`) to the source id `_clips` is keyed by.
var _traits: WeaponTraits = null
## Participant id -> clock, present only while a change is in the making.
var _clocks: Dictionary = {}


## Clocks already running keep the lengths they were charged.
func set_clips(clips: Dictionary, traits: WeaponTraits) -> void:
	_clips = clips
	_traits = traits


func clear() -> void:
	_clocks.clear()


func erase(id: String) -> void:
	_clocks.erase(id)


## Starts, or redirects, a change of gun. The drop charges `weaponTime` the old gun's
## WP_ANIM_DROP (`bg_pmove.c:1990`), then `PM_FinishWeaponChange` the new gun's WP_ANIM_CHANGE
## (`bg_pmove.c:2151`).
func begin(id: String, from_weapon: String, from_instance: String, to_weapon: String, to_instance: String) -> void:
	if to_weapon == from_weapon and to_instance == from_instance:
		# Asking for the gun in the player's hands costs nothing (`bg_pmove.c:3286`).
		return
	var clock: RefCounted = _clocks.get(id)
	if clock == null:
		clock = WeaponSwitch.new()
		_clocks[id] = clock
	if clock.phase == WeaponSwitch.PHASE_LOWERING:
		# A choice mid-drop does not restart it: `PM_BeginWeaponChange` returns for a player already
		# WEAPON_DROPPING (`bg_pmove.c:1932`), and `PM_FinishWeaponChange` raises whatever
		# `pm->cmd.weapon` says by then (`bg_pmove.c:2063`).
		clock.aim_at(to_weapon, clip_ms(to_weapon, "change_ms"))
		return
	clock.begin(from_weapon, clip_ms(from_weapon, "drop_ms"))
	clock.aim_at(to_weapon, clip_ms(to_weapon, "change_ms"))


## True while the change still forbids the trigger; the turn it runs out it does not, the
## source's own boundary (`bg_pmove.c:2711-2745`).
func advance(id: String, elapsed: int) -> bool:
	var clock: RefCounted = _clocks.get(id)
	if clock == null or not clock.running():
		return false
	clock.advance(elapsed)
	return bool(clock.running())


## The shape of `match_presenter.owner_weapon_switch_state`; empty when the player is not changing.
func state(id: String) -> Dictionary:
	var clock: RefCounted = _clocks.get(id)
	if clock == null or not clock.running():
		return {}
	return {
		"phase": str(clock.phase),
		"drawn_weapon": str(clock.drawn_weapon),
		"target_weapon": str(clock.target_weapon),
		"remaining_ms": int(clock.remaining_ms),
		"progress": float(clock.progress()),
	}


func is_switching(id: String) -> bool:
	var clock: RefCounted = _clocks.get(id)
	return clock != null and bool(clock.running())


## Zero for a weapon the catalogue has no such clip for, which changes in no time as the
## source's spent stick does.
func clip_ms(weapon: String, field: String) -> int:
	var clips: Variant = _clips.get(_traits.source_id(weapon) if _traits != null else "", {})
	if not (clips is Dictionary):
		return 0
	return maxi(0, int((clips as Dictionary).get(field, 0)))
