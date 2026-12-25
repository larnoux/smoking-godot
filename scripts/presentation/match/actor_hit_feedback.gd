# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation timing and pain selection: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_event.c:683-705, cg_players.c:1897-1916,
# cg_local.h:52, cg_main.c:1004-1015; code/game/g_active.c:74-79.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
class_name ActorHitFeedback
## Presentation-only consumer of authoritative local-match hit events.

signal player_hurt(damage: int)

const VerifiedWav = preload("res://scripts/presentation/audio/verified_wav.gd")

const PRIVATE_ROOT := "res://assets/_restricted_upstream/sg_pak0/"
const SOURCE_KIND := VerifiedWav.SOURCE_KIND
const STATUS_WORDS := {
	VerifiedWav.REASON_MISSING: "private_file_missing",
	VerifiedWav.REASON_HASH_MISMATCH: "sha256_mismatch",
	VerifiedWav.REASON_UNDECODABLE: "unsupported_pcm_wav",
	VerifiedWav.REASON_VERIFIED: "verified_private_pcm",
}
const PAIN_GATE_MS := 500
const PAIN_TWITCH_MS := 200
const PAIN_ROLL_RADIANS := deg_to_rad(20.0)
const VICTIM_BOT := "bot"
const VICTIM_PLAYER := "player"
const VALID_VICTIMS: Array[String] = [VICTIM_BOT, VICTIM_PLAYER]

const AUDIO_SOURCES := {
	"pain25": {
		"path": "sound/player/male/pain25_1.wav",
		"sha256": "9d6a2a25c672851e84074a6a9bc388239daff223be75a79d92ffc597c4165a82",
	},
	"pain50": {
		"path": "sound/player/male/pain50_1.wav",
		"sha256": "88bce4e97bda924e876785de628b445cee07bb17abf580eec8ad5d26c4356db6",
	},
	"pain75": {
		"path": "sound/player/male/pain75_1.wav",
		"sha256": "6517c3a7ca03863150de9bac43718032a85def65444fa585b1ff4e3558aebc0a",
	},
	"pain100": {
		"path": "sound/player/male/pain100_1.wav",
		"sha256": "cb26364914335af36452d39f7811b66cf8a514cb05b21799ec938d552bef4358",
	},
	"death_default": {
		"path": "sound/player/death_default.wav",
		"sha256": "0848f3e4356ddd28bc276df4f356dd857d72e7a750b093e84980573b850aa5bd",
	},
}

## Whether the killing hit plays `death_default` itself. A host that presents
## the death event's own clip-matched voice (death_audio.gd) turns this off; the
## killing hit then plays nothing and only cuts this victim's pain voice, as the
## original's death sound takes the victim's CHAN_VOICE (cg_event.c).
var death_voice_enabled := true

var _bot_visual: Node3D
var _bot_base_transform := Transform3D.IDENTITY
var _torso_recoil_target: Node3D
var _configured := false
var _paused := false
var _clock_ms := 0
var _last_pain_ms := {VICTIM_BOT: -PAIN_GATE_MS, VICTIM_PLAYER: -PAIN_GATE_MS}
var _dead := {VICTIM_BOT: false, VICTIM_PLAYER: false}
## Marked dead by the death event, whose killing hit has not been presented yet.
var _killing_hit_due := {VICTIM_BOT: false, VICTIM_PLAYER: false}
var _streams: Dictionary = {}
var _audio_status: Dictionary = {}
var _voices: Dictionary = {}
var _recoil_elapsed_ms := PAIN_TWITCH_MS
var _recoil_direction := 1.0
var _recoil_count := 0
var _event_count := 0
var _sound_count := 0
var _last_event: Dictionary = {}


