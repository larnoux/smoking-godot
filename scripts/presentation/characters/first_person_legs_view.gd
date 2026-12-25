# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed local-player lower-body view, Smokin' Guns v1.1 revision
# 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_players.c:3555-3564, 3844-3851, 3875-3888 and
# code/game/bg_misc.c:3231-3284.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## Cosmetic lower MD3 part for the living local first-person actor.

const Part = preload("res://scripts/presentation/characters/character_glb_part.gd")
const Profile = preload("res://scripts/presentation/characters/character_animation_profile.gd")
const SOURCE_PREFIX := "pkg:smokinguns/sg_pak0.pk3::models/wq3_players/"
const LEGACY_SCALE := 1.0 / 32.0
const SOURCE_ORIGIN_ABOVE_FEET := 24.0
const EYE_PIVOT_DIVISOR := 3.5
const MAX_SOURCE_PITCH := 88.0

var ready_original := false
var status := "Not configured"
var lower: Node3D
var profile := Profile.new()
var _source_root: Node3D
var _look_pitch := 0.0
var _fake_eye_pivot := true


func configure(character_id: String = "wq_male1", skin_id: String = "blue") -> bool:
	clear_view()
	if not is_inside_tree():
		status = "Add first-person legs to the scene before configuring"
		return false
	if character_id not in ["wq_male1", "wq_female1", "wq_male2", "wq_male3"]:
		status = "Unsupported original character: " + character_id
		return false
	_source_root = Node3D.new()
	_source_root.name = "SourceLower"
	# Source CG_Player scales only the local player's two horizontal leg axes.
	_source_root.scale = Vector3(1.5, 1.0, 1.5) * LEGACY_SCALE
	_source_root.rotation.y = PI * 0.5
	add_child(_source_root)
	lower = Part.new()
	lower.name = "Lower"
	_source_root.add_child(lower)
	if not lower.load_part(SOURCE_PREFIX + character_id + "/lower.md3", skin_id):
		return _fail(str(lower.status))
	if not profile.configure_lower_only(lower.entry.get("clips", [])):
		return _fail(str(profile.status))
	ready_original = true
	status = "Original first-person lower / %s / %s" % [character_id, skin_id]
	reset_view()
	return true


## Whether the legs walk back to stand in for the source's eye pivot. Turn it off when
## the camera takes the pivot itself (`player_body.has_eye_pivot`): doing both doubles
## the gap and the legs leave the screen.
func set_fake_eye_pivot(enabled: bool) -> void:
	if _fake_eye_pivot == enabled:
		return
	_fake_eye_pivot = enabled
	_sample_pose()


func fakes_eye_pivot() -> bool:
	return _fake_eye_pivot


func apply_pose(velocity_local: Vector3, crouched: bool, walking: bool, look_pitch: float) -> void:
	if not ready_original or not velocity_local.is_finite() or not is_finite(look_pitch):
		return
	_look_pitch = clampf(look_pitch, -deg_to_rad(MAX_SOURCE_PITCH), deg_to_rad(MAX_SOURCE_PITCH))
	var moving := Vector2(velocity_local.x, velocity_local.z).length() > 0.05
	profile.set_motion(moving, crouched, walking, velocity_local.z > 0.05)
	_sample_pose()


func advance_visual(elapsed_ms: int) -> void:
	if not ready_original:
		return
	profile.advance_visual(elapsed_ms)
	_sample_pose()


func reset_view() -> void:
	if not ready_original:
		return
	_look_pitch = 0.0
	profile.reset_view()
	_sample_pose()


func get_visual_snapshot() -> Dictionary:
	return {"ready_original": ready_original, "status": status,
		"lower_clip": profile.lower_clip, "lower_sample": profile.get_lower_sample(),
		"source_root_position": _source_root.position if _source_root != null else Vector3.ZERO}


func clear_view() -> void:
	ready_original = false
	lower = null
	if is_instance_valid(_source_root):
		_source_root.queue_free()
	_source_root = null
	profile.reset_view()
	status = "Not configured"


func _sample_pose() -> void:
	if lower == null:
		return
	var sample: Vector3 = profile.get_lower_sample()
	lower.sample_blend_frames(int(sample.x), int(sample.y), sample.z)
	# BG_ModifyEyeAngles moves the original camera forward by pitch / 3.5 source units;
	# without a camera that does so, the legs walk back by the same amount.
	var source_pitch := -rad_to_deg(_look_pitch) if _fake_eye_pivot else 0.0
	_source_root.position = Vector3(0.0, SOURCE_ORIGIN_ABOVE_FEET * LEGACY_SCALE,
		(source_pitch / EYE_PIVOT_DIVISOR) * LEGACY_SCALE)


func _fail(message: String) -> bool:
	clear_view()
	status = message
	return false
