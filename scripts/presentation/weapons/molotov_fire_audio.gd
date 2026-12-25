# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed fire cue routing: Smokin' Guns 1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: cgame/cg_main.c:1692
# (cgs.media.firesound, sound/world/fire.wav), cgame/cg_localents.c:551-553 (one
# looping fire sound per burning whiskey fire, all on ENTITYNUM_NONE),
# game/g_missile.c:367 and 470 (WhiskeyBurn's G_Sound of the pool's noise_index,
# sound/world/electro.wav, on every burn).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2012 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## The Molotov's world sounds: the burning-fire loop and the burn cue. The weapon
## bank serves only `sound/weapons/`, so these `sound/world/` files are verified here.
##
## The source adds every fire's loop on ENTITYNUM_NONE, and ioq3's OpenAL keeps one
## loop per entity number, so one fire loop sounds however many burn, at the newest.

const SoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")

const FIRE_LOOP := "sound/world/fire.wav"
const BURN := "sound/world/electro.wav"
const SOURCE_SOUNDS := {
	FIRE_LOOP: "be685239318584f89e9f524ca50604bfd4e7165bfce6b01265279ec1be4ddbf5",
	BURN: "e2f70d0a5ade8ccc75e97bc3f9e97ef9afbaed96b73c0002aa9f52e1c219f718",
}
const LOOP_KEY := "whiskey_fire"

var bank: Node3D
var burns_played := 0


func _ready() -> void:
	bank = SoundBank.new()
	bank.name = "MolotovFireSoundBank"
	bank.set("source_attenuation", true)
	add_child(bank)
	bank.call("load_sources", SOURCE_SOUNDS)


## The burning fires' positions, oldest first; an empty list stops the loop.
func set_fires(positions: Array) -> void:
	if not is_instance_valid(bank):
		return
	if positions.is_empty():
		bank.call("set_loop", LOOP_KEY, FIRE_LOOP, false)
		return
	bank.call("set_positional_loop", LOOP_KEY, FIRE_LOOP, true, positions.back())


## WhiskeyBurn's cue on the burned player.
func present_burn(at: Vector3) -> bool:
	if not is_instance_valid(bank):
		return false
	var played := bool(bank.call("present_sound", BURN, at))
	if played:
		burns_played += 1
	return played


func is_fire_looping() -> bool:
	return is_instance_valid(bank) and bool(bank.call("is_looping", LOOP_KEY))


func reset_audio() -> void:
	burns_played = 0
	if is_instance_valid(bank):
		bank.call("reset_audio")


func get_diagnostics() -> Dictionary:
	var result: Dictionary = bank.call("get_diagnostics") if is_instance_valid(bank) else {}
	result["burns_played"] = burns_played
	return result
