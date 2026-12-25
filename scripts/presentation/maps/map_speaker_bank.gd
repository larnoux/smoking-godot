# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed: Smokin' Guns 1.1 (ioquake3), commit
# 633725a6276cf2ab1be878d37fde0c953e79668a.
#   code/cgame/cg_ents.c:150-163   the ET_SPEAKER looping voice
#   code/cgame/cg_ents.c:225-244   CG_Speaker's one-shot schedule
#   code/client/snd_openal.c:1258-1366  S_AL_SrcLoop and the two looping entries
#   code/client/snd_openal.c:600-631, 2370-2373  the distance curve this obeys
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2005-2012 Smokin' Guns.
# GNU General Public License version 2 or (at your option) later.
extends Node3D
## The map's `target_speaker` ambience: the loops that start at load and the one-shots
## that fire on their own. The triggered speakers belong to the target dispatch.
## `map_speaker_rules.gd` decides what each speaker is; this decides which are worth a
## voice and plays them. It owns no gameplay state and raises no event.
## Only speakers inside the original's silence radius get a voice, and past `LOOP_BUDGET`
## only the loudest: the original sheds ambient loops (`SRCPRI_AMBIENT`) first.
## Not reproduced: the original also silences a loop whose cluster leaves the player's PVS
## (except spawnflag 4, `SVF_BROADCAST`).

const SoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")
const LoopVoices = preload("res://scripts/presentation/audio/loop_voices.gd")
const SpeakerRules = preload("res://scripts/domain/maps/map_speaker_rules.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")
const SpeakerSounds = preload("res://scripts/presentation/maps/map_speaker_sounds.gd")
const SourceAttenuation = preload("res://scripts/presentation/audio/source_attenuation.gd")

## Where the original's curve reaches zero: `s_alMaxDistance` 1024 plus
## `s_alGraceDistance` 512 (snd_openal.c:2371-2373). Beyond it a speaker is silent.
const SILENCE_UNITS: float = SourceAttenuation.MAX_UNITS + SourceAttenuation.GRACE_UNITS
const UNITS_PER_METRE: float = SourceAttenuation.UNITS_PER_METRE

## A port budget: the original's limit is a pool of 96 sources shared across the whole
## mix. Which loops keep a voice is the original's rule.
const LOOP_BUDGET := 24
## Seconds between recomputations of the audible set; the gain is updated every frame.
const REFRESH_SECONDS := 0.25

## Zero: the curve is the level in the original, where an ambient loop plays at
## `s_alGain * s_volume` as a one-shot does. Mix tuning belongs on the bus.
const VOICE_DB := 0.0

## In entity order.
var records: Array[Dictionary] = []
## Godot-space position per record index.
var positions: Dictionary = {}
var sound_status: Dictionary = {}
## Noises the map names that `map_speaker_sounds.gd` has no row for.
var unknown_sounds := PackedStringArray()
var census: Dictionary = {}
## Level clock in milliseconds, as `cg.time`.
var clock_ms: int = 0
## A position to attenuate against instead of the active camera's: a headless suite has
## no camera, and a capture would otherwise follow the wrong one.
var listener_override: Variant = null
## Draws for `crandom()`, seeded from the speaker set unless `rng_seed` is set, so a map's
## schedule is reproducible and two maps do not share one.
var rng := RandomNumberGenerator.new()
## Negative derives the seed.
var rng_seed: int = -1
var fired: int = 0
## `configure`'s cost in microseconds: `sounds_us` verifies and parses the files and scales
## with their size, `build_us` is the rest and scales with the speaker count.
var sounds_us: int = 0
var build_us: int = 0

var _bank: Node3D = null
## Normalised noise -> the one looping `AudioStreamWAV` every voice on it shares.
var _loop_streams: Dictionary = {}
var _loop_set := LoopVoices.new()
## Record index -> its live `AudioStreamPlayer3D`.
var _loop_voices: Dictionary:
	get:
		return _loop_set.voices
