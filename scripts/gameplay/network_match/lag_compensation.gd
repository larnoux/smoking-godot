# SPDX-License-Identifier: GPL-2.0-or-later
## Lag compensation for the dedicated server: a remote player's shot is tested against the others where their
## screen showed them when they fired (g_unlagged.c, on by default: g_delagHitscan 1, cg_delag 1). Only
## shooters registered with `track_shooter` are compensated: bots see the present (SVF_BOT). A stab and a
## thrown weapon are not rewound, as CheckKnifeAttack and missiles are not.
extends RefCounted

const ShotHistory = preload("res://scripts/gameplay/combat/shot_history.gd")
const WireViewClock = preload("res://scripts/gameplay/network_match/wire_view_clock.gd")

const DEFAULT_MAX_REWIND_TICKS: int = ShotHistory.DEFAULT_MAX_REWIND_TICKS
const HISTORY_TICKS: int = ShotHistory.HISTORY_TICKS
const TELEPORT_METRES: float = ShotHistory.TELEPORT_METRES
const VIEW_RING: int = WireViewClock.VIEW_RING

var session: Node3D:
	get:
		return _shots.session
	set(value):
		_shots.session = value
## 0 turns compensation off. 350 ms by default; the source's bound is its 17-frame history.
var max_rewind_ticks: int:
	get:
		return _shots.max_rewind_ticks
	set(value):
		_shots.max_rewind_ticks = value
## `--shot-debug`: every shot leaves `debug_record` for the session to publish.
var debug: bool:
	get:
		return _shots.debug
	set(value):
		_shots.debug = value
var counters: Dictionary:
	get:
		return _shots.counters
	set(value):
		_shots.counters = value
var _latest_tick: int:
	get:
		return _shots.latest_tick
var _history: Dictionary:
	get:
		return _shots.history

var _clock := WireViewClock.new()
var _shots: ShotHistory


func _init(match_session: Node3D = null) -> void:
	_shots = ShotHistory.new(match_session, _clock)


## `source`'s `last_consumed_seq` names the command being run.
func track_shooter(id: String, source: RefCounted) -> void:
	_clock.track_shooter(id, source)


func forget_shooter(id: String) -> void:
	_clock.forget_shooter(id)


func is_tracked(id: String) -> bool:
	return _clock.is_tracked(id)


func note_commands(id: String, newest_seq: int, count: int, render_time: float) -> void:
	_clock.note_commands(id, newest_seq, count, render_time)


func view_time(id: String) -> float:
	return _clock.view_time(id)


## A restart moves everybody at once.
func clear() -> void:
	_shots.clear()


func record(tick: int, shown: Dictionary = {}, sent: bool = true) -> void:
	_shots.record(tick, shown, sent)


func begin_shot(shooter_id: String) -> bool:
	return _shots.begin_shot(shooter_id)


func end_shot() -> void:
	_shots.end_shot()


func rewind_to(time: float, skip_id: String = "") -> int:
	return _shots.rewind_to(time, skip_id)


func restore() -> void:
	_shots.restore()


func is_rewound() -> bool:
	return _shots.is_rewound()


func debug_record() -> Dictionary:
	return _shots.debug_record()


func summary() -> Dictionary:
	return _shots.summary()
