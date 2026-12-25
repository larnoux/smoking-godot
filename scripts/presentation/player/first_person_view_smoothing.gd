# SPDX-License-Identifier: GPL-2.0-or-later
## Where a first-person camera is drawn between two physics ticks: the body's last two
## advanced records, interpolated by the frame's physics fraction, so the view is up to one
## tick behind the body and never ahead. Presentation only: nothing here moves the body,
## and the shot and traces read the tick position. While the host's draw clock is active
## the view is drawn for the clock's moment, from the ticks kept here. Also the source's
## stair sweep, landing dip and roll, hit shake and crouch smoothing.
extends RefCounted

const DrawClock = preload("res://scripts/presentation/timing/draw_clock.gd")

## About 150 m/s at 60 Hz: far past any run or knockback, short of a teleport.
const MAX_STEP_M: float = 2.5
const DEPTH_TICKS: int = DrawClock.DEPTH_TICKS

const METRES_PER_LEGACY_UNIT: float = 1.0 / 32.0
## `cg_local.h:50` STEP_TIME.
const STEP_TIME_SECONDS: float = 200.0 / 1000.0
## `cg_local.h:64` MAX_STEP_CHANGE: the most the view may lag the body on stairs.
const MAX_STEP_CHANGE_M: float = 32.0 * METRES_PER_LEGACY_UNIT
## `bg_slidemove.c:326` raises no step event below this rise.
const MIN_STEP_UNITS: float = 2.0
## `cg_local.h:48` LAND_DEFLECT_TIME and `:49` LAND_RETURN_TIME.
const LAND_DEFLECT_TIME_SECONDS: float = 150.0 / 1000.0
const LAND_RETURN_TIME_SECONDS: float = 300.0 / 1000.0
## Units each fall event sinks the view (`cg_event.c:820-909`, SMOKINGUNS branch). A delta
## of 6 or less raises no event (`bg_pmove.c:1296-1301`).
const LAND_CHANGE_UNITS: Dictionary = {
	"EV_FALL_VERY_SHORT": -4.0,
	"EV_FALL_SHORT": -4.0,
	"EV_FALL_MEDIUM": -16.0,
	"EV_FALL_FAR": -20.0,
	"EV_FALL_VERY_FAR": -24.0,
}
## `cg.landAngleChange` degrees (`cg_event.c:820-927`), signed by `rand()%2`: 0 positive.
const LAND_ANGLE_DEGREES: Dictionary = {
	"EV_FALL_VERY_SHORT": 0.0,
	"EV_FALL_SHORT": 0.0,
	"EV_FALL_MEDIUM": 10.0,
	"EV_FALL_FAR": 20.0,
	"EV_FALL_VERY_FAR": 30.0,
}
## Share of `cg.landChange` the weapon drops (`cg_weapons.c:1094-1100`).
const WEAPON_LAND_SHARE: float = 0.25
## `cg_local.h:51` DUCK_TIME.
const DUCK_TIME_SECONDS: float = 100.0 / 1000.0

var _frame: int = -1
var _prev_origin: Vector3 = Vector3.ZERO
var _curr_origin: Vector3 = Vector3.ZERO
var _prev_local: Vector3 = Vector3.ZERO
var _curr_local: Vector3 = Vector3.ZERO
var _snap_frame: int = -1
var _step_change: float = 0.0
var _step_frame: int = -1
## This frame's own rise, without what was carried in: `camera_local` must not interpolate it.
var _step_rise: float = 0.0
## `cg.landChange` in metres (negative down); `cg.landTime` as a physics frame.
var _land_change: float = 0.0
var _land_frame: int = -1
## `cg.landAngleChange`, source degrees; alone (`_land_change` 0) after a `shake`.
var _land_angle: float = 0.0
## Own generator, so a landing takes nothing from the random state the simulation reads.
var roll_sign_source: Callable
var _roll_random := RandomNumberGenerator.new()
## A correction replays commands already drawn: landings and shakes are ignored, and a snap
## keeps the running landing, as the original's prediction never touches `cg.landTime`.
var replaying: bool = false
## `cg.duckChange` in metres and `cg.duckTime` as a physics frame.
var _duck_change: float = 0.0
var _duck_frame: int = -1
## The last DEPTH_TICKS + 1 records, oldest first: [frame, origin, camera_local]. Kept with
## the clock off too, so turning it on finds them.
var _ticks: Array = []
## The step, landing and stance change the newest replaced: [frame, change, rise],
## [frame, change, angle], [frame, change], or empty.
var _older_step: Array = []
var _older_land: Array = []
var _older_duck: Array = []
## The moment `_on_clock` named; `_drawn_jumped` when a jump dropped the tick before.
var _drawn_tick: int = -1
var _drawn_t: float = 1.0
var _drawn_jumped: bool = false


