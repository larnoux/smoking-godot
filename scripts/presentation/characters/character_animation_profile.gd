# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived presentation logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_players.c:291-508, 1547-1693, 1718-1775;
# code/game/bg_pmove.c:203-246, 1700-1837, 2181-2235, 2847-2868;
# code/cgame/cg_players.c:3689-3722 (BOTH_DEATH_LAND playback);
# code/game/g_client.c:792-839 (the BOTH_DEAD_* holds).
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends RefCounted
## Presentation-only multipart character frame scheduler, fed clip dictionaries by the
## private catalogue manifest.
##
## A death plays the server's clip, then holds its one-frame `BOTH_DEAD_*` clip
## (DeathAnimRule.dead_hold_anim). A fall-off (BOTH_FALL, BOTH_FALL_BACK) holds its last
## frame until `show_landing()` plays BOTH_DEATH_LAND and holds BOTH_DEAD_LAND. Only
## BOTH_DEATH_DEFAULT is required: a missing death clip plays it instead, and a missing
## hold clip holds the death clip's last frame.

const LEGS_IDLE := "LEGS_IDLE"
const LEGS_RUN := "LEGS_RUN"
const LEGS_RUN_BACK := "LEGS_RUN_BACK"
const LEGS_WALK := "LEGS_WALK"
const LEGS_WALK_BACK := "LEGS_WALK_BACK"
const LEGS_CROUCH_WALK := "LEGS_CROUCH_WALK"
const LEGS_CROUCH_BACK := "LEGS_CROUCH_BACK"
const LEGS_CROUCHED_IDLE := "LEGS_CROUCHED_IDLE"
const TORSO_PISTOL_STAND := "TORSO_PISTOL_STAND"
const TORSO_PISTOL_ATTACK := "TORSO_PISTOL_ATTACK"
const BOTH_DEATH_DEFAULT := "BOTH_DEATH_DEFAULT"

const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")

## A complete character's death clips, in animation.cfg order.
const DEATH_CLIPS: Array[String] = [
	"BOTH_DEATH_DEFAULT", "BOTH_DEAD_DEFAULT", "BOTH_DEATH_HEAD", "BOTH_DEAD_HEAD",
	"BOTH_DEATH_ARM_L", "BOTH_DEAD_ARM_L", "BOTH_DEATH_ARM_R", "BOTH_DEAD_ARM_R",
	"BOTH_DEATH_CHEST", "BOTH_DEAD_CHEST", "BOTH_DEATH_STOMACH", "BOTH_DEAD_STOMACH",
	"BOTH_DEATH_LEG_L", "BOTH_DEAD_LEG_L", "BOTH_DEATH_LEG_R", "BOTH_DEAD_LEG_R",
	"BOTH_FALL_BACK", "BOTH_DEATH_LAND", "BOTH_FALL", "BOTH_DEAD_LAND",
]

const PHASE_ALIVE := ""
const PHASE_DYING := "dying"
## A fall-off clip is playing, or holding its last frame until the landing.
const PHASE_FALLING := "falling"
const PHASE_LANDING := "landing"
## The one-frame BOTH_DEAD_* hold, or the death clip's last frame.
const PHASE_HELD := "held"

const _LOWER_REQUIRED: Array[String] = [
	LEGS_IDLE,
	LEGS_RUN,
	LEGS_RUN_BACK,
	LEGS_WALK,
	LEGS_WALK_BACK,
	LEGS_CROUCH_WALK,
	LEGS_CROUCH_BACK,
	LEGS_CROUCHED_IDLE,
	BOTH_DEATH_DEFAULT,
]
const _UPPER_REQUIRED: Array[String] = [
	TORSO_PISTOL_STAND,
	TORSO_PISTOL_ATTACK,
	BOTH_DEATH_DEFAULT,
]

var lower_clip: String = ""
var upper_clip: String = ""
var dead: bool = false
var status: String = "unconfigured"
## AnimationConfig id, -1 while alive; BOTH_DEATH_LAND once a fall-off lands.
var death_anim: int = -1
var dead_phase: String = PHASE_ALIVE

var _lower_clips: Dictionary = {}
var _upper_clips: Dictionary = {}
var _lower_elapsed_ms: int = 0
var _upper_elapsed_ms: int = 0
var _configured: bool = false


