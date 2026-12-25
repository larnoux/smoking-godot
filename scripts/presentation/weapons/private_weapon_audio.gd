# SPDX-License-Identifier: GPL-2.0-or-later
extends Node
class_name PrivateWeaponAudio
## Verify restricted Smokin' Guns WAV hashes. Only development may fall back to OGG.
## Sounds overlap except on replacing channels. At capacity stop the oldest sound.

const ContentServices = preload("res://scripts/adapters/content/content_services.gd")
const ContentResolver = preload("res://scripts/adapters/content/content_resolver.gd")
const VerifiedWav = preload("res://scripts/presentation/audio/verified_wav.gd")

const PRIVATE_ROOT := "res://assets/_restricted_upstream/sg_pak0/"
const DERIVATIVE_ROOT := "res://assets/_restricted_derivatives/weapon_audio/"
const SOURCE_KIND := VerifiedWav.SOURCE_KIND
const PRIVATE_PROVENANCE := "verified_private"
const EVENT_PRIMARY := "primary"
const EVENT_RELOAD_STARTED := "reload_started"
const EVENT_RELOAD_INSERTED := "reload_inserted"
const EVENT_DRY_FIRE := "dry_fire"
const EVENT_EQUIP := "equip"
const SUPPORTED_EVENTS: PackedStringArray = [EVENT_PRIMARY, EVENT_RELOAD_STARTED, EVENT_RELOAD_INSERTED, EVENT_DRY_FIRE, EVENT_EQUIP]
## Channels on which a new sound stops the earlier one still playing; any other overlaps.
const REPLACING_CHANNELS: PackedStringArray = ["equip"]
## A guard against a runaway caller, above the 13 a held trigger with reloads, a dry fire
## and an equip can reach. Every player is at one level, so the oldest is stopped.
const MAX_PLAYERS := 16

var _weapon_maps: Dictionary = {}
var _availability: Dictionary = {}
var _diagnostics: Array[Dictionary] = []
var _stream_cache: Dictionary = {}
## How many times a source WAV was read and hashed; a remembered verdict does not count.
var verifications := 0
## Accepted, playable results only, weapon_id -> event_name -> result, so a file that
## appears or a derivative that is fixed is seen at the next call.
var _verdicts: Dictionary = {}
## Either changing makes every verdict stale.
var _verdict_resolver: ContentResolver = null
var _verdict_mode := ""


func configure_weapon(weapon_id: String, event_map: Dictionary) -> Dictionary:
	var result := {"weapon_id": weapon_id, "configured": false, "reason": ""}
	if weapon_id.is_empty():
		result["reason"] = "invalid_weapon_id"
		_record(result)
		return result
	_weapon_maps[weapon_id] = event_map.duplicate(true)
	_availability.erase(weapon_id)
	_verdicts.erase(weapon_id)
	result["configured"] = true
	result["reason"] = "configured"
	_record(result)
	return result


