# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1 (ioquake3), commit
# 633725a6276cf2ab1be878d37fde0c953e79668a.
#   code/game/g_target.c:173-256   SP_target_speaker / Use_Target_Speaker
#   code/cgame/cg_ents.c:150-163   CG_EntityEffects, the ET_SPEAKER loop
#   code/cgame/cg_ents.c:225-244   CG_Speaker, the auto-trigger schedule
#   code/cgame/cg_event.c:1682-1748 EV_GENERAL_SOUND / EV_GLOBAL_SOUND
#   code/qcommon/msg.c:833-870     the entityState field widths
#   code/qcommon/q_shared.h:693-694 random() and crandom()
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2005-2012 Smokin' Guns.
# GNU General Public License version 2 or (at your option) later.
extends RefCounted
## What a `target_speaker` does, as arithmetic over its authored fields: what it plays,
## whether it loops, whether it fires on its own and how often. Looping and auto-firing
## are decided by the client from the entity state; only the use path raises an event.
## Origins in Q3 units, times in milliseconds. The traps (the auto gate, the 8-bit
## variance, what "global" does not mean) are in the design document.

## `target_speaker` spawnflags, g_target.c:173.
const LOOPED_ON := 1
const LOOPED_OFF := 2
## Sets `SVF_BROADCAST`, a networking property: the automatic arms still attenuate.
const GLOBAL := 4
const ACTIVATOR := 8

## `{ NETF(clientNum), 8 }` and `{ NETF(frame), 16 }`, msg.c:840 and 870.
const CLIENT_NUM_MASK := 0xff
const FRAME_MASK := 0xffff

## A record's headline, chosen in the order the original resolves them; a speaker can be
## more than one, and the booleans beside it are the truth.
const KIND_LOOP := &"loop"
const KIND_AUTO := &"auto"
const KIND_TRIGGERED := &"triggered"
const KIND_SILENT := &"silent"

const CLASSNAME := "target_speaker"


## The `noise` field as a lookup key: `.wav` appended by the case-sensitive raw test of
## g_target.c:227-231, then separators forward and case folded, as the original's
## filesystem resolves it. A leading `*` (per-player sound) is kept.
static func normalise_noise(raw: String) -> String:
	var value := raw.strip_edges()
	if value.is_empty():
		return ""
	if not value.contains(".wav"):
		value += ".wav"
	return value.replace("\\", "/").to_lower()


## A player-relative sound, which the original forces to spawnflag 8 (g_target.c:221-224).
static func is_player_relative(raw: String) -> bool:
	return raw.strip_edges().begins_with("*")


## `targeted` is whether anything in the map targets this `targetname`, which needs the
## whole entity list. `index` is the record's identity and its schedule's seed offset.
static func classify(fields: Dictionary, index: int, targeted: bool = false) -> Dictionary:
	var raw_noise := str(fields.get("noise", ""))
	var spawnflags := int(str(fields.get("spawnflags", "0")).to_int())
	if is_player_relative(raw_noise):
		spawnflags |= ACTIVATOR
	var wait := float(str(fields.get("wait", "0")).to_float())
	var random := float(str(fields.get("random", "0")).to_float())
	# Written at g_target.c:235-236 and truncated to their wire widths on every server,
	# listen or remote: a `random` above 25.5 reaches the client changed.
	var frame := int(wait * 10.0) & FRAME_MASK
	var client_num := int(random * 10.0) & CLIENT_NUM_MASK
	var loops := (spawnflags & LOOPED_ON) != 0
	var auto := client_num != 0
	var record := {
		"index": index,
		"noise": normalise_noise(raw_noise),
		"raw_noise": raw_noise,
		"origin": _source_vector(str(fields.get("origin", "0 0 0"))),
		"targetname": str(fields.get("targetname", "")),
		"spawnflags": spawnflags,
		"wait": wait,
		"random": random,
		"frame": frame,
		"client_num": client_num,
		# Spawnflag 1 sets `s.loopSound` in `SP_target_speaker` (g_target.c:242-244).
		"loops_at_spawn": loops,
		# Spawnflags 1 or 2 make `Use_Target_Speaker` toggle the loop instead of playing
		# a one-shot (g_target.c:186).
		"toggles_on_use": (spawnflags & (LOOPED_ON | LOOPED_OFF)) != 0,
		# `CG_Speaker` gates on `clientNum`, not `frame` (cg_ents.c:231): a `wait` with no
		# `random` never fires.
		"auto_fires": auto,
		"targeted": targeted,
		# Networking only; only the triggered arm's `EV_GLOBAL_SOUND` plays unattenuated.
		"broadcast": (spawnflags & GLOBAL) != 0,
		"activator": (spawnflags & ACTIVATOR) != 0,
		# The authored `random` differs from the byte the client receives.
		"variance_truncated": int(random * 10.0) > CLIENT_NUM_MASK,
	}
	record["kind"] = _kind(record)
	return record


