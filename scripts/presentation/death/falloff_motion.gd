# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived presentation logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_players.c:3644-3835 (the client fall-off slide,
# gravity, landing clip and landing sound); code/game/bg_pmove.c PM_DEAD.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends RefCounted
## Where a dead body is drawn relative to where it died while it slides off a ledge
## (fall-off) or drops to the floor (mid-air). Pure: no nodes, no clock, no physics but
## the caller's floor probe.
##
## Probe contract, world space in metres: `probe.call(from, to) -> Dictionary`, {} for no
## hit or {"position", "normal"} for the first, as `intersect_ray` answers. It must see
## the world only, not bodies.

const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")

const UNITS_PER_METRE: float = SourceSpace.UNITS_PER_METRE
## A body whose feet are within this of the floor is standing on it.
const GROUNDED_GAP_UNITS := 2.0
## Above the feet, so a stair step under a sliding body is found (the original's STEPSIZE).
const PROBE_ABOVE_UNITS := 18.0
const MAX_DROP_UNITS := 2048.0
const FLOOR_CELL_UNITS := 16.0
## So a late start or a long frame cannot jump past the floor or the landing.
const MAX_STEP_MS := 50
## cg_players.c ends the landing after frameLerp * (numFrames - 1): wq_male1's
## BOTH_DEATH_LAND is 42 frames at 30 fps, 33 ms each.
const DEFAULT_LAND_CLIP_MS := 33 * 41
## Ground steeper than this does not start the landing.
const LAND_MIN_NORMAL_UP := 0.75

const MODE_NONE := 0
const MODE_FALLOFF := 1
const MODE_DROP := 2

const EVENT_NONE := 0
## Play BOTH_DEATH_LAND and the landing sound at `land_point`.
const EVENT_LANDED := 1

var mode: int = MODE_NONE
## World space, metres, at the feet.
var origin: Vector3 = Vector3.ZERO
## Horizontal, world space.
var forward: Vector3 = Vector3.FORWARD
var falloff: int = DeathRecord.FALLOFF_NONE
## From `origin`, world space, metres.
var offset: Vector3 = Vector3.ZERO
var landing: bool = false
## Ms since the death.
var landed_at_ms: int = -1
var land_point: Vector3 = Vector3.ZERO
## The body has stopped for good.
var fixed: bool = true
var probes: int = 0
var land_clip_ms: int = DEFAULT_LAND_CLIP_MS
## Re-read from `config/movement.cfg` at each start so an edit reaches the next fall. The
## mid-air drop uses it in place of the original's g_gravity, by the owner's decision.
var trajectory_gravity: float = MovementSettingsLoader.trajectory_gravity()

var _probe: Callable
var _elapsed_ms: int = 0
## Source cent->fallTime, ms since the death: when the gravity curve starts.
var _fall_time_ms: int = 0
## Relative to `origin`, Quake units (<= 0 once falling).
var _z_units: float = 0.0
var _slide_units: float = 0.0
## Quake units relative to `origin`.
var _drop_floor_units: float = 0.0
## cell index -> [floor height units relative to origin or NAN, normal up]
var _floor_cells: Dictionary = {}


## `body_forward` is the direction the body faces; BOTH_FALL_BACK slides against it.
func start_falloff(death_origin: Vector3, body_forward: Vector3, falloff_sign: int, probe: Callable, land_clip_length_ms: int = DEFAULT_LAND_CLIP_MS) -> void:
	_reset(death_origin, probe)
	var flat := Vector3(body_forward.x, 0.0, body_forward.z)
	forward = flat.normalized() if flat.length_squared() > 0.000001 else Vector3.FORWARD
	falloff = signi(falloff_sign)
	land_clip_ms = maxi(land_clip_length_ms, 0)
	if falloff == DeathRecord.FALLOFF_NONE:
		return
	mode = MODE_FALLOFF
	fixed = false


## Any other death. Returns whether the body is in the air and will drop.
func start_drop(death_origin: Vector3, probe: Callable) -> bool:
	_reset(death_origin, probe)
	var below: Dictionary = _probe_floor(death_origin)
	if below.is_empty():
		# No floor at all: leave the body rather than drop it out of the world.
		return false
	var floor_units: float = ((below["position"] as Vector3).y - death_origin.y) * UNITS_PER_METRE
	if floor_units > -GROUNDED_GAP_UNITS:
		return false
	_drop_floor_units = floor_units
	mode = MODE_DROP
	fixed = false
	return true


