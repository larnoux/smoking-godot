# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived box trace: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/qcommon/cm_trace.c (CM_Trace, CM_TraceThroughBrush, CM_TransformedBoxTrace),
# cm_load.c CM_BoundBrush, server/sv_world.c SV_ClipMoveToEntities.
# Copyright 1999-2005 Id Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; without warranty.
extends RefCounted
## What the original server needs from a BSP to place an item: its solid brushes, for
## the drop-to-floor trace. Everything is in source units, read from the BSP's own
## lumps, so nothing depends on how the reader converted the world for drawing.

const LUMP_SHADERS := 1
const LUMP_PLANES := 2
const LUMP_MODELS := 7
const LUMP_BRUSHES := 8
const LUMP_BRUSHSIDES := 9
const CONTENTS_SOLID := 1
## cm_local.h. A trace stops this far short of a plane so it never starts inside one.
const SURFACE_CLIP_EPSILON := 0.125

## One entry per solid world brush: [mins, maxs, planes], planes as [normal, dist].
var _brushes: Array[Array] = []
## The same, per BSP model (0 is the world), for add_brush_model.
var _model_brushes: Array[Array] = []
var error := ""


static func from_bsp(path: String) -> RefCounted:
	var world: RefCounted = new()
	world.call("_load", path)
	return world


