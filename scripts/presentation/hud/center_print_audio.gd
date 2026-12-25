# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_draw.c:2504-2512 (CG_CenterPrint), cg_main.c:1243-1245
# (the three registrations).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node
## CG_CenterPrint plays bang1..3.wav on the viewer's CHAN_ANNOUNCER (cg_draw.c:2511).
## Each non-positional bang interrupts the last. Missing sg_pak0 means silence.
## There is no spoken countdown.

const PrivateSoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")

## sha256 of each sg_pak0 bang sound.
const SOURCES: Dictionary = {
	"sound/misc/bang1.wav": "ada4743925ee0acd98a955f3885f2e7b81a36e8879fcf4d3e3ce5a0b92523f5e",
	"sound/misc/bang2.wav": "73b086d411c2af416853e4d54be75b359a415a05ddea114849b577e0412382c5",
	"sound/misc/bang3.wav": "a0d75c4b2a892959abf1dd610d6e04fd543078981016a2c4e6d0871a38531b14",
}
## `rand()%3` (`cg_draw.c:2511`).
const VARIANTS: int = 3
const CHANNEL: String = "announcer"
## Port mix, not source parity: matches the death voices' level.
const VOLUME_DB: float = -6.0
const HISTORY_LIMIT: int = 32

## Every bang asked for, played or not, newest last: {"index": 0..2, "source", "played"}.
var requests: Array[Dictionary] = []
## Unbounded, unlike `requests`.
var total: int = 0
var bank: Node3D = null
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_ensure_bank()


## A random variant unless `index` names one. Returns whether a sound started.
func play_bang(index: int = -1) -> bool:
	_ensure_bank()
	var variant: int = index if index >= 0 and index < VARIANTS else _rng.randi() % VARIANTS
	var source: String = "sound/misc/bang%d.wav" % (variant + 1)
	var played: bool = bool(bank.call("present_channel_sound", CHANNEL, source, Vector3.ZERO, false, VOLUME_DB))
	total += 1
	requests.append({"index": variant, "source": source, "played": played})
	if requests.size() > HISTORY_LIMIT:
		requests.pop_front()
	return played


func bang_count() -> int:
	return total


func set_paused(paused: bool) -> void:
	if bank == null:
		return
	for child: Node in bank.get_children():
		if child is AudioStreamPlayer or child is AudioStreamPlayer3D:
			child.set("stream_paused", paused)


func reset_audio() -> void:
	if bank != null:
		bank.call("stop_channel", CHANNEL)
	requests.clear()
	total = 0


func _ensure_bank() -> void:
	if bank != null:
		return
	bank = PrivateSoundBank.new()
	bank.name = "BangSoundBank"
	add_child(bank)
	bank.call("load_sources", SOURCES)