func _init() -> void:
	roll_sign_source = _random_roll_sign


func _random_roll_sign() -> int:
	return int(_roll_random.randi() % 2)


## Several advances in one frame (a replay, an extra tick) keep the frame's first `prev`.
func record(frame: int, origin: Vector3, camera_local: Vector3) -> void:
	if frame != _frame:
		if _frame < 0:
			_prev_origin = origin
			_prev_local = camera_local
		else:
			_prev_origin = _curr_origin
			_prev_local = _curr_local
		_frame = frame
	_curr_origin = origin
	_curr_local = camera_local
	if not _ticks.is_empty() and int((_ticks.back() as Array)[0]) == frame:
		_ticks[_ticks.size() - 1] = [frame, origin, camera_local]
	else:
		_ticks.append([frame, origin, camera_local])
		if _ticks.size() > DEPTH_TICKS + 1:
			_ticks.pop_front()


## The body jumped in `frame`: that step is drawn at once, not swept.
func snap(frame: int) -> void:
	_snap_frame = frame
	# Not a stair: a running sweep would draw the view climbing out of where the player was.
	_step_change = 0.0
	_step_frame = -1
	_step_rise = 0.0
	if not replaying:
		_land_change = 0.0
		_land_frame = -1
		_land_angle = 0.0
	_duck_change = 0.0
	_duck_frame = -1
	_older_step = []
	if not replaying:
		_older_land = []
	_older_duck = []


func clear() -> void:
	_frame = -1
	_snap_frame = -1
	_step_change = 0.0
	_step_frame = -1
	_step_rise = 0.0
	_land_change = 0.0
	_land_frame = -1
	_land_angle = 0.0
	_duck_change = 0.0
	_duck_frame = -1
	_ticks = []
	_older_step = []
	_older_land = []
	_older_duck = []


## Sweeps the view up to a step of `rise` metres: `CG_StepOffset` (`cg_view.c:395-403`) fed
## by `cg_event.c:935-966`. A deliberate departure: the whole rise is swept, not the source's
## bucketed EV_STEP figure (`bg_slidemove.c:326-337`), which drops up to 6 units at once.
func step(frame: int, rise: float, seconds_per_tick: float) -> void:
	if rise / METRES_PER_LEGACY_UNIT <= MIN_STEP_UNITS:
		return
	if _step_frame >= 0 and frame != _step_frame:
		_older_step = [_step_frame, _step_change, _step_rise]
	var carried: float = _remaining(frame, 0.0, seconds_per_tick)
	_step_change = minf(carried + rise, MAX_STEP_CHANGE_M)
	# A second advance in one frame adds its rise; `carried` already holds the first's.
	_step_rise = rise + (_step_rise if frame == _step_frame else 0.0)
	_step_frame = frame


## Metres below the body's eye; the caller subtracts it after everything else, as the
## source applies it to `refdef.vieworg` last.
func step_offset(frame: int, fraction: float, seconds_per_tick: float) -> float:
	if _on_clock(frame):
		if _step_frame >= 0 and _step_frame <= _drawn_tick:
			return _sweep(_step_change, _step_frame, _drawn_tick, _drawn_t, seconds_per_tick)
		if not _older_step.is_empty() and int(_older_step[0]) <= _drawn_tick:
			return _sweep(float(_older_step[1]), int(_older_step[0]), _drawn_tick, _drawn_t, seconds_per_tick)
		return 0.0
	return _remaining(frame, fraction, seconds_per_tick)


func _remaining(frame: int, fraction: float, seconds_per_tick: float) -> float:
	return _sweep(_step_change, _step_frame, frame, fraction, seconds_per_tick)


## Linear, as the source's: `change` low at the step, level STEP_TIME later.
static func _sweep(change: float, at: int, frame: int, fraction: float, seconds_per_tick: float) -> float:
	if at < 0 or change <= 0.0 or seconds_per_tick <= 0.0:
		return 0.0
	var elapsed: float = (float(frame - at) + clampf(fraction, 0.0, 1.0)) * seconds_per_tick
	if elapsed < 0.0 or elapsed >= STEP_TIME_SECONDS:
		return 0.0
	return change * (STEP_TIME_SECONDS - elapsed) / STEP_TIME_SECONDS


