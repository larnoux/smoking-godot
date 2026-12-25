# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived domain logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_hit.c:552-699 (G_ParseAnimationFile),
# code/cgame/cg_players.c:291-472 (CG_ParseAnimationFile),
# code/game/bg_public.h:969-1113 (animNumber_t, animation_t, ANIM_TOGGLEBIT).
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends RefCounted
## The timing table of one `animation.cfg`, parsed as `G_ParseAnimationFile` does, and the
## one home of the player animation ids (`animNumber_t`).
## Optional `footsteps`, `headoffset`, `sex`, then MAX_ANIMATIONS lines of `first frame,
## frame count, looping frames, fps`; a negative count plays backwards, fps 0 reads as 1.
## Smokin' Guns compiles out Quake 3's legs-frame offset (`#ifndef SMOKINGUNS` in cgame,
## commented out in game): legs clips address the lower model's frames 472 and up as written.
## LEGS_RUN_SLIDE is never read: the client copies LEGS_RUN into it, the server leaves it
## zero, so `G_RunLerpFrame` returns early and a diagonal run freezes the server's legs
## frame. `parse()` defaults to the server table.

# ---BOTH--- #
const BOTH_DEATH_DEFAULT := 0
const BOTH_DEAD_DEFAULT := 1
const BOTH_DEATH_HEAD := 2
const BOTH_DEAD_HEAD := 3
const BOTH_DEATH_ARM_L := 4
const BOTH_DEAD_ARM_L := 5
const BOTH_DEATH_ARM_R := 6
const BOTH_DEAD_ARM_R := 7
const BOTH_DEATH_CHEST := 8
const BOTH_DEAD_CHEST := 9
const BOTH_DEATH_STOMACH := 10
const BOTH_DEAD_STOMACH := 11
const BOTH_DEATH_LEG_L := 12
const BOTH_DEAD_LEG_L := 13
const BOTH_DEATH_LEG_R := 14
const BOTH_DEAD_LEG_R := 15
const BOTH_FALL_BACK := 16
const BOTH_DEATH_LAND := 17
const BOTH_FALL := 18
const BOTH_DEAD_LAND := 19
const BOTH_JUMP := 20
const BOTH_LAND := 21
const BOTH_LADDER := 22
const BOTH_LADDER_STAND := 23
# ---TORSO--- #
const TORSO_HOLSTERED := 24
const TORSO_KNIFE_STAND := 25
const TORSO_KNIFE_ATTACK := 26
const TORSO_THROW := 27
const TORSO_PISTOL_STAND := 28
const TORSO_PISTOL_ATTACK := 29
const TORSO_PISTOL_RELOAD := 30
const TORSO_PISTOLS_STAND := 31
const TORSO_PISTOLS_ATTACK := 32
const TORSO_RIFLE_STAND := 33
const TORSO_RIFLE_ATTACK := 34
const TORSO_RIFLE_RELOAD := 35
const TORSO_GATLING_STAND := 36
const TORSO_GATLING_FIRE := 37
const TORSO_GATLING_RELOAD := 38
const TORSO_PISTOL_DROP := 39
const TORSO_PISTOL_RAISE := 40
const TORSO_RIFLE_DROP := 41
const TORSO_RIFLE_RAISE := 42
const TORSO_TAUNT := 43
const TORSO_TAUNT_PISTOL := 44
# ---LEGS--- #
const LEGS_WALK := 45
const LEGS_WALK_BACK := 46
const LEGS_TURN := 47
const LEGS_RUN := 48
const LEGS_RUN_BACK := 49
const LEGS_SLIDE_LEFT := 50
const LEGS_SLIDE_RIGHT := 51
const LEGS_IDLE := 52
const LEGS_CROUCH_WALK := 53
const LEGS_CROUCH_BACK := 54
const LEGS_CROUCHED_IDLE := 55
const LEGS_SWIM := 56
## Number of clips read from the file.
const MAX_ANIMATIONS := 57
## Not in the file; the client copies LEGS_RUN into it.
const LEGS_RUN_SLIDE := 57
const MAX_TOTAL_ANIMATIONS := 58

## Flipped every time pmove restarts an animation, so a restart of the same clip
## is visible to the lerp frame.
const ANIM_TOGGLEBIT := 128

const GENDER_MALE := 0
const GENDER_FEMALE := 1
const GENDER_NEUTER := 2