func configure(bot_visual: Node3D) -> bool:
	reset_feedback()
	_bot_visual = bot_visual
	_torso_recoil_target = null
	_bot_base_transform = Transform3D.IDENTITY
	_configured = is_instance_valid(_bot_visual)
	if _configured:
		_bot_base_transform = _bot_visual.transform
		if _bot_visual.has_method("get_visual_snapshot"):
			_torso_recoil_target = _bot_visual.find_child("TorsoAim", true, false) as Node3D
	_load_private_streams()
	_last_event = {
		"accepted": _configured,
		"reason": "configured" if _configured else "invalid_bot_visual",
	}
	return _configured


func present_hit(victim_id: String, damage: int, killed: bool, position: Vector3, remaining_health: int = -1) -> bool:
	var event := {
		"victim_id": victim_id,
		"damage": damage,
		"killed": killed,
		"remaining_health": remaining_health,
		"position": position,
		"accepted": false,
		"audio_played": false,
		"recoil_started": false,
		"reason": "",
	}
	if not _configured:
		return _reject(event, "not_configured")
	if _paused:
		return _reject(event, "paused")
	if victim_id not in VALID_VICTIMS:
		return _reject(event, "invalid_victim")
	if damage <= 0:
		return _reject(event, "invalid_damage")
	if not position.is_finite():
		return _reject(event, "invalid_position")
	if bool(_dead[victim_id]):
		# The original announces a death first and no EV_PAIN follows (P_DamageFeedback returns for
		# PM_DEAD, g_active.c:46); the session also emits `death` before its hit. The one killing hit
		# after `mark_dead` is counted and felt, without a voice. Any other hit on the dead is refused.
		if not killed or not bool(_killing_hit_due[victim_id]):
			return _reject(event, "victim_already_dead")
		_killing_hit_due[victim_id] = false
		event["accepted"] = true
		_event_count += 1
		if victim_id == VICTIM_PLAYER:
			player_hurt.emit(damage)
		event["audio_key"] = ""
		event["reason"] = "death_already_presented"
		_last_event = event
		return true

	event["accepted"] = true
	_event_count += 1
	if victim_id == VICTIM_PLAYER:
		player_hurt.emit(damage)

	if killed:
		_dead[victim_id] = true
		_killing_hit_due[victim_id] = false
		if victim_id == VICTIM_BOT:
			_clear_bot_recoil()
		# No pain on the killing hit (cg_playerstate.c:388, g_combat.c).
		if death_voice_enabled:
			event["audio_key"] = "death_default"
			event["audio_played"] = _play_voice(victim_id, "death_default", position)
		else:
			_stop_voice(victim_id)
			event["audio_key"] = ""
		event["reason"] = "death_presented"
		_last_event = event
		return true

	var since_pain := _clock_ms - int(_last_pain_ms[victim_id])
	if since_pain < PAIN_GATE_MS:
		event["reason"] = "pain_gated"
		event["gate_remaining_ms"] = PAIN_GATE_MS - since_pain
		_last_event = event
		return true

	_last_pain_ms[victim_id] = _clock_ms
	var audio_key := _pain_key(remaining_health)
	event["audio_key"] = audio_key
	event["selection"] = "remaining_health" if remaining_health >= 0 else "unknown_health_fallback"
	event["audio_played"] = _play_voice(victim_id, audio_key, position)
	if victim_id == VICTIM_BOT:
		_start_bot_recoil()
		event["recoil_started"] = true
	event["reason"] = "pain_presented"
	_last_event = event
	return true


