# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# game/g_unlagged.c:32-398 (G_ResetHistory to G_UnTimeShiftClient), based on Unlagged 2.01 code by Neil "haste" Toronto.
# Copyright (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
## Rewind other bodies for one shot, clamped to max_rewind_ticks. Interpolate origins only,
## taking the later pose and box. Restart history on teleport or respawn. Move only static
## physics copies since kinematic updates wait a step (godot_body_3d.cpp set_state).
extends RefCounted

const ViewClock = preload("res://scripts/gameplay/contracts/view_clock.gd")

const DEFAULT_MAX_REWIND_TICKS: int = 21
## The bound plus the two a lerp needs.
const HISTORY_TICKS: int = DEFAULT_MAX_REWIND_TICKS + 4
const TELEPORT_METRES: float = 4.0


class Record:
	extends RefCounted
	var tick: int = 0
	var life: int = 0
	var transform: Transform3D = Transform3D.IDENTITY
	## Null data when the body is not a single box.
	var shape_transform: Transform3D = Transform3D.IDENTITY
	var shape_data: Variant = null
	var pose: RefCounted = null
	var sent: bool = true


class Saved:
	extends RefCounted
	var id: String = ""
	var rid: RID
	var mode: int = PhysicsServer3D.BODY_MODE_KINEMATIC
	var transform: Transform3D = Transform3D.IDENTITY
	var shape: RID
	var shape_transform: Transform3D = Transform3D.IDENTITY
	var shape_data: Variant = null


var session: Node3D
var clock: ViewClock
## 350 ms at the server's 60 Hz; 0 tests every shot against the present.
var max_rewind_ticks: int = DEFAULT_MAX_REWIND_TICKS
var debug: bool = false
var counters: Dictionary = {
	"shots": 0, "rewound_shots": 0, "clamped": 0, "no_view": 0, "not_needed": 0,
	"bodies_moved": 0, "rewind_ticks_sum": 0.0, "rewind_ticks_max": 0.0,
}
## participant id -> Array[Record], oldest first.
var history: Dictionary = {}
## A shot runs in the tick after this one.
var latest_tick: int = -1
var _debug: Dictionary = {}
var _moved: Array[Saved] = []


func _init(match_session: Node3D = null, view_clock: ViewClock = null) -> void:
	session = match_session
	clock = view_clock if view_clock != null else ViewClock.new()


func clear() -> void:
	history.clear()
	latest_tick = -1


## At the end of a tick, where its snapshot says the bodies stand: `shown` (id -> origin) or in place. No snapshot: not `sent`.
func record(tick: int, shown: Dictionary = {}, sent: bool = true) -> void:
	latest_tick = tick
	if session == null:
		return
	var bodies: RefCounted = session.get("bodies")
	for id: String in session.match_state.participant_ids:
		if session.vacant.has(id) or not bool(session.match_state.alive.get(id, false)):
			history.erase(id)
			continue
		var actor: CharacterBody3D = session.actors.get(id)
		if actor == null:
			continue
		var place: Transform3D = actor.global_transform
		place.origin = shown.get(id, place.origin)
		var life: int = int(session.life_generations.get(id, 0))
		var records: Array = history.get(id, [])
		if not records.is_empty():
			var last: Record = records.back()
			if last.life != life or last.transform.origin.distance_to(place.origin) > TELEPORT_METRES:
				records.clear()
		var entry := Record.new()
		entry.tick = tick
		entry.life = life
		entry.transform = place
		entry.sent = sent
		var rid: RID = actor.get_rid()
		if PhysicsServer3D.body_get_shape_count(rid) == 1:
			entry.shape_transform = PhysicsServer3D.body_get_shape_transform(rid, 0)
			entry.shape_data = PhysicsServer3D.shape_get_data(PhysicsServer3D.body_get_shape(rid, 0))
		if bodies != null and bool(bodies.call("has_clock", id)):
			entry.pose = bodies.call("pose_record", id)
		if sent:
			_straighten(records, entry)
		records.append(entry)
		while records.size() > HISTORY_TICKS:
			records.pop_front()
		history[id] = records


## A client draws a straight line between two snapshots, whatever the body did on the ticks between them.
func _straighten(records: Array, newer: Record) -> void:
	var first: int = records.size()
	while first > 0 and not (records[first - 1] as Record).sent:
		first -= 1
	if first == 0:
		return
	var older: Record = records[first - 1]
	for index: int in range(first, records.size()):
		var between: Record = records[index]
		var fraction: float = float(between.tick - older.tick) / float(newer.tick - older.tick)
		between.transform.origin = older.transform.origin.lerp(newer.transform.origin, fraction)


## True when anything moved, and then `end_shot` must follow.
func begin_shot(shooter_id: String) -> bool:
	if debug:
		# A fresh record per shot, so a shot that rewound nobody never shows the last one's ghosts.
		_debug = {"shooter_id": shooter_id, "reason": "untracked", "view_time": -1.0,
			"now": float(latest_tick + 1), "ticks_back": 0.0, "clamped": false,
			"max_rewind_ticks": max_rewind_ticks, "targets": []}
	if not clock.is_tracked(shooter_id):
		return false
	counters.shots += 1
	var seen: float = clock.view_time(shooter_id)
	if debug:
		_debug["view_time"] = seen
		_debug["reason"] = "no_view" if seen < 0.0 else "not_needed"
	if seen < 0.0:
		counters.no_view += 1
		return false
	return rewind_to(seen, shooter_id) > 0


func end_shot() -> void:
	restore()