func inspect_event(weapon_id: String, event_name: String) -> Dictionary:
	var remembered := _remembered_verdict(weapon_id, event_name)
	if not remembered.is_empty():
		return _finish(remembered)
	var result := {"weapon_id": weapon_id, "event": event_name, "accepted": false, "available": false, "reason": ""}
	if not SUPPORTED_EVENTS.has(event_name):
		result["reason"] = "unsupported_event"
		return _finish(result)
	if not _weapon_maps.has(weapon_id):
		result["reason"] = "missing_weapon_mapping"
		return _finish(result)
	var event_map: Dictionary = _weapon_maps[weapon_id]
	if not event_map.has(event_name):
		result["reason"] = "missing_mapping"
		return _finish(result)
	var mapping: Variant = event_map[event_name]
	if not mapping is Dictionary:
		result["reason"] = "invalid_mapping"
		return _finish(result)
	if mapping.get("applicable", true) == false:
		result["reason"] = "non_applicable"
		return _finish(result)
	if mapping.get("source_confirmed", false) != true:
		result["reason"] = "source_unconfirmed"
		return _finish(result)
	if mapping.get("provenance_status", "") != PRIVATE_PROVENANCE:
		result["reason"] = "provenance_unverified"
		return _finish(result)
	var relative_path := str(mapping.get("source_path", ""))
	if not _is_safe_relative_wav(relative_path):
		result["reason"] = "unsafe_source_path"
		return _finish(result)
	var expected_hash := str(mapping.get("expected_sha256", "")).to_lower()
	if not _is_sha256(expected_hash):
		result["reason"] = "invalid_expected_sha256"
		return _finish(result)
	var source_bytes := VerifiedWav.read_legacy(PRIVATE_ROOT + relative_path, SOURCE_KIND)
	if source_bytes.is_empty():
		result["reason"] = "private_file_missing"
		return _finish(result)
	verifications += 1
	if VerifiedWav.sha256(source_bytes) != expected_hash:
		result["reason"] = "sha256_mismatch"
		return _finish(result)
	result["accepted"] = true
	result["available"] = true
	result["playback_available"] = false
	result["reason"] = "verified_private_source"
	var installed := ContentServices.mode() == ContentServices.MODE_INSTALLED
	var wav := _wav_stream(relative_path, expected_hash, source_bytes)
	if wav != null:
		result["stream"] = wav
		result["playback_available"] = true
		result["reason"] = "available_private_stream"
		_remember_verdict(weapon_id, event_name, result)
		return _finish(result)
	if installed:
		return _finish(result)
	var derivative_path := str(mapping.get("derivative_path", ""))
	if _is_safe_derivative_ogg(derivative_path) and FileAccess.file_exists(DERIVATIVE_ROOT + derivative_path):
		var expected_output := str(mapping.get("derivative_sha256", ""))
		if not expected_output.is_empty() and _sha256_file(DERIVATIVE_ROOT + derivative_path) != expected_output:
			result["accepted"] = false
			result["available"] = false
			result["reason"] = "derivative_sha256_mismatch"
			return _finish(result)
		# Runtime decoding avoids dependence on an editor import pass/cache.
		if not _stream_cache.has(derivative_path):
			_stream_cache[derivative_path] = AudioStreamOggVorbis.load_from_file(DERIVATIVE_ROOT + derivative_path)
		var stream := _stream_cache[derivative_path] as AudioStream
		if stream != null:
			result["stream"] = stream
			result["playback_available"] = true
			result["reason"] = "available_private_stream"
			_remember_verdict(weapon_id, event_name, result)
	return _finish(result)


func dispatch_event(weapon_id: String, event_name: String, play_audio := false, channel := "weapon") -> Dictionary:
	var result := inspect_event(weapon_id, event_name)
	if not bool(result["accepted"]):
		return result
	result["dispatched"] = true
	if play_audio and bool(result.get("playback_available", false)):
		var players: Array[AudioStreamPlayer] = _players()
		for old: AudioStreamPlayer in players.duplicate():
			if REPLACING_CHANNELS.has(channel) and old.get_meta("channel", "weapon") == channel:
				_stop_player(old)
				players.erase(old)
		while players.size() >= MAX_PLAYERS:
			_stop_player(players.pop_front())
		var player := AudioStreamPlayer.new()
		player.set_meta("channel", channel)
		player.stream = result["stream"] as AudioStream
		player.volume_db = -6.0 # Local mix headroom; source-engine gain calibration pending.
		player.finished.connect(player.queue_free)
		add_child(player)
		player.play()
		result["player_attached"] = true
	else:
		result["player_attached"] = false
		if play_audio:
			result["playback_reason"] = "audio_stream_unavailable"
	result.erase("stream")
	_record(result)
	return result


func get_availability(weapon_id: String) -> Dictionary:
	if not _availability.has(weapon_id):
		var per_event := {}
		for event_name: String in SUPPORTED_EVENTS:
			var inspected := inspect_event(weapon_id, event_name)
			inspected.erase("stream")
			per_event[event_name] = inspected
		_availability[weapon_id] = per_event
	return (_availability[weapon_id] as Dictionary).duplicate(true)


func get_diagnostics() -> Array[Dictionary]:
	return _diagnostics.duplicate(true)