## A fall's harm (MOD_FALLING). A fall sets `pain_debounce_time` before its G_Damage (g_active.c:978-979),
## so the server adds no EV_PAIN and nobody hears a health-chosen voice for another player's fall.
## `health_pain` is the victim's own: their client sees their health drop by more than 1 and runs CG_PainEvent
## (cg_playerstate.c:387-392), with the 500 ms gate, the choice by health, painTime and the twitch.
## `dropped_keys` are pain keys the original's mixer drops because the same sound started on this entity
## under 50 ms ago (snd_dma.c:527-536); the gate is still taken. A fatal fall, or one on the dead, is `present_hit`'s.
func present_fall_hit(victim_id: String, damage: int, killed: bool, position: Vector3, remaining_health: int,
		health_pain: bool, dropped_keys: PackedStringArray = PackedStringArray()) -> bool:
	if killed or (victim_id in VALID_VICTIMS and bool(_dead[victim_id])):
		return present_hit(victim_id, damage, killed, position, remaining_health)
	var event := {
		"victim_id": victim_id,
		"damage": damage,
		"killed": killed,
		"remaining_health": remaining_health,
		"position": position,
		"fall": true,
		"accepted": false,
		"audio_played": false,
		"recoil_started": false,
		"reason": "",
	}
	if not _configured:
		return _reject(event, "not_configured")
	if _paused:
		return _reject(event, "paused")
	if victim_id not in VALID_VICTIMS:
		return _reject(event, "invalid_victim")
	if damage <= 0:
		return _reject(event, "invalid_damage")
	if not position.is_finite():
		return _reject(event, "invalid_position")
	event["accepted"] = true
	_event_count += 1
	if victim_id == VICTIM_PLAYER:
		player_hurt.emit(damage)
	event["audio_key"] = ""
	if not health_pain:
		# The server's pain_debounce_time: no EV_PAIN, so no voice and no twitch.
		event["reason"] = "fall_no_pain_event"
		_last_event = event
		return true
	# `ps->stats[STAT_HEALTH] < ops->stats[STAT_HEALTH] - 1` (cg_playerstate.c:388).
	if damage <= 1:
		event["reason"] = "health_drop_too_small"
		_last_event = event
		return true
	var since_pain := _clock_ms - int(_last_pain_ms[victim_id])
	if since_pain < PAIN_GATE_MS:
		event["reason"] = "pain_gated"
		event["gate_remaining_ms"] = PAIN_GATE_MS - since_pain
		_last_event = event
		return true
	_last_pain_ms[victim_id] = _clock_ms
	var audio_key := _pain_key(remaining_health)
	event["audio_key"] = audio_key
	event["selection"] = "remaining_health" if remaining_health >= 0 else "unknown_health_fallback"
	if audio_key in dropped_keys:
		event["reason"] = "pain_same_clip_dropped"
	else:
		event["audio_played"] = _play_voice(victim_id, audio_key, position)
		event["reason"] = "pain_presented"
	if victim_id == VICTIM_BOT:
		_start_bot_recoil()
		event["recoil_started"] = true
	_last_event = event
	return true


## `cent->pe.painTime = cg.time` of EV_FALL_VERY_FAR (cg_event.c:905), "don't play a pain
## sound right after this": the 500 ms gate is closed from now. painTime is also the pain
## twitch's clock (CG_AddPainTwitch, cg_players.c:1899-1916), so a player seen from outside
## twitches, in the direction they last twitched: only CG_PainEvent flips it (cg_event.c:705).
## Nothing for a dead player or while paused.
func note_pain_time(victim_id: String) -> bool:
	if not _configured or _paused or victim_id not in VALID_VICTIMS or bool(_dead[victim_id]):
		return false
	_last_pain_ms[victim_id] = _clock_ms
	var twitched := false
	if victim_id == VICTIM_BOT:
		_recoil_elapsed_ms = 0
		_recoil_count += 1
		_apply_bot_recoil()
		twitched = true
	_last_event = {"accepted": true, "reason": "pain_time_noted", "victim_id": victim_id, "recoil_started": twitched}
	return true


## The victim died without a hit of its own to say so (a fall, a suicide, the
## world), or before the killing hit's event arrived: no more pain, no twitch,
## and its pain voice is cut. The killing hit that follows is still counted,
## without a voice; later hits on this life are refused.
func mark_dead(victim_id: String) -> bool:
	if victim_id not in VALID_VICTIMS:
		return false
	_killing_hit_due[victim_id] = not bool(_dead[victim_id])
	_dead[victim_id] = true
	_stop_voice(victim_id)
	if victim_id == VICTIM_BOT:
		_clear_bot_recoil()
	_last_event = {"accepted": true, "reason": "marked_dead", "victim_id": victim_id}
	return true


