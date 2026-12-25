extends RefCounted
## Where the original's server rules put each func_train at a given level time. The client
## evaluates the trajectory it was sent at its own `cg.time` (CG_CalcEntityLerpPositions),
## so a train's position is a pure function of the level time. Follows SP_func_train,
## Reached_Train and G_MoverTeam (g_mover.c) and BG_EvaluateTrajectory (bg_misc.c).
## Source units and degrees. Movers are assumed never blocked: a train that pushes a
## player backs up its trTime, which a capture cannot see.

const FRAMETIME_MSEC := 100
const SERVER_FRAME_MSEC := 50
## SV_SpawnServer's three settle frames and one after the clients reconnect, then
## SV_Frame every 1000 / sv_fps ms.
const SPAWN_FRAMES: Array[int] = [0, 100, 200, 300]
const FIRST_RUNNING_FRAME := 450
const DEFAULT_TRAIN_SPEED := 100.0
const DEFAULT_TRAIN_ASPEED := 90.0

const TRAIN_MOV_SYNC_SPEEDUP := 8
const TRAIN_MOV_SYNC_SLOWDOWN := 16
const TRAIN_ROT_SYNC_SPEEDUP := 32
const TRAIN_ROT_SYNC_SLOWDOWN := 64
const TRAIN_ROTATION_ONLY := 128
const TRAIN_RELATIVE_MOVE := 256
## Iteration guard: one leg per server frame at most, so this covers hours of level time.
const MAX_LEGS := 1000000

## Source entity index -> train record, for every func_train whose path resolves.
var trains: Dictionary = {}
## Why a func_train could not be placed, by source entity index.
var unresolved: Dictionary = {}

var _corners: Array[Dictionary] = []


## `entities` is every BSP entity in lump order, each `{"index": int, "fields": {...}}`
## with the raw key/value strings (map_entity_parser.gd records).
static func from_entities(entities: Array) -> RefCounted:
	var phase: RefCounted = new()
	phase.call("_build", entities)
	return phase


## The first server frame whose level time is at or after `time_ms`.
static func frame_at_or_after(time_ms: int) -> int:
	for frame: int in SPAWN_FRAMES:
		if time_ms <= frame:
			return frame
	if time_ms <= FIRST_RUNNING_FRAME:
		return FIRST_RUNNING_FRAME
	return int(ceil(float(time_ms) / SERVER_FRAME_MSEC)) * SERVER_FRAME_MSEC


## The last server frame at or before `time_ms`, or -1 before the level's first frame.
static func frame_at_or_before(time_ms: int) -> int:
	if time_ms < 0:
		return -1
	if time_ms >= FIRST_RUNNING_FRAME:
		return int(floor(float(time_ms) / SERVER_FRAME_MSEC)) * SERVER_FRAME_MSEC
	var found := -1
	for frame: int in SPAWN_FRAMES:
		if frame <= time_ms:
			found = frame
	return found


## q_math.c AngleSubtract, per component.
static func angles_subtract(a: Vector3, b: Vector3) -> Vector3:
	var result := a - b
	for axis in range(3):
		while result[axis] > 180.0:
			result[axis] -= 360.0
		while result[axis] < -180.0:
			result[axis] += 360.0
	return result


## `{"origin": Vector3, "angles": Vector3}` in source space for the train at source
## entity index `index` at `level_time_ms`, or an empty dictionary when the original
## has not placed it yet (before its setup frame) or the train is unknown.
func train_state(index: int, level_time_ms: int) -> Dictionary:
	if not trains.has(index):
		return {}
	var train: Dictionary = trains[index]
	var setup_frame := frame_at_or_after(FRAMETIME_MSEC)
	var snapshot_frame := frame_at_or_before(level_time_ms)
	if snapshot_frame < setup_frame:
		return {}
	var corner: int = int(train.first_corner)
	var leg_start := setup_frame
	for _leg in range(MAX_LEGS):
		var next: int = int(_corners[corner].next)
		var leg := _leg_for(train, corner, next)
		# A corner wait holds the train at pos1 until Think_BeginMoving's frame.
		var moving_from := leg_start
		var wait_ms: int = int(round(float(_corners[corner].wait) * 1000.0))
		if wait_ms != 0:
			moving_from = frame_at_or_after(leg_start + wait_ms)
			if snapshot_frame < moving_from:
				return {"origin": leg.pos1, "angles": leg.apos1}
		var reached := frame_at_or_after(moving_from + int(leg.duration))
		if reached > snapshot_frame:
			return _evaluate(leg, moving_from, level_time_ms)
		# Every corner on a started train's path has a successor (_path_is_linked), so
		# Reached_Train's "just stop" case cannot arise here.
		leg_start = reached
		corner = next
	return {}


func _evaluate(leg: Dictionary, trajectory_time: int, level_time_ms: int) -> Dictionary:
	var move_ms := clampi(level_time_ms - trajectory_time, 0, int(leg.duration))
	var turn_ms := clampi(level_time_ms - trajectory_time, 0, int(leg.aduration))
	var pos1: Vector3 = leg.pos1
	var apos1: Vector3 = leg.apos1
	var move: Vector3 = leg.pos2 - leg.pos1
	var turn: Vector3 = angles_subtract(leg.apos2, leg.apos1)
	return {
		"origin": pos1 + move * (float(move_ms) / float(leg.duration)),
		"angles": apos1 + turn * (float(turn_ms) / float(leg.aduration)),
	}


