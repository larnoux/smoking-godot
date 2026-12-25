# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived domain logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_client.c:662-884 (BodySink, CopyToBodyQue),
# code/game/g_local.h BODY_QUEUE_SIZE.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends RefCounted
## The eight left-behind bodies as a ring (CopyToBodyQue, BodySink); every client runs its
## own from the replicated deaths and respawns, and they agree. A body is admitted when its
## player respawns, not when they die. BodySink thinks on the 50 ms grid from 4000 ms after
## admission: nothing before 10000 ms, one unit lower each think through 15000 ms (101 in
## all), unlinked at the first think past 15000 ms. Duel bodies never sink. In round modes
## every body from an earlier round goes at the next think after the round changes.

const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")

const BODY_QUEUE_SIZE := 8
const SINK_START_MS := 10000
const SINK_STEP_MS := 50
const SINK_UNITS_PER_STEP := 1.0
## BodySink unlinks once `level.time - timestamp > 15000`.
const REMOVE_AFTER_MS := 15000
## From 10000 ms through 15000 ms inclusive.
const MAX_SINK_STEPS := 101
## The first think with elapsed > REMOVE_AFTER_MS.
const REMOVED_AT_MS := REMOVE_AFTER_MS + SINK_STEP_MS

## Duel: bodies never sink or expire; only `clear` removes them.
var no_sink: bool = false

var _records: Array = []
var _admitted_ms: PackedInt64Array = PackedInt64Array()
var _rounds: PackedInt64Array = PackedInt64Array()
var _present: PackedByteArray = PackedByteArray()
var _next: int = 0


func _init(duel_no_sink: bool = false) -> void:
	no_sink = duel_no_sink
	_records.resize(BODY_QUEUE_SIZE)
	_admitted_ms.resize(BODY_QUEUE_SIZE)
	_rounds.resize(BODY_QUEUE_SIZE)
	_present.resize(BODY_QUEUE_SIZE)


## `now_ms` is the respawn time. `evicted` is the slot's previous record if still present.
## `round_id` is g_round or the duel session, 0 outside round modes. The caller skips a
## body in a CONTENTS_NODROP area, as CopyToBodyQue does.
func admit(death_record: RefCounted, now_ms: int, round_id: int = 0) -> Dictionary:
	var slot := _next
	_next = (_next + 1) % BODY_QUEUE_SIZE
	var evicted: RefCounted = null
	if _present[slot] != 0 and is_present(slot, now_ms):
		evicted = _records[slot]
	_records[slot] = death_record
	_admitted_ms[slot] = now_ms
	_rounds[slot] = round_id
	_present[slot] = 1
	return {"slot": slot, "evicted": evicted}


func next_slot() -> int:
	return _next


func record_at(slot: int) -> RefCounted:
	if slot < 0 or slot >= BODY_QUEUE_SIZE or _present[slot] == 0:
		return null
	return _records[slot]


func admitted_ms(slot: int) -> int:
	return int(_admitted_ms[slot])


## `body->angle`.
func round_of(slot: int) -> int:
	return int(_rounds[slot])


func is_present(slot: int, now_ms: int) -> bool:
	if slot < 0 or slot >= BODY_QUEUE_SIZE or _present[slot] == 0:
		return false
	if no_sink:
		return true
	return now_ms - int(_admitted_ms[slot]) < REMOVED_AT_MS


## Quake units.
func sink_offset(slot: int, now_ms: int) -> float:
	if not is_present(slot, now_ms) or no_sink:
		return 0.0
	var elapsed := now_ms - int(_admitted_ms[slot])
	if elapsed < SINK_START_MS:
		return 0.0
	@warning_ignore("integer_division")
	var steps := mini((elapsed - SINK_START_MS) / SINK_STEP_MS + 1, MAX_SINK_STEPS)
	return float(steps) * SINK_UNITS_PER_STEP


## -1 for an empty slot.
func hold_anim(slot: int) -> int:
	var record := record_at(slot)
	if record == null:
		return -1
	return DeathAnimRule.dead_hold_anim(int(record.death_anim))


## BodySink does this at the body's next think, within 50 ms.
func begin_round(round_id: int) -> void:
	for slot in BODY_QUEUE_SIZE:
		if _present[slot] != 0 and int(_rounds[slot]) < round_id:
			_forget(slot)


func clear() -> void:
	for slot in BODY_QUEUE_SIZE:
		_forget(slot)
	_next = 0


## Releases expired records; presence does not depend on calling this.
func expire(now_ms: int) -> void:
	for slot in BODY_QUEUE_SIZE:
		if _present[slot] != 0 and not is_present(slot, now_ms):
			_forget(slot)


func _forget(slot: int) -> void:
	_present[slot] = 0
	_records[slot] = null
