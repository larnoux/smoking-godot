# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_event.c:820-927 (EV_FALL_*, SMOKINGUNS branch),
# cg_main.c:965 (landSound), cg_players.c:28-46, 56-75, 1096-1123 (CG_CustomSound and
# the male/female voice folder), cg_players.c:324-379 (the `sex` of animation.cfg),
# code/client/snd_dma.c:527-536 (the same sound on the same entity within 50 ms).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## Use the server's landing tier (cg_event.c:820-927) and play local landings without position.
## Suppress only same-entity repeats of the same sound within 50 ms (snd_dma.c:527-536).

const PrivateSoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")
const AnimationConfigLoader = preload("res://scripts/adapters/characters/animation_config_loader.gd")
const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const LandingTier = preload("res://scripts/gameplay/movement/landing_tier.gd")

const TIER_VERY_SHORT := LandingTier.VERY_SHORT
const TIER_SHORT := LandingTier.SHORT
const TIER_MEDIUM := LandingTier.MEDIUM
const TIER_FAR := LandingTier.FAR
const TIER_VERY_FAR := LandingTier.VERY_FAR
## Least to most.
const TIERS: PackedStringArray = LandingTier.TIERS

## cg_event.c:820-927. `sound` is a custom name with its `*`, a path, or `footstep`.
const TIER_RULES: Dictionary = {
	TIER_VERY_SHORT: {"sound": "footstep", "channel": "CHAN_BODY", "blood": false, "pain_time": false},
	TIER_SHORT: {"sound": "sound/player/land1.wav", "channel": "CHAN_AUTO", "blood": false, "pain_time": false},
	TIER_MEDIUM: {"sound": "*pain100_1.wav", "channel": "CHAN_VOICE", "blood": true, "pain_time": false},
	TIER_FAR: {"sound": "*pain100_1.wav", "channel": "CHAN_VOICE", "blood": true, "pain_time": false},
	TIER_VERY_FAR: {"sound": "*fall1.wav", "channel": "CHAN_AUTO", "blood": true, "pain_time": true},
}

const LAND_SOUND := "sound/player/land1.wav"
const VOICE_MALE := "male"
const VOICE_FEMALE := "female"
const PLAYERS_ROOT := "res://assets/_restricted_upstream/sg_pak0/models/wq3_players/"

## sha256 of each sg_pak0 sound this node plays.
const SOURCES: Dictionary = {
	"sound/player/land1.wav": "34baf36ff82a2fcd22356d5f190e9f3f40997d2421148249d14e937723c408fe",
	"sound/player/male/pain100_1.wav": "cb26364914335af36452d39f7811b66cf8a514cb05b21799ec938d552bef4358",
	"sound/player/female/pain100_1.wav": "32283b1141ffb33022a78b4f147fbb42eb3b392adf700ae6b765e9c5337f0bbd",
	"sound/player/male/fall1.wav": "b4dd30b58df7967b16f3ef1f77baee35c99664e02bfa61f7861633791ae8fd58",
	"sound/player/female/fall1.wav": "ebe198a00409adb419c87c7d74a8bd62e712b44b14437c58a1adb4755700dcb9",
}

## snd_dma.c:529: `if (time - ch->allocTime < 50) return;`
const SAME_CLIP_MS := 50
## Matches the pain voices' level in ActorHitFeedback.
const VOICE_VOLUME_DB := -6.0
const LAND_VOLUME_DB := -4.0
## The pain voice keys of `actor_hit_feedback.gd`.
const PAIN_KEYS: Dictionary = {"*pain100_1.wav": "pain100"}

## cg_footsteps; the port has no such setting, so it is on.
var footsteps_enabled := true
## Set by the host; without it the very short tier is decided and not played.
var footsteps: Node3D = null
## Com_Milliseconds, read by the 50 ms rule.
var clock_ms: Callable = Time.get_ticks_msec

var requests: Array[Dictionary] = []
const HISTORY_LIMIT := 32

var bank: Node3D = null
var _status: Dictionary = {}
## "actor_id|sound" -> when it last started.
var _started: Dictionary = {}
var _voice_folders: Dictionary = {}
var _own_channels := 0


func _ready() -> void:
	_ensure_bank()


