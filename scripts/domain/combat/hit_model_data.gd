# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived .hit file layout and parse order: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_hit.c G_ParseHitFile
# (818-1069) and G_LoadHitFiles (1078-1105), code/game/bg_public.h hit file
# structures (1470-1570).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The parsed `{lower,upper,head}.hit` hit model, with the per-frame values the query needs
## precomputed at parse time. Positions are MD3 fixed point, 1/64 Quake unit. `parse()` never
## crashes: bad input gives `ok` false and an `error`.

const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")
const SourceMath = preload("res://scripts/domain/combat/source_math.gd")

const HIT_IDENT: int = 21
const MAX_HITFILE: int = 30000
const MAX_HIT_FRAMES: int = 300
const HIT_DEATHANIM_OFFSET: int = 437
const MD3_SCALE: float = 1.0 / 64.0

const HEADER_BYTES: int = 6
const TAG_BYTES: int = 24
const MESH_NAME_BYTES: int = 20
const MESH_HEADER_BYTES: int = 38
const MESH_FRAME_BYTES: int = 12

var ok: bool = false
var error: String = ""

## `numFrames` of each file, indexed by `HitLocations.PART_*` (slot 0 unused).
var part_frame_counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0])
## `numMeshes` as declared by each file, indexed by part.
var part_mesh_counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0])

## `hit_data->tag_torso[f]`, read from lower.hit. Angles are stored after
## `AnglesNormalize180`, as the source does at load time.
var tag_torso_angles: PackedVector3Array = PackedVector3Array()
var tag_torso_origins: PackedVector3Array = PackedVector3Array()
## `hit_data->tag_head[f]`, read from upper.hit.
var tag_head_angles: PackedVector3Array = PackedVector3Array()
var tag_head_origins: PackedVector3Array = PackedVector3Array()

## Raw mesh headers, one entry per location, in the file's integer units.
var mesh_loaded: PackedByteArray = PackedByteArray()
var mesh_a1: PackedInt32Array = PackedInt32Array()
var mesh_a2: PackedInt32Array = PackedInt32Array()
var mesh_length: PackedInt32Array = PackedInt32Array()
var mesh_dir1: PackedVector3Array = PackedVector3Array()
var mesh_dir2: PackedVector3Array = PackedVector3Array()

## Per-frame positions for every mesh, flattened: frame `f` of location `i` is at
## `mesh_frame_base[i] + f`, with `mesh_frame_count[i]` frames.
var mesh_frame_base: PackedInt32Array = PackedInt32Array()
var mesh_frame_count: PackedInt32Array = PackedInt32Array()
## The raw shorts, kept exact (a short fits a float32 without rounding).
var raw_normals: PackedVector3Array = PackedVector3Array()
var raw_origins: PackedVector3Array = PackedVector3Array()

## Exactly as SetupLines derives them: `VectorNormalize`, then `* MD3_SCALE`.
var unit_normals: PackedVector3Array = PackedVector3Array()
var scaled_origins: PackedVector3Array = PackedVector3Array()
var scaled_a1: PackedFloat64Array = PackedFloat64Array()
var scaled_a2: PackedFloat64Array = PackedFloat64Array()
var scaled_length: PackedFloat64Array = PackedFloat64Array()
## SetupLines' edge offsets depend only on the header and frame 0, so they are constant per
## location: `AnglesNormalize180(vectoangles(pos[0].normal) - vectoangles(dirN))`.
var edge1_angles: PackedVector3Array = PackedVector3Array()
var edge2_angles: PackedVector3Array = PackedVector3Array()
## 8 per location, edge1 (cos p, sin p, cos y, sin y) then edge2: all AngleVectors reads.
var edge_trig: PackedFloat64Array = PackedFloat64Array()


func _init() -> void:
	mesh_loaded.resize(HitLocations.COUNT)
	mesh_a1.resize(HitLocations.COUNT)
	mesh_a2.resize(HitLocations.COUNT)
	mesh_length.resize(HitLocations.COUNT)
	mesh_dir1.resize(HitLocations.COUNT)
	mesh_dir2.resize(HitLocations.COUNT)
	mesh_frame_base.resize(HitLocations.COUNT)
	mesh_frame_count.resize(HitLocations.COUNT)
	scaled_a1.resize(HitLocations.COUNT)
	scaled_a2.resize(HitLocations.COUNT)
	scaled_length.resize(HitLocations.COUNT)
	edge1_angles.resize(HitLocations.COUNT)
	edge2_angles.resize(HitLocations.COUNT)
	edge_trig.resize(HitLocations.COUNT * 8)