## The enum names, indexed by animation id.
const NAMES: PackedStringArray = [
	"BOTH_DEATH_DEFAULT", "BOTH_DEAD_DEFAULT", "BOTH_DEATH_HEAD", "BOTH_DEAD_HEAD",
	"BOTH_DEATH_ARM_L", "BOTH_DEAD_ARM_L", "BOTH_DEATH_ARM_R", "BOTH_DEAD_ARM_R",
	"BOTH_DEATH_CHEST", "BOTH_DEAD_CHEST", "BOTH_DEATH_STOMACH", "BOTH_DEAD_STOMACH",
	"BOTH_DEATH_LEG_L", "BOTH_DEAD_LEG_L", "BOTH_DEATH_LEG_R", "BOTH_DEAD_LEG_R",
	"BOTH_FALL_BACK", "BOTH_DEATH_LAND", "BOTH_FALL", "BOTH_DEAD_LAND",
	"BOTH_JUMP", "BOTH_LAND", "BOTH_LADDER", "BOTH_LADDER_STAND",
	"TORSO_HOLSTERED", "TORSO_KNIFE_STAND", "TORSO_KNIFE_ATTACK", "TORSO_THROW",
	"TORSO_PISTOL_STAND", "TORSO_PISTOL_ATTACK", "TORSO_PISTOL_RELOAD",
	"TORSO_PISTOLS_STAND", "TORSO_PISTOLS_ATTACK",
	"TORSO_RIFLE_STAND", "TORSO_RIFLE_ATTACK", "TORSO_RIFLE_RELOAD",
	"TORSO_GATLING_STAND", "TORSO_GATLING_FIRE", "TORSO_GATLING_RELOAD",
	"TORSO_PISTOL_DROP", "TORSO_PISTOL_RAISE", "TORSO_RIFLE_DROP", "TORSO_RIFLE_RAISE",
	"TORSO_TAUNT", "TORSO_TAUNT_PISTOL",
	"LEGS_WALK", "LEGS_WALK_BACK", "LEGS_TURN", "LEGS_RUN", "LEGS_RUN_BACK",
	"LEGS_SLIDE_LEFT", "LEGS_SLIDE_RIGHT", "LEGS_IDLE",
	"LEGS_CROUCH_WALK", "LEGS_CROUCH_BACK", "LEGS_CROUCHED_IDLE", "LEGS_SWIM",
	"LEGS_RUN_SLIDE",
]

const SCRIPT_PATH := "res://scripts/domain/characters/animation_config.gd"

## False until a parse succeeded; `error` then says why.
var ok: bool = false
var error: String = ""
## Tokens the optional-key loop did not recognise (the original prints them).
var warnings: PackedStringArray = PackedStringArray()

## `sex` as written (empty when absent) and the cgame reading of it.
var sex: String = ""
var gender: int = GENDER_MALE
## `footsteps` as written. Smokin' Guns ignores its value (always normal).
var footsteps: String = ""
var head_offset: Vector3 = Vector3.ZERO

# animation_t, indexed by animation id.
var first_frame: PackedInt32Array = PackedInt32Array()
var num_frames: PackedInt32Array = PackedInt32Array()
var loop_frames: PackedInt32Array = PackedInt32Array()
var frame_lerp: PackedInt32Array = PackedInt32Array()
var initial_lerp: PackedInt32Array = PackedInt32Array()
var reversed: PackedByteArray = PackedByteArray()


func _init() -> void:
	first_frame.resize(MAX_TOTAL_ANIMATIONS)
	num_frames.resize(MAX_TOTAL_ANIMATIONS)
	loop_frames.resize(MAX_TOTAL_ANIMATIONS)
	frame_lerp.resize(MAX_TOTAL_ANIMATIONS)
	initial_lerp.resize(MAX_TOTAL_ANIMATIONS)
	reversed.resize(MAX_TOTAL_ANIMATIONS)


## Parses `animation.cfg` text. Always returns a config; check `ok`.
static func parse(text: String, for_client: bool = false) -> RefCounted:
	var config: RefCounted = load(SCRIPT_PATH).new()
	config._parse(text, for_client)
	return config


static func anim_name(anim: int) -> String:
	var base := anim & ~ANIM_TOGGLEBIT
	if base < 0 or base >= NAMES.size():
		return "ANIM_%d" % anim
	return NAMES[base]


## The id for an enum name, -1 when unknown.
static func anim_id(anim_name_text: String) -> int:
	return NAMES.find(anim_name_text)


## Diagnostic view of one clip. Allocates; not for per-tick use.
func timing(anim: int) -> Dictionary:
	var base := anim & ~ANIM_TOGGLEBIT
	return {
		"name": anim_name(base),
		"first_frame": first_frame[base],
		"num_frames": num_frames[base],
		"loop_frames": loop_frames[base],
		"frame_lerp": frame_lerp[base],
		"initial_lerp": initial_lerp[base],
		"reversed": reversed[base] != 0,
	}


## Duration of a non-looping clip in ms, frame count times frame lerp.
func clip_length_ms(anim: int) -> int:
	var base := anim & ~ANIM_TOGGLEBIT
	return num_frames[base] * frame_lerp[base]


