# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived curve tessellation: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/renderer/tr_curve.c (R_SubdividePatchToGrid, LerpDrawVert, Transpose,
# MakeMeshNormals, InvertCtrl, InvertErrorTable, PutPointsOnCurve,
# R_CreateSurfaceGridMesh), tr_bsp.c (ParseMesh, R_MergedWidthPoints,
# R_MergedHeightPoints, R_FixSharedVertexLodError[_r]), tr_surface.c (LodErrorForVolume,
# RB_SurfaceGrid), tr_local.h (MAX_GRID_SIZE), tr_init.c (r_subdivisions,
# r_lodCurveError). Copyright 1999-2005 Id Software; 2005-2012 Smokin' Guns. GNU GPL
# version 2 or later; without warranty.
class_name MapPatchGrid
extends RefCounted
## Curved surfaces (BSP patches) tessellated as the original renderer does: the control
## grid is subdivided adaptively at load, each inserted row's error is recorded, and each
## frame draws only the rows whose error is large enough for the distance.
## A grid is a Dictionary in source units: `width`, `height`, `xyz`, `st`, `lm`, `color`
## (four bytes per vertex), `normal`, `width_lod_error`, `height_lod_error`, `lod_origin`,
## `lod_radius`.
## Not ported: R_StitchAllPatches (seals T-junction cracks with a neighbour's columns).
## Vertex colours are halved as raw BSP bytes, not after R_ColorShiftLightingBytes: at
## most a rounding step apart unless the shift saturates.

## SG raises Q3's 65 so that a lower r_subdivisions cannot overflow (tr_local.h).
const MAX_GRID_SIZE := 129
## tr_init.c defaults.
const SUBDIVISIONS := 4.0
const LOD_CURVE_ERROR := 250.0


## R_SubdividePatchToGrid: `points` are the `width` x `height` control vertices, row
## by row, each {xyz, st, lm, color (four ints)}.
static func subdivide(width: int, height: int, points: Array, subdivisions: float = SUBDIVISIONS) -> Dictionary:
	var ctrl := _Ctrl.new()
	for i in range(width):
		for j in range(height):
			ctrl.put(j, i, points[j * width + i] as Dictionary)
	var error_table: Array[PackedFloat32Array] = [PackedFloat32Array(), PackedFloat32Array()]
	for dir in range(2):
		error_table[dir].resize(MAX_GRID_SIZE)
		error_table[dir].fill(0.0)
		var j := 0
		# for ( j = 0 ; j + 2 < width ; j += 2 ), with `j -= 2` after an insertion.
		while j + 2 < width:
			var max_len := 0.0
			for i in range(height):
				var a := ctrl.xyz(i, j)
				var mid := (a + ctrl.xyz(i, j + 1) * 2.0 + ctrl.xyz(i, j + 2)) * 0.25
				mid -= a
				var direction := (ctrl.xyz(i, j + 2) - a).normalized()
				var projected := direction * mid.dot(direction)
				var length := (mid - projected).length_squared()
				if length > max_len:
					max_len = length
			max_len = sqrt(max_len)
			# All the points on the lines: remove the entire columns.
			if max_len < 0.1:
				error_table[dir][j + 1] = 999.0
				j += 2
				continue
			if width + 2 > MAX_GRID_SIZE or max_len <= subdivisions:
				error_table[dir][j + 1] = 1.0 / max_len
				j += 2
				continue
			error_table[dir][j + 2] = 1.0 / max_len
			width += 2
			for i in range(height):
				var prev := _lerp(ctrl.get_vert(i, j), ctrl.get_vert(i, j + 1))
				var next := _lerp(ctrl.get_vert(i, j + 1), ctrl.get_vert(i, j + 2))
				var middle := _lerp(prev, next)
				for k in range(width - 1, j + 3, -1):
					ctrl.copy(i, k, i, k - 2)
				ctrl.put(i, j + 1, prev)
				ctrl.put(i, j + 2, middle)
				ctrl.put(i, j + 3, next)
			# `j` is not advanced: the same set is checked again.
		ctrl.transpose(width, height)
		var swap := width
		width = height
		height = swap
	_put_points_on_curve(ctrl, width, height)
	var i := 1
	while i < width - 1:
		if error_table[0][i] != 999.0:
			i += 1
			continue
		for jj in range(i + 1, width):
			for k in range(height):
				ctrl.copy(k, jj - 1, k, jj)
			error_table[0][jj - 1] = error_table[0][jj]
		width -= 1
		# The C loop still advances i here, so a run of culled columns keeps every other one.
		i += 1
	i = 1
	while i < height - 1:
		if error_table[1][i] != 999.0:
			i += 1
			continue
		for jj in range(i + 1, height):
			for k in range(width):
				ctrl.copy(jj - 1, k, jj, k)
			error_table[1][jj - 1] = error_table[1][jj]
		height -= 1
		i += 1
	# Flip for longest tristrips; the result is visually identical.
	if height > width:
		ctrl.transpose(width, height)
		error_table = _invert_error_table(error_table, width, height)
		var swap := width
		width = height
		height = swap
		ctrl.invert(width, height)
	var normals := _mesh_normals(ctrl, width, height)
	return _create_grid(ctrl, width, height, error_table, normals)