## Reached_Train's trajectory for the leg from `corner` to `next`.
func _leg_for(train: Dictionary, corner: int, next: int) -> Dictionary:
	var from: Dictionary = _corners[corner]
	var to: Dictionary = _corners[next]
	var flags: int = int(train.spawnflags) | int(from.spawnflags)
	var pos1: Vector3 = from.origin
	var pos2: Vector3 = to.origin
	if flags & TRAIN_ROTATION_ONLY:
		pos1 = train.origin
		pos2 = train.origin
	elif flags & TRAIN_RELATIVE_MOVE:
		var offset: Vector3 = train.origin - _corners[int(train.first_corner)].origin
		pos1 += offset
		pos2 += offset
	var speed: float = float(from.speed) if float(from.speed) != 0.0 else float(train.speed)
	speed = maxf(speed, 1.0)
	var aspeed: float = float(from.aspeed) if float(from.aspeed) != 0.0 else float(train.aspeed)
	aspeed = maxf(aspeed, 1.0)
	var duration := maxi(int((pos2 - pos1).length() * 1000.0 / speed), 1)
	var aduration := maxi(int(angles_subtract(to.angles, from.angles).length() * 1000.0 / aspeed), 1)
	var rot_up := flags & TRAIN_ROT_SYNC_SPEEDUP != 0
	var rot_down := flags & TRAIN_ROT_SYNC_SLOWDOWN != 0
	var mov_up := flags & TRAIN_MOV_SYNC_SPEEDUP != 0
	var mov_down := flags & TRAIN_MOV_SYNC_SLOWDOWN != 0
	if aduration > duration:
		if rot_up and mov_down:
			duration = (duration + aduration) / 2
			aduration = duration
		elif rot_up:
			aduration = duration
		elif mov_down:
			duration = aduration
	elif duration > aduration:
		if rot_down and mov_up:
			duration = (duration + aduration) / 2
			aduration = duration
		elif rot_down:
			aduration = duration
		elif mov_up:
			duration = aduration
	return {"pos1": pos1, "pos2": pos2, "apos1": from.angles, "apos2": to.angles, "duration": duration, "aduration": aduration}


func _build(entities: Array) -> void:
	var corner_of_entity: Dictionary = {}
	var by_targetname: Dictionary = {}
	var ordered: Array[Dictionary] = []
	for raw: Variant in entities:
		var record := raw as Dictionary
		var fields := record.get("fields", {}) as Dictionary
		var entry := {"index": int(record.get("index", -1)), "fields": fields, "classname": str(fields.get("classname", "")).to_lower()}
		ordered.append(entry)
		var targetname := str(fields.get("targetname", ""))
		if not targetname.is_empty():
			if not by_targetname.has(targetname):
				by_targetname[targetname] = []
			(by_targetname[targetname] as Array).append(entry)
		if entry.classname == "path_corner":
			corner_of_entity[entry.index] = _corners.size()
			_corners.append({
				"index": entry.index,
				"origin": source_vector(fields.get("origin", "")),
				"angles": _angles(fields),
				"speed": _float(fields.get("speed", "0")),
				"aspeed": _float(fields.get("aspeed", "0")),
				"wait": _float(fields.get("wait", "0")),
				"spawnflags": int(_float(fields.get("spawnflags", "0"))),
				"target": str(fields.get("target", "")),
				"next": -1,
			})
	# Think_SetupTrainTargets: each corner's next is the first path_corner, in entity
	# order, among the entities its target names (G_Find walks g_entities in order).
	for corner: Dictionary in _corners:
		corner.next = _first_corner(by_targetname, corner_of_entity, str(corner.target))
	for entry: Dictionary in ordered:
		if entry.classname != "func_train":
			continue
		var fields: Dictionary = entry.fields
		var first := _first_corner(by_targetname, corner_of_entity, str(fields.get("target", "")))
		if first < 0:
			unresolved[entry.index] = "target_not_found"
			continue
		if not _path_is_linked(first):
			unresolved[entry.index] = "corner_without_target"
			continue
		trains[entry.index] = {
			"first_corner": first,
			"origin": source_vector(fields.get("origin", "")),
			"speed": _float(fields.get("speed", "0")) if _float(fields.get("speed", "0")) != 0.0 else DEFAULT_TRAIN_SPEED,
			"aspeed": _float(fields.get("aspeed", str(DEFAULT_TRAIN_ASPEED))),
			"spawnflags": int(_float(fields.get("spawnflags", "0"))),
		}


## Think_SetupTrainTargets gives up, leaving the train unstarted, when any corner on
## the loop from the first one lacks a path_corner target.
func _path_is_linked(first: int) -> bool:
	var seen: Dictionary = {}
	var corner := first
	while not seen.has(corner):
		seen[corner] = true
		corner = int(_corners[corner].next)
		if corner < 0:
			return false
	return true


func _first_corner(by_targetname: Dictionary, corner_of_entity: Dictionary, targetname: String) -> int:
	if targetname.is_empty() or not by_targetname.has(targetname):
		return -1
	for entry: Dictionary in by_targetname[targetname]:
		if entry.classname == "path_corner":
			return int(corner_of_entity[entry.index])
	return -1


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