func clear_diagnostics() -> void:
	_diagnostics.clear()


func stop_all() -> void:
	for child: Node in get_children():
		if child is AudioStreamPlayer:
			_stop_player(child as AudioStreamPlayer)


func stop_channel(channel: String) -> void:
	for player: AudioStreamPlayer in _players():
		if player.get_meta("channel", "weapon") == channel:
			_stop_player(player)


## Oldest first; one queued for deletion is not counted.
func _players() -> Array[AudioStreamPlayer]:
	var players: Array[AudioStreamPlayer] = []
	for child: Node in get_children():
		if child is AudioStreamPlayer and not child.is_queued_for_deletion():
			players.append(child as AudioStreamPlayer)
	return players


func _stop_player(player: AudioStreamPlayer) -> void:
	player.stop()
	remove_child(player)
	player.queue_free()


func active_players() -> int:
	var count := 0
	for child: Node in get_children():
		if child is AudioStreamPlayer and (child as AudioStreamPlayer).playing:
			count += 1
	return count


## Decoded once per source and hash; null for an empty or undecodable file.
func _wav_stream(relative_path: String, expected_hash: String, source_bytes: PackedByteArray) -> AudioStream:
	var key := relative_path + "|" + expected_hash
	if not _stream_cache.has(key):
		var decoded := VerifiedWav.decode(source_bytes, VerifiedWav.DECODER_ENGINE)
		_stream_cache[key] = decoded if decoded != null and not decoded.data.is_empty() else null
	return _stream_cache[key] as AudioStream


## Empty when nothing is remembered or the content in force changed (then every verdict
## is dropped). A copy, so a caller's added fields stay its own; the stream is shared.
func _remembered_verdict(weapon_id: String, event_name: String) -> Dictionary:
	if _verdicts.is_empty():
		return {}
	if ContentServices.resolver() != _verdict_resolver or ContentServices.mode() != _verdict_mode:
		_verdicts.clear()
		return {}
	var per_event: Variant = _verdicts.get(weapon_id)
	if per_event == null:
		return {}
	var hit: Variant = (per_event as Dictionary).get(event_name)
	if hit == null:
		return {}
	return (hit as Dictionary).duplicate()


func _remember_verdict(weapon_id: String, event_name: String, result: Dictionary) -> void:
	var resolver := ContentServices.resolver()
	var mode := ContentServices.mode()
	if _verdicts.is_empty() or resolver != _verdict_resolver or mode != _verdict_mode:
		_verdicts.clear()
		_verdict_resolver = resolver
		_verdict_mode = mode
	if not _verdicts.has(weapon_id):
		_verdicts[weapon_id] = {}
	(_verdicts[weapon_id] as Dictionary)[event_name] = result.duplicate()


func _finish(result: Dictionary) -> Dictionary:
	var cached := result.duplicate(true)
	cached.erase("stream")
	_record(cached)
	return result


func _record(diagnostic: Dictionary) -> void:
	_diagnostics.append(diagnostic.duplicate(true))
	if _diagnostics.size() > 128:
		_diagnostics.pop_front()


static func _is_safe_relative_wav(relative_path: String) -> bool:
	if relative_path.is_empty() or not relative_path.ends_with(".wav"):
		return false
	if relative_path.begins_with("/") or relative_path.begins_with("\\") or relative_path.contains(":"):
		return false
	if relative_path.contains("\\") or relative_path.contains(".."):
		return false
	return relative_path.begins_with("sound/")


static func _is_sha256(value: String) -> bool:
	if value.length() != 64:
		return false
	for character: String in value:
		if not (character >= "0" and character <= "9") and not (character >= "a" and character <= "f"):
			return false
	return true


static func _is_safe_derivative_ogg(relative_path: String) -> bool:
	return not relative_path.is_empty() and relative_path.ends_with(".ogg") and not relative_path.contains(":") and not relative_path.contains("..") and not relative_path.contains("/") and not relative_path.contains("\\")


static func _sha256_file(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	while file.get_position() < file.get_length():
		context.update(file.get_buffer(mini(65536, file.get_length() - file.get_position())))
	return context.finish().hex_encode()
