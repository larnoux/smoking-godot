# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived hit model query: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_hit.c SetupLines (56-136),
# LineHitsPlane (145-164), SmallestDistance (172-208), CheckIntersection
# (216-273), TagOffset (281-311), G_BuildHitModel (322-363), GetVectorOfPart
# (370-435), G_NearestPart (442-510) and G_HitModelCheck (521-542).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Which of the 19 body locations a shot line strikes, ported from `G_HitModelCheck` with its quirks.
## A query allocates nothing; an instance is not safe to share between threads.

const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")
const HitModelData = preload("res://scripts/domain/combat/hit_model_data.gd")
const HitPose = preload("res://scripts/domain/combat/hit_pose.gd")
const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const SourceMath = preload("res://scripts/domain/combat/source_math.gd")

## LineHitsPlane's parallel threshold.
const SMALL: float = 0.001
## A part further than this from `end` is never ranked.
const NEAREST_START_DISTANCE: float = 999.0

const COUNT: int = HitLocations.COUNT
const DEG: float = PI * 2.0 / 360.0

var last_location: int = -1
## False after a miss or a `locate` that fell back to the nearest part.
var last_exact: bool = false
var last_hit_point: Vector3 = Vector3.ZERO
var last_tested_order: PackedInt32Array = PackedInt32Array()
var last_tested_count: int = 0

var placed_upper_origin: Vector3 = Vector3.ZERO
var placed_upper_angles: Vector3 = Vector3.ZERO
var placed_head_origin: Vector3 = Vector3.ZERO
## Applied to the head origin and the bending cylinders; never to the legs or `placed_upper_*`.
var placed_tilt: Transform3D = Transform3D.IDENTITY

var _data: HitModelData = null
var _prepared: bool = false
var _cyl_start: PackedVector3Array = PackedVector3Array()
var _cyl_dir: PackedVector3Array = PackedVector3Array()
var _upright_dir: PackedVector3Array = PackedVector3Array()
var _cyl_end: PackedVector3Array = PackedVector3Array()
var _qv: PackedFloat64Array = PackedFloat64Array()
var _sqrt_v: PackedFloat64Array = PackedFloat64Array()
var _edge1: PackedVector3Array = PackedVector3Array()
var _edge2: PackedVector3Array = PackedVector3Array()
var _edges_ready: PackedByteArray = PackedByteArray()
var _s: PackedFloat64Array = PackedFloat64Array()
var _t: PackedFloat64Array = PackedFloat64Array()
var _near_dist: PackedFloat64Array = PackedFloat64Array()
# 0 untested, 1 miss, 2 hit, for the current ray.
var _verdict: PackedByteArray = PackedByteArray()
var _verdict_point: PackedVector3Array = PackedVector3Array()
var _trace_start: Vector3 = Vector3.ZERO
var _trace_dir: Vector3 = Vector3.ZERO
var _tag_origin: Vector3 = Vector3.ZERO
var _tag_angles: Vector3 = Vector3.ZERO
# As AngleVectors evaluates vectoangles' exact degree values: none is exactly zero.
var _cos_90: float = cos(90.0 * DEG)
var _cos_270: float = cos(270.0 * DEG)
var _cos_minus_90: float = cos(-90.0 * DEG)
var _cos_minus_270: float = cos(-270.0 * DEG)
var _sin_180: float = sin(180.0 * DEG)
var _part_locations: Array[PackedInt32Array] = [PackedInt32Array(), PackedInt32Array(),
	PackedInt32Array(), PackedInt32Array()]
var _bends: PackedByteArray = PackedByteArray()


func _init() -> void:
	# Packed arrays are values in GDScript: each member is resized by name.
	_cyl_start.resize(COUNT)
	_cyl_dir.resize(COUNT)
	_upright_dir.resize(COUNT)
	_cyl_end.resize(COUNT)
	_qv.resize(COUNT)
	_sqrt_v.resize(COUNT)
	_edge1.resize(COUNT)
	_edge2.resize(COUNT)
	_edges_ready.resize(COUNT)
	_s.resize(COUNT)
	_t.resize(COUNT)
	_near_dist.resize(COUNT)
	_verdict.resize(COUNT)
	_verdict_point.resize(COUNT)
	last_tested_order.resize(COUNT)
	_bends.resize(COUNT)
	for location: int in range(COUNT):
		var part: int = HitLocations.PARTS[location]
		_part_locations[part].append(location)
		_bends[location] = 1 if part != HitLocations.PART_LOWER else 0


