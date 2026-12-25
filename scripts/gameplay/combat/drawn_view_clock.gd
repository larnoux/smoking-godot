# SPDX-License-Identifier: GPL-2.0-or-later
## Records the physics frame the keyboard player last saw. Only the match tick for the
## recorded frame may use it for a shot. Skip bots as in G_DoTimeShiftFor (SVF_BOT,
## g_unlagged.c:343-360, especially :353, and g_active.c:1317).
extends "res://scripts/gameplay/contracts/view_clock.gd"

## &"" (a view was given), &"untracked", &"no_frame" or &"not_this_frames_tick".
var last_refusal: StringName = &""
## "" with no local player.
var shooter_id: String = ""
## -1 before any rendered frame.
var drawn_time: float = -1.0

var _physics_frame: Callable
var _in_physics_frame: Callable
var _session_ticks: Callable
var _tick_frame: int = -1
var _session_ticks_at_note: int = -1


## Each answers the engine's frame number, whether it is inside a physics frame, and the session's tick count.
func _init(physics_frame: Callable, in_physics_frame: Callable, session_ticks: Callable) -> void:
	_physics_frame = physics_frame
	_in_physics_frame = in_physics_frame
	_session_ticks = session_ticks


## The time a rendered frame drew the others at, from what the host placed them by; `last_frame` is
## `Engine.get_physics_frames()` in `_process`. Smoothing off: `last_frame`; the frame clock:
## `last_frame - 1 + fraction`; the draw clock: `last_frame - behind`, both clamped as the presenter clamps them.
static func drawn_frame(last_frame: int, interpolate: bool, frame_clock: bool, fraction: float, behind: float) -> float:
	if not interpolate:
		return float(last_frame)
	if frame_clock:
		return float(last_frame) - 1.0 + clampf(fraction, 0.0, 1.0)
	return float(last_frame) - clampf(behind, 0.0, 2.0)


## The start of physics frame `frame`, before the session ticks in it, with the seat the keyboard drives.
func note_tick(frame: int, seat: String) -> void:
	shooter_id = seat
	_tick_frame = frame
	_session_ticks_at_note = int(_session_ticks.call())


func note_frame(drawn: float) -> void:
	drawn_time = drawn if is_finite(drawn) else -1.0


func is_tracked(id: String) -> bool:
	return not shooter_id.is_empty() and id == shooter_id


func view_time(id: String) -> float:
	if id.is_empty() or id != shooter_id:
		last_refusal = &"untracked"
		return -1.0
	if drawn_time < 0.0:
		last_refusal = &"no_frame"
		return -1.0
	if not bool(_in_physics_frame.call()) or int(_physics_frame.call()) != _tick_frame or int(_session_ticks.call()) != _session_ticks_at_note + 1:
		last_refusal = &"not_this_frames_tick"
		return -1.0
	last_refusal = &""
	return drawn_time