## Record index -> `clock_ms` of its next firing.
var _due_ms: Dictionary = {}
var _by_index: Dictionary = {}
var _since_refresh: float = 0.0


## `speaker_records` is `map_speaker_rules.from_entity_records` output. Returns the load
## summary the arena reports. Without the restricted lanes the node loads, reports every
## sound missing and plays nothing.
func configure(speaker_records: Array, unit_scale: float = UNITS_PER_METRE) -> Dictionary:
	# A second configure would otherwise stack a second bank and leave the first map's
	# voices playing.
	_loop_set.stop_all()
	if is_instance_valid(_bank):
		_bank.queue_free()
		_bank = null
	_loop_streams.clear()
	_due_ms.clear()
	sound_status.clear()
	fired = 0
	clock_ms = 0
	records.clear()
	positions.clear()
	_by_index.clear()
	for raw: Variant in speaker_records:
		var record := raw as Dictionary
		if record == null:
			continue
		records.append(record)
		var index := int(record["index"])
		_by_index[index] = record
		positions[index] = _to_godot(record["origin"] as Vector3, unit_scale)
	census = SpeakerRules.census(records)
	var started_us := Time.get_ticks_usec()
	var needed := SpeakerRules.required_sounds(records)
	unknown_sounds = SpeakerSounds.missing_for(needed)
	_bank = SoundBank.new()
	_bank.name = "SpeakerSoundBank"
	# Keeps the one-shots, the only voices the bank holds, on the curve; this node
	# attenuates its own loop voices.
	_bank.set("source_attenuation", true)
	add_child(_bank)
	var sounds_started_us := Time.get_ticks_usec()
	sound_status = _bank.call("load_sources", SpeakerSounds.sources_for(needed)) as Dictionary
	sounds_us = Time.get_ticks_usec() - sounds_started_us
	rng.seed = rng_seed if rng_seed >= 0 else _derived_seed()
	_build_loop_streams()
	# Every auto speaker is due at zero: `cent->miscTime` starts at zero and CG_Speaker's
	# guard is `cg.time < cent->miscTime`, so it fires the first frame it is in the snapshot.
	_seed_schedule()
	_refresh()
	build_us = Time.get_ticks_usec() - started_us - sounds_us
	return summary()


func summary() -> Dictionary:
	var verified := 0
	for state: Variant in sound_status.values():
		if str(state) == "verified_private_pcm":
			verified += 1
	var result := census.duplicate()
	result["sounds_named"] = sound_status.size() + unknown_sounds.size()
	result["sounds_verified"] = verified
	result["sounds_unknown"] = unknown_sounds.size()
	result["loop_voices"] = _loop_voices.size()
	result["sounds_us"] = sounds_us
	result["build_us"] = build_us
	result["scheduled"] = _due_ms.size()
	result["fired"] = fired
	return result


## Depends on which speakers this map has and on nothing else.
func _derived_seed() -> int:
	var text := ""
	for record: Dictionary in records:
		text += "%d:%s;" % [int(record["index"]), str(record["noise"])]
	return int(text.hash())


func _to_godot(source_origin: Vector3, unit_scale: float) -> Vector3:
	var scale := unit_scale if unit_scale > 0.0 else UNITS_PER_METRE
	return SourceAxes.to_port(source_origin, scale)


## One looping stream per distinct sound, shared by every voice that plays it, so many
## speakers of one sound keep one copy of the PCM.
func _build_loop_streams() -> void:
	for record: Dictionary in records:
		if not bool(record["loops_at_spawn"]):
			continue
		var noise := str(record["noise"])
		if _loop_streams.has(noise):
			continue
		var path := SpeakerSounds.path_for(noise)
		var source := _bank.call("stream_for", path) as AudioStream
		if source == null:
			continue
		_loop_streams[noise] = LoopVoices.looping_wav(source as AudioStreamWAV)


func _seed_schedule() -> void:
	for record: Dictionary in records:
		if bool(record["auto_fires"]):
			_due_ms[int(record["index"])] = 0