func hit_model_check(data: HitModelData, pose: HitPose, start: Vector3, end: Vector3) -> int:
	if not prepare_pose(data, pose):
		_clear_result()
		return -1
	return check_prepared(start, end)


func check_prepared(start: Vector3, end: Vector3) -> int:
	_clear_result()
	if not _prepared:
		return -1
	_rank_parts(start, end)
	_replay_order()
	return last_location


## Not source behaviour: a miss answers the first part G_NearestPart ranks; -1 only for an unusable model or pose.
func locate(data: HitModelData, pose: HitPose, start: Vector3, end: Vector3) -> int:
	var exact: int = hit_model_check(data, pose, start, end)
	if exact != -1 or not _prepared:
		return exact
	# `bestpart` starts at 0: with nothing ranked this is the head, as the source's first round picks.
	var best: int = 0
	var best_dist: float = NEAREST_START_DISTANCE
	for location: int in range(COUNT):
		var dist: float = _near_dist[location]
		if dist < best_dist and dist > 0.0:
			best_dist = dist
			best = location
	last_location = best
	last_exact = false
	last_hit_point = nearest_point(best)
	return best


func prepare_pose(data: HitModelData, pose: HitPose) -> bool:
	_prepared = false
	_data = data
	if data == null or not data.ok or pose == null:
		return false
	if not (pose.origin.is_finite() and pose.legs_angles.is_finite() and pose.torso_angles.is_finite()
			and pose.head_angles.is_finite() and is_finite(pose.legs_backlerp) and is_finite(pose.torso_backlerp)
			and is_finite(pose.lean_tilt) and is_finite(pose.lean_pivot)):
		return false

	var lower_origin: Vector3 = pose.origin
	var lower_angles: Vector3 = pose.legs_angles
	var legs_frames: Vector2i = _part_frames(data, HitLocations.PART_LOWER, pose.legs_frame, pose.legs_old_frame)

	_tag_offset(lower_origin, lower_angles, data.tag_torso_origins, data.tag_torso_angles,
		legs_frames, pose.legs_backlerp)
	var upper_origin: Vector3 = _tag_origin
	var upper_angles: Vector3 = _tag_angles + pose.torso_angles

	# TagOffset(tag_head, torso), then the angles are REPLACED by the view angles.
	var torso_frames: Vector2i = _part_frames(data, HitLocations.PART_UPPER, pose.torso_frame, pose.torso_old_frame)
	_tag_offset(upper_origin, upper_angles, data.tag_head_origins, data.tag_head_angles,
		torso_frames, pose.torso_backlerp)
	var head_origin: Vector3 = _tag_origin
	placed_upper_origin = upper_origin
	placed_upper_angles = upper_angles
	placed_head_origin = head_origin

	_place_part_group(data, HitLocations.PART_LOWER, lower_origin, lower_angles, legs_frames, pose.legs_backlerp, true)
	_place_part_group(data, HitLocations.PART_UPPER, upper_origin, upper_angles, torso_frames, pose.torso_backlerp, true)
	# The head passes lerp == NULL: always hit frame 0, never interpolated.
	_place_part_group(data, HitLocations.PART_HEAD, head_origin, pose.head_angles, Vector2i.ZERO, 0.0, false)
	placed_tilt = Transform3D.IDENTITY
	if pose.lean_tilt != 0.0:
		_tilt_placed(pose)
	_prepared = true
	return true


func _tilt_placed(pose: HitPose) -> void:
	var yaw: float = pose.head_angles.y * SourceMath.DEG_TO_RAD
	var turn: Transform3D = LeanRules.tilt_transform(
		pose.lean_tilt, Vector3(cos(yaw), sin(yaw), 0.0), placed_upper_origin)
	if turn == Transform3D.IDENTITY:
		return
	placed_tilt = turn
	var basis: Basis = turn.basis
	for location: int in range(COUNT):
		if not _bends[location]:
			continue
		var cyl_start: Vector3 = turn * _cyl_start[location]
		var cyl_dir: Vector3 = basis * _cyl_dir[location]
		_cyl_start[location] = cyl_start
		_cyl_dir[location] = cyl_dir
		_cyl_end[location] = turn * _cyl_end[location]
		_qv[location] = cyl_start.dot(cyl_dir)
		_sqrt_v[location] = cyl_dir.dot(cyl_dir)
	placed_head_origin = turn * placed_head_origin