func _parse(text: String, for_client: bool) -> void:
	var cursor := PackedInt32Array([0])
	# Optional parameters, then the first number starts the table.
	while true:
		var before := cursor[0]
		var token := _com_parse(text, cursor)
		if token.is_empty():
			# COM_Parse never returns NULL, so the original loops forever here.
			error = "no animation table"
			return
		var lowered := token.to_lower()
		if lowered == "footsteps":
			footsteps = _com_parse(text, cursor)
			continue
		if lowered == "headoffset":
			for axis in 3:
				head_offset[axis] = _atof(_com_parse(text, cursor))
			continue
		if lowered == "sex":
			sex = _com_parse(text, cursor)
			var initial := sex.left(1)
			if initial == "f" or initial == "F":
				gender = GENDER_FEMALE
			elif initial == "n" or initial == "N":
				gender = GENDER_NEUTER
			else:
				gender = GENDER_MALE
			continue
		var code := token.unicode_at(0)
		if code >= 48 and code <= 57:
			cursor[0] = before
			break
		warnings.append(token)
	for i in MAX_ANIMATIONS:
		var token := _com_parse(text, cursor)
		if token.is_empty():
			error = "animation table ends at entry %d of %d" % [i, MAX_ANIMATIONS]
			return
		first_frame[i] = _atoi(token)
		token = _com_parse(text, cursor)
		if token.is_empty():
			error = "entry %d has no frame count" % i
			return
		var count := _atoi(token)
		reversed[i] = 0
		if count < 0:
			count = -count
			reversed[i] = 1
		num_frames[i] = count
		token = _com_parse(text, cursor)
		if token.is_empty():
			error = "entry %d has no looping frames" % i
			return
		loop_frames[i] = _atoi(token)
		token = _com_parse(text, cursor)
		if token.is_empty():
			error = "entry %d has no fps" % i
			return
		var fps := _atof(token)
		if fps == 0.0:
			fps = 1.0
		# `animation_t.frameLerp` is an int: the float quotient is truncated.
		frame_lerp[i] = int(1000.0 / fps)
		initial_lerp[i] = frame_lerp[i]
	if for_client:
		first_frame[LEGS_RUN_SLIDE] = first_frame[LEGS_RUN]
		num_frames[LEGS_RUN_SLIDE] = num_frames[LEGS_RUN]
		loop_frames[LEGS_RUN_SLIDE] = loop_frames[LEGS_RUN]
		frame_lerp[LEGS_RUN_SLIDE] = frame_lerp[LEGS_RUN]
		initial_lerp[LEGS_RUN_SLIDE] = initial_lerp[LEGS_RUN]
		reversed[LEGS_RUN_SLIDE] = reversed[LEGS_RUN]
	ok = true


## COM_Parse with line breaks allowed: skips whitespace, `//` and `/* */`
## comments, reads a quoted string or a run of characters above space.
static func _com_parse(text: String, cursor: PackedInt32Array) -> String:
	var length := text.length()
	var at := cursor[0]
	while true:
		while at < length and text.unicode_at(at) <= 32:
			at += 1
		if at >= length:
			cursor[0] = at
			return ""
		var c := text.unicode_at(at)
		if c == 47 and at + 1 < length and text.unicode_at(at + 1) == 47:
			while at < length and text.unicode_at(at) != 10:
				at += 1
			continue
		if c == 47 and at + 1 < length and text.unicode_at(at + 1) == 42:
			at += 2
			while at < length and not (text.unicode_at(at) == 42 and at + 1 < length and text.unicode_at(at + 1) == 47):
				at += 1
			at = mini(at + 2, length)
			continue
		break
	var start := at
	if text.unicode_at(at) == 34:
		at += 1
		start = at
		while at < length and text.unicode_at(at) != 34:
			at += 1
		var quoted := text.substr(start, at - start)
		cursor[0] = mini(at + 1, length)
		return quoted
	while at < length and text.unicode_at(at) > 32:
		at += 1
	cursor[0] = at
	return text.substr(start, at - start)


## C `atoi`: optional sign and leading digits, anything after ignored.
static func _atoi(token: String) -> int:
	var at := 0
	var negative := false
	if at < token.length() and (token[at] == "-" or token[at] == "+"):
		negative = token[at] == "-"
		at += 1
	var value := 0
	while at < token.length():
		var code := token.unicode_at(at)
		if code < 48 or code > 57:
			break
		value = value * 10 + (code - 48)
		at += 1
	return -value if negative else value


## C `atof` on the leading numeric prefix.
static func _atof(token: String) -> float:
	var at := 0
	var length := token.length()
	if at < length and (token[at] == "-" or token[at] == "+"):
		at += 1
	var digits := 0
	while at < length and token.unicode_at(at) >= 48 and token.unicode_at(at) <= 57:
		at += 1
		digits += 1
	if at < length and token[at] == ".":
		at += 1
		while at < length and token.unicode_at(at) >= 48 and token.unicode_at(at) <= 57:
			at += 1
			digits += 1
	if digits == 0:
		return 0.0
	if at < length and (token[at] == "e" or token[at] == "E"):
		var exponent_at := at + 1
		if exponent_at < length and (token[exponent_at] == "-" or token[exponent_at] == "+"):
			exponent_at += 1
		var exponent_digits := 0
		while exponent_at < length and token.unicode_at(exponent_at) >= 48 and token.unicode_at(exponent_at) <= 57:
			exponent_at += 1
			exponent_digits += 1
		if exponent_digits > 0:
			at = exponent_at
	return token.substr(0, at).to_float()
