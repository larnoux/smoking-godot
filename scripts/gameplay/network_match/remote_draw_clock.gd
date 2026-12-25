# SPDX-License-Identifier: GPL-2.0-or-later
## The server tick a client draws other players at: `CL_AdjustTimeDelta` and `CL_SetCGameTime`
## (code/client/cl_cgame.c:939-995, 1118-1156). It creeps toward the newest snapshot and backs
## off when it came too near, so it settles about one interval behind on an even line.
## Two departures: our server's ticks can run slow for seconds, which 2 ms a snapshot cannot
## follow, so a snapshot older than the picture is answered by halving too; and a halving is
## paid out over ticks instead of jumped.
extends RefCounted

const CREEP_MS: float = 1.0
const BACK_OFF_MS: float = 2.0
const MARGIN_MS: float = 5.0
const HALVE_MS: float = 100.0
const RESTART_HALVINGS: float = 5.0
## Ticks gained or lost per tick. Losing may be quicker, as it happens while players are guessed.
const MAX_GAIN: float = 0.15
const MAX_LOSS: float = 0.5
const FIXED_INTERVALS: int = 2
const FIXED_NUDGE: float = 0.1

## Off is `--fixed-view-delay`: always two intervals behind.
var adaptive: bool = true:
	set(value):
		if value != adaptive:
			adaptive = value
			_owed = 0.0
			_unsettled = false
			_came_near = false
## Advanced once per physics tick; -1 before the first snapshot.
var tick: float = -1.0

var _newest: int = -1
var _interval: int = 1
var _tick_ms: float = 1000.0 / 60.0
## Correction decided and not yet applied to `tick`.
var _owed: float = 0.0
var _unsettled: bool = false
var _came_near: bool = false
var _last_time: float = -1.0


func reset() -> void:
	tick = -1.0
	_newest = -1
	_owed = 0.0
	_unsettled = false
	_came_near = false
	_last_time = -1.0


func note_snapshot(server_tick: int, interval: int, tick_rate: int) -> void:
	_newest = server_tick
	_interval = maxi(1, interval)
	_tick_ms = 1000.0 / float(maxi(1, tick_rate))
	if not adaptive:
		_nudge_to_fixed()
	elif tick < 0.0:
		_start()
	else:
		_unsettled = true


## Once a tick, before `advance`: snapshots that arrive together count as one.
func settle() -> void:
	if not _unsettled:
		return
	_unsettled = false
	var halve_ticks: float = maxf(HALVE_MS / _tick_ms, float(_interval * 2))
	var behind: float = float(_newest) - (tick + 1.0 + _owed)
	if absf(behind) > halve_ticks * RESTART_HALVINGS:
		_start()
		return
	if behind > halve_ticks or behind < 0.0:
		_owed += behind * 0.5
	else:
		_owed += (-BACK_OFF_MS if _came_near else CREEP_MS) / _tick_ms
	_came_near = false


func advance() -> void:
	if tick < 0.0:
		return
	var paid: float = clampf(_owed, -MAX_LOSS, MAX_GAIN)
	_owed -= paid
	tick += 1.0 + paid
	# Frames up to the next tick draw as far as one tick on.
	if tick + 1.0 >= float(_newest) - MARGIN_MS / _tick_ms:
		_came_near = true


## The time to draw at, `fraction` of a tick past the last one. Never earlier than the last answer.
func time_at(fraction: float) -> float:
	var time: float = tick + fraction
	if adaptive and tick >= 0.0:
		time = maxf(time, _last_time)
	_last_time = time
	return time


func _start() -> void:
	tick = float(_newest - _interval - 1) - MARGIN_MS / _tick_ms
	_owed = 0.0
	_unsettled = false
	_came_near = false
	_last_time = -1.0


func _nudge_to_fixed() -> void:
	var delay: int = _interval * FIXED_INTERVALS
	var target: float = float(_newest - delay)
	if tick < 0.0 or absf(target - tick) > float(delay + 2):
		tick = target
	else:
		tick += (target - tick) * FIXED_NUDGE