## Replaces any running landing and restarts the curve, as every fall event sets
## `cg.landChange` and `cg.landTime` (`cg_event.c:820-909`). `change_m` negative is down.
func land(frame: int, change_m: float, angle_degrees: float = 0.0) -> void:
	if replaying:
		return
	if _land_frame >= 0 and frame != _land_frame:
		_older_land = [_land_frame, _land_change, _land_angle]
	_land_change = change_m
	_land_angle = angle_degrees
	_land_frame = frame


## `events` are `source_pmove.gd` `Event`s, read by name. The sign is drawn only for the
## events that roll, as the source draws `rand()%2` only in their cases.
func land_events(frame: int, events: Array) -> void:
	if replaying:
		return
	for event: Variant in events:
		var units: float = float(LAND_CHANGE_UNITS.get(String(event.name), 0.0))
		if units != 0.0:
			var angle: float = float(LAND_ANGLE_DEGREES.get(String(event.name), 0.0))
			if angle != 0.0 and int(roll_sign_source.call()) != 0:
				angle = -angle
			land(frame, units * METRES_PER_LEGACY_UNIT, angle)


## A bullet hit's shake: a landing with `landChange` 0 (`cg_event.c:1622-1627`, :1658-1664;
## the design document lists every caller). The caller draws the angle.
func shake(frame: int, angle_degrees: float) -> void:
	land(frame, 0.0, angle_degrees)


## `cg.landTime` as a physics frame (-1 for none), `cg.landChange` in units.
func land_state() -> Dictionary:
	return {"frame": _land_frame, "change_units": _land_change / METRES_PER_LEGACY_UNIT, "angle_degrees": _land_angle}


## Metres the caller adds to the eye: `cg.landChange * f` (`cg_view.c:588-599`). A shake's
## halved times (`cg_view.c:569-573`) come with a zero dip, so only `land_roll` shows them.
func land_offset(frame: int, fraction: float, seconds_per_tick: float) -> float:
	if _on_clock(frame):
		if _land_frame >= 0 and _land_frame <= _drawn_tick:
			return _dip(_land_change, _land_frame, _drawn_tick, _drawn_t, seconds_per_tick)
		if not _older_land.is_empty() and int(_older_land[0]) <= _drawn_tick:
			return _dip(float(_older_land[1]), int(_older_land[0]), _drawn_tick, _drawn_t, seconds_per_tick)
		return 0.0
	return _dip(_land_change, _land_frame, frame, fraction, seconds_per_tick)


## Radians to add to the camera's `rotation.z` (`cg_view.c:589-599`). A Quake roll of +d is
## -deg_to_rad(d), as in `LeanRules.camera_roll`. Camera only: the game-logic eye never rolls.
func land_roll(frame: int, fraction: float, seconds_per_tick: float) -> float:
	if _on_clock(frame):
		if _land_frame >= 0 and _land_frame <= _drawn_tick:
			return _roll(_land_change, _land_angle, _land_frame, _drawn_tick, _drawn_t, seconds_per_tick)
		if not _older_land.is_empty() and int(_older_land[0]) <= _drawn_tick:
			return _roll(float(_older_land[1]), float(_older_land[2]), int(_older_land[0]), _drawn_tick, _drawn_t, seconds_per_tick)
		return 0.0
	return _roll(_land_change, _land_angle, _land_frame, frame, fraction, seconds_per_tick)


## Metres along the world's up, on top of the view's dip (`cg_weapons.c:1093-1100`): never
## halved, and 0 after a shake.
func weapon_land_offset(frame: int, fraction: float, seconds_per_tick: float) -> float:
	if _on_clock(frame):
		if _land_frame >= 0 and _land_frame <= _drawn_tick:
			return _weapon_drop(_land_change, _land_frame, _drawn_tick, _drawn_t, seconds_per_tick)
		if not _older_land.is_empty() and int(_older_land[0]) <= _drawn_tick:
			return _weapon_drop(float(_older_land[1]), int(_older_land[0]), _drawn_tick, _drawn_t, seconds_per_tick)
		return 0.0
	return _weapon_drop(_land_change, _land_frame, frame, fraction, seconds_per_tick)