## `G_LoadHitFiles`: lower, then upper, then head. The first failure wins.
static func parse(lower_bytes: PackedByteArray, upper_bytes: PackedByteArray,
		head_bytes: PackedByteArray) -> RefCounted:
	var data: RefCounted = new()
	var failure: String = data._parse_part(lower_bytes, HitLocations.PART_LOWER, "lower.hit")
	if failure.is_empty():
		failure = data._parse_part(upper_bytes, HitLocations.PART_UPPER, "upper.hit")
	if failure.is_empty():
		failure = data._parse_part(head_bytes, HitLocations.PART_HEAD, "head.hit")
	if failure.is_empty():
		failure = data._finish()
	data.ok = failure.is_empty()
	data.error = failure
	return data


## As SetupLines, TagOffset and GetVectorOfPart choose it: if either MD3 frame is a death
## frame, both become 0.
static func hit_frames(frame: int, old_frame: int) -> Vector2i:
	if frame < HIT_DEATHANIM_OFFSET or old_frame < HIT_DEATHANIM_OFFSET:
		return Vector2i.ZERO
	return Vector2i(frame - HIT_DEATHANIM_OFFSET, old_frame - HIT_DEATHANIM_OFFSET)


## PORT DEVIATION: the source indexes `pos[MAX_HIT_FRAMES]` unchecked, reading zeros or the
## next mesh past `numFrames`; this falls back to frame 0. No frame animation.cfg can
## produce is out of range.
func clamp_frame(part: int, hit_frame: int) -> int:
	if hit_frame < 0 or hit_frame >= part_frame_counts[part]:
		return 0
	return hit_frame


func _parse_part(bytes: PackedByteArray, part: int, label: String) -> String:
	var length: int = bytes.size()
	if length == 0:
		return "hit file not found or empty: %s" % label
	if length >= MAX_HITFILE:
		return "hit file too large: %s is %d, max allowed is %d" % [label, length, MAX_HITFILE]
	if length < HEADER_BYTES:
		return "hit file truncated in header: %s" % label
	var ident: int = bytes.decode_s16(0)
	var num_frames: int = bytes.decode_s16(2)
	var num_meshes: int = bytes.decode_s16(4)
	if ident != HIT_IDENT:
		return "no valid hitfile: %s ident %d frames %d meshes %d" % [label, ident, num_frames, num_meshes]
	# PORT GUARD: the source trusts these counts and would overflow its arrays.
	if num_frames < 1 or num_frames > MAX_HIT_FRAMES:
		return "hit file %s has %d frames, expected 1..%d" % [label, num_frames, MAX_HIT_FRAMES]
	if num_meshes < 0 or num_meshes > HitLocations.COUNT:
		return "hit file %s has %d meshes, expected 0..%d" % [label, num_meshes, HitLocations.COUNT]
	part_frame_counts[part] = num_frames
	part_mesh_counts[part] = num_meshes
	var pos: int = HEADER_BYTES

	if part != HitLocations.PART_HEAD:
		if pos + num_frames * TAG_BYTES > length:
			return "hit file truncated in tags: %s" % label
		var angles_out := PackedVector3Array()
		var origins_out := PackedVector3Array()
		angles_out.resize(num_frames)
		origins_out.resize(num_frames)
		for f: int in range(num_frames):
			var angles := Vector3(bytes.decode_float(pos), bytes.decode_float(pos + 4), bytes.decode_float(pos + 8))
			var origin := Vector3(bytes.decode_float(pos + 12), bytes.decode_float(pos + 16), bytes.decode_float(pos + 20))
			if not angles.is_finite() or not origin.is_finite():
				return "hit file %s has a non-finite tag in frame %d" % [label, f]
			angles_out[f] = SourceMath.angles_normalize_180(angles)
			origins_out[f] = origin
			pos += TAG_BYTES
		if part == HitLocations.PART_UPPER:
			tag_head_angles = angles_out
			tag_head_origins = origins_out
		else:
			tag_torso_angles = angles_out
			tag_torso_origins = origins_out

	for m: int in range(num_meshes):
		if pos + MESH_HEADER_BYTES + num_frames * MESH_FRAME_BYTES > length:
			return "hit file truncated in mesh %d: %s" % [m, label]
		var name: String = _read_name(bytes, pos)
		pos += MESH_NAME_BYTES
		var location: int = HitLocations.index_for_mesh(part, name)
		if location == HitLocations.NONE:
			return "invalid mesh found %s in %s" % [name, label]
		# A repeated name overwrites the earlier mesh, as the source's memcpy does.
		mesh_a1[location] = bytes.decode_s16(pos)
		mesh_a2[location] = bytes.decode_s16(pos + 2)
		mesh_dir1[location] = Vector3(bytes.decode_s16(pos + 4), bytes.decode_s16(pos + 6), bytes.decode_s16(pos + 8))
		mesh_dir2[location] = Vector3(bytes.decode_s16(pos + 10), bytes.decode_s16(pos + 12), bytes.decode_s16(pos + 14))
		mesh_length[location] = bytes.decode_s16(pos + 16)
		pos += MESH_HEADER_BYTES - MESH_NAME_BYTES
		mesh_frame_base[location] = raw_normals.size()
		mesh_frame_count[location] = num_frames
		for f: int in range(num_frames):
			raw_normals.append(Vector3(bytes.decode_s16(pos), bytes.decode_s16(pos + 2), bytes.decode_s16(pos + 4)))
			raw_origins.append(Vector3(bytes.decode_s16(pos + 6), bytes.decode_s16(pos + 8), bytes.decode_s16(pos + 10)))
			pos += MESH_FRAME_BYTES
		mesh_loaded[location] = 1
	return ""


