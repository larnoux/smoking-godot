# SPDX-License-Identifier: GPL-2.0-or-later
## Rewinds other bodies to the local shooter's drawn time (Unlagged, g_unlagged.c).
## At the start of physics frame F, record F - 1 so interpolation at F_last - behind
## uses the presenter's pair of samples even when several ticks share a render.
extends RefCounted

const ShotHistory = preload("res://scripts/gameplay/combat/shot_history.gd")
const DrawnViewClock = preload("res://scripts/gameplay/combat/drawn_view_clock.gd")

const DEFAULT_MAX_REWIND_TICKS: int = ShotHistory.DEFAULT_MAX_REWIND_TICKS
const HISTORY_TICKS: int = ShotHistory.HISTORY_TICKS
const TELEPORT_METRES: float = ShotHistory.TELEPORT_METRES

var session: Node3D:
	get:
		return _shots.session
	set(value):
		_shots.session = value
var max_rewind_ticks: int:
	get:
		return _shots.max_rewind_ticks
	set(value):
		_shots.max_rewind_ticks = value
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
var last_refusal: StringName:
	get:
		return _clock.last_refusal
var shooter_id: String:
	get:
		return _clock.shooter_id
var drawn_time: float:
	get:
		return _clock.drawn_time

var _clock: DrawnViewClock
var _shots: ShotHistory
var _tree: SceneTree = null


func _init(match_session: Node3D = null) -> void:
	_clock = DrawnViewClock.new(_physics_frame, _in_physics_frame, _session_ticks)
	_shots = ShotHistory.new(match_session, _clock)


static func drawn_frame(last_frame: int, interpolate: bool, frame_clock: bool, fraction: float, behind: float) -> float:
	return DrawnViewClock.drawn_frame(last_frame, interpolate, frame_clock, fraction, behind)


## Notes the start of every physics frame of `tree` and forgets the history at a restart. Idempotent.
func follow(tree: SceneTree) -> void:
	if tree == _tree:
		return
	release()
	_tree = tree
	if _tree != null:
		_tree.physics_frame.connect(note_tick)
	if is_instance_valid(session) and not session.is_connected("combat_event", _on_combat_event):
		session.connect("combat_event", _on_combat_event)


func release() -> void:
	if _tree != null and is_instance_valid(_tree) and _tree.physics_frame.is_connected(note_tick):
		_tree.physics_frame.disconnect(note_tick)
	_tree = null
	if is_instance_valid(session) and session.is_connected("combat_event", _on_combat_event):
		session.disconnect("combat_event", _on_combat_event)
	if is_rewound():
		restore()


## Called before the session ticks in `frame`.
func note_tick(frame: int = -1) -> void:
	if frame < 0:
		frame = Engine.get_physics_frames()
	if not is_instance_valid(session):
		return
	var id: String = str(session.call("view_owner_id")) if session.has_method("view_owner_id") else ""
	_clock.note_tick(frame, id)
	if frame - 1 > _shots.latest_tick:
		_shots.record(frame - 1)


func note_frame(drawn: float) -> void:
	_clock.note_frame(drawn)


func view_time(id: String) -> float:
	return _clock.view_time(id)


func is_tracked(id: String) -> bool:
	return _clock.is_tracked(id)


func clear() -> void:
	_shots.clear()


func record(tick: int) -> void:
	_shots.record(tick)


func begin_shot(id: String) -> bool:
	return _shots.begin_shot(id)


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


## Suites answer their own frame through these.
func _physics_frame() -> int:
	return Engine.get_physics_frames()


func _in_physics_frame() -> bool:
	return Engine.is_in_physics_frame()


func _session_ticks() -> int:
	var counted: Variant = session.get("counters")
	return int((counted as Dictionary).get("ticks", -1)) if counted is Dictionary else -1


func _on_combat_event(event: Dictionary) -> void:
	if str(event.get("kind", "")) == "restart":
		clear()