## The halving is decided by the landing drawn, which on the draw clock may be the older one.
static func _roll(change: float, angle: float, at: int, frame: int, fraction: float, seconds_per_tick: float) -> float:
	if at < 0 or angle == 0.0 or seconds_per_tick <= 0.0:
		return 0.0
	var deflect: float = LAND_DEFLECT_TIME_SECONDS
	var back: float = LAND_RETURN_TIME_SECONDS
	if change == 0.0:
		# `cg_view.c:569-573`.
		deflect /= 2.0
		back /= 2.0
	var elapsed: float = (float(frame - at) + clampf(fraction, 0.0, 1.0)) * seconds_per_tick
	if elapsed < 0.0:
		return 0.0
	var degrees: float = 0.0
	if elapsed < deflect:
		degrees = angle * elapsed / deflect
	elif elapsed < deflect + back:
		degrees = angle * (1.0 - (elapsed - deflect) / back)
	else:
		return 0.0
	return -deg_to_rad(degrees)


static func _weapon_drop(change: float, at: int, frame: int, fraction: float, seconds_per_tick: float) -> float:
	if at < 0 or change == 0.0 or seconds_per_tick <= 0.0:
		return 0.0
	var elapsed: float = (float(frame - at) + clampf(fraction, 0.0, 1.0)) * seconds_per_tick
	if elapsed < 0.0:
		return 0.0
	if elapsed < LAND_DEFLECT_TIME_SECONDS:
		return change * WEAPON_LAND_SHARE * elapsed / LAND_DEFLECT_TIME_SECONDS
	if elapsed < LAND_DEFLECT_TIME_SECONDS + LAND_RETURN_TIME_SECONDS:
		return change * WEAPON_LAND_SHARE * (LAND_DEFLECT_TIME_SECONDS + LAND_RETURN_TIME_SECONDS - elapsed) / LAND_RETURN_TIME_SECONDS
	return 0.0


static func _dip(change: float, at: int, frame: int, fraction: float, seconds_per_tick: float) -> float:
	if at < 0 or change == 0.0 or seconds_per_tick <= 0.0:
		return 0.0
	var elapsed: float = (float(frame - at) + clampf(fraction, 0.0, 1.0)) * seconds_per_tick
	if elapsed < 0.0:
		return 0.0
	if elapsed < LAND_DEFLECT_TIME_SECONDS:
		return change * elapsed / LAND_DEFLECT_TIME_SECONDS
	if elapsed < LAND_DEFLECT_TIME_SECONDS + LAND_RETURN_TIME_SECONDS:
		return change * (1.0 - (elapsed - LAND_DEFLECT_TIME_SECONDS) / LAND_RETURN_TIME_SECONDS)
	return 0.0


## A change of eye height replaces the running one (`cg_playerstate.c:591-595`); two in one
## frame add up to its net change. Not smoothed in a snapped frame: a replay or a respawn is
## no crouch.
func duck(frame: int, change_m: float) -> void:
	if frame == _snap_frame:
		return
	if _duck_frame >= 0 and frame != _duck_frame:
		_older_duck = [_duck_frame, _duck_change]
	_duck_change = change_m + (_duck_change if frame == _duck_frame else 0.0)
	_duck_frame = frame


## Metres the caller SUBTRACTS from the eye, as `cg_view.c:553-556` does: the whole change at
## the change's tick, none DUCK_TIME later.
func duck_offset(frame: int, fraction: float, seconds_per_tick: float) -> float:
	if _on_clock(frame):
		if _duck_frame >= 0 and _duck_frame <= _drawn_tick:
			return _duck_curve(_duck_change, _duck_frame, _drawn_tick, _drawn_t, seconds_per_tick)
		if not _older_duck.is_empty() and int(_older_duck[0]) <= _drawn_tick:
			return _duck_curve(float(_older_duck[1]), int(_older_duck[0]), _drawn_tick, _drawn_t, seconds_per_tick)
		return 0.0
	return _duck_curve(_duck_change, _duck_frame, frame, fraction, seconds_per_tick)


static func _duck_curve(change: float, at: int, frame: int, fraction: float, seconds_per_tick: float) -> float:
	if at < 0 or change == 0.0 or seconds_per_tick <= 0.0:
		return 0.0
	var elapsed: float = (float(frame - at) + clampf(fraction, 0.0, 1.0)) * seconds_per_tick
	if elapsed < 0.0 or elapsed >= DUCK_TIME_SECONDS:
		return 0.0
	return change * (DUCK_TIME_SECONDS - elapsed) / DUCK_TIME_SECONDS