func configure(lower_clips: Array, upper_clips: Array) -> bool:
	var prepared_lower := _prepare_clips(lower_clips)
	if prepared_lower.is_empty():
		status = "invalid lower clip metadata"
		return false
	var prepared_upper := _prepare_clips(upper_clips)
	if prepared_upper.is_empty():
		status = "invalid upper clip metadata"
		return false
	for clip_name in _LOWER_REQUIRED:
		if not prepared_lower.has(clip_name):
			status = "missing lower clip: %s" % clip_name
			return false
	for clip_name in _UPPER_REQUIRED:
		if not prepared_upper.has(clip_name):
			status = "missing upper clip: %s" % clip_name
			return false
	_lower_clips = prepared_lower
	_upper_clips = prepared_upper
	_configured = true
	reset_view()
	return true


## For the first-person legs: same clock and clip selection, no upper model required.
func configure_lower_only(lower_clips: Array) -> bool:
	var prepared_lower := _prepare_clips(lower_clips)
	if prepared_lower.is_empty():
		status = "invalid lower clip metadata"
		return false
	for clip_name in _LOWER_REQUIRED:
		if not prepared_lower.has(clip_name):
			status = "missing lower clip: %s" % clip_name
			return false
	_lower_clips = prepared_lower
	_upper_clips = {}
	_configured = true
	reset_view()
	return true


func reset_view() -> void:
	dead = false
	death_anim = -1
	dead_phase = PHASE_ALIVE
	_lower_elapsed_ms = 0
	_upper_elapsed_ms = 0
	if not _configured:
		lower_clip = ""
		upper_clip = ""
		status = "unconfigured"
		return
	lower_clip = LEGS_IDLE
	upper_clip = TORSO_PISTOL_STAND
	status = "ready"


func set_motion(moving: bool, crouched: bool, walking: bool = false, backwards: bool = false) -> void:
	if not _configured or dead:
		return
	var requested := LEGS_IDLE
	if crouched:
		if moving:
			requested = LEGS_CROUCH_BACK if backwards else LEGS_CROUCH_WALK
		else:
			requested = LEGS_CROUCHED_IDLE
	elif moving:
		if walking:
			requested = LEGS_WALK_BACK if backwards else LEGS_WALK
		else:
			requested = LEGS_RUN_BACK if backwards else LEGS_RUN
	_set_lower_clip(requested)


func show_shot() -> void:
	if not _configured or dead:
		return
	upper_clip = TORSO_PISTOL_ATTACK
	_upper_elapsed_ms = 0


## Starts `elapsed_ms` into the clip, so a late joiner's corpse is where everyone else's
## is. A missing clip or a non-death id plays BOTH_DEATH_DEFAULT; a `BOTH_DEAD_*` id goes
## straight to that hold. A corpse never restarts its clip.
func show_death(anim: int = AnimConfig.BOTH_DEATH_DEFAULT, elapsed_ms: int = 0) -> void:
	if not _configured or dead:
		return
	dead = true
	var base := anim & ~AnimConfig.ANIM_TOGGLEBIT
	if _is_hold(base):
		death_anim = base
		_enter_hold(base)
		return
	if DeathAnimRule.death_sound_index(base) < 0 or not _has_death_clip(AnimConfig.anim_name(base)):
		base = AnimConfig.BOTH_DEATH_DEFAULT
	death_anim = base
	var falling := base == AnimConfig.BOTH_FALL or base == AnimConfig.BOTH_FALL_BACK
	dead_phase = PHASE_FALLING if falling else PHASE_DYING
	_start_dead_clip(AnimConfig.anim_name(base), elapsed_ms)


## The fall-off body hit the ground (cg_players.c). False when it is not falling. Without
## the landing clip it goes straight to the hold, or keeps the fall's last frame.
func show_landing(elapsed_ms: int = 0) -> bool:
	if not _configured or dead_phase != PHASE_FALLING:
		return false
	death_anim = AnimConfig.BOTH_DEATH_LAND
	if not _has_death_clip("BOTH_DEATH_LAND"):
		_enter_hold(AnimConfig.BOTH_DEAD_LAND)
		return true
	dead_phase = PHASE_LANDING
	_start_dead_clip("BOTH_DEATH_LAND", elapsed_ms)
	return true


## Both parts, or only the lower one for a lower-only profile.
func has_clip(clip_name: String) -> bool:
	return _configured and _has_death_clip(clip_name)


