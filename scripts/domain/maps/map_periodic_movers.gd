# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived mover trajectories: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, g_mover.c:2528-2740 and bg_misc.c.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends RefCounted
## Where the original's server puts each func_rotating, func_bobbing and func_pendulum
## at a given level time. Each has a fixed trajectory the client evaluates at `cg.time`,
## so its pose is a pure function of the level time. The match and the capture driver
## both pose them from here. Source units and degrees throughout.

enum Trajectory { STATIONARY, LINEAR, SINE }

const CLASSNAMES: Array[String] = ["func_rotating", "func_bobbing", "func_pendulum"]
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

## cm_load.c, CMod_LoadSubmodels: inline model bounds are spread by one unit.
const CM_BOUNDS_SPREAD := 1.0
const PENDULUM_MIN_LENGTH := 8.0

const ROTATING_X_AXIS := 4
const ROTATING_Y_AXIS := 8
const BOBBING_X_AXIS := 1
const BOBBING_Y_AXIS := 2

## Source entity index -> {"classname", "pos": trajectory, "apos": trajectory}.
var movers: Dictionary = {}


## `entities` are `map_entity_parser.gd` records in lump order. `model_mins` maps an entity
## index to its model's lump mins, relative to the origin; a pendulum without one is skipped.
static func from_entities(entities: Array, model_mins: Dictionary = {}, mover_gravity: float = MovementSettings.MOVER_GRAVITY) -> RefCounted:
	var built: RefCounted = new()
	for raw: Variant in entities:
		var record := raw as Dictionary
		var fields := record.get("fields", {}) as Dictionary
		var index := int(record.get("index", -1))
		var classname := str(fields.get("classname", "")).to_lower()
		if classname == "func_pendulum" and not model_mins.has(index):
			continue
		var mover := mover_for(classname, fields, model_mins.get(index, Vector3.ZERO) as Vector3, mover_gravity)
		if not mover.is_empty():
			(built.get("movers") as Dictionary)[index] = mover
	return built


## `{"classname", "pos", "apos"}`, or empty when `classname` is not one of the three.
static func mover_for(classname: String, fields: Dictionary, lump_mins: Vector3, mover_gravity: float = MovementSettings.MOVER_GRAVITY) -> Dictionary:
	var mover := {}
	match classname:
		"func_rotating":
			mover = rotating(fields)
		"func_bobbing":
			mover = bobbing(fields)
		"func_pendulum":
			mover = pendulum(fields, lump_mins, mover_gravity)
	if not mover.is_empty():
		mover["classname"] = classname
	return mover


## `ent->damage`: `dmg`, default 0 for rotating and pendulum under SMOKINGUNS
## (g_mover.c:2538, :2712) and 2 for bobbing (:2659).
static func damage_of(classname: String, fields: Dictionary) -> int:
	return int(_float(fields.get("dmg", "2" if classname == "func_bobbing" else "0")))


## G_MoverPush kills what a TR_SINE mover cannot push rather than stopping for it.
static func is_sine(mover: Dictionary) -> bool:
	return int((mover.pos as Dictionary).type) == Trajectory.SINE or int((mover.apos as Dictionary).type) == Trajectory.SINE


## The farthest the origin gets from its spawn, source units: a bobber's amplitude, else 0.
static func travel_of(mover: Dictionary) -> float:
	return ((mover.pos as Dictionary).delta as Vector3).length()


## `{"origin", "angles"}`, or empty for an unknown index. A negative time gives the spawn pose.
func state(index: int, level_time_ms: int) -> Dictionary:
	if not movers.has(index):
		return {}
	var mover: Dictionary = movers[index]
	if level_time_ms < 0:
		return {"origin": (mover.pos as Dictionary).base, "angles": (mover.apos as Dictionary).base}
	return {
		"origin": evaluate(mover.pos, level_time_ms),
		"angles": evaluate(mover.apos, level_time_ms),
	}


## bg_misc.c, BG_EvaluateTrajectory for the three types these movers use.
static func evaluate(trajectory: Dictionary, at_time: int) -> Vector3:
	var base: Vector3 = trajectory.base
	var delta: Vector3 = trajectory.delta
	match int(trajectory.type):
		Trajectory.LINEAR:
			return base + delta * (float(at_time - int(trajectory.time)) * 0.001)
		Trajectory.SINE:
			var cycle := float(at_time - int(trajectory.time)) / float(trajectory.duration)
			return base + delta * sin(cycle * PI * 2.0)
	return base