static func _kind(record: Dictionary) -> StringName:
	if bool(record["loops_at_spawn"]):
		return KIND_LOOP
	if bool(record["auto_fires"]):
		return KIND_AUTO
	if bool(record["targeted"]):
		return KIND_TRIGGERED
	return KIND_SILENT


## Every `targetname` something in `records` (`{index, fields}`) points at.
static func targeted_names(records: Array) -> Dictionary:
	var names := {}
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var fields: Dictionary = record.get("fields", {})
		var target := str(fields.get("target", ""))
		if not target.is_empty():
			names[target] = true
	return names


static func from_entity_records(records: Array) -> Array[Dictionary]:
	var names := targeted_names(records)
	var speakers: Array[Dictionary] = []
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var fields: Dictionary = record.get("fields", {})
		if str(fields.get("classname", "")).to_lower() != CLASSNAME:
			continue
		var targetname := str(fields.get("targetname", ""))
		var targeted := not targetname.is_empty() and names.has(targetname)
		speakers.append(classify(fields, int(record.get("index", speakers.size())), targeted))
	return speakers


## `frame * 100 + clientNum * 100 * crandom()` (cg_ents.c:243); `unit` is the `crandom()`
## draw in [-1, 1]. May be negative, and is not clamped: the original then fires again
## on the next frame.
static func fire_interval_ms(record: Dictionary, unit: float) -> int:
	return int(record["frame"]) * 100 + int(round(int(record["client_num"]) * 100.0 * unit))


## Player-relative sounds are excluded: they have no file of their own.
static func required_sounds(records: Array) -> PackedStringArray:
	var seen := {}
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null or is_player_relative(str(record.get("raw_noise", ""))):
			continue
		var noise := str(record.get("noise", ""))
		if not noise.is_empty():
			seen[noise] = true
	var sounds := PackedStringArray()
	for noise: String in seen:
		sounds.append(noise)
	sounds.sort()
	return sounds


static func census(records: Array) -> Dictionary:
	var counts := {KIND_LOOP: 0, KIND_AUTO: 0, KIND_TRIGGERED: 0, KIND_SILENT: 0}
	var broadcast := 0
	var activator := 0
	var truncated := 0
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var kind: StringName = record.get("kind", KIND_SILENT)
		counts[kind] = int(counts.get(kind, 0)) + 1
		if bool(record.get("broadcast", false)):
			broadcast += 1
		if bool(record.get("activator", false)):
			activator += 1
		if bool(record.get("variance_truncated", false)):
			truncated += 1
	return {
		"total": records.size(),
		"loop": counts[KIND_LOOP],
		"auto": counts[KIND_AUTO],
		"triggered": counts[KIND_TRIGGERED],
		"silent": counts[KIND_SILENT],
		"broadcast": broadcast,
		"activator": activator,
		"variance_truncated": truncated,
	}


## `"x y z"`. The reader's own parser is outside what the domain layer may import.
static func _source_vector(text: String) -> Vector3:
	var parts := text.split_floats(" ", false)
	if parts.size() < 3:
		return Vector3.ZERO
	return Vector3(parts[0], parts[1], parts[2])
