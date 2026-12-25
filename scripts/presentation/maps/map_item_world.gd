# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived entity lighting: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/renderer/tr_bsp.c (R_ColorShiftLightingBytes, R_LoadLightGrid, R_LoadEntities),
# tr_light.c (R_SetupEntityLightingGrid, R_SetupEntityLighting) and tr_init.c defaults.
# Copyright 1999-2005 Id Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; without warranty.
extends RefCounted
## The light grid the original renderer lights an item's model from, read from the BSP's
## own lumps in source units, so nothing depends on how the reader converted the world.
## Only a reference capture reads this.

const LUMP_MODELS := 7
const LUMP_LIGHTGRID := 15
## tr_bsp.c: shifted by r_mapOverBrightBits (2) - tr.overbrightBits (0 in a window).
const LIGHT_SHIFT := 2
## tr_init.c defaults, both CVAR_CHEAT.
const AMBIENT_SCALE := 0.6
const DIRECTED_SCALE := 1.0
## tr.identityLight is 1 in a window; the minimum add is identityLight * 32 and the
## ambient clamp identityLightByte, 255.
const MINIMUM_AMBIENT := 32.0
const IDENTITY_LIGHT_BYTE := 255.0
const FUNCTABLE_SIZE := 1024

var _grid := PackedByteArray()
var _grid_origin := Vector3.ZERO
var _grid_size := Vector3(64, 64, 128)
var _grid_bounds := Vector3i.ZERO
var error := ""


static func from_bsp(path: String, worldspawn: Dictionary) -> RefCounted:
	var world: RefCounted = new()
	world.call("_load", path, worldspawn)
	return world


func _load(path: String, worldspawn: Dictionary) -> void:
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
	# The grid is laid out over model 0, the world: its bounds fix the cell count.
	var models := lumps[LUMP_MODELS]
	var world_mins := Vector3(data.decode_float(models.x), data.decode_float(models.x + 4), data.decode_float(models.x + 8))
	var world_maxs := Vector3(data.decode_float(models.x + 12), data.decode_float(models.x + 16), data.decode_float(models.x + 20))
	_load_grid(data, lumps[LUMP_LIGHTGRID], world_mins, world_maxs, worldspawn)


func _load_grid(data: PackedByteArray, lump: Vector2i, world_mins: Vector3, world_maxs: Vector3, worldspawn: Dictionary) -> void:
	# R_LoadEntities: worldspawn's "gridsize", else 64 64 128.
	var words := str(worldspawn.get("gridsize", "")).split(" ", false)
	if words.size() == 3:
		_grid_size = Vector3(words[0].to_float(), words[1].to_float(), words[2].to_float())
	var bounds := Vector3i.ZERO
	for axis in range(3):
		_grid_origin[axis] = _grid_size[axis] * ceilf(world_mins[axis] / _grid_size[axis])
		var top := _grid_size[axis] * floorf(world_maxs[axis] / _grid_size[axis])
		bounds[axis] = int((top - _grid_origin[axis]) / _grid_size[axis]) + 1
	if lump.y != bounds.x * bounds.y * bounds.z * 8:
		# R_LoadLightGrid: "light grid mismatch" leaves the world without grid data.
		return
	_grid_bounds = bounds
	_grid = data.slice(lump.x, lump.x + lump.y)
	for point in range(0, _grid.size(), 8):
		_shift_bytes(_grid, point)
		_shift_bytes(_grid, point + 3)


static func _shift_bytes(bytes: PackedByteArray, at: int) -> void:
	var red := int(bytes[at]) << LIGHT_SHIFT
	var green := int(bytes[at + 1]) << LIGHT_SHIFT
	var blue := int(bytes[at + 2]) << LIGHT_SHIFT
	var top := maxi(red, maxi(green, blue))
	if top > 255:
		red = red * 255 / top
		green = green * 255 / top
		blue = blue * 255 / top
	bytes[at] = red
	bytes[at + 1] = green
	bytes[at + 2] = blue


func has_grid() -> bool:
	return not _grid.is_empty()


## R_SetupEntityLighting for an entity at `origin` with no dynamic lights in view:
## {"ambient", "directed" (0-255 floats), "direction" (unit, world space)}.
func light_at(origin: Vector3) -> Dictionary:
	var ambient := Vector3.ZERO
	var directed := Vector3.ZERO
	var direction := Vector3.ZERO
	if _grid.is_empty():
		# RDF_NOWORLDMODEL or a grid-less map: identityLight * 150 from the sun direction.
		ambient = Vector3.ONE * 150.0
		directed = Vector3.ONE * 150.0
		direction = Vector3(0.45, 0.3, 0.9).normalized()
	else:
		var local := origin - _grid_origin
		var cell := Vector3i.ZERO
		var frac := Vector3.ZERO
		for axis in range(3):
			var v := local[axis] / _grid_size[axis]
			cell[axis] = int(floorf(v))
			frac[axis] = v - floorf(v)
			if cell[axis] < 0:
				cell[axis] = 0
			elif cell[axis] >= _grid_bounds[axis] - 1:
				cell[axis] = _grid_bounds[axis] - 1
		var step := Vector3i(8, 8 * _grid_bounds.x, 8 * _grid_bounds.x * _grid_bounds.y)
		var base := cell.x * step.x + cell.y * step.y + cell.z * step.z
		var total := 0.0
		for corner in range(8):
			var factor := 1.0
			var at := base
			for axis in range(3):
				if corner & (1 << axis):
					factor *= frac[axis]
					at += step[axis]
				else:
					factor *= 1.0 - frac[axis]
			if at < 0 or at + 8 > _grid.size():
				continue
			if int(_grid[at]) + int(_grid[at + 1]) + int(_grid[at + 2]) == 0:
				continue	# samples in walls
			total += factor
			ambient += factor * Vector3(_grid[at], _grid[at + 1], _grid[at + 2])
			directed += factor * Vector3(_grid[at + 3], _grid[at + 4], _grid[at + 5])
			var lat := int(_grid[at + 7]) * (FUNCTABLE_SIZE / 256)
			var lng := int(_grid[at + 6]) * (FUNCTABLE_SIZE / 256)
			direction += factor * Vector3(_sin_table((lat + FUNCTABLE_SIZE / 4) & (FUNCTABLE_SIZE - 1)) * _sin_table(lng),
				_sin_table(lat) * _sin_table(lng), _sin_table((lng + FUNCTABLE_SIZE / 4) & (FUNCTABLE_SIZE - 1)))
		if total > 0.0 and total < 0.99:
			ambient /= total
			directed /= total
		ambient *= AMBIENT_SCALE
		directed *= DIRECTED_SCALE
		direction = direction.normalized() if direction.length() > 0.0 else Vector3.ZERO
	ambient += Vector3.ONE * MINIMUM_AMBIENT
	ambient = ambient.min(Vector3.ONE * IDENTITY_LIGHT_BYTE)
	return {"ambient": ambient, "directed": directed, "direction": direction}


## tr.sinTable.
static func _sin_table(index: int) -> float:
	return sin(float(index) * TAU / float(FUNCTABLE_SIZE))