## Time only goes forward: an earlier `elapsed_ms` does nothing. EVENT_LANDED on the
## step the landing starts.
func advance_to(elapsed_ms: int) -> int:
	var event := EVENT_NONE
	while not fixed and _elapsed_ms < elapsed_ms:
		var step_to := mini(elapsed_ms, _elapsed_ms + MAX_STEP_MS)
		_elapsed_ms = step_to
		if mode == MODE_DROP:
			_step_drop()
		elif _step_falloff():
			event = EVENT_LANDED
	_elapsed_ms = maxi(_elapsed_ms, elapsed_ms)
	return event


func is_moving() -> bool:
	return not fixed


func _reset(death_origin: Vector3, probe: Callable) -> void:
	mode = MODE_NONE
	origin = death_origin
	falloff = DeathRecord.FALLOFF_NONE
	offset = Vector3.ZERO
	landing = false
	landed_at_ms = -1
	land_point = death_origin
	fixed = true
	probes = 0
	_probe = probe
	_elapsed_ms = 0
	_fall_time_ms = 0
	_z_units = 0.0
	_slide_units = 0.0
	_floor_cells.clear()
	trajectory_gravity = MovementSettingsLoader.trajectory_gravity()


func _step_drop() -> void:
	var seconds := float(_elapsed_ms) * 0.001
	var z := -0.5 * trajectory_gravity * seconds * seconds
	if z <= _drop_floor_units:
		z = _drop_floor_units
		fixed = true
	_z_units = z
	offset = Vector3.UP * (_z_units / UNITS_PER_METRE)


## True when the landing starts on this step.
func _step_falloff() -> bool:
	var started_landing := false
	if landing and _elapsed_ms - landed_at_ms >= land_clip_ms:
		# The landing clip has run: cg_players.c fixes the body there.
		fixed = true
		return false
	_slide_units = DeathAnimRule.falloff_slide_distance(_elapsed_ms, falloff)
	var cell: Array = _floor_at(_slide_units)
	var floor_units: float = float(cell[0])
	var candidate := -DeathAnimRule.falloff_drop(_elapsed_ms - _fall_time_ms, trajectory_gravity)
	var has_floor := not is_nan(floor_units)
	if has_floor and candidate <= floor_units:
		# Held up: restart the curve here, as the source moves fallTime on.
		_z_units = floor_units
		var drop_needed := maxf(-floor_units, 0.0)
		var seconds := sqrt(drop_needed / (DeathAnimRule.FALLOFF_GRAVITY_SCALE * trajectory_gravity))
		_fall_time_ms = _elapsed_ms - int(seconds * 1000.0)
		if landing or floor_units < -GROUNDED_GAP_UNITS:
			# Landed, or resting below the ledge without a landing: stop. The source
			# keeps pushing the latter along the ground.
			fixed = true
	else:
		_z_units = maxf(candidate, -MAX_DROP_UNITS)
		if _z_units <= -MAX_DROP_UNITS:
			fixed = true
	if not landing and -_z_units > DeathAnimRule.FALLOFF_LAND_MIN_DROP and has_floor:
		var gap := _z_units - floor_units
		if gap < DeathAnimRule.FALLOFF_LAND_MAX_GROUND_DISTANCE and float(cell[1]) > LAND_MIN_NORMAL_UP:
			landing = true
			landed_at_ms = _elapsed_ms
			land_point = origin + forward * (_slide_units / UNITS_PER_METRE) + Vector3.UP * (floor_units / UNITS_PER_METRE)
			started_landing = true
	offset = forward * (_slide_units / UNITS_PER_METRE) + Vector3.UP * (_z_units / UNITS_PER_METRE)
	return started_landing


## [floor height relative to origin in units (NAN for none), normal up], probed once
## per cell.
func _floor_at(slide_units: float) -> Array:
	var index := int(floor(slide_units / FLOOR_CELL_UNITS + 0.5))
	if _floor_cells.has(index):
		return _floor_cells[index]
	var at := origin + forward * (float(index) * FLOOR_CELL_UNITS / UNITS_PER_METRE)
	var hit: Dictionary = _probe_floor(at)
	var cell: Array = [NAN, 0.0]
	if not hit.is_empty():
		var normal: Vector3 = hit.get("normal", Vector3.UP)
		cell = [((hit["position"] as Vector3).y - origin.y) * UNITS_PER_METRE, normal.y]
	_floor_cells[index] = cell
	return cell


func _probe_floor(at: Vector3) -> Dictionary:
	if not _probe.is_valid():
		return {}
	probes += 1
	var from := at + Vector3.UP * (PROBE_ABOVE_UNITS / UNITS_PER_METRE)
	var to := at - Vector3.UP * (MAX_DROP_UNITS / UNITS_PER_METRE)
	var result: Variant = _probe.call(from, to)
	if not result is Dictionary or not (result as Dictionary).get("position") is Vector3:
		return {}
	return result