func _process(delta: float) -> void:
	FrameProfiler.begin(&"maps/speakers")
	clock_ms += int(round(delta * 1000.0))
	_advance_schedule()
	_since_refresh += delta
	if _since_refresh >= REFRESH_SECONDS:
		_since_refresh = 0.0
		_refresh()
	_attenuate()
	FrameProfiler.end(&"maps/speakers")


## The schedule advances whether or not the speaker can be heard, as `cent->miscTime`
## does, so approaching a speaker does not release a burst of what it owed.
func _advance_schedule() -> void:
	var listener: Variant = _listener()
	for index: int in _due_ms.keys():
		if clock_ms < int(_due_ms[index]):
			continue
		var record := _record(index)
		if record.is_empty():
			_due_ms.erase(index)
			continue
		_due_ms[index] = clock_ms + maxi(0, SpeakerRules.fire_interval_ms(record,
			rng.randf_range(-1.0, 1.0)))
		if listener == null:
			continue
		var at: Vector3 = positions[index]
		if (at.distance_to(listener as Vector3) * UNITS_PER_METRE) >= SILENCE_UNITS:
			continue
		var path := SpeakerSounds.path_for(str(record["noise"]))
		if _bank.call("present_sound", path, at, VOICE_DB):
			fired += 1


func _refresh() -> void:
	var listener: Variant = _listener()
	if listener == null:
		# A running set is left alone: one frame between two cameras should not restart
		# every loop in the map.
		return
	var ranked: Array[Array] = []
	for record: Dictionary in records:
		if not bool(record["loops_at_spawn"]):
			continue
		var index := int(record["index"])
		if not _loop_streams.has(str(record["noise"])):
			continue
		var units := (positions[index] as Vector3).distance_to(listener as Vector3) * UNITS_PER_METRE
		if units >= SILENCE_UNITS:
			continue
		ranked.append([SourceAttenuation.gain(units), index])
	# The index breaks ties so equal distances do not shuffle voices between refreshes.
	ranked.sort_custom(func(a: Array, b: Array) -> bool:
		return a[0] > b[0] if a[0] != b[0] else a[1] < b[1])
	var keep := {}
	for entry: Array in ranked.slice(0, LOOP_BUDGET):
		keep[int(entry[1])] = true
	for index: int in _loop_voices.keys():
		if not keep.has(index):
			_loop_set.stop(index)
	for index: int in keep:
		if not _loop_voices.has(index):
			_start_loop(index)


func _start_loop(index: int) -> void:
	var record := _record(index)
	if record.is_empty():
		return
	var stream: AudioStreamWAV = _loop_streams.get(str(record["noise"]))
	if stream == null:
		return
	var voice := AudioStreamPlayer3D.new()
	voice.stream = stream
	voice.volume_db = VOICE_DB
	SourceAttenuation.prepare(voice)
	add_child(voice)
	voice.global_position = positions[index]
	_loop_set.play(index, voice)


func _attenuate() -> void:
	var listener: Variant = _listener()
	if listener == null:
		return
	for voice: Variant in _loop_voices.values():
		if voice is AudioStreamPlayer3D:
			SourceAttenuation.update(voice as AudioStreamPlayer3D, listener as Vector3)


func _listener() -> Variant:
	# The bank's one-shots are measured from the same place as these loops.
	if is_instance_valid(_bank):
		_bank.set("listener_override", listener_override)
	return listener_override if listener_override != null else SourceAttenuation.listener_of(self)


func _record(index: int) -> Dictionary:
	return _by_index.get(index, {}) as Dictionary


## For a host that reloads a map in place.
func reset_audio() -> void:
	_loop_set.stop_all()
	if is_instance_valid(_bank):
		_bank.call("reset_audio")
	clock_ms = 0
	fired = 0
	_seed_schedule()


func get_diagnostics() -> Dictionary:
	var result := summary()
	result["clock_ms"] = clock_ms
	result["unknown_sounds"] = unknown_sounds
	result["sound_status"] = sound_status.duplicate()
	return result
