# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived light grid: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/renderer/tr_bsp.c:1649-1688 (R_LoadLightGrid), 1701-1703 and 1762-1765
# (default and worldspawn `gridsize`), code/renderer/tr_light.c:127-230
# (R_SetupEntityLightingGrid) and 283-370 (R_SetupEntityLighting). Copyright
# 1999-2005 Id Software; 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without
# warranty.
extends RefCounted
## The map's light grid, sampled the way the original lights a model: every entity
## that is not part of the world (players, their weapons, items) takes an ambient
## colour and one directed light from the grid cell around its lighting origin,
## blended over the eight surrounding cells. The world itself is lightmapped and
## never reads this.
##
## Values come back as the original's 0-255 bytes divided by 255, which is how the
## map's own materials use their lightmaps, so a model and the floor under it agree.

const TaggedFile = preload("res://scripts/adapters/files/tagged_file.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

## A release ships no BSP, so the grid is also baked into a sidecar beside the map
## bundles, exactly as `load_bsp` leaves it, colours already shifted.
const SIDECAR_DIRECTORY := "res://assets/_restricted_derivatives/map_bundles"
const SIDECAR_SUFFIX := ".lightgrid"
const SIDECAR_MAGIC := "SGLG"
const SIDECAR_VERSION: int = 1
const _SIDECAR_REFUSALS := {
	TaggedFile.REFUSED_SHORT: "light_grid_sidecar_bad_magic",
	TaggedFile.REFUSED_TAG: "light_grid_sidecar_bad_magic",
	TaggedFile.REFUSED_VERSION: "light_grid_sidecar_version",
}
const HEADER_LUMPS: int = 17
const LUMP_ENTITIES: int = 0
const LUMP_MODELS: int = 7
const LUMP_LIGHTVOLS: int = 15
## tr_bsp.c:1701-1703.
const DEFAULT_GRID_SIZE := Vector3(64.0, 64.0, 128.0)
## tr_init.c:1104-1105, both cheat-protected defaults.
const AMBIENT_SCALE: float = 0.6
const DIRECTED_SCALE: float = 1.0
## tr_light.c:318-323: every entity gets this added to its ambient light, windowed
## identityLight being 1.
const MINIMUM_AMBIENT_BYTE: float = 32.0

var grid_size := DEFAULT_GRID_SIZE
var grid_origin := Vector3.ZERO
var bounds := Vector3i.ZERO
## Eight bytes a cell: ambient RGB, directed RGB, then the direction's two angles.
## Colours are already shifted by the windowed overbright rule.
var data := PackedByteArray()
var unit_scale: float = 32.0
var error: String = ""
var sidecar_directory: String = SIDECAR_DIRECTORY


## Returns `error`, empty on success. Without the BSP file the sidecar stands in. A map
## compiled without light has no grid, and every sample is the no-world fallback.
func load_bsp(path: String, source_units_per_metre: float) -> String:
	unit_scale = source_units_per_metre
	error = ""
	data = PackedByteArray()
	if not FileAccess.file_exists(path):
		var sidecar := sidecar_directory.path_join(sidecar_name(path))
		if FileAccess.file_exists(sidecar):
			return load_sidecar(sidecar, source_units_per_metre)
	_read(path)
	return error


static func sidecar_name(bsp_path: String) -> String:
	return bsp_path.get_file().get_basename() + SIDECAR_SUFFIX


## Writes the grid as it is held, valid or not, so a map compiled without one reads back
## to the same invalid state and the same error. Returns an error string, empty on success.
func save_sidecar(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return "light_grid_sidecar_unwritable"
	TaggedFile.write_header(file, TaggedFile.ascii_tag(SIDECAR_MAGIC), SIDECAR_VERSION)
	file.store_8(1 if is_valid() else 0)
	var message := error.to_utf8_buffer()
	file.store_32(message.size())
	file.store_buffer(message)
	for axis: int in range(3):
		file.store_float(grid_size[axis])
	for axis: int in range(3):
		file.store_float(grid_origin[axis])
	for axis: int in range(3):
		file.store_32(bounds[axis])
	file.store_32(data.size())
	file.store_buffer(data)
	file.close()
	return ""


## Returns `error`, empty on success. The saved colours are already shifted.
func load_sidecar(path: String, source_units_per_metre: float) -> String:
	unit_scale = source_units_per_metre
	error = ""
	data = PackedByteArray()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		error = "light_grid_sidecar_unreadable"
		return error
	# Nine bytes: the header and the validity byte.
	var refused := TaggedFile.refusal(file, TaggedFile.ascii_tag(SIDECAR_MAGIC), SIDECAR_VERSION, _SIDECAR_REFUSALS, 9)
	if not refused.is_empty():
		error = refused
		return error
	var valid: bool = file.get_8() != 0
	if file.get_length() - file.get_position() < 4:
		error = "light_grid_sidecar_truncated"
		return error
	var message_length: int = file.get_32()
	# Message, six floats, three i32 and the data length.
	if file.get_length() - file.get_position() < message_length + 24 + 12 + 4:
		error = "light_grid_sidecar_truncated"
		return error
	var message := file.get_buffer(message_length).get_string_from_utf8()
	var size := Vector3.ZERO
	var origin := Vector3.ZERO
	var extent := Vector3i.ZERO
	for axis: int in range(3):
		size[axis] = file.get_float()
	for axis: int in range(3):
		origin[axis] = file.get_float()
	for axis: int in range(3):
		extent[axis] = file.get_32()
	var length: int = file.get_32()
	if file.get_length() - file.get_position() < length:
		error = "light_grid_sidecar_truncated"
		return error
	if valid and length != extent.x * extent.y * extent.z * 8:
		error = "light_grid_sidecar_truncated"
		return error
	grid_size = size
	grid_origin = origin
	bounds = extent
	data = file.get_buffer(length)
	error = message
	return error


func is_valid() -> bool:
	return error.is_empty() and not data.is_empty()


func _read(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		error = "light_grid_bsp_unreadable"
		return
	if file.get_buffer(4).get_string_from_ascii() != "IBSP":
		error = "light_grid_not_ibsp"
		return
	file.get_32()
	var offsets := PackedInt64Array()
	var lengths := PackedInt64Array()
	for _index: int in range(HEADER_LUMPS):
		offsets.append(file.get_32())
		lengths.append(file.get_32())
	file.seek(offsets[LUMP_ENTITIES])
	grid_size = _worldspawn_grid_size(file.get_buffer(lengths[LUMP_ENTITIES]).get_string_from_ascii())
	if lengths[LUMP_MODELS] < 24:
		error = "light_grid_no_world_model"
		return
	file.seek(offsets[LUMP_MODELS])
	var mins := Vector3(file.get_float(), file.get_float(), file.get_float())
	var maxs := Vector3(file.get_float(), file.get_float(), file.get_float())
	var maxs_on_grid := Vector3.ZERO
	for axis: int in range(3):
		grid_origin[axis] = grid_size[axis] * ceilf(mins[axis] / grid_size[axis])
		maxs_on_grid[axis] = grid_size[axis] * floorf(maxs[axis] / grid_size[axis])
		bounds[axis] = int((maxs_on_grid[axis] - grid_origin[axis]) / grid_size[axis]) + 1
	var points: int = bounds.x * bounds.y * bounds.z
	if points <= 0 or lengths[LUMP_LIGHTVOLS] != points * 8:
		error = "light_grid_mismatch"
		return
	file.seek(offsets[LUMP_LIGHTVOLS])
	data = file.get_buffer(lengths[LUMP_LIGHTVOLS])
	for index: int in range(0, data.size(), 8):
		_shift(index)
		_shift(index + 3)


## R_ColorShiftLightingBytes with the windowed defaults (see map_lighting.gd).
func _shift(index: int) -> void:
	var red := int(data[index]) << 2
	var green := int(data[index + 1]) << 2
	var blue := int(data[index + 2]) << 2
	var maximum := maxi(red, maxi(green, blue))
	if maximum > 255:
		red = int(red * 255.0 / maximum)
		green = int(green * 255.0 / maximum)
		blue = int(blue * 255.0 / maximum)
	data[index] = red
	data[index + 1] = green
	data[index + 2] = blue


## R_LoadEntities reads only the first entity, the worldspawn.
static func _worldspawn_grid_size(entities: String) -> Vector3:
	var end := entities.find("}")
	var worldspawn := entities.substr(0, end) if end >= 0 else entities
	var key := worldspawn.to_lower().find("\"gridsize\"")
	if key < 0:
		return DEFAULT_GRID_SIZE
	var value_start := worldspawn.find("\"", key + 10)
	var value_end := worldspawn.find("\"", value_start + 1)
	if value_start < 0 or value_end < 0:
		return DEFAULT_GRID_SIZE
	var parts := worldspawn.substr(value_start + 1, value_end - value_start - 1).split(" ", false)
	if parts.size() != 3:
		return DEFAULT_GRID_SIZE
	var size := Vector3(parts[0].to_float(), parts[1].to_float(), parts[2].to_float())
	return size if size.x > 0.0 and size.y > 0.0 and size.z > 0.0 else DEFAULT_GRID_SIZE


## The light on a model whose lighting origin is `point`, in Godot world space.
## Returns `ambient` and `directed` as Colors of byte/255 and `direction`, the unit
## vector toward the light in Godot world space. The ambient already carries the
## minimum add and the clamp; the directed light is left unclamped, as the original
## clamps only the per-vertex sum.
func sample(point: Vector3) -> Dictionary:
	return _sample(point, false)


## `sample` with the original's sine table for the direction: tr_init.c:1223 fills 1024
## entries including both endpoints, tr_light.c:217-230 indexes it in steps of four,
## cosine a quarter table ahead with wrap.
func sample_original(point: Vector3) -> Dictionary:
	return _sample(point, true)


static func _table(angle: int) -> float:
	return sin(float((angle * 4) & 1023) * TAU / 1023.0)


func _sample(point: Vector3, original: bool) -> Dictionary:
	var ambient := Vector3.ZERO
	var directed := Vector3.ZERO
	var direction := Vector3.ZERO
	if not is_valid():
		# tr_light.c:309-316, the lighting a model gets with no world grid.
		ambient = Vector3(150.0, 150.0, 150.0)
		directed = ambient
		direction = Vector3(1.0, 1.0, 1.0).normalized()
	else:
		var source := SourceAxes.to_source(point, unit_scale) - grid_origin
		var cell := Vector3i.ZERO
		var fraction := Vector3.ZERO
		for axis: int in range(3):
			var v: float = source[axis] / grid_size[axis]
			cell[axis] = int(floorf(v))
			fraction[axis] = v - cell[axis]
			cell[axis] = clampi(cell[axis], 0, bounds[axis] - 1)
		var total := 0.0
		for corner: int in range(8):
			var factor := 1.0
			var at := cell
			for axis: int in range(3):
				if corner & (1 << axis):
					factor *= fraction[axis]
					# The original steps past the last cell here and reads its
					# neighbour row; staying on the last cell keeps the read in bounds.
					at[axis] = mini(at[axis] + 1, bounds[axis] - 1)
				else:
					factor *= 1.0 - fraction[axis]
			var base: int = (at.x + at.y * bounds.x + at.z * bounds.x * bounds.y) * 8
			if int(data[base]) + int(data[base + 1]) + int(data[base + 2]) == 0:
				continue  # a sample inside a wall
			total += factor
			ambient += factor * Vector3(data[base], data[base + 1], data[base + 2])
			directed += factor * Vector3(data[base + 3], data[base + 4], data[base + 5])
			if original:
				var a := int(data[base + 7])
				var b := int(data[base + 6])
				direction += factor * Vector3(_table(a + 64) * _table(b), _table(a) * _table(b), _table(b + 64))
			else:
				var lat: float = data[base + 7] * TAU / 256.0
				var lng: float = data[base + 6] * TAU / 256.0
				direction += factor * Vector3(cos(lat) * sin(lng), sin(lat) * sin(lng), cos(lng))
		if total > 0.0 and total < 0.99:
			ambient /= total
			directed /= total
		ambient *= AMBIENT_SCALE
		directed *= DIRECTED_SCALE
		direction = SourceAxes.to_port_direction(direction).normalized()
	ambient += Vector3.ONE * MINIMUM_AMBIENT_BYTE
	ambient = ambient.min(Vector3.ONE * 255.0)
	return {
		"ambient": Color(ambient.x / 255.0, ambient.y / 255.0, ambient.z / 255.0),
		"directed": Color(directed.x / 255.0, directed.y / 255.0, directed.z / 255.0),
		"direction": direction if original or direction.length_squared() > 0.0 else Vector3.UP,
	}
