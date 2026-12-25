# SPDX-License-Identifier: GPL-2.0-or-later
## Verified private WAV loading and voice pooling, held (not subclassed) by presentation
## sound banks. It never decides that a sound should happen.
extends Node3D

const LoopVoices = preload("res://scripts/presentation/audio/loop_voices.gd")
const SourceAttenuation = preload("res://scripts/presentation/audio/source_attenuation.gd")
const VerifiedWav = preload("res://scripts/presentation/audio/verified_wav.gd")

const PRIVATE_ROOT := "res://assets/_restricted_upstream/sg_pak0/"
const SOURCE_KIND := VerifiedWav.SOURCE_KIND
const STATUS_WORDS := {
	VerifiedWav.REASON_MISSING: "missing_private_source",
	VerifiedWav.REASON_HASH_MISMATCH: "sha256_mismatch",
	VerifiedWav.REASON_UNDECODABLE: "unsupported_pcm_wav",
	VerifiedWav.REASON_VERIFIED: "verified_private_pcm",
}
## Port presentation budget, not source parity.
const MAX_VOICES := 8

var dispatched := 0
var last_source := ""
## The original's distance curve for every positional voice, instead of Godot's inverse
## model to 80 m.
var source_attenuation := false
var last_positional := false
## Used instead of the active camera. A headless suite has no camera, and every voice
## would keep its starting level, which a test would read as "the curve applied".
var listener_override: Variant = null

var _streams: Dictionary = {}
var _status: Dictionary = {}
var _voices: Array[AudioStreamPlayer3D] = []
var _loop_set := LoopVoices.new()
## channel -> the one voice playing on it.
var _channels: Dictionary = {}


## `sources` is `{source_path: expected_sha256}`; returns each file's status.
func load_sources(sources: Dictionary) -> Dictionary:
	for source_path: String in sources:
		_status[source_path] = _prepare(source_path, str(sources[source_path]))
	return _status.duplicate(true)


func has_sound(source_path: String) -> bool:
	return _streams.has(source_path)


## Null when unverified. For a caller that owns its voices: `set_positional_loop`
## duplicates the PCM per key, and a map can place over a hundred speakers on one sound.
func stream_for(source_path: String) -> AudioStream:
	return _streams.get(source_path) as AudioStream


## False when the private source is unavailable: a missing lane is silence, not an error.
func present_sound(source_path: String, at: Vector3, volume_db: float = -4.0) -> bool:
	if not _streams.has(source_path):
		return false
	_prune()
	while _voices.size() >= MAX_VOICES:
		_remove_voice(_voices[0])
	var voice := AudioStreamPlayer3D.new()
	voice.stream = _streams[source_path]
	voice.volume_db = volume_db
	voice.max_distance = 80.0
	if source_attenuation:
		SourceAttenuation.prepare(voice)
	add_child(voice)
	voice.global_position = at
	if source_attenuation:
		_attenuate([voice])
	_voices.append(voice)
	voice.finished.connect(_remove_voice.bind(voice), CONNECT_ONE_SHOT)
	voice.play()
	dispatched += 1
	last_source = source_path
	last_positional = true
	return true


## As the original's per-entity channels (CHAN_VOICE): a new sound cuts the channel's
## last. `positional` false is for the listener's own voice, heard at full volume.
## Callers bound the channels (one per participant), not MAX_VOICES.
func present_channel_sound(channel: String, source_path: String, at: Vector3, positional: bool = true, volume_db: float = -4.0) -> bool:
	stop_channel(channel)
	if not _streams.has(source_path):
		return false
	var voice: Node
	if positional:
		var spatial := AudioStreamPlayer3D.new()
		spatial.max_distance = 80.0
		voice = spatial
	else:
		voice = AudioStreamPlayer.new()
	voice.set("stream", _streams[source_path])
	voice.set("volume_db", volume_db)
	add_child(voice)
	if voice is AudioStreamPlayer3D:
		(voice as AudioStreamPlayer3D).global_position = at
	_channels[channel] = voice
	voice.connect("finished", _end_channel.bind(channel, voice), CONNECT_ONE_SHOT)
	voice.call("play")
	dispatched += 1
	last_source = source_path
	last_positional = positional
	return true


func stop_channel(channel: String) -> void:
	if not _channels.has(channel):
		return
	var voice: Node = _channels[channel]
	_channels.erase(channel)
	if is_instance_valid(voice):
		voice.call("stop")
		voice.queue_free()