## Every living participant but `skip_id` to tick `time` (fractional), no further back than
## `max_rewind_ticks` before the tick being run. Returns how many bodies moved.
func rewind_to(time: float, skip_id: String = "") -> int:
	if not _moved.is_empty():
		restore()
	var ghosts: Array = []
	if debug:
		_debug["targets"] = ghosts
	if max_rewind_ticks <= 0 or latest_tick < 0 or session == null:
		if debug:
			_debug["reason"] = "off"
		return 0
	var now: float = float(latest_tick + 1)
	var target: float = time
	if now - target > float(max_rewind_ticks):
		target = now - float(max_rewind_ticks)
		counters.clamped += 1
		if debug:
			_debug["clamped"] = true
	if debug:
		_debug["now"] = now
		_debug["ticks_back"] = now - target
	if target >= float(latest_tick):
		counters.not_needed += 1
		if debug:
			_debug["reason"] = "not_needed"
			_debug["ticks_back"] = 0.0
		return 0
	var bodies: RefCounted = session.get("bodies")
	for id: String in history:
		if id == skip_id or session.vacant.has(id) or not bool(session.match_state.alive.get(id, false)):
			continue
		var records: Array = history[id]
		if records.is_empty():
			continue
		var pair: Array = _sandwich(records, target)
		var older: Record = pair[0]
		var newer: Record = pair[1]
		var actor: CharacterBody3D = session.actors.get(id)
		if actor == null:
			continue
		var rid: RID = actor.get_rid()
		var saved := Saved.new()
		saved.id = id
		saved.rid = rid
		saved.mode = PhysicsServer3D.body_get_mode(rid)
		saved.transform = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM)
		PhysicsServer3D.body_set_mode(rid, PhysicsServer3D.BODY_MODE_STATIC)
		var place: Transform3D = newer.transform
		if newer.tick != older.tick:
			var fraction: float = clampf((target - float(older.tick)) / float(newer.tick - older.tick), 0.0, 1.0)
			place.origin = older.transform.origin.lerp(newer.transform.origin, fraction)
		if newer.shape_data != null and PhysicsServer3D.body_get_shape_count(rid) == 1:
			saved.shape = PhysicsServer3D.body_get_shape(rid, 0)
			saved.shape_transform = PhysicsServer3D.body_get_shape_transform(rid, 0)
			saved.shape_data = PhysicsServer3D.shape_get_data(saved.shape)
			if saved.shape_data != newer.shape_data:
				PhysicsServer3D.shape_set_data(saved.shape, newer.shape_data)
			if saved.shape_transform != newer.shape_transform:
				PhysicsServer3D.body_set_shape_transform(rid, 0, newer.shape_transform)
		# After the box: a static body's transform refreshes its shapes' bounds.
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM, place)
		if bodies != null and newer.pose != null:
			bodies.call("set_rewound_pose", id, newer.pose)
		if debug:
			ghosts.append({"id": id, "from": saved.transform.origin, "to": place.origin,
				"half": newer.shape_data if newer.shape_data is Vector3 else Vector3(0.45, 0.9, 0.45),
				"offset": newer.shape_transform.origin})
		_moved.append(saved)
	if not _moved.is_empty():
		var ticks: float = now - target
		counters.rewound_shots += 1
		counters.bodies_moved += _moved.size()
		counters.rewind_ticks_sum += ticks
		counters.rewind_ticks_max = maxf(float(counters.rewind_ticks_max), ticks)
		if debug:
			_debug["reason"] = "rewound"
	return _moved.size()


## G_UnTimeShiftAllClients: the transform and box the rewind found, and the live pose in charge again.
func restore() -> void:
	var bodies: RefCounted = session.get("bodies") if session != null else null
	for index: int in range(_moved.size() - 1, -1, -1):
		var saved: Saved = _moved[index]
		if saved.shape.is_valid():
			if PhysicsServer3D.shape_get_data(saved.shape) != saved.shape_data:
				PhysicsServer3D.shape_set_data(saved.shape, saved.shape_data)
			if PhysicsServer3D.body_get_shape_transform(saved.rid, 0) != saved.shape_transform:
				PhysicsServer3D.body_set_shape_transform(saved.rid, 0, saved.shape_transform)
		PhysicsServer3D.body_set_state(saved.rid, PhysicsServer3D.BODY_STATE_TRANSFORM, saved.transform)
		PhysicsServer3D.body_set_mode(saved.rid, saved.mode)
		if bodies != null:
			bodies.call("clear_rewound_pose", saved.id)
	_moved.clear()


func is_rewound() -> bool:
	return not _moved.is_empty()


## The two records around `time`, older first; one record twice at its own tick or outside the history.
func _sandwich(records: Array, time: float) -> Array:
	var newest: Record = records.back()
	if time >= float(newest.tick):
		return [newest, newest]
	var oldest: Record = records[0]
	if time <= float(oldest.tick):
		return [oldest, oldest]
	for index: int in range(records.size() - 1, 0, -1):
		var older: Record = records[index - 1]
		if float(older.tick) == time:
			return [older, older]
		if float(older.tick) < time:
			return [older, records[index]]
	return [oldest, oldest]


## `reason` is rewound, not_needed, no_view, off or untracked; `targets` holds `{id, from, to, half,
## offset}`. Empty while `debug` is off; a copy, as the event stream keeps it.
func debug_record() -> Dictionary:
	return _debug.duplicate(true) if debug else {}


func summary() -> Dictionary:
	var result: Dictionary = counters.duplicate()
	result["max_rewind_ticks"] = max_rewind_ticks
	result["rewind_ticks_mean"] = snappedf(float(counters.rewind_ticks_sum) / float(counters.rewound_shots), 0.01) if int(counters.rewound_shots) > 0 else 0.0
	return result