func cylinder_start(location: int) -> Vector3:
	return _cyl_start[location]


func cylinder_direction(location: int) -> Vector3:
	return _cyl_dir[location]


func cylinder_end(location: int) -> Vector3:
	return _cyl_end[location]


## The direction `a2` is measured along.
func cylinder_edge1(location: int) -> Vector3:
	_ensure_edges(location)
	return _edge1[location]


## The direction `a1` is measured along.
func cylinder_edge2(location: int) -> Vector3:
	_ensure_edges(location)
	return _edge2[location]


## GetVectorOfPart's axis point for the last ranking; NaN distance where the source divides by zero.
func nearest_point(location: int) -> Vector3:
	var s: float = _s[location]
	var half: float = _data.scaled_length[location] * 0.5
	if absf(s - half) > half:
		return _cyl_end[location]
	return _cyl_start[location] + _cyl_dir[location] * s


func nearest_distance(location: int) -> float:
	return _near_dist[location]


func _clear_result() -> void:
	last_location = -1
	last_exact = false
	last_hit_point = Vector3.ZERO
	last_tested_count = 0


static func _part_frames(data: HitModelData, part: int, frame: int, old_frame: int) -> Vector2i:
	var frames: Vector2i = HitModelData.hit_frames(frame, old_frame)
	return Vector2i(data.clamp_frame(part, frames.x), data.clamp_frame(part, frames.y))


## `TagOffset` into `_tag_origin`, `_tag_angles`. Angles lerp unwrapped: across +-180 they swing the long way.
func _tag_offset(offset_origin: Vector3, offset_angles: Vector3, tag_origins: PackedVector3Array,
		tag_angles: PackedVector3Array, frames: Vector2i, backlerp: float) -> void:
	var forward_lerp: float = 1.0 - backlerp
	var old_origin: Vector3 = tag_origins[frames.y]
	var old_angles: Vector3 = tag_angles[frames.y]
	var tag: Vector3 = old_origin + (tag_origins[frames.x] - old_origin) * forward_lerp
	var angles: Vector3 = old_angles + (tag_angles[frames.x] - old_angles) * forward_lerp
	var rotated: Vector3 = SourceMath.rotate_vector_around_vector(offset_angles, tag)
	_tag_origin = offset_origin + rotated
	_tag_angles = offset_angles + angles


## SetupLines' placement: from the NEW frame toward the old by `backlerp`, normal not renormalised.
func _place_part_group(data: HitModelData, part: int, group_origin: Vector3, group_angles: Vector3,
		frames: Vector2i, backlerp: float, lerp: bool) -> void:
	var c0: float = cos(group_angles.x * SourceMath.DEG_TO_RAD)
	var s0: float = sin(group_angles.x * SourceMath.DEG_TO_RAD)
	var c1: float = cos(group_angles.y * SourceMath.DEG_TO_RAD)
	var s1: float = sin(group_angles.y * SourceMath.DEG_TO_RAD)
	var c2: float = cos(group_angles.z * SourceMath.DEG_TO_RAD)
	var s2: float = sin(group_angles.z * SourceMath.DEG_TO_RAD)
	var rotation := Basis(
		SourceMath.rotate_with_trig(Vector3(1, 0, 0), c0, s0, c1, s1, c2, s2),
		SourceMath.rotate_with_trig(Vector3(0, 1, 0), c0, s0, c1, s1, c2, s2),
		SourceMath.rotate_with_trig(Vector3(0, 0, 1), c0, s0, c1, s1, c2, s2))
	var normals: PackedVector3Array = data.unit_normals
	var origins: PackedVector3Array = data.scaled_origins
	var bases: PackedInt32Array = data.mesh_frame_base
	var lengths: PackedFloat64Array = data.scaled_length
	var fx: int = frames.x
	var fy: int = frames.y
	var locations: PackedInt32Array = _part_locations[part]
	for location: int in locations:
		var base: int = bases[location]
		var direction: Vector3 = normals[base + fx]
		var origin: Vector3 = origins[base + fx]
		if lerp:
			direction += (normals[base + fy] - direction) * backlerp
			origin += (origins[base + fy] - origin) * backlerp
		# `_turn` inlined for speed; keep the two in step.
		var dx: float = direction.x
		var dy: float = direction.y
		var dz: float = direction.z
		var cp: float
		var sp: float
		var cy: float
		var sy: float
		if dx == 0.0 and dy == 0.0:
			cy = 1.0
			sy = 0.0
			if dz > 0.0:
				cp = _cos_minus_90
				sp = -1.0
			else:
				cp = _cos_minus_270
				sp = 1.0
		else:
			var h: float = sqrt(dx * dx + dy * dy)
			if dx != 0.0:
				if dy == 0.0:
					cy = 1.0 if dx > 0.0 else -1.0
					sy = 0.0 if dx > 0.0 else _sin_180
				else:
					cy = dx / h
					sy = dy / h
			elif dy > 0.0:
				cy = _cos_90
				sy = 1.0
			else:
				cy = _cos_270
				sy = -1.0
			var r: float = sqrt(h * h + dz * dz)
			cp = h / r
			sp = -dz / r
		var cpt: float = cp * c0 - sp * s0
		var cyt: float = cy * c1 - sy * s1
		var cyl_dir: Vector3 = Vector3(cpt * cyt, cpt * (sy * c1 + cy * s1), -(sp * c0 + cp * s0)).normalized()
		var cyl_start: Vector3 = rotation * origin + group_origin
		_cyl_dir[location] = cyl_dir
		_upright_dir[location] = cyl_dir
		_cyl_start[location] = cyl_start
		_cyl_end[location] = cyl_start + cyl_dir * lengths[location]
		_qv[location] = cyl_start.dot(cyl_dir)
		_sqrt_v[location] = cyl_dir.dot(cyl_dir)
		_edges_ready[location] = 0


