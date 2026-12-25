# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived pickup cue: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_event.c:1089-1133
# (EV_ITEM_PICKUP -> trap_S_StartSound(NULL, es->number, CHAN_AUTO,
# item->pickup_sound)), code/game/bg_misc.c:1601, 1625, 1706, 1964 (the four
# pickup_sound files bg_itemlist actually names).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends Node3D
## Spatial playback of the four private pickup cues through `private_sound_bank.gd`. A bank
## of its own because the weapon bank serves only `sound/weapons/` and every pickup cue is
## under `sound/misc/`. Owns no gameplay state.

const SoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")

## bg_misc.c's `pickup_sound` column: four files for thirteen item classes.
const SOURCE_SOUNDS := {
	"sound/misc/w_pickup.wav": "4a221397858427d9966a32799564c0b0d4d3981c80bb7c99b734a49069e2a601",
	"sound/misc/am_pickup.wav": "cb7582803f154aa2794ef4e78771b71209eaaf1d41d70ddc3893c1570006fd0b",
	"sound/misc/m_pickup.wav": "99eef5387d359635fa32d3d1fcfaba756742549b4688d6b46056fc4e39573274",
	"sound/misc/it_pickup.wav": "50fdc0ac0d85a4b8c4b692265f4f688281e462874aaddc6255305450a218b517",
}

var bank: Node3D

var dispatched: int:
	get:
		return int(bank.dispatched) if is_instance_valid(bank) else 0

var last_source: String:
	get:
		return str(bank.last_source) if is_instance_valid(bank) else ""


func _ready() -> void:
	bank = SoundBank.new()
	bank.name = &"PickupSoundBank"
	# CHAN_AUTO on the original's distance curve, as every positional cue.
	bank.set("source_attenuation", true)
	add_child(bank)
	bank.call("load_sources", SOURCE_SOUNDS)


## False when the private source is unavailable: a missing lane is silence, not an error.
## `at` is the item's place; the original sounds on the toucher, but `Touch_Item` fires only
## once the toucher's box contains the item, so the two are within a body's width.
func present_pickup(source_path: String, at: Vector3) -> bool:
	if not is_instance_valid(bank) or source_path.is_empty():
		return false
	return bool(bank.call("present_sound", source_path, at))


func reset_audio() -> void:
	if is_instance_valid(bank):
		bank.call("reset_audio")


func get_diagnostics() -> Dictionary:
	if not is_instance_valid(bank):
		return {"available": [], "status": {}, "dispatched": 0, "active_voices": 0}
	return bank.call("get_diagnostics") as Dictionary
