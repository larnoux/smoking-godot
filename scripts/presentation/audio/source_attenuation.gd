# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1 (ioquake3 client), commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: code/client/snd_main.c:498
# (s_useOpenAL defaults to 1; the release ships openal32.dll),
# code/client/snd_openal.c:600-631 (S_AL_ScaleGain), 775-786 (reference distance
# and rolloff per source), 2370-2373 (s_alMinDistance 120, s_alMaxDistance 1024,
# s_alRolloff 2, s_alGraceDistance 512) and 2472 (AL_INVERSE_DISTANCE_CLAMPED).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2005-2012 Smokin' Guns.
# GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The original's OpenAL inverse-distance-clamped curve: full volume inside 120 units,
## then 120 / (120 + 2 (d - 120)), scaled linearly to silence from 1024 to 1536. Godot's
## inverse model has another knee and never reaches silence, so a prepared voice turns
## its attenuation off (keeping the panning) and is set from this curve each frame.

const REFERENCE_UNITS := 120.0
const ROLLOFF := 2.0
const MAX_UNITS := 1024.0
const GRACE_UNITS := 512.0
const UNITS_PER_METRE := 32.0
const SILENT_DB := -80.0
const BASE_DB_META := "source_attenuation_base_db"


static func gain(distance_units: float) -> float:
	var clamped := maxf(distance_units, REFERENCE_UNITS)
	var value := REFERENCE_UNITS / (REFERENCE_UNITS + ROLLOFF * (clamped - REFERENCE_UNITS))
	var over := distance_units - MAX_UNITS
	if over > 0.0:
		value *= maxf(0.0, 1.0 - over / GRACE_UNITS)
	return value


## The voice's current volume_db becomes its level at full volume.
static func prepare(voice: AudioStreamPlayer3D) -> void:
	voice.set_meta(BASE_DB_META, voice.volume_db)
	voice.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
	voice.max_distance = 0.0
	voice.unit_size = 1.0


## `listener` in Godot metres.
static func update(voice: AudioStreamPlayer3D, listener: Vector3) -> void:
	if not is_instance_valid(voice) or not voice.is_inside_tree():
		return
	var base_db := float(voice.get_meta(BASE_DB_META, voice.volume_db))
	var linear := gain(voice.global_position.distance_to(listener) * UNITS_PER_METRE)
	voice.volume_db = base_db + linear_to_db(linear) if linear > 0.0 else SILENT_DB


## The active camera's position, or null without one.
static func listener_of(node: Node) -> Variant:
	if node == null or not node.is_inside_tree():
		return null
	var viewport := node.get_viewport()
	var camera := viewport.get_camera_3d() if viewport != null else null
	return camera.global_position if camera != null else null


static func update_all(node: Node, voices: Array) -> void:
	var listener: Variant = listener_of(node)
	if listener == null:
		return
	for voice: Variant in voices:
		if voice is AudioStreamPlayer3D:
			update(voice as AudioStreamPlayer3D, listener as Vector3)