func advance_visual(elapsed_ms: int) -> void:
	if not _configured or _paused:
		return
	var elapsed := maxi(elapsed_ms, 0)
	_clock_ms += elapsed
	if _recoil_elapsed_ms >= PAIN_TWITCH_MS:
		return
	_recoil_elapsed_ms = mini(_recoil_elapsed_ms + elapsed, PAIN_TWITCH_MS)
	_apply_bot_recoil()


func reset_actor(victim_id: String) -> bool:
	if victim_id not in VALID_VICTIMS:
		return false
	_stop_voice(victim_id)
	_dead[victim_id] = false
	_killing_hit_due[victim_id] = false
	_last_pain_ms[victim_id] = _clock_ms - PAIN_GATE_MS
	if victim_id == VICTIM_BOT:
		_clear_bot_recoil()
	_last_event = {"accepted": true, "reason": "actor_reset", "victim_id": victim_id}
	return true


func reset_feedback() -> void:
	for victim_id: String in _voices.keys():
		_stop_voice(victim_id)
	_clear_bot_recoil()
	_clock_ms = 0
	_last_pain_ms = {VICTIM_BOT: -PAIN_GATE_MS, VICTIM_PLAYER: -PAIN_GATE_MS}
	_dead = {VICTIM_BOT: false, VICTIM_PLAYER: false}
	_killing_hit_due = {VICTIM_BOT: false, VICTIM_PLAYER: false}
	_paused = false
	_recoil_direction = 1.0
	_recoil_count = 0
	_event_count = 0
	_sound_count = 0
	_last_event = {}


func set_paused(paused: bool) -> void:
	_paused = paused
	for voice: Node in _voices.values():
		if is_instance_valid(voice):
			voice.set("stream_paused", paused)


func get_diagnostics() -> Dictionary:
	var available: Array[String] = []
	for key: String in _streams:
		available.append(key)
	available.sort()
	return {
		"configured": _configured,
		"paused": _paused,
		"clock_ms": _clock_ms,
		"audio_available": available,
		"audio_status": _audio_status.duplicate(true),
		"active_voices": _voices.size(),
		"event_count": _event_count,
		"sound_count": _sound_count,
		"recoil_count": _recoil_count,
		"recoil_active": _recoil_elapsed_ms < PAIN_TWITCH_MS,
		"dead": _dead.duplicate(),
		"last_event": _last_event.duplicate(true),
		"source_client_pain_gate_ms": PAIN_GATE_MS,
		"source_server_event_debounce_ms": 700,
		"source_pain_twitch_ms": PAIN_TWITCH_MS,
		"visual_target": "original_torso" if is_instance_valid(_torso_recoil_target) else "whole_visual_fallback",
		"visual_approximation": "source duration/direction/angle; no original-runtime comparison",
	}


func _pain_key(remaining_health: int) -> String:
	if remaining_health < 0:
		return "pain100"
	if remaining_health < 25:
		return "pain25"
	if remaining_health < 50:
		return "pain50"
	if remaining_health < 75:
		return "pain75"
	return "pain100"


func _start_bot_recoil() -> void:
	_recoil_direction *= -1.0
	_recoil_elapsed_ms = 0
	_recoil_count += 1
	_apply_bot_recoil()


func _apply_bot_recoil() -> void:
	if not is_instance_valid(_bot_visual):
		return
	var factor := 1.0 - float(_recoil_elapsed_ms) / float(PAIN_TWITCH_MS)
	var recoil := _recoil_direction * PAIN_ROLL_RADIANS * clampf(factor, 0.0, 1.0)
	if is_instance_valid(_torso_recoil_target):
		# The original view refreshes its aim before this helper advances. Derive the
		# public aim base so the pain roll stays additive instead of accumulating.
		_torso_recoil_target.rotation.z = _original_torso_base_roll() + recoil
		return
	var posed := _bot_base_transform
	posed.basis = posed.basis.rotated(Vector3.FORWARD, recoil)
	_bot_visual.transform = posed


