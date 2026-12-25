# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed break cue routing: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_sg_utils.c:529-538
# (`cgs.media.sfxglassgib[rand()%2]` and `sfxstonegib`),
# code/cgame/cg_main.c:1192-1194 (the registered files).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends Node3D
## Spatial playback of the verified private gib sounds for break events: which files
## breakables play. It owns no gameplay state and never decides that something broke.

const SoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")

const SOURCE_SOUNDS := {
	"sound/gibs/glass1.wav": "dae0f5165d264bb9b1d3c861fcfa615a54e61dcc13b40f88ebb08ad2372c34ce",
	"sound/gibs/glass2.wav": "62f49d13a4f9239885d10d5d046a6629b4e1a5fceffe3fb3801bd2e8637cbcae",
	"sound/gibs/stone1.wav": "5dd7cb6fde6dc03978b3569bbd4ef00c6f39ff31bb4d467f15822631951ea123",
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
	bank.name = "BreakableSoundBank"
	add_child(bank)
	bank.call("load_sources", SOURCE_SOUNDS)


## Returns false when the private source is unavailable: a missing lane is silence, not
## an error. The debris node's `sound_requested` signal connects straight to this method.
func present_sound(source_path: String, at: Vector3) -> bool:
	if not is_instance_valid(bank):
		return false
	return bool(bank.call("present_sound", source_path, at))


func reset_audio() -> void:
	if is_instance_valid(bank):
		bank.call("reset_audio")


func get_diagnostics() -> Dictionary:
	if not is_instance_valid(bank):
		return {"available": [], "status": {}, "dispatched": 0, "active_voices": 0}
	return bank.call("get_diagnostics") as Dictionary