func missing_death_clips() -> Array[String]:
	var missing: Array[String] = []
	if not _configured:
		return missing
	for clip_name: String in DEATH_CLIPS:
		if not _has_death_clip(clip_name):
			missing.append(clip_name)
	return missing


func advance_visual(elapsed_ms: int) -> void:
	if not _configured:
		return
	var elapsed := maxi(elapsed_ms, 0)
	if elapsed == 0:
		return
	_lower_elapsed_ms += elapsed
	_upper_elapsed_ms += elapsed
	if dead:
		_update_dead_phase()
		return
	if upper_clip == TORSO_PISTOL_ATTACK:
		var attack: Dictionary = _upper_clips[TORSO_PISTOL_ATTACK]
		if _upper_elapsed_ms >= _clip_duration_ms(attack):
			upper_clip = TORSO_PISTOL_STAND
			_upper_elapsed_ms = 0


func get_frames() -> Vector2:
	if not _configured:
		return Vector2.ZERO
	return Vector2(_diagnostic_frame(get_lower_sample()), _diagnostic_frame(get_upper_sample()))


func get_lower_sample() -> Vector3:
	if not _configured:
		return Vector3.ZERO
	if dead_phase == PHASE_LANDING:
		return _sample_landing(_lower_clips[lower_clip], _lower_elapsed_ms)
	return _sample_frames(_lower_clips[lower_clip], _lower_elapsed_ms)


func get_upper_sample() -> Vector3:
	if not _configured or _upper_clips.is_empty():
		return Vector3.ZERO
	if dead_phase == PHASE_LANDING:
		return _sample_landing(_upper_clips[upper_clip], _upper_elapsed_ms)
	return _sample_frames(_upper_clips[upper_clip], _upper_elapsed_ms)


func _has_death_clip(clip_name: String) -> bool:
	if not _lower_clips.has(clip_name):
		return false
	return _upper_clips.is_empty() or _upper_clips.has(clip_name)


static func _is_hold(anim: int) -> bool:
	return anim == AnimConfig.BOTH_DEAD_LAND or (anim >= AnimConfig.BOTH_DEAD_DEFAULT and anim <= AnimConfig.BOTH_DEAD_LEG_R and anim % 2 == 1)


func _start_dead_clip(clip_name: String, elapsed_ms: int) -> void:
	lower_clip = clip_name
	if not _upper_clips.is_empty():
		upper_clip = clip_name
	_lower_elapsed_ms = maxi(elapsed_ms, 0)
	_upper_elapsed_ms = _lower_elapsed_ms
	_update_dead_phase()


## A fall clip keeps its last frame: only the landing ends it.
func _update_dead_phase() -> void:
	if dead_phase != PHASE_DYING and dead_phase != PHASE_LANDING:
		return
	var clip: Dictionary = _lower_clips[lower_clip]
	if _lower_elapsed_ms < _clip_duration_ms(clip):
		return
	_enter_hold(DeathAnimRule.dead_hold_anim(death_anim))


## Without the hold clip, the death clip showing stays on its last frame (what the hold
## is authored to be); with no death showing, the default death's last frame.
func _enter_hold(hold_anim: int) -> void:
	dead_phase = PHASE_HELD
	var hold_name := AnimConfig.anim_name(hold_anim)
	if _has_death_clip(hold_name):
		lower_clip = hold_name
		if not _upper_clips.is_empty():
			upper_clip = hold_name
		_lower_elapsed_ms = 0
		_upper_elapsed_ms = 0
	elif not lower_clip.begins_with("BOTH_"):
		lower_clip = BOTH_DEATH_DEFAULT
		if not _upper_clips.is_empty():
			upper_clip = BOTH_DEATH_DEFAULT
		var clip: Dictionary = _lower_clips[BOTH_DEATH_DEFAULT]
		_lower_elapsed_ms = _clip_duration_ms(clip) * 2
		_upper_elapsed_ms = _lower_elapsed_ms


func _set_lower_clip(requested: String) -> void:
	if requested == lower_clip:
		return
	lower_clip = requested
	_lower_elapsed_ms = 0