## SP_func_rotating, SMOKINGUNS branch.
static func rotating(fields: Dictionary) -> Dictionary:
	var origin := source_vector(fields.get("origin", ""))
	var spawnflags := int(_float(fields.get("spawnflags", "0")))
	var func_name := str(fields.get("func", "linear")).strip_edges().get_slice(" ", 0)
	var apos := {}
	if func_name.to_lower() == "sin":
		var freq := clampf(_float(fields.get("freq", "1000")), 0.001, 20.0)
		var duration := int(_f32(1000.0 / _f32(freq)))
		apos = _trajectory(Trajectory.SINE, _angles(fields), _rotating_axis(spawnflags, _float(fields.get("delta", "0"))),
			int(float(duration) * _float(fields.get("phase", "0"))), duration)
	else:
		# The `speed` field (ent->speed), not the G_SpawnFloat("speed", "30") local,
		# which the standard branch never reads.
		var speed := _float(fields.get("speed", "0"))
		if speed == 0.0:
			speed = 100.0
		apos = _trajectory(Trajectory.LINEAR, Vector3.ZERO, _rotating_axis(spawnflags, speed), 0, 0)
	return {"pos": _trajectory(Trajectory.STATIONARY, origin, Vector3.ZERO, 0, 0), "apos": apos}


## SP_func_bobbing.
static func bobbing(fields: Dictionary) -> Dictionary:
	var origin := source_vector(fields.get("origin", ""))
	var spawnflags := int(_float(fields.get("spawnflags", "0")))
	var speed := _float(fields.get("speed", "4"))
	var height := _float(fields.get("height", "32"))
	var duration := int(_f32(speed * 1000.0))
	var delta := Vector3(0, 0, height)
	if spawnflags & BOBBING_X_AXIS:
		delta = Vector3(height, 0, 0)
	elif spawnflags & BOBBING_Y_AXIS:
		delta = Vector3(0, height, 0)
	return {
		"pos": _trajectory(Trajectory.SINE, origin, delta, int(float(duration) * _float(fields.get("phase", "0"))), duration),
		"apos": _trajectory(Trajectory.STATIONARY, Vector3.ZERO, Vector3.ZERO, 0, 0),
	}


## SP_func_pendulum, with `lump_mins` the model's mins as the BSP stores them.
static func pendulum(fields: Dictionary, lump_mins: Vector3, mover_gravity: float = MovementSettings.MOVER_GRAVITY) -> Dictionary:
	var origin := source_vector(fields.get("origin", ""))
	var speed := _float(fields.get("speed", "30"))
	var duration := pendulum_duration(lump_mins.z, mover_gravity)
	return {
		"pos": _trajectory(Trajectory.STATIONARY, origin, Vector3.ZERO, 0, 0),
		"apos": _trajectory(Trajectory.SINE, _angles(fields), Vector3(0, 0, speed),
			int(float(duration) * _float(fields.get("phase", "0"))), duration),
	}


## SP_func_pendulum's period in ms for a model whose lump mins z is `lump_mins_z`.
static func pendulum_duration(lump_mins_z: float, mover_gravity: float = MovementSettings.MOVER_GRAVITY) -> int:
	var length := maxf(absf(lump_mins_z - CM_BOUNDS_SPREAD), PENDULUM_MIN_LENGTH)
	var freq := _f32(1.0 / (PI * 2.0) * sqrt(mover_gravity / (3.0 * length)))
	return int(_f32(1000.0 / freq))


## SP_func_rotating's axis choice: X_AXIS turns roll, Y_AXIS pitch, else yaw.
static func _rotating_axis(spawnflags: int, amount: float) -> Vector3:
	if spawnflags & ROTATING_X_AXIS:
		return Vector3(0, 0, amount)
	if spawnflags & ROTATING_Y_AXIS:
		return Vector3(amount, 0, 0)
	return Vector3(0, amount, 0)


static func _trajectory(type: Trajectory, base: Vector3, delta: Vector3, time: int, duration: int) -> Dictionary:
	return {"type": type, "base": base, "delta": delta, "time": time, "duration": duration}


## The C code stores these intermediate results in `float`s before truncating them.
static func _f32(value: float) -> float:
	return PackedFloat32Array([value])[0]


## g_spawn.c: "angle" is the F_ANGLEHACK yaw-only form of "angles".
static func _angles(fields: Dictionary) -> Vector3:
	if fields.has("angles"):
		return source_vector(fields.angles)
	if fields.has("angle"):
		return Vector3(0.0, _float(fields.angle), 0.0)
	return Vector3.ZERO


static func source_vector(value: Variant) -> Vector3:
	var parts := str(value).split_floats(" ", false)
	if parts.size() < 3:
		return Vector3.ZERO
	return Vector3(parts[0], parts[1], parts[2])


static func _float(value: Variant) -> float:
	return str(value).to_float()
