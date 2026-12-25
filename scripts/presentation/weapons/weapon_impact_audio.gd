extends Node3D
## Spatial presentation of already verified private impact cues; no gameplay RNG. The
## distance curve is the original's (source_attenuation.gd), applied from the active camera.
##
## DEVIATION: a cue silent where it starts gets no voice (`out_of_range`). With a full pool
## a new cue louder than the quietest voice takes it; one no louder is dropped
## (`voice_limit`). With no camera every cue starts and the oldest voice is stolen.
const SourceAttenuation = preload("res://scripts/presentation/audio/source_attenuation.gd")
## The original's s_alSources default (snd_openal.c:2367).
const MAX_VOICES := 96
## `volume_db` is single precision; a new cue within this of the quietest is dropped.
const LEVEL_TIE_DB := 0.001
## A voice's level at full volume, before the source curve.
const VOICE_DB := -6.0
var sound_bank: Node
var _voices: Array[AudioStreamPlayer3D] = []
## Cues the bank could play, heard or not: voices started and cues refused as
## `out_of_range` or `voice_limit` (which also move `last_position`, `last_source` and
## `recent_sources`), because the audio output monitor counts far cues. A missing bank or
## an unplayable source counts nowhere.
var dispatched := 0
var last_position := Vector3.ZERO
var last_source := ""
## Newest last. One hit can ask for two sounds, the weapon's and the material's.
var recent_sources: Array[String] = []
const MAX_RECENT_SOURCES := 8
## A read-only hook for the shot-latency capture; null in the game. It is told
## `impact_voice_started(voice, source_path)` after `play()`, `impact_voice_refused(
## source_path, reason)`, and `impact_voice_cut(voice, reason)` before the stop, so the
## playback position is still the one reached. A voice that ends emits its own `finished`.
var voice_observer: Object = null

func present_sound(source_path: String, at: Vector3) -> bool:
	if not is_instance_valid(sound_bank):
		if voice_observer != null:
			voice_observer.call(&"impact_voice_refused", source_path, &"no_sound_bank")
		return false
	FrameProfiler.begin(&"impact/sound_inspect")
	var result: Dictionary = sound_bank.inspect_source_sound(source_path)
	FrameProfiler.end(&"impact/sound_inspect")
	if not bool(result.get("playback_available", false)):
		if voice_observer != null:
			voice_observer.call(&"impact_voice_refused", source_path, StringName(str(result.get("reason", "unavailable"))))
		return false
	# The gain the per-frame update would give this voice on its first frame.
	var listener: Variant = SourceAttenuation.listener_of(self)
	if listener != null and SourceAttenuation.gain(
			at.distance_to(listener as Vector3) * SourceAttenuation.UNITS_PER_METRE) <= 0.0:
		if voice_observer != null:
			voice_observer.call(&"impact_voice_refused", source_path, &"out_of_range")
		_count(source_path, at)
		return false
	FrameProfiler.begin(&"impact/sound_voice")
	_prune()
	if _voices.size() >= MAX_VOICES and listener != null:
		var level_db: float = VOICE_DB + linear_to_db(SourceAttenuation.gain(
				at.distance_to(listener as Vector3) * SourceAttenuation.UNITS_PER_METRE))
		if level_db <= _quietest().volume_db + LEVEL_TIE_DB:
			FrameProfiler.end(&"impact/sound_voice")
			if voice_observer != null:
				voice_observer.call(&"impact_voice_refused", source_path, &"voice_limit")
			_count(source_path, at)
			return false
	while _voices.size() >= MAX_VOICES:
		var stolen: AudioStreamPlayer3D = _voices[0] if listener == null else _quietest()
		if voice_observer != null:
			voice_observer.call(&"impact_voice_cut", stolen, &"voice_limit")
		_remove_voice(stolen)
	var voice := AudioStreamPlayer3D.new()
	voice.stream = result.stream
	voice.volume_db = VOICE_DB
	SourceAttenuation.prepare(voice)
	add_child(voice)
	voice.global_position = at
	if listener != null:
		SourceAttenuation.update(voice, listener as Vector3)
	_voices.append(voice)
	voice.finished.connect(_remove_voice.bind(voice), CONNECT_ONE_SHOT)
	voice.play()
	if voice_observer != null:
		voice_observer.call(&"impact_voice_started", voice, source_path)
	FrameProfiler.end(&"impact/sound_voice")
	_count(source_path, at)
	return true

func _count(source_path: String, at: Vector3) -> void:
	dispatched += 1
	last_position = at
	last_source = source_path
	recent_sources.append(source_path)
	while recent_sources.size() > MAX_RECENT_SOURCES:
		recent_sources.pop_front()

func _process(_delta: float) -> void:
	if not _voices.is_empty():
		SourceAttenuation.update_all(self, _voices)

func reset_audio() -> void:
	for voice: AudioStreamPlayer3D in _voices.duplicate():
		if voice_observer != null and is_instance_valid(voice):
			voice_observer.call(&"impact_voice_cut", voice, &"reset")
		_remove_voice(voice)
	dispatched = 0
	last_position = Vector3.ZERO
	last_source = ""
	recent_sources.clear()

func get_diagnostics() -> Dictionary:
	_prune()
	return {"active_voices": _voices.size(), "dispatched": dispatched,
		"last_position": last_position, "last_source": last_source,
		"recent_sources": recent_sources.duplicate()}

func _prune() -> void:
	for voice: AudioStreamPlayer3D in _voices.duplicate():
		if not is_instance_valid(voice):
			_voices.erase(voice)

## The voice with the lowest `volume_db`, the oldest of equals (`_voices` is in start order).
func _quietest() -> AudioStreamPlayer3D:
	var quietest: AudioStreamPlayer3D = _voices[0]
	for voice: AudioStreamPlayer3D in _voices:
		if voice.volume_db < quietest.volume_db:
			quietest = voice
	return quietest

func _remove_voice(voice: AudioStreamPlayer3D) -> void:
	_voices.erase(voice)
	if is_instance_valid(voice):
		voice.stop()
		voice.queue_free()