func _load(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		error = "item_world_bsp_unreadable"
		return
	var data := file.get_buffer(file.get_length())
	if data.size() < 8 + 17 * 8 or data.slice(0, 4).get_string_from_ascii() != "IBSP":
		error = "item_world_bsp_invalid"
		return
	var lumps: Array[Vector2i] = []
	for index in range(17):
		lumps.append(Vector2i(data.decode_s32(8 + index * 8), data.decode_s32(12 + index * 8)))
	var shader_contents: Array[int] = []
	var shaders := lumps[LUMP_SHADERS]
	for offset in range(shaders.x, shaders.x + shaders.y, 72):
		shader_contents.append(data.decode_s32(offset + 68))
	var planes: Array[Array] = []
	var plane_lump := lumps[LUMP_PLANES]
	for offset in range(plane_lump.x, plane_lump.x + plane_lump.y, 16):
		planes.append([Vector3(data.decode_float(offset), data.decode_float(offset + 4), data.decode_float(offset + 8)), data.decode_float(offset + 12)])
	var models := lumps[LUMP_MODELS]
	# Every model's solid brushes are kept: a brush entity's join through add_brush_model
	# once the caller knows it is solid and where it stands.
	var brushes := lumps[LUMP_BRUSHES]
	var sides := lumps[LUMP_BRUSHSIDES]
	for model in range(models.y / 40):
		var first_brush := data.decode_s32(models.x + model * 40 + 32)
		var brush_count := data.decode_s32(models.x + model * 40 + 36)
		var solid: Array[Array] = []
		for brush in range(first_brush, first_brush + brush_count):
			var offset := brushes.x + brush * 12
			var first_side := data.decode_s32(offset)
			var side_count := data.decode_s32(offset + 4)
			var shader := data.decode_s32(offset + 8)
			if shader < 0 or shader >= shader_contents.size() or not (shader_contents[shader] & CONTENTS_SOLID) or side_count < 6:
				continue
			var brush_planes: Array[Array] = []
			for side in range(first_side, first_side + side_count):
				brush_planes.append(planes[data.decode_s32(sides.x + side * 8)])
			# CM_BoundBrush: the first six sides are the axial ones, -x +x -y +y -z +z.
			var mins := Vector3(-float(brush_planes[0][1]), -float(brush_planes[2][1]), -float(brush_planes[4][1]))
			var maxs := Vector3(float(brush_planes[1][1]), float(brush_planes[3][1]), float(brush_planes[5][1]))
			solid.append([mins, maxs, brush_planes])
		_model_brushes.append(solid)
	if not _model_brushes.is_empty():
		_brushes.append_array(_model_brushes[0])


## Brush model `*N` at `origin`, source units, unrotated: SV_ClipMoveToEntities's
## CM_TransformedBoxTrace at r.currentOrigin, with no rotation. Returns the brushes added.
func add_brush_model(model: int, origin: Vector3) -> int:
	if model <= 0 or model >= _model_brushes.size():
		return 0
	for brush: Array in _model_brushes[model]:
		var moved: Array[Array] = []
		for plane: Array in brush[2]:
			var normal: Vector3 = plane[0]
			moved.append([normal, float(plane[1]) + normal.dot(origin)])
		_brushes.append([(brush[0] as Vector3) + origin, (brush[1] as Vector3) + origin, moved])
	return (_model_brushes[model] as Array).size()


func brush_count() -> int:
	return _brushes.size()


## FinishSpawningItem's drop: the box swept 4096 units straight down against MASK_SOLID.
## Returns {"endpos", "fraction", "startsolid"} in source units.
func drop_to_floor(origin: Vector3, mins: Vector3, maxs: Vector3) -> Dictionary:
	return trace(origin, origin - Vector3(0, 0, 4096), mins, maxs)


## CM_Trace for a box against every solid world brush. The BSP walk only chooses
## which brushes to test; testing all of them gives the same answer.
func trace(start: Vector3, end: Vector3, mins: Vector3, maxs: Vector3) -> Dictionary:
	# CM_Trace moves a symmetric box: the offset recentres it on the start point.
	var offset := (mins + maxs) * 0.5
	var half := maxs - offset
	var from := start + offset
	var to := end + offset
	var sweep_mins := from.min(to) - half
	var sweep_maxs := from.max(to) + half
	var fraction := 1.0
	var startsolid := false
	for brush: Array in _brushes:
		var brush_mins: Vector3 = brush[0]
		var brush_maxs: Vector3 = brush[1]
		if sweep_mins.x > brush_maxs.x or sweep_mins.y > brush_maxs.y or sweep_mins.z > brush_maxs.z \
				or sweep_maxs.x < brush_mins.x or sweep_maxs.y < brush_mins.y or sweep_maxs.z < brush_mins.z:
			continue
		var result := _trace_through_brush(brush[2], from, to, half, fraction)
		if result < 0.0:
			startsolid = true
		elif result < fraction:
			fraction = result
	if startsolid:
		fraction = 0.0
	return {"endpos": start + (end - start) * fraction, "fraction": fraction, "startsolid": startsolid}


## CM_TraceThroughBrush. Returns the new fraction, 2.0 for no hit, -1.0 when the box
## starts inside the brush.
static func _trace_through_brush(planes: Array[Array], from: Vector3, to: Vector3, half: Vector3, best: float) -> float:
	var enter_frac := -1.0
	var leave_frac := 1.0
	var startout := false
	for plane: Array in planes:
		var normal: Vector3 = plane[0]
		# dist - DotProduct(offsets[signbits], normal): the box corner deepest into it.
		var dist: float = float(plane[1]) + absf(normal.x) * half.x + absf(normal.y) * half.y + absf(normal.z) * half.z
		var d1 := from.dot(normal) - dist
		var d2 := to.dot(normal) - dist
		if d1 > 0.0:
			startout = true
		# Completely in front of this face: no contact with the brush.
		if d1 > 0.0 and (d2 >= SURFACE_CLIP_EPSILON or d2 >= d1):
			return 2.0
		if d1 <= 0.0 and d2 <= 0.0:
			continue
		if d1 > d2:
			var entering := maxf((d1 - SURFACE_CLIP_EPSILON) / (d1 - d2), 0.0)
			if entering > enter_frac:
				enter_frac = entering
		else:
			var leaving := minf((d1 + SURFACE_CLIP_EPSILON) / (d1 - d2), 1.0)
			if leaving < leave_frac:
				leave_frac = leaving
	if not startout:
		return -1.0
	if enter_frac < leave_frac and enter_frac > -1.0 and enter_frac < best:
		return maxf(enter_frac, 0.0)
	return 2.0