func _clear_bot_recoil() -> void:
	_recoil_elapsed_ms = PAIN_TWITCH_MS
	if is_instance_valid(_torso_recoil_target):
		_torso_recoil_target.rotation.z = _original_torso_base_roll()
	if is_instance_valid(_bot_visual):
		_bot_visual.transform = _bot_base_transform


func _original_torso_base_roll() -> float:
	if not is_instance_valid(_bot_visual) or not _bot_visual.has_method("get_visual_snapshot"):
		return 0.0
	var snapshot: Dictionary = _bot_visual.call("get_visual_snapshot")
	if bool(snapshot.get("dead", false)):
		return 0.0
	return float(snapshot.get("aim_pitch", 0.0)) * 0.75


func _play_voice(victim_id: String, audio_key: String, position: Vector3) -> bool:
	if not _streams.has(audio_key):
		return false
	_stop_voice(victim_id)
	var voice: Node
	if victim_id == VICTIM_BOT:
		var spatial := AudioStreamPlayer3D.new()
		spatial.max_distance = 80.0
		# A provisional mix that keeps mono voices audible across a yard, not the original's attenuation.
		spatial.unit_size = 12.0
		voice = spatial
	else:
		voice = AudioStreamPlayer.new()
	voice.name = "ActorVoice_" + victim_id
	voice.set("stream", _streams[audio_key])
	voice.set("volume_db", -6.0)
	add_child(voice)
	if voice is AudioStreamPlayer3D:
		(voice as AudioStreamPlayer3D).global_position = position
	voice.tree_exited.connect(_on_voice_exited.bind(victim_id, voice), CONNECT_ONE_SHOT)
	voice.connect("finished", _on_voice_finished.bind(victim_id, voice), CONNECT_ONE_SHOT)
	voice.set("stream_paused", _paused)
	voice.call("play")
	_voices[victim_id] = voice
	_sound_count += 1
	return true


func _stop_voice(victim_id: String) -> void:
	if not _voices.has(victim_id):
		return
	var voice: Node = _voices[victim_id]
	_voices.erase(victim_id)
	if is_instance_valid(voice):
		voice.call("stop")
		voice.set("stream", null)
		voice.queue_free()


func _on_voice_exited(victim_id: String, voice: Node) -> void:
	if _voices.get(victim_id) == voice:
		_voices.erase(victim_id)


func _on_voice_finished(victim_id: String, voice: Node) -> void:
	if _voices.get(victim_id) == voice:
		_voices.erase(victim_id)
	if is_instance_valid(voice):
		voice.set("stream", null)
		voice.queue_free()


## A path the content resolver does not give, or cannot read, reports `private_file_missing`.
func _load_private_streams() -> void:
	_streams.clear()
	_audio_status.clear()
	for audio_key: String in AUDIO_SOURCES:
		var source: Dictionary = AUDIO_SOURCES[audio_key]
		var loaded := VerifiedWav.load_verified(PRIVATE_ROOT + str(source.path), str(source.sha256), VerifiedWav.DECODER_PCM)
		if loaded.stream != null:
			_streams[audio_key] = loaded.stream
		_audio_status[audio_key] = {"path": str(source.path), "available": loaded.stream != null, "reason": STATUS_WORDS[loaded.reason]}


static func _pcm_wav_from_bytes(bytes: PackedByteArray) -> AudioStreamWAV:
	return VerifiedWav.decode(bytes, VerifiedWav.DECODER_PCM)


func _reject(event: Dictionary, reason: String) -> bool:
	event.reason = reason
	_last_event = event
	return false
