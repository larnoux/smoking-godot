# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed footstep routing: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/bg_pmove.c:1840-1861
# (PM_Footsteps' cycle boundary: a dry step only for a player who is running, a
# splash at water level 1 and 2, nothing at all at 3), bg_pmove.c:1118-1143
# (PM_FootstepForSurface), code/cgame/cg_event.c:754-760, 798-817 (one of four
# samples per step) and cg_main.c:1020-1063 (the registered footstep banks).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends Node3D
## Plays a footfall the simulation already decided on: a dry step or a splash. It owns no
## cadence, as in the source PM_Footsteps decides and cgame only picks one of four samples.
## Without the private lane every call is a silent no-op.

const SoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")
const WaterAudio = preload("res://scripts/presentation/player/water_audio.gd")

## PM_SetWaterLevel's "head under" classification: the source plays nothing.
const SUBMERGED_LEVEL := 3

## FOOTSTEP_NORMAL only: the source's per-model and per-surface banks need surface flags
## the port's movement does not produce yet, so they are absent rather than guessed.
const STEPS: PackedStringArray = [
	"sound/footsteps/step1.wav",
	"sound/footsteps/step2.wav",
	"sound/footsteps/step3.wav",
	"sound/footsteps/step4.wav",
]

const SOURCE_SOUNDS := {
	"sound/footsteps/step1.wav": "af6210a6ed43d533a66aee119cefe3a263838a8657d9b25e4dd6e5a41bd4512c",
	"sound/footsteps/step2.wav": "3f12963866c409aaa56c263ddc3415626822e527eccf1a34372272258719f7af",
	"sound/footsteps/step3.wav": "fbf1b7b24acd80a22a3d5c0359ee074d7e98220c1e3be9a50c37e7c5ffb64994",
	"sound/footsteps/step4.wav": "6d6ac7021a9ce47cf2713c0185f4d0e19c5f9b4f93a668f30bdac474337359cf",
}

var bank: Node3D
var _random := RandomNumberGenerator.new()


func _ready() -> void:
	bank = SoundBank.new()
	bank.name = "FootstepSoundBank"
	add_child(bank)
	# FOOTSTEP_SPLASH is in the source's footstep table; its samples are named in water_audio.
	var sources: Dictionary = SOURCE_SOUNDS.duplicate()
	for source_path: String in WaterAudio.SPLASHES:
		sources[source_path] = WaterAudio.SOURCE_SOUNDS[source_path]
	bank.call("load_sources", sources)
	_random.seed = 4102


## `running` (neither ducked nor walking) gates only the dry step, as in PM_Footsteps; a
## splash plays regardless. False when nothing played.
func present_stride(water_level: int, running: bool, at: Vector3) -> bool:
	if water_level >= SUBMERGED_LEVEL:
		return false
	if water_level > 0:
		return _one_of(WaterAudio.SPLASHES, at)
	if not running:
		return false
	return _one_of(STEPS, at)


func reset_audio() -> void:
	bank.call("reset_audio")
	_random.seed = 4102


func get_diagnostics() -> Dictionary:
	return bank.call("get_diagnostics")


func _one_of(samples: PackedStringArray, at: Vector3) -> bool:
	return bool(bank.call("present_sound", samples[_random.randi_range(0, samples.size() - 1)], at))