func _turn(direction: Vector3, cos_pitch: float, sin_pitch: float, cos_yaw: float, sin_yaw: float) -> Vector3:
	var dx: float = direction.x
	var dy: float = direction.y
	var dz: float = direction.z
	var cp: float
	var sp: float
	var cy: float
	var sy: float
	if dx == 0.0 and dy == 0.0:
		cy = 1.0
		sy = 0.0
		if dz > 0.0:
			cp = _cos_minus_90
			sp = -1.0
		else:
			cp = _cos_minus_270
			sp = 1.0
	else:
		var h: float = sqrt(dx * dx + dy * dy)
		if dx != 0.0:
			if dy == 0.0:
				cy = 1.0 if dx > 0.0 else -1.0
				sy = 0.0 if dx > 0.0 else _sin_180
			else:
				cy = dx / h
				sy = dy / h
		elif dy > 0.0:
			cy = _cos_90
			sy = 1.0
		else:
			cy = _cos_270
			sy = -1.0
		var r: float = sqrt(h * h + dz * dz)
		cp = h / r
		sp = -dz / r
	var cpt: float = cp * cos_pitch - sp * sin_pitch
	var spt: float = sp * cos_pitch + cp * sin_pitch
	var cyt: float = cy * cos_yaw - sy * sin_yaw
	var syt: float = sy * cos_yaw + cy * sin_yaw
	return Vector3(cpt * cyt, cpt * syt, -spt).normalized()


## A bent part's edges come from the upright axis, then turn, so SetupLines' quirk is not re-run.
func _ensure_edges(location: int) -> void:
	if _edges_ready[location] == 1:
		return
	var trig: PackedFloat64Array = _data.edge_trig
	var i: int = location * 8
	var cyl_dir: Vector3 = _upright_dir[location]
	var edge1: Vector3 = _turn(cyl_dir, trig[i], trig[i + 1], trig[i + 2], trig[i + 3]).normalized()
	var edge2: Vector3 = _turn(cyl_dir, trig[i + 4], trig[i + 5], trig[i + 6], trig[i + 7]).normalized()
	if placed_tilt != Transform3D.IDENTITY and _bends[location] == 1:
		edge1 = placed_tilt.basis * edge1
		edge2 = placed_tilt.basis * edge2
	_edge1[location] = edge1
	_edge2[location] = edge2
	_edges_ready[location] = 1