## ParseMesh: the LOD origin and radius come from the group bounds q3map stores in the
## surface's lightmapVecs, shared by every patch that must subdivide alike.
static func set_lod_group(grid: Dictionary, bounds_min: Vector3, bounds_max: Vector3) -> void:
	var origin := (bounds_min + bounds_max) * 0.5
	grid["lod_origin"] = origin
	grid["lod_radius"] = (bounds_min - origin).length()


## R_FixSharedVertexLodError over `grids` in surface order (nulls skipped): patches of
## one LOD group take the same error for the rows they share, so they drop rows alike.
static func fix_shared_vertex_lod_error(grids: Array) -> void:
	var fixed: Dictionary = {}
	for index in range(grids.size()):
		var grid1 = grids[index]
		if grid1 == null or fixed.has(index):
			continue
		fixed[index] = 2
		_fix_shared_r(grids, fixed, index + 1, grid1 as Dictionary)


## tr_surface.c LodErrorForVolume: `depth` is the LOD origin's distance along the view
## axis in source units (the caller transforms it by the entity and the camera).
static func lod_error(depth: float, lod_radius: float, curve_error: float = LOD_CURVE_ERROR) -> float:
	if curve_error < 0.0:
		return 0.0
	var d := absf(depth) - lod_radius
	if d < 1.0:
		d = 1.0
	return curve_error / d


## RB_SurfaceGrid's widthTable / heightTable: the rows and columns drawn at `error`.
static func lod_rows(lod_errors: PackedFloat32Array, size: int, error: float) -> PackedInt32Array:
	var rows := PackedInt32Array([0])
	for i in range(1, size - 1):
		if lod_errors[i] <= error:
			rows.append(i)
	rows.append(size - 1)
	return rows


## RB_SurfaceGrid's triangles over the chosen rows, as indices into the grid's own
## vertices (row * width + column): v2 v3 v1, v1 v3 v4 per quad.
static func lod_indices(grid: Dictionary, columns: PackedInt32Array, rows: PackedInt32Array) -> PackedInt32Array:
	var width := int(grid["width"])
	var out := PackedInt32Array()
	for i in range(rows.size() - 1):
		for j in range(columns.size() - 1):
			var v1 := rows[i] * width + columns[j + 1]
			var v2 := rows[i] * width + columns[j]
			var v3 := rows[i + 1] * width + columns[j]
			var v4 := rows[i + 1] * width + columns[j + 1]
			out.append_array([v2, v3, v1, v1, v3, v4])
	return out


static func _lerp(a: Dictionary, b: Dictionary) -> Dictionary:
	var ca: PackedInt32Array = a["color"]
	var cb: PackedInt32Array = b["color"]
	return {
		"xyz": ((a["xyz"] as Vector3) + (b["xyz"] as Vector3)) * 0.5,
		"st": ((a["st"] as Vector2) + (b["st"] as Vector2)) * 0.5,
		"lm": ((a["lm"] as Vector2) + (b["lm"] as Vector2)) * 0.5,
		"color": PackedInt32Array([(ca[0] + cb[0]) >> 1, (ca[1] + cb[1]) >> 1, (ca[2] + cb[2]) >> 1, (ca[3] + cb[3]) >> 1]),
	}


static func _put_points_on_curve(ctrl: _Ctrl, width: int, height: int) -> void:
	for i in range(width):
		var j := 1
		while j < height:
			var prev := _lerp(ctrl.get_vert(j, i), ctrl.get_vert(j + 1, i))
			var next := _lerp(ctrl.get_vert(j, i), ctrl.get_vert(j - 1, i))
			ctrl.put(j, i, _lerp(prev, next))
			j += 2
	for j in range(height):
		var i := 1
		while i < width:
			var prev := _lerp(ctrl.get_vert(j, i), ctrl.get_vert(j, i + 1))
			var next := _lerp(ctrl.get_vert(j, i), ctrl.get_vert(j, i - 1))
			ctrl.put(j, i, _lerp(prev, next))
			i += 2