func _prepare_clips(source: Array) -> Dictionary:
	var prepared: Dictionary = {}
	for value in source:
		if not value is Dictionary:
			return {}
		var clip: Dictionary = value
		if not _valid_clip(clip):
			return {}
		var clip_name: String = clip["name"]
		if prepared.has(clip_name):
			return {}
		prepared[clip_name] = {
			"name": clip_name,
			"first_frame": int(clip["first_frame"]),
			"num_frames": int(clip["num_frames"]),
			"loop_frames": int(clip["loop_frames"]),
			"fps": int(clip["fps"]),
			"reverse": bool(clip.get("reverse", false)),
		}
	return prepared


func _valid_clip(clip: Dictionary) -> bool:
	for field in ["name", "first_frame", "num_frames", "loop_frames", "fps"]:
		if not clip.has(field):
			return false
	if not clip["name"] is String or String(clip["name"]).is_empty():
		return false
	for field in ["first_frame", "num_frames", "loop_frames", "fps"]:
		if not _is_integral_number(clip[field]):
			return false
	if int(clip["first_frame"]) < 0 or int(clip["num_frames"]) <= 0:
		return false
	if int(clip["loop_frames"]) < 0 or int(clip["loop_frames"]) > int(clip["num_frames"]):
		return false
	if int(clip["fps"]) <= 0 or int(clip["fps"]) > 1000:
		return false
	if clip.has("reverse") and not clip["reverse"] is bool:
		return false
	return true


func _is_integral_number(value: Variant) -> bool:
	if value is int:
		return true
	if not value is float:
		return false
	var number := float(value)
	return is_finite(number) and number == floor(number)


func _clip_duration_ms(clip: Dictionary) -> int:
	return int(clip["num_frames"]) * _frame_lerp_ms(clip)


func _frame_lerp_ms(clip: Dictionary) -> int:
	# CG_ParseAnimationFile stores the integer result of 1000 / fps in animation_t.
	return 1000 / int(clip["fps"])


func _sample_frames(clip: Dictionary, elapsed_ms: int) -> Vector3:
	var frame_lerp_ms := _frame_lerp_ms(clip)
	var count := int(clip["num_frames"])
	var loop_count := int(clip["loop_frames"])
	var sequence_start := count - 1 if bool(clip["reverse"]) else 0
	var first_frame := int(clip["first_frame"]) + sequence_start
	# animationTime is frameTime + initialLerp in CG_SetLerpFrameAnimation. The prior
	# clip's frame is unknown, so that first interval holds the new clip's first frame.
	if elapsed_ms < frame_lerp_ms or count == 1:
		return Vector3(first_frame, first_frame, 0.0)
	var position := float(elapsed_ms - frame_lerp_ms) / float(frame_lerp_ms)
	var from_index := int(floor(position))
	var alpha := position - float(from_index)
	if loop_count > 0:
		if from_index >= count:
			from_index = count - loop_count + ((from_index - count) % loop_count)
	else:
		from_index = mini(from_index, count - 1)
		if from_index == count - 1:
			alpha = 0.0
	var to_index := from_index + 1
	if to_index >= count:
		to_index = count - loop_count if loop_count > 0 else count - 1
	var from_frame := int(clip["first_frame"]) + _sequence_offset(from_index, count, bool(clip["reverse"]))
	var to_frame := int(clip["first_frame"]) + _sequence_offset(to_index, count, bool(clip["reverse"]))
	return Vector3(from_frame, to_frame, alpha)


## cg_players.c plays the landing with no initial lerp: frame = deltaTime / frameLerp,
## clamped to the last frame.
func _sample_landing(clip: Dictionary, elapsed_ms: int) -> Vector3:
	var frame_lerp_ms := _frame_lerp_ms(clip)
	var count := int(clip["num_frames"])
	var first_frame := int(clip["first_frame"])
	var position := float(maxi(elapsed_ms, 0)) / float(frame_lerp_ms)
	if position >= float(count - 1):
		return Vector3(first_frame + count - 1, first_frame + count - 1, 0.0)
	var from_index := int(floor(position))
	return Vector3(first_frame + from_index, first_frame + from_index + 1, position - float(from_index))


func _sequence_offset(index: int, count: int, reverse: bool) -> int:
	return count - 1 - index if reverse else index


func _diagnostic_frame(sample: Vector3) -> float:
	# A scalar cannot encode a nonadjacent loop edge. Hold its from-frame in this
	# compatibility view; renderers use get_*_sample() to blend the true edge.
	if absi(int(sample.y) - int(sample.x)) > 1:
		return sample.x
	return lerpf(sample.x, sample.y, sample.z)