## `char name[20]` compared with strcmp: stops at the first NUL.
static func _read_name(bytes: PackedByteArray, pos: int) -> String:
	var end: int = pos
	while end < pos + MESH_NAME_BYTES and bytes[end] != 0:
		end += 1
	return bytes.slice(pos, end).get_string_from_ascii()


func _finish() -> String:
	# PORT GUARD: the source leaves a location that no file names as zeros and
	# tests it anyway. A model missing a location is refused here instead.
	for location: int in range(HitLocations.COUNT):
		if mesh_loaded[location] == 0:
			return "hit model has no mesh %s" % HitLocations.MESH_NAMES[location]
	unit_normals.resize(raw_normals.size())
	scaled_origins.resize(raw_origins.size())
	for index: int in range(raw_normals.size()):
		# VectorNormalize leaves a zero vector at zero.
		unit_normals[index] = raw_normals[index].normalized()
		scaled_origins[index] = raw_origins[index] * MD3_SCALE
	for location: int in range(HitLocations.COUNT):
		scaled_a1[location] = mesh_a1[location] * MD3_SCALE
		scaled_a2[location] = mesh_a2[location] * MD3_SCALE
		scaled_length[location] = mesh_length[location] * MD3_SCALE
		var norm_angles: Vector3 = SourceMath.vectoangles(raw_normals[mesh_frame_base[location]])
		edge1_angles[location] = SourceMath.angles_normalize_180(norm_angles - SourceMath.vectoangles(mesh_dir1[location]))
		edge2_angles[location] = SourceMath.angles_normalize_180(norm_angles - SourceMath.vectoangles(mesh_dir2[location]))
		var k: float = PI * 2.0 / 360.0
		var e1: Vector3 = edge1_angles[location]
		var e2: Vector3 = edge2_angles[location]
		var i: int = location * 8
		edge_trig[i] = cos(e1.x * k)
		edge_trig[i + 1] = sin(e1.x * k)
		edge_trig[i + 2] = cos(e1.y * k)
		edge_trig[i + 3] = sin(e1.y * k)
		edge_trig[i + 4] = cos(e2.x * k)
		edge_trig[i + 5] = sin(e2.x * k)
		edge_trig[i + 6] = cos(e2.y * k)
		edge_trig[i + 7] = sin(e2.y * k)
	return ""
