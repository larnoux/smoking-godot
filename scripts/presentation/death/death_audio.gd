# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_event.c:1885-1898 (EV_DEATH_* on CHAN_VOICE),
# cg_main.c:1003-1015 (snd_death), cg_players.c:3800-3812 (the landing sound).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## Every death, whatever killed the player, plays its clip's `snd_death` sound (chosen by
## DeathAnimRule) on the victim's voice channel; a fall-off body plays `death_land.wav`
## where it lands. A missing private lane is silence, not an error.
##
## EV_DEATH_* starts on the victim's entity, and a client hears its own entity at full
## volume, so the owner's own death is not positional; the landing starts on the world,
## so it is positional for everyone. One voice per victim (CHAN_VOICE): a second death
## sound cuts the first. A host turns off ActorHitFeedback's death voice and cuts its
## pain voice on death.

const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")
const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const PrivateSoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")

## sha256 of each sg_pak0 death sound.
const SOURCES: Dictionary = {
	"sound/player/death_default.wav": "0848f3e4356ddd28bc276df4f356dd857d72e7a750b093e84980573b850aa5bd",
	"sound/player/death_head.wav": "c5b1f8a8aba02ed20857e0efeb17d9bc4c7587d10c67a34328d3ef30aa4600b0",
	"sound/player/death_arm.wav": "c574e51176ae7cc0f8c76764aff31dbaa2db1dfa1028594c50799feeda4748b8",
	"sound/player/death_chest.wav": "80d7d62dc918d6658f63094972f911c30ad39f6748075a8da03d7e6a7088f770",
	"sound/player/death_stomach.wav": "0a231fd3ef99c208626d87b4f928ea4e859bca23a44cd3319aac60498bac2982",
	"sound/player/death_leg.wav": "f0cae0eb7a43d93eeac6d599a8f243d8ff0f5e59224a4e8d1076b1350b62ea66",
	"sound/player/death_falloff.wav": "35a21fdb3b5caaf074f175c6b98521a921a65bbfe318ece57112ba798b5b6a05",
	"sound/player/death_land.wav": "3db31bd743fbdff00a3d68f323630f45b77e0ede15a06c338bcbda9032843925",
}
## Matches the pain voices' level in ActorHitFeedback.
const VOICE_VOLUME_DB := -6.0

## Every sound asked for, played or not, newest last, at most HISTORY_LIMIT:
## {"kind": "death" or "land", "victim_id", "source", "at", "positional", "played"}.
var requests: Array[Dictionary] = []
const HISTORY_LIMIT := 32

var bank: Node3D = null
var _status: Dictionary = {}


func _ready() -> void:
	_ensure_bank()


## death_default for a clip player_die never plays.
static func sound_for_anim(anim: int) -> String:
	var index := DeathAnimRule.death_sound_index(anim)
	if index < 0:
		index = DeathAnimRule.death_sound_index(AnimConfig.BOTH_DEATH_DEFAULT)
	return DeathAnimRule.DEATH_SOUNDS[index]


static func land_sound() -> String:
	return DeathAnimRule.DEATH_SOUNDS[DeathAnimRule.LAND_SOUND_INDEX]


## `at` is world space; `own_death` when the listener is the victim. Whether it played.
func present_death(victim_id: String, death_anim: int, at: Vector3, own_death: bool) -> bool:
	_ensure_bank()
	var source := sound_for_anim(death_anim)
	var played: bool = bool(bank.call("present_channel_sound", _channel(victim_id), source, at, not own_death, VOICE_VOLUME_DB))
	_remember({"kind": "death", "victim_id": victim_id, "source": source, "at": at, "positional": not own_death, "played": played})
	return played


func present_landing(victim_id: String, at: Vector3) -> bool:
	_ensure_bank()
	var source := land_sound()
	var played: bool = bool(bank.call("present_sound", source, at, VOICE_VOLUME_DB))
	_remember({"kind": "land", "victim_id": victim_id, "source": source, "at": at, "positional": true, "played": played})
	return played


## For a restart. A respawn does not cut the voice in the original.
func stop_victim(victim_id: String) -> void:
	if bank != null:
		bank.call("stop_channel", _channel(victim_id))


func set_paused(paused: bool) -> void:
	if bank == null:
		return
	for child: Node in bank.get_children():
		if child is AudioStreamPlayer or child is AudioStreamPlayer3D:
			child.set("stream_paused", paused)


func reset_audio() -> void:
	if bank != null:
		bank.call("reset_audio")
	requests.clear()


func get_diagnostics() -> Dictionary:
	_ensure_bank()
	var result: Dictionary = bank.call("get_diagnostics")
	result["requests"] = requests.size()
	result["last_request"] = requests.back() if not requests.is_empty() else {}
	return result


func _ensure_bank() -> void:
	if bank != null:
		return
	bank = PrivateSoundBank.new()
	bank.name = "DeathSoundBank"
	add_child(bank)
	_status = bank.call("load_sources", SOURCES)


func _remember(entry: Dictionary) -> void:
	requests.append(entry)
	if requests.size() > HISTORY_LIMIT:
		requests.pop_front()


static func _channel(victim_id: String) -> String:
	return "voice:" + victim_id