## The tier's rule plus `source`, the file it plays; empty for an unknown tier.
static func decide(tier: String, voice_folder: String = VOICE_MALE) -> Dictionary:
	if not TIER_RULES.has(tier):
		return {}
	var decision: Dictionary = (TIER_RULES[tier] as Dictionary).duplicate()
	var sound: String = str(decision.sound)
	if sound.begins_with("*"):
		decision["source"] = "sound/player/%s/%s" % [voice_folder, sound.substr(1)]
	elif sound == "footstep":
		decision["source"] = ""
	else:
		decision["source"] = sound
	return decision


## `female` only for GENDER_FEMALE, a missing animation.cfg is `male` (cg_players.c:1100-1121).
func voice_folder(character_id: String) -> String:
	if character_id.is_empty():
		return VOICE_MALE
	if not _voice_folders.has(character_id):
		var parsed: RefCounted = AnimationConfigLoader.load_file(PLAYERS_ROOT + character_id + "/animation.cfg", true)
		var female: bool = bool(parsed.ok) and int(parsed.gender) == AnimConfig.GENDER_FEMALE
		_voice_folders[character_id] = VOICE_FEMALE if female else VOICE_MALE
	return str(_voice_folders[character_id])


func set_voice_folder(character_id: String, folder: String) -> void:
	_voice_folders[character_id] = folder


## `own`: the listener is the player who landed. Returns the decision with `played`, `dropped`
## (the 50 ms rule), `positional` and `stream`.
func present_land(actor_id: String, tier: String, at: Vector3, own: bool, character_id: String = "") -> Dictionary:
	_ensure_bank()
	var decision: Dictionary = decide(tier, voice_folder(character_id))
	if decision.is_empty():
		return {}
	decision["actor_id"] = actor_id
	decision["tier"] = tier
	decision["at"] = at
	decision["own"] = own
	decision["played"] = false
	decision["dropped"] = false
	var sound: String = str(decision.sound)
	if sound == "footstep":
		decision["positional"] = true
		var steps: Variant = footsteps.get("bank") if is_instance_valid(footsteps) else null
		var heard: bool = steps is Node and bool((steps as Node).call("has_sound", "sound/footsteps/step1.wav"))
		decision["stream"] = "available" if heard else "unavailable"
		if footsteps_enabled and is_instance_valid(footsteps):
			# FOOTSTEP_NORMAL whatever the water (cg_event.c:825-826): the dry step.
			decision["played"] = bool(footsteps.call("present_stride", 0, true, at))
		decision["skipped"] = not footsteps_enabled
		_remember(decision)
		return decision
	var source: String = str(decision.source)
	decision["positional"] = not own
	decision["stream"] = "available" if bool(bank.call("has_sound", source)) else "unavailable"
	var now: int = int(clock_ms.call())
	var key: String = actor_id + "|" + sound
	if _started.has(key) and now - int(_started[key]) < SAME_CLIP_MS:
		decision["dropped"] = true
		_remember(decision)
		return decision
	_started[key] = now
	var volume: float = VOICE_VOLUME_DB if sound.begins_with("*") else LAND_VOLUME_DB
	if own:
		# A channel per sound, so nothing cuts anything.
		_own_channels += 1
		decision["played"] = bool(bank.call("present_channel_sound", "own:%d" % _own_channels, source, at, false, volume))
	else:
		decision["played"] = bool(bank.call("present_sound", source, at, volume))
	_remember(decision)
	return decision


## The pain voice keys the mixer would drop for `actor_id` now (snd_dma.c:527-536).
func recent_voice_keys(actor_id: String) -> PackedStringArray:
	var keys := PackedStringArray()
	var now: int = int(clock_ms.call())
	for sound: String in PAIN_KEYS:
		var key: String = actor_id + "|" + sound
		if _started.has(key) and now - int(_started[key]) < SAME_CLIP_MS:
			keys.append(str(PAIN_KEYS[sound]))
	return keys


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
	_started.clear()


func get_diagnostics() -> Dictionary:
	_ensure_bank()
	var result: Dictionary = bank.call("get_diagnostics")
	result["requests"] = requests.size()
	result["last_request"] = requests.back() if not requests.is_empty() else {}
	result["voice_folders"] = _voice_folders.duplicate()
	return result


func _ensure_bank() -> void:
	if bank != null:
		return
	bank = PrivateSoundBank.new()
	bank.name = "LandingSoundBank"
	add_child(bank)
	_status = bank.call("load_sources", SOURCES)


func _remember(entry: Dictionary) -> void:
	requests.append(entry)
	if requests.size() > HISTORY_LIMIT:
		requests.pop_front()