## `rest_local` itself whenever the step is not interpolated (see the design document).
func camera_local(frame: int, fraction: float, origin: Vector3, body_basis: Basis, rest_local: Vector3) -> Vector3:
	if _on_clock(frame):
		return _camera_on_clock(origin, body_basis, rest_local)
	if not smoothing(frame, origin, rest_local):
		return rest_local
	var t: float = clampf(fraction, 0.0, 1.0)
	var drawn_origin: Vector3 = _prev_origin.lerp(_curr_origin, t)
	# This frame's step arrives whole and the sweep alone lowers the view, as the source's
	# predicted view is never interpolated (`cg_event.c:941-950`).
	if _step_frame == _frame:
		drawn_origin.y += _step_rise * (1.0 - t)
	# Yaw is applied per mouse event, so the offset is turned by the body's basis as it is now.
	var drawn_local: Vector3 = _prev_local.lerp(_curr_local, t) + body_basis.inverse() * (drawn_origin - origin)
	# Likewise a stance change, which `duck_offset` alone moves the view through.
	if _duck_frame == _frame:
		drawn_local.y += _duck_change * (1.0 - t)
	return drawn_local


## The frame clock's rule; the draw clock's is `_camera_on_clock`.
func smoothing(frame: int, origin: Vector3, rest_local: Vector3) -> bool:
	if _frame < 0 or frame != _frame or _snap_frame == _frame:
		return false
	if not origin.is_equal_approx(_curr_origin) or not rest_local.is_equal_approx(_curr_local):
		return false
	return _prev_origin.distance_to(_curr_origin) <= MAX_STEP_M


## Whether the draw clock is active; if so, stores the moment it names behind `frame`. A jump
## in a stored tick drops everything before it, as `match_presenter` does for bodies.
func _on_clock(frame: int) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	var clock: DrawClock = DrawClock.current(tree) as DrawClock
	if clock == null:
		return false
	var behind: float = clampf(clock.behind_now(tree), 0.0, float(DEPTH_TICKS))
	var segment: int = clampi(ceili(behind) - 1, 0, DEPTH_TICKS - 1)
	_drawn_tick = frame - segment
	_drawn_t = float(segment + 1) - behind
	_drawn_jumped = false
	var jump: int = _snap_frame if _snap_frame <= frame else -1
	for index: int in range(1, _ticks.size()):
		var at: int = int(_ticks[index][0])
		if at > jump and at <= frame and (_ticks[index - 1][1] as Vector3).distance_to(_ticks[index][1]) > MAX_STEP_M:
			jump = at
	if jump >= 0 and _drawn_tick <= jump:
		_drawn_tick = jump
		_drawn_t = 1.0
		_drawn_jumped = true
	return true


## The rules of `camera_local`, keyed to the stored tick drawn.
func _camera_on_clock(origin: Vector3, body_basis: Basis, rest_local: Vector3) -> Vector3:
	if _ticks.is_empty():
		return rest_local
	var newest: Array = _ticks.back()
	if not origin.is_equal_approx(newest[1]) or not rest_local.is_equal_approx(newest[2]):
		return rest_local
	var to: int = _record_at(_drawn_tick)
	var from: int = to if _drawn_jumped else _record_at(_drawn_tick - 1)
	if from == _ticks.size() - 1:
		return rest_local
	var t: float = _drawn_t
	var drawn_origin: Vector3 = (_ticks[from][1] as Vector3).lerp(_ticks[to][1], t)
	# The drawn tick's rise, not the newest's: from the newest the dip came back a tick late.
	drawn_origin.y += _rise_in(_drawn_tick) * (1.0 - t)
	var drawn_local: Vector3 = (_ticks[from][2] as Vector3).lerp(_ticks[to][2], t) + body_basis.inverse() * (drawn_origin - origin)
	drawn_local.y += _duck_in(_drawn_tick) * (1.0 - t)
	return drawn_local


## The newest record at or before `frame`, else the oldest kept.
func _record_at(frame: int) -> int:
	for index: int in range(_ticks.size() - 1, -1, -1):
		if int(_ticks[index][0]) <= frame:
			return index
	return 0


func _rise_in(frame: int) -> float:
	if _step_frame >= 0 and _step_frame == frame:
		return _step_rise
	if not _older_step.is_empty() and int(_older_step[0]) == frame:
		return float(_older_step[2])
	return 0.0


func _duck_in(frame: int) -> float:
	if _duck_frame >= 0 and _duck_frame == frame:
		return _duck_change
	if not _older_duck.is_empty() and int(_older_duck[0]) == frame:
		return float(_older_duck[1])
	return 0.0