## SmallestDistance's divisions are kept: a line perpendicular to an axis gives NaN, as C floats do.
func _rank_parts(start: Vector3, end: Vector3) -> void:
	_trace_start = start
	# VectorNormalize: a zero-length line stays zero.
	var trace_dir: Vector3 = (end - start).normalized()
	_trace_dir = trace_dir
	var lengths: PackedFloat64Array = _data.scaled_length
	var pu: float = start.dot(trace_dir)
	var sqrt_u: float = trace_dir.dot(trace_dir)
	for location: int in range(COUNT):
		_verdict[location] = 0
		var cyl_start: Vector3 = _cyl_start[location]
		var cyl_dir: Vector3 = _cyl_dir[location]
		var uv: float = trace_dir.dot(cyl_dir)
		var sqrt_v: float = _sqrt_v[location]
		var c1: float = pu - cyl_start.dot(trace_dir)
		var c2: float = start.dot(cyl_dir) - _qv[location]
		var factor: float = sqrt_u / uv
		var s: float = -(factor * c2 - c1) / (uv - factor * sqrt_v)
		factor = uv / sqrt_v
		_t[location] = (factor * c2 - c1) / (sqrt_u - factor * uv)
		_s[location] = s
		# SOURCE QUIRK: GetVectorOfPart compares |s - length/2| with Distance(midpoint, start),
		# so the END is used even when the nearest axis point lies before the start.
		var half: float = lengths[location] * 0.5
		if absf(s - half) > half:
			_near_dist[location] = _cyl_end[location].distance_to(end)
		else:
			_near_dist[location] = (cyl_start + cyl_dir * s).distance_to(end)


## Each round takes the smallest distance strictly above the last; the first index wins a tie.
func _replay_order() -> void:
	var mindist: float = 0.0
	for round_index: int in range(COUNT):
		var best_dist: float = NEAREST_START_DISTANCE
		var best: int = 0
		for location: int in range(COUNT):
			var dist: float = _near_dist[location]
			if dist < best_dist and dist > mindist:
				best_dist = dist
				best = location
		mindist = best_dist
		var verdict: int = _verdict[best]
		if verdict == 0:
			last_tested_order[last_tested_count] = best
			last_tested_count += 1
			verdict = 2 if _check_intersection(best) else 1
			_verdict[best] = verdict
		if verdict == 2:
			last_location = best
			last_exact = true
			last_hit_point = _verdict_point[best]
			return
		if best_dist == NEAREST_START_DISTANCE:
			return


func _check_intersection(location: int) -> bool:
	var cyl_start: Vector3 = _cyl_start[location]
	var cyl_dir: Vector3 = _cyl_dir[location]
	var length: float = _data.scaled_length[location]
	var a1: float = _data.scaled_a1[location]
	var a2: float = _data.scaled_a2[location]
	var trace_p: Vector3 = _trace_start + _trace_dir * _t[location]
	var cyl_p: Vector3 = cyl_start + cyl_dir * _s[location]

	var half: float = length * 0.5
	var diff: Vector3 = trace_p - cyl_p
	var midpoint: Vector3 = cyl_start + cyl_dir * half
	var p: Vector3 = midpoint + diff
	if p.distance_to(trace_p) > half:
		# SOURCE QUIRK: both caps share the normal `cyl_dir`: the end-cap branch never runs.
		var dot: float = cyl_dir.dot(_trace_dir)
		if dot < SMALL and dot > -SMALL:
			var dot_end: float = cyl_dir.dot(_trace_dir)
			if dot_end < SMALL and dot_end > -SMALL:
				return false
			trace_p = _line_hits_plane(_cyl_end[location], cyl_dir)
			cyl_p = _cyl_end[location]
		else:
			trace_p = _line_hits_plane(cyl_start, cyl_dir)
			cyl_p = cyl_start

	# distance(p, g) = |(p - q) * n|, as two dot products subtracted (source order).
	_ensure_edges(location)
	var edge1: Vector3 = _edge1[location]
	var edge2: Vector3 = _edge2[location]
	var dist1: float = absf(edge2.dot(trace_p) - edge2.dot(cyl_p))
	var dist2: float = absf(edge1.dot(trace_p) - edge1.dot(cyl_p))
	if dist1 > a1 or dist2 > a2:
		return false

	# SOURCE QUIRK: C reads `dist1*dist1/a1*a1` as dist1^2; past one unit the root is NaN and the hit stands.
	var dist2_check: float = sqrt(1.0 - dist1 * dist1 / a1 * a1) * a2
	if dist2 > dist2_check:
		return false
	_verdict_point[location] = trace_p
	return true


## `LineHitsPlane` for a line the caller has found not parallel.
func _line_hits_plane(plane_origin: Vector3, plane_normal: Vector3) -> Vector3:
	var w: Vector3 = _trace_start - plane_origin
	var s: float = -plane_normal.dot(w) / plane_normal.dot(_trace_dir)
	return _trace_start + _trace_dir * s