func is_channel_playing(channel: String) -> bool:
	return _channels.has(channel) and is_instance_valid(_channels[channel])


func _end_channel(channel: String, voice: Node) -> void:
	if _channels.get(channel) == voice:
		_channels.erase(channel)
	if is_instance_valid(voice):
		voice.queue_free()


## Non-positional, for a cue the source attaches to the listening client. Idempotent
## while the key's loop runs.
func set_loop(key: String, source_path: String, playing: bool, volume_db: float = -8.0) -> bool:
	if not playing:
		_loop_set.stop(key)
		return false
	if _loop_set.is_live(key):
		return true
	if not _streams.has(source_path):
		return false
	var stream: AudioStreamWAV = _streams[source_path]
	# The source re-adds an ordinary sound every frame; one looping stream sounds the same.
	var looping := LoopVoices.looping_wav(stream)
	var voice := AudioStreamPlayer.new()
	voice.stream = looping
	voice.volume_db = volume_db
	add_child(voice)
	_loop_set.play(key, voice)
	dispatched += 1
	last_source = source_path
	return true


## The original's trap_S_AddLoopingSound at an origin. A running key only moves to `at`.
func set_positional_loop(key: String, source_path: String, playing: bool, at: Vector3 = Vector3.ZERO, volume_db: float = -8.0) -> bool:
	if not playing:
		return set_loop(key, source_path, false)
	if _loop_set.is_live(key):
		if _loop_set.voices[key] is AudioStreamPlayer3D:
			(_loop_set.voices[key] as AudioStreamPlayer3D).global_position = at
		return true
	if not _streams.has(source_path):
		return false
	var looping := LoopVoices.looping_wav(_streams[source_path] as AudioStreamWAV)
	var voice := AudioStreamPlayer3D.new()
	voice.stream = looping
	voice.volume_db = volume_db
	voice.max_distance = 80.0
	if source_attenuation:
		SourceAttenuation.prepare(voice)
	add_child(voice)
	voice.global_position = at
	if source_attenuation:
		_attenuate([voice])
	_loop_set.play(key, voice)
	dispatched += 1
	last_source = source_path
	return true


func _process(_delta: float) -> void:
	if source_attenuation and (not _voices.is_empty() or not _loop_set.voices.is_empty()):
		var voices: Array = _voices.duplicate()
		voices.append_array(_loop_set.voices.values())
		_attenuate(voices)


func _attenuate(voices: Array) -> void:
	if listener_override == null:
		SourceAttenuation.update_all(self, voices)
		return
	for voice: Variant in voices:
		if voice is AudioStreamPlayer3D:
			SourceAttenuation.update(voice as AudioStreamPlayer3D, listener_override as Vector3)


func is_looping(key: String) -> bool:
	return _loop_set.is_live(key)


func reset_audio() -> void:
	for voice: AudioStreamPlayer3D in _voices.duplicate():
		_remove_voice(voice)
	_loop_set.stop_all()
	for channel: String in _channels.keys():
		stop_channel(channel)
	dispatched = 0
	last_source = ""


func get_diagnostics() -> Dictionary:
	_prune()
	return {
		"available": _streams.keys(),
		"status": _status.duplicate(true),
		"dispatched": dispatched,
		"last_source": last_source,
		"active_voices": _voices.size(),
		"active_loops": _loop_set.voices.keys(),
		"active_channels": _channels.keys(),
	}


## A `res://` key is the path itself: the map speakers name sounds from two paks and
## resolve their own root.
func _prepare(source_path: String, expected_sha256: String) -> String:
	var path := source_path if source_path.begins_with("res://") else PRIVATE_ROOT + source_path
	var loaded := VerifiedWav.load_verified(path, expected_sha256, VerifiedWav.DECODER_PCM)
	if loaded.stream != null:
		_streams[source_path] = loaded.stream
	return STATUS_WORDS[loaded.reason]


func _prune() -> void:
	for voice: AudioStreamPlayer3D in _voices.duplicate():
		if not is_instance_valid(voice):
			_voices.erase(voice)


func _remove_voice(voice: AudioStreamPlayer3D) -> void:
	_voices.erase(voice)
	if is_instance_valid(voice):
		voice.stop()
		voice.queue_free()


static func _pcm_wav_from_bytes(bytes: PackedByteArray) -> AudioStreamWAV:
	return VerifiedWav.decode(bytes, VerifiedWav.DECODER_PCM)