static func _invert_error_table(table: Array[PackedFloat32Array], width: int, height: int) -> Array[PackedFloat32Array]:
	var out: Array[PackedFloat32Array] = [table[0].duplicate(), table[1].duplicate()]
	for i in range(width):
		out[1][i] = table[0][i]
	for i in range(height):
		out[0][i] = table[1][height - 1 - i]
	return out


const _NEIGHBORS := [[0, 1], [1, 1], [1, 0], [1, -1], [0, -1], [-1, -1], [-1, 0], [-1, 1]]


static func _mesh_normals(ctrl: _Ctrl, width: int, height: int) -> PackedVector3Array:
	var wrap_width := true
	for i in range(height):
		if (ctrl.xyz(i, 0) - ctrl.xyz(i, width - 1)).length_squared() > 1.0:
			wrap_width = false
			break
	var wrap_height := true
	for i in range(width):
		if (ctrl.xyz(0, i) - ctrl.xyz(height - 1, i)).length_squared() > 1.0:
			wrap_height = false
			break
	var normals := PackedVector3Array()
	normals.resize(width * height)
	for i in range(width):
		for j in range(height):
			var base := ctrl.xyz(j, i)
			var around: Array[Vector3] = []
			var good: Array[bool] = []
			for k in range(8):
				around.append(Vector3.ZERO)
				good.append(false)
				for dist in range(1, 4):
					var x: int = i + int(_NEIGHBORS[k][0]) * dist
					var y: int = j + int(_NEIGHBORS[k][1]) * dist
					if wrap_width:
						if x < 0:
							x = width - 1 + x
						elif x >= width:
							x = 1 + x - width
					if wrap_height:
						if y < 0:
							y = height - 1 + y
						elif y >= height:
							y = 1 + y - height
					if x < 0 or x >= width or y < 0 or y >= height:
						break
					var temp := ctrl.xyz(y, x) - base
					if temp.length() == 0.0:
						continue
					good[k] = true
					around[k] = temp.normalized()
					break
			var sum := Vector3.ZERO
			for k in range(8):
				if not good[k] or not good[(k + 1) & 7]:
					continue
				var normal := around[(k + 1) & 7].cross(around[k])
				if normal.length() == 0.0:
					continue
				sum += normal.normalized()
			normals[j * width + i] = sum.normalized()
	return normals


static func _create_grid(ctrl: _Ctrl, width: int, height: int, error_table: Array[PackedFloat32Array], normals: PackedVector3Array) -> Dictionary:
	var xyz := PackedVector3Array()
	var st := PackedVector2Array()
	var lm := PackedVector2Array()
	var color := PackedInt32Array()
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for j in range(height):
		for i in range(width):
			var v := ctrl.get_vert(j, i)
			xyz.append(v["xyz"])
			st.append(v["st"])
			lm.append(v["lm"])
			color.append_array(v["color"])
			lo = lo.min(v["xyz"])
			hi = hi.max(v["xyz"])
	var origin := (lo + hi) * 0.5
	return {
		"width": width, "height": height, "xyz": xyz, "st": st, "lm": lm, "color": color, "normal": normals,
		"width_lod_error": error_table[0].slice(0, width), "height_lod_error": error_table[1].slice(0, height),
		# R_CreateSurfaceGridMesh's own centre; ParseMesh replaces it with the group's.
		"lod_origin": origin, "lod_radius": (lo - origin).length(),
	}


static func _fix_shared_r(grids: Array, fixed: Dictionary, start: int, grid1: Dictionary) -> void:
	for j in range(start, grids.size()):
		var raw = grids[j]
		if raw == null or int(fixed.get(j, 0)) == 2:
			continue
		var grid2 := raw as Dictionary
		if float(grid1["lod_radius"]) != float(grid2["lod_radius"]) or grid1["lod_origin"] != grid2["lod_origin"]:
			continue
		var touch := false
		var w1 := int(grid1["width"])
		var h1 := int(grid1["height"])
		var w2 := int(grid2["width"])
		var h2 := int(grid2["height"])
		var xyz1: PackedVector3Array = grid1["xyz"]
		var xyz2: PackedVector3Array = grid2["xyz"]
		var we1: PackedFloat32Array = grid1["width_lod_error"]
		var he1: PackedFloat32Array = grid1["height_lod_error"]
		var we2: PackedFloat32Array = grid2["width_lod_error"]
		var he2: PackedFloat32Array = grid2["height_lod_error"]
		# grid1's width edges, then its height edges, against both kinds on grid2.
		for edge in range(4):
			var along_width := edge < 2
			var offset1: int
			if along_width:
				offset1 = (h1 - 1) * w1 if edge == 1 else 0
				if _merged_width(grid1, offset1):
					continue
			else:
				offset1 = w1 - 1 if edge == 3 else 0
				if _merged_height(grid1, offset1):
					continue
			var count1 := w1 if along_width else h1
			for k in range(1, count1 - 1):
				var p1: Vector3 = xyz1[k + offset1] if along_width else xyz1[w1 * k + offset1]
				var error1: float = we1[k] if along_width else he1[k]
				for m in range(2):
					var offset2 := (h2 - 1) * w2 if m == 1 else 0
					if _merged_width(grid2, offset2):
						continue
					for l in range(1, w2 - 1):
						if _close(p1, xyz2[l + offset2]):
							we2[l] = error1
							touch = true
				for m in range(2):
					var offset2 := w2 - 1 if m == 1 else 0
					if _merged_height(grid2, offset2):
						continue
					for l in range(1, h2 - 1):
						if _close(p1, xyz2[w2 * l + offset2]):
							he2[l] = error1
							touch = true
		grid2["width_lod_error"] = we2
		grid2["height_lod_error"] = he2
		if touch:
			fixed[j] = 2
			_fix_shared_r(grids, fixed, start, grid2)


