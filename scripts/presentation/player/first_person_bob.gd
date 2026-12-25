extends RefCounted
## Advance ps->bobCycle in simulated milliseconds per velocity substep as PM_Footsteps
## does per command. Apply bob, push and drift to the view only.

const ViewBob = preload("res://scripts/domain/view/view_bob.gd")

const UNITS_PER_METRE: float = 32.0
## PM_CrashLand's delta where the port's rules report none: impact speed squared times
## 0.00013 (bg_pmove.c:1205), times 0.9 ducked (:1217). Unused when `last_land_delta` reports.
const FALL_DELTA_FACTOR: float = 0.00013
const FALL_DUCK_FACTOR: float = 0.9

var bob := ViewBob.new()
## `cg.time` for the idle drift: simulated milliseconds of every tick advanced.
var time_ms: float = 0.0
## The tick drawn towards: `_added` is 0 when it held or reset the cycle, drawn at once.
var _from_cycle: int = 0
var _added: int = 0
var _tick_ms: float = 0.0
var _from_xyspeed: float = 0.0
var _xyspeed: float = 0.0
## World axes, m/s: the push's direction.
var _velocity: Vector3 = Vector3.ZERO
var _grounded: bool = true
var _vertical_units: float = 0.0
var _ticks: int = 0
## So a second command in one physics frame (a prediction replay) replaces the first.
var _frame: int = -1
var _before: Array = []


## `velocity` in m/s, `crouched` PMF_DUCKED, `walk_held` BUTTON_WALKING. One tick counts per
## physics frame: a replay keeps the last, as the original's prediction ends on it.
func tick(body: Object, delta: float, velocity: Vector3, crouched: bool, walk_held: bool, frame: int = -1) -> void:
	var physics_frame: int = frame if frame >= 0 else Engine.get_physics_frames()
	if physics_frame == _frame and not _before.is_empty():
		_restore()
	else:
		_save()
	_frame = physics_frame
	var snapshot: Dictionary = body.call("get_snapshot") if body != null and body.has_method("get_snapshot") else {}
	var on_ground: bool = bool(snapshot.get("grounded", false))
	var on_ladder: bool = bool(snapshot.get("ladder_active", false))
	var move: Variant = snapshot.get("movement_input", Vector2.ZERO)
	var move_input: bool = move is Vector2 and not (move as Vector2).is_zero_approx()
	var water_level: int = int(snapshot.get("water_level", 0))
	var xyspeed: float = Vector2(velocity.x, velocity.z).length() * UNITS_PER_METRE
	var steps: Array[int] = _command_msecs(body, delta)
	# PM_CrashLand runs inside the command that lands, before its PM_Footsteps (bg_pmove.c:1547,
	# :4029): the cycle starts over from 0 and that command's step is taken from there.
	if on_ground and not _grounded and ViewBob.crash_land_resets(_land_delta(body, crouched), water_level):
		bob.land()
	var start: int = bob.cycle
	for msec: int in steps:
		bob.step(msec, xyspeed, on_ground, on_ladder, move_input, crouched, walk_held)
	# Only a forward advance is drawn on between ticks; a held or reset cycle is drawn at once.
	var advanced: bool = move_input and on_ground and not on_ladder
	_from_cycle = start if advanced else bob.cycle
	_added = ((bob.cycle - start) & ViewBob.CYCLE_MASK) if advanced else 0
	_tick_ms = 0.0
	for msec: int in steps:
		_tick_ms += float(msec)
	time_ms += _tick_ms
	_from_xyspeed = _xyspeed
	_xyspeed = xyspeed
	_velocity = velocity
	_grounded = on_ground
	_vertical_units = velocity.y * UNITS_PER_METRE
	_ticks += 1


## `angles`: Quake degrees (PITCH, YAW, ROLL) added to the view's (cg_weapons.c:1075-1085,
## :1112-1122). `push`: metres, world axes, along the velocity (:1088-1090), speed-faded.
## At `fraction` 1 it is the source's formula; the pitch pose (:1120-1129) is the gun's own.
func weapon_frame(fraction: float) -> Dictionary:
	var f: float = clampf(fraction, 0.0, 1.0)
	var phase: float = fposmod(float(_from_cycle) + float(_added) * f, 256.0)
	var fracsin: float = ViewBob.fracsin_at(phase)
	var xyspeed: float = lerpf(_from_xyspeed, _xyspeed, f)
	var drawn_time: float = time_ms - _tick_ms * (1.0 - f)
	var angles: Vector3 = ViewBob.gun_bob_angles(xyspeed, fracsin, ViewBob.leg_at(phase)) + ViewBob.gun_drift_angles(xyspeed, drawn_time)
	# A deviation: faded by the drawn flat speed, so it is 0 where the cycle resets.
	var push_share: float = ViewBob.gun_push_speed_share(xyspeed)
	var push: Vector3 = _velocity.normalized() * (ViewBob.gun_push_units(fracsin) / UNITS_PER_METRE) * push_share
	return {"angles": angles, "push": push, "cycle": int(floorf(phase)) & ViewBob.CYCLE_MASK, "fracsin": fracsin, "xyspeed": xyspeed, "push_share": push_share}


## A respawn: a new player state starts the cycle at 0.
func reset() -> void:
	bob.cycle = 0
	_from_cycle = 0
	_added = 0
	_from_xyspeed = 0.0
	_xyspeed = 0.0
	_velocity = Vector3.ZERO
	_grounded = true
	_before = []
	_frame = -1


## The `pml.msec` of each command this tick ran.
func _command_msecs(body: Object, delta: float) -> Array[int]:
	var result: Array[int] = []
	if body != null and body.has_method("uses_velocity_split") and bool(body.call("uses_velocity_split")) and delta > 0.0:
		var step_msec: int = int(body.call("velocity_step_msec"))
		var count: int = int(body.call("velocity_split_steps", _ticks, roundi(1.0 / delta), step_msec))
		for index: int in count:
			result.append(step_msec)
	if result.is_empty():
		result.append(int(round(delta * 1000.0)))
	return result


func _land_delta(body: Object, crouched: bool) -> float:
	var reported: float = float(body.call("last_land_delta")) if body != null and body.has_method("last_land_delta") else 0.0
	if reported > 0.0:
		return reported
	var delta: float = _vertical_units * _vertical_units * FALL_DELTA_FACTOR
	return delta * FALL_DUCK_FACTOR if crouched else delta


func _save() -> void:
	_before = [bob.cycle, time_ms, _from_cycle, _added, _tick_ms, _from_xyspeed, _xyspeed, _velocity, _grounded, _vertical_units, _ticks]


func _restore() -> void:
	bob.cycle = int(_before[0])
	time_ms = float(_before[1])
	_from_cycle = int(_before[2])
	_added = int(_before[3])
	_tick_ms = float(_before[4])
	_from_xyspeed = float(_before[5])
	_xyspeed = float(_before[6])
	_velocity = _before[7] as Vector3
	_grounded = bool(_before[8])
	_vertical_units = float(_before[9])
	_ticks = int(_before[10])