static func _close(a: Vector3, b: Vector3) -> bool:
	return absf(a.x - b.x) <= 0.1 and absf(a.y - b.y) <= 0.1 and absf(a.z - b.z) <= 0.1


static func _merged_width(grid: Dictionary, offset: int) -> bool:
	var width := int(grid["width"])
	var xyz: PackedVector3Array = grid["xyz"]
	for i in range(1, width - 1):
		for j in range(i + 1, width - 1):
			if _close(xyz[i + offset], xyz[j + offset]):
				return true
	return false


static func _merged_height(grid: Dictionary, offset: int) -> bool:
	var width := int(grid["width"])
	var height := int(grid["height"])
	var xyz: PackedVector3Array = grid["xyz"]
	for i in range(1, height - 1):
		for j in range(i + 1, height - 1):
			if _close(xyz[width * i + offset], xyz[width * j + offset]):
				return true
	return false


## The fixed MAX_GRID_SIZE x MAX_GRID_SIZE `ctrl[row][column]` array of drawVerts.
class _Ctrl:
	var cells: Array = []

	func _init() -> void:
		cells.resize(MAX_GRID_SIZE * MAX_GRID_SIZE)

	func get_vert(row: int, column: int) -> Dictionary:
		var cell = cells[row * MAX_GRID_SIZE + column]
		if cell == null:
			return {"xyz": Vector3.ZERO, "st": Vector2.ZERO, "lm": Vector2.ZERO, "color": PackedInt32Array([0, 0, 0, 0])}
		return cell as Dictionary

	func xyz(row: int, column: int) -> Vector3:
		return get_vert(row, column)["xyz"]

	func put(row: int, column: int, vert: Dictionary) -> void:
		cells[row * MAX_GRID_SIZE + column] = vert

	func copy(to_row: int, to_column: int, from_row: int, from_column: int) -> void:
		cells[to_row * MAX_GRID_SIZE + to_column] = cells[from_row * MAX_GRID_SIZE + from_column]

	## tr_curve.c Transpose, including its copy-only half for the non-square part.
	func transpose(width: int, height: int) -> void:
		if width > height:
			for i in range(height):
				for j in range(i + 1, width):
					if j < height:
						var temp = cells[j * MAX_GRID_SIZE + i]
						cells[j * MAX_GRID_SIZE + i] = cells[i * MAX_GRID_SIZE + j]
						cells[i * MAX_GRID_SIZE + j] = temp
					else:
						cells[j * MAX_GRID_SIZE + i] = cells[i * MAX_GRID_SIZE + j]
		else:
			for i in range(width):
				for j in range(i + 1, height):
					if j < width:
						var temp = cells[i * MAX_GRID_SIZE + j]
						cells[i * MAX_GRID_SIZE + j] = cells[j * MAX_GRID_SIZE + i]
						cells[j * MAX_GRID_SIZE + i] = temp
					else:
						cells[i * MAX_GRID_SIZE + j] = cells[j * MAX_GRID_SIZE + i]

	## tr_curve.c InvertCtrl: mirror every row.
	func invert(width: int, height: int) -> void:
		for i in range(height):
			for j in range(width / 2):
				var temp = cells[i * MAX_GRID_SIZE + j]
				cells[i * MAX_GRID_SIZE + j] = cells[i * MAX_GRID_SIZE + width - 1 - j]
				cells[i * MAX_GRID_SIZE + width - 1 - j] = temp
