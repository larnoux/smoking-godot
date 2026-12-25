# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived func_smoke: SG 1.1, code/game/g_mover.c (SP_func_smoke, Think_SmokeInit),
# code/cgame/cg_ents.c (CG_Smoke), cg_sg_utils.c (CG_AddSmokeParticle), cg_localents.c
# (CG_AddSmoke, CG_AddLocalEntities), cg_main.c (ent_smoke), code/renderer/tr_surface.c
# (RB_SurfaceSprite), tr_shade.c (ComputeColors), code/server/sv_game.c (SV_SetBrushModel),
# sv_world.c (SV_LinkEntity), code/qcommon/cm_load.c (CMod_LoadSubmodels) and
# scripts/wqfx.shader (wqfx/smoke). Copyright 1999-2005 Id Software; 2000-2003 Iron Claw;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends Node3D
## One mesh per `func_smoke` whose vertex shader works every sprite out from the level time.
## Key spellings, integer divisions and byte wrapping follow the C, not the .map comments.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")
const DeformStages = preload("res://scripts/presentation/maps/map_deform_stages.gd")

## cg_ents.c:739. The cell size the box is cut into, independent of the `size` key.
const SMOKE_SIZE := 50
## cg_localents.c:825-827.
const SPEED := 0.015
const FADE_IN_MS := 750.0
const FADE_OUT_MS := 2000.0
## `FADE_IN * 2` (cg_localents.c:866-867): the wind builds up over this long.
const WIND_FADE_MS := 1500.0
## `re.rotation += fade_in / 20` (cg_localents.c:842): a degree per this many ms.
const ROTATION_STEP_MS := 20.0
## cmod mins/maxs spread (cm_load.c:147-149) plus the link's (sv_world.c:273-285), per side.
const BOUNDS_SPREAD := 2.0
## g_mover.c:1695-1702.
const DEFAULT_SIZE := 50
const DEFAULT_TRANS := 0.6
const DEFAULT_LIFETIME := 5000
const DEFAULT_RATE := 3
const DEFAULT_WIND := 5
const DEFAULT_BOOST := 5
## So a mistyped `rate` or `lifetime` cannot ask for gigabytes; past it the emitter draws nothing.
const MAX_SPRITES := 100000
const SIDECAR_DIRECTORY := "res://assets/_restricted_derivatives/map_bundles"
const SIDECAR_SUFFIX := ".smoke"
const SIDECAR_SCHEMA := "sg.map.smoke/1"
const CLASSNAME := "func_smoke"
const MASK32 := 0xFFFFFFFF

var unit_scale: float = 32.0
## Another throw of the original's unseeded `rand()`, to measure how much a frame depends on it.
var seed_salt: int = 0
## The level time in ms at which batch 0 spawns (design document, "The origin").
var origin_ms: float = 0.0:
	set = set_origin_ms
var smoke_texture: Texture2D
var texture_filter: String = "filter_linear_mipmap"

var _emitters: Array[Dictionary] = []
var _shader: Shader = null


## SP_func_smoke's defaults (g_mover.c:1695-1702): `G_SpawnInt` atoi, `G_SpawnFloat` atof, `G_SpawnVector` sscanf.
## Keys match case-insensitively (Q_stricmp). `wind` and `boost` wrap at 8 bits and `rate` at 16,
## as the client holds them.
static func settings_from_fields(fields: Dictionary) -> Dictionary:
	var parts := _sscanf_floats(_field(fields, "color", "1 1 1"), 3)
	var color := Vector3(parts[0], parts[1], parts[2])
	var trans := _f32(_atof(_field(fields, "trans", str(DEFAULT_TRANS))))
	return {
		"size": _atoi(_field(fields, "size", str(DEFAULT_SIZE))),
		"trans": trans,
		"color": color,
		"lifetime": _atoi(_field(fields, "lifetime", str(DEFAULT_LIFETIME))),
		"rate": _atoi(_field(fields, "rate", str(DEFAULT_RATE))) & 0xFFFF,
		"wind": _atoi(_field(fields, "wind", str(DEFAULT_WIND))) & 0xFF,
		"boost": _atoi(_field(fields, "boost", str(DEFAULT_BOOST))) & 0xFF,
		"target": _field(fields, "target", ""),
	}


## The box `SP_func_smoke` stores, in source units.
static func absolute_box(model_mins: Vector3, model_maxs: Vector3, origin: Vector3) -> Array[Vector3]:
	var spread := Vector3.ONE * BOUNDS_SPREAD
	return [origin + model_mins - spread, origin + model_maxs + spread]


## `CG_Smoke`'s cell counts (cg_ents.c:766-785); only x and y matter.
static func grid_counts(extent: Vector3) -> Vector2i:
	return Vector2i(_cells_along(extent.x), _cells_along(extent.y))


static func _cells_along(length: float) -> int:
	var quotient := _f32(length / float(SMOKE_SIZE))
	var count := int(quotient)
	if quotient > float(count):
		count += 1
	count -= 1
	return count if count > 0 else 1


## `Think_SmokeInit` (g_mover.c:1657-1672). Coincident points give zero, as `VectorNormalize` does.
static func wind_direction(target: String, centre: Vector3, records: Array) -> Vector3:
	if target.is_empty():
		return Vector3.ZERO
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var fields: Dictionary = record.get("fields", {})
		if _field(fields, "targetname", "").to_lower() != target.to_lower():
			continue
		var delta := _origin_of(fields) - centre
		return delta.normalized()
	return Vector3.ZERO


## An entity whose `model` is not `*N` for a known N is skipped, where the original would drop
## the map (`SV_SetBrushModel` errors on it).
static func emitters_from_records(records: Array, bounds: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var fields: Dictionary = record.get("fields", {})
		if _field(fields, "classname", "").to_lower() != CLASSNAME:
			continue
		var model := model_index(_field(fields, "model", ""))
		if model < 1 or not bounds.has(model):
			continue
		var model_box: Array = bounds[model]
		var box := absolute_box(model_box[0] as Vector3, model_box[1] as Vector3, _origin_of(fields))
		var centre := (box[0] + box[1]) * 0.5
		var settings := settings_from_fields(fields)
		result.append({
			"entity_index": int(record.get("index", result.size())),
			"settings": settings,
			"absmin": box[0],
			"absmax": box[1],
			"wind_dir": wind_direction(str(settings["target"]), centre, records),
		})
	return result


static func smoke_models(records: Array) -> PackedInt32Array:
	var wanted := PackedInt32Array()
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var fields: Dictionary = record.get("fields", {})
		if _field(fields, "classname", "").to_lower() != CLASSNAME:
			continue
		var model := model_index(_field(fields, "model", ""))
		if model >= 1 and not wanted.has(model):
			wanted.append(model)
	return wanted


static func model_index(text: String) -> int:
	if not text.begins_with("*") or not text.substr(1).is_valid_int():
		return 0
	return text.substr(1).to_int()


static func model_bounds(models: Variant, sidecar_directory: String, map_id: String, wanted: PackedInt32Array) -> Dictionary:
	var result := {}
	if models is Array:
		for model_number: int in wanted:
			if model_number < (models as Array).size():
				var model: Object = (models as Array)[model_number]
				if model != null and model.get("bounds_min") is Vector3 and model.get("bounds_max") is Vector3:
					result[model_number] = [model.get("bounds_min") as Vector3, model.get("bounds_max") as Vector3]
	if result.size() == wanted.size() or map_id.is_empty():
		return result
	var from_sidecar := read_sidecar(sidecar_path(sidecar_directory, map_id))
	for model_number: int in wanted:
		if not result.has(model_number) and from_sidecar.has(model_number):
			result[model_number] = from_sidecar[model_number]
	return result


static func sidecar_path(directory: String, map_id: String) -> String:
	return directory.path_join(map_id + SIDECAR_SUFFIX)


static func sidecar_text(map_id: String, bounds: Dictionary) -> String:
	var models := {}
	var numbers: Array = bounds.keys()
	numbers.sort()
	for model_number: int in numbers:
		var box: Array = bounds[model_number]
		var low: Vector3 = box[0]
		var high: Vector3 = box[1]
		models[str(model_number)] = [[low.x, low.y, low.z], [high.x, high.y, high.z]]
	return JSON.stringify({"schema": SIDECAR_SCHEMA, "map": map_id, "models": models}, "\t", true)


static func read_sidecar(path: String) -> Dictionary:
	var result := {}
	if not FileAccess.file_exists(path):
		return result
	return parse_sidecar(FileAccess.get_file_as_string(path))


static func parse_sidecar(text: String) -> Dictionary:
	var result := {}
	var json := JSON.new()
	if json.parse(text) != OK:
		return result
	var parsed: Variant = json.data
	if not parsed is Dictionary or str((parsed as Dictionary).get("schema", "")) != SIDECAR_SCHEMA:
		return result
	var models: Variant = (parsed as Dictionary).get("models", {})
	if not models is Dictionary:
		return result
	for key: Variant in (models as Dictionary).keys():
		var box: Variant = (models as Dictionary)[key]
		if not str(key).is_valid_int() or not box is Array or (box as Array).size() != 2:
			continue
		var low: Variant = (box as Array)[0]
		var high: Variant = (box as Array)[1]
		if low is Array and high is Array and (low as Array).size() == 3 and (high as Array).size() == 3:
			result[int(str(key))] = [
				Vector3(float(low[0]), float(low[1]), float(low[2])),
				Vector3(float(high[0]), float(high[1]), float(high[2]))]
	return result


## Integer division as in the C (cg_ents.c:756); 0 for `!rate`. A rate above 1000 would give 0
## and spawn every frame; it is held at 1 ms here.
@warning_ignore("integer_division")
static func interval_ms(rate: int) -> int:
	if rate <= 0:
		return 0
	return maxi(1000 / rate, 1)


## Batch `k` and `k + slots` are `slots * interval >= lifetime` apart, so never alive together.
static func slot_count(lifetime: int, interval: int) -> int:
	if lifetime <= 0 or interval <= 0:
		return 0
	return ceili(float(lifetime) / float(interval))


static func batch_start_ms(batch: int, interval: int) -> int:
	return batch * interval


## Oldest first; `CG_AddLocalEntities` frees an entity at `cg.time >= endTime`.
static func live_batches(now_ms: int, interval: int, lifetime: int) -> PackedInt32Array:
	var alive := PackedInt32Array()
	if interval <= 0 or lifetime <= 0 or now_ms < 0:
		return alive
	@warning_ignore("integer_division")
	var newest := now_ms / interval
	for batch: int in range(newest, -1, -1):
		if now_ms - batch * interval >= lifetime:
			break
		alive.append(batch)
	alive.reverse()
	return alive


## -1 before the slot has held a batch; the batch may be dead. The shader does the same arithmetic.
static func slot_batch(slot: int, slots: int, now_ms: int, interval: int) -> int:
	@warning_ignore("integer_division")
	var newest := now_ms / interval
	if slot > newest:
		return -1
	@warning_ignore("integer_division")
	return slot + slots * ((newest - slot) / slots)


## 32-bit mixing function (the "lowbias32" finalizer); the shader has the same, step for step.
static func hash32(value: int) -> int:
	var x := value & MASK32
	x ^= x >> 16
	x = (x * 0x7feb352d) & MASK32
	x ^= x >> 15
	x = (x * 0x846ca68b) & MASK32
	x ^= x >> 16
	return x


## Keyed by spawn number, so batch 400 of an entity is a new draw and not batch 0 again.
static func batch_key(entity_index: int, batch: int, salt: int = 0) -> int:
	return hash32(entity_index * 0x9E3779B1 + batch * 0x85EBCA6B + salt * 0x27D4EB2F + 0x68E31DA4)


static func draw(key: int, n: int) -> float:
	return float(hash32(key + n * 0xC2B2AE35) >> 8) / 16777216.0


## In `CG_Smoke`'s draw order (cg_ents.c:786-810), offsets from `absmin` in source units. The
## shader computes the same draws in the same order (design document, "What a spawn is").
static func batch_sprites(entity_index: int, batch: int, extent: Vector3, size: int, salt: int = 0) -> Array[Dictionary]:
	var cells := grid_counts(extent)
	var x_dist := _f32(extent.x / float(cells.x))
	var y_dist := _f32(extent.y / float(cells.y))
	var key := batch_key(entity_index, batch, salt)
	var sprites: Array[Dictionary] = []
	@warning_ignore("integer_division")
	var spread := size / 4
	var n := 0
	for x: int in range(cells.x):
		var column := float(x) * x_dist + floorf(draw(key, n) * float(maxi(int(x_dist * 10.0), 1))) / 10.0
		n += 1
		for y: int in range(cells.y):
			var row := float(y) * y_dist + floorf(draw(key, n) * float(maxi(int(y_dist * 10.0), 1))) / 10.0
			var extra := int(floorf(draw(key, n + 1) * float(spread))) if spread > 0 else 0
			sprites.append({
				"offset": Vector2(column, row),
				"radius": float(size + extra),
				"rotation": floorf(draw(key, n + 2) * 360.0),
			})
			n += 3
	return sprites


static func alpha_start(trans: float) -> int:
	return int(_f32(_f32(trans) * 255.0))


static func color_byte(value: float) -> int:
	return int(_f32(_f32(value) * 255.0)) & 0xFF


## cg_localents.c:847-855.
static func fade_alpha(age_ms: float, lifetime_ms: float, start: int) -> int:
	var fade_out := lifetime_ms - age_ms
	var alpha := float(start)
	if age_ms <= FADE_IN_MS:
		alpha = float(start) * (age_ms / FADE_IN_MS)
	elif fade_out <= FADE_OUT_MS:
		alpha = float(start) * (fade_out / FADE_OUT_MS)
	return int(alpha) & 0xFF


## cg_localents.c:847-852.
static func radius_scale(age_ms: float, lifetime_ms: float) -> float:
	var fade_out := lifetime_ms - age_ms
	if age_ms <= FADE_IN_MS:
		return age_ms / FADE_IN_MS
	if fade_out <= FADE_OUT_MS:
		return 1.0 + (FADE_OUT_MS - fade_out) / FADE_IN_MS
	return 1.0


## `CG_Smoke` doubles the key (cg_ents.c:747) and `CG_AddSmoke` divides by 5 as integers
## (cg_localents.c:832-833), so `boost 5` is 2.
@warning_ignore("integer_division")
static func rise_per_ms(boost_key: int) -> float:
	return SPEED * float((boost_key * 2) / 5)


@warning_ignore("integer_division")
static func wind_per_ms(wind_key: int) -> float:
	return SPEED * float(wind_key / 5)


## How much of the wind has built up at `age_ms` (cg_localents.c:866-869).
static func wind_factor(age_ms: float) -> float:
	return age_ms / WIND_FADE_MS if age_ms < WIND_FADE_MS else 1.0


## `age / 20` is an integer division on whole milliseconds (cg_localents.c:842).
static func rotation_degrees(spawn_angle: float, age_ms: float) -> float:
	return spawn_angle + floorf(age_ms / ROTATION_STEP_MS)


## Relative to the spawn point, in source units (z up).
static func drift(age_ms: float, boost_key: int, wind_key: int, wind_dir: Vector3) -> Vector3:
	var moved := Vector3(0.0, 0.0, age_ms * rise_per_ms(boost_key))
	if wind_dir != Vector3.ZERO and wind_key != 0:
		moved += wind_dir * (age_ms * wind_per_ms(wind_key) * wind_factor(age_ms))
	return moved


static func sprite_state(settings: Dictionary, wind_dir: Vector3, base_radius: float, base_rotation: float, age_ms: float) -> Dictionary:
	var lifetime := float(settings["lifetime"])
	if age_ms < 0.0 or age_ms >= lifetime:
		return {"alive": false}
	return {
		"alive": true,
		"alpha": fade_alpha(age_ms, lifetime, alpha_start(float(settings["trans"]))),
		"radius": base_radius * radius_scale(age_ms, lifetime),
		"rotation": rotation_degrees(base_rotation, age_ms),
		"offset": drift(age_ms, int(settings["boost"]), int(settings["wind"]), wind_dir),
	}


## Null when it draws nothing (a rate of zero, or too many sprites).
func add_emitter(emitter: Dictionary) -> MeshInstance3D:
	var settings: Dictionary = emitter["settings"]
	var interval := interval_ms(int(settings["rate"]))
	var lifetime := int(settings["lifetime"])
	var slots := slot_count(lifetime, interval)
	var absmin: Vector3 = emitter["absmin"]
	var absmax: Vector3 = emitter["absmax"]
	var cells := grid_counts(absmax - absmin)
	var record := emitter.duplicate()
	record["interval_ms"] = interval
	record["slots"] = slots
	record["cells"] = cells
	record["sprite_count"] = slots * cells.x * cells.y
	record["instance"] = null
	_emitters.append(record)
	if slots == 0 or slots * cells.x * cells.y > MAX_SPRITES:
		return null
	var sprite := MeshInstance3D.new()
	sprite.name = "SmokeEmitter%d" % int(emitter["entity_index"])
	sprite.mesh = _emitter_mesh(emitter, slots)
	sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := _emitter_material(emitter, interval, slots)
	sprite.material_override = material
	DeformStages.remember(material)
	add_child(sprite)
	record["instance"] = sprite
	record["material"] = material
	return sprite


func emitter_count() -> int:
	return _emitters.size()


func set_origin_ms(value: float) -> void:
	origin_ms = value
	for row: Dictionary in _emitters:
		var material := row.get("material") as ShaderMaterial
		if material != null:
			material.set_shader_parameter("origin_ms", origin_ms)


func emitter(index: int) -> Dictionary:
	return _emitters[index]


func _emitter_mesh(emitter: Dictionary, slots: int) -> ArrayMesh:
	var settings: Dictionary = emitter["settings"]
	var absmin: Vector3 = emitter["absmin"]
	var absmax: Vector3 = emitter["absmax"]
	var extent := absmax - absmin
	var size := int(settings["size"])
	var vertices := PackedVector3Array()
	var corners := PackedVector2Array()
	var custom := PackedFloat32Array()
	var indices := PackedInt32Array()
	var corner_uv := [Vector2(0.0, 0.0), Vector2(1.0, 0.0), Vector2(1.0, 1.0), Vector2(0.0, 1.0)]
	var cells := grid_counts(extent)
	var x_dist := _f32(extent.x / float(cells.x))
	var y_dist := _f32(extent.y / float(cells.y))
	for slot: int in range(slots):
		for x: int in range(cells.x):
			for y: int in range(cells.y):
				# The vertex is the cell's corner; the shader adds the batch's draws (see batch_sprites).
				var origin := _to_godot(Vector3(absmin.x + float(x) * x_dist, absmin.y + float(y) * y_dist, absmin.z))
				var first := vertices.size()
				for corner: Vector2 in corner_uv:
					vertices.append(origin)
					corners.append(corner)
					custom.append_array(PackedFloat32Array([float(slot), float(x), float(y), 0.0]))
				indices.append_array(PackedInt32Array([first, first + 1, first + 2, first, first + 2, first + 3]))
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_TEX_UV] = corners
	arrays[Mesh.ARRAY_CUSTOM0] = custom
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	# The shader moves every vertex off its spawn point, so the bounds are the reach: the largest
	# radius (scale tops out at 1 + 2000 / 750) plus the rise and the drift over a lifetime.
	var reach := float(size + maxi(size / 4, 0)) * (1.0 + FADE_OUT_MS / FADE_IN_MS)
	var lifetime := float(settings["lifetime"])
	reach += lifetime * (rise_per_ms(int(settings["boost"])) + wind_per_ms(int(settings["wind"])))
	var low := _to_godot(absmin)
	var high := _to_godot(absmax)
	var box := AABB(low, Vector3.ZERO).expand(high)
	mesh.custom_aabb = box.grow(reach / unit_scale)
	return mesh


func _emitter_material(emitter: Dictionary, interval: int, slots: int) -> ShaderMaterial:
	var settings: Dictionary = emitter["settings"]
	var color: Vector3 = settings["color"]
	var wind: Vector3 = emitter["wind_dir"]
	var material := ShaderMaterial.new()
	material.shader = _sprite_shader()
	if smoke_texture != null:
		material.set_shader_parameter("smoke_texture", smoke_texture)
	# A Vector3, not a Color: a Color does not survive a save (map_flares.gd `sprite_color_uniform`).
	material.set_shader_parameter("smoke_rgb", Vector3(color_byte(color.x), color_byte(color.y), color_byte(color.z)) / 255.0)
	material.set_shader_parameter("alpha_start", float(alpha_start(float(settings["trans"]))))
	material.set_shader_parameter("interval_ms", float(interval))
	material.set_shader_parameter("lifetime_ms", float(settings["lifetime"]))
	material.set_shader_parameter("slot_count", float(slots))
	var cells: Vector2i = grid_counts((emitter["absmax"] as Vector3) - (emitter["absmin"] as Vector3))
	var extent: Vector3 = (emitter["absmax"] as Vector3) - (emitter["absmin"] as Vector3)
	var size := int(settings["size"])
	material.set_shader_parameter("entity_index", int(emitter["entity_index"]))
	material.set_shader_parameter("seed_salt", seed_salt)
	material.set_shader_parameter("cells_y", cells.y)
	material.set_shader_parameter("x_tenths", maxi(int(_f32(extent.x / float(cells.x)) * 10.0), 1))
	material.set_shader_parameter("y_tenths", maxi(int(_f32(extent.y / float(cells.y)) * 10.0), 1))
	@warning_ignore("integer_division")
	material.set_shader_parameter("size_spread", size / 4)
	material.set_shader_parameter("size_base", float(size))
	material.set_shader_parameter("rise_per_ms", rise_per_ms(int(settings["boost"])))
	var drifting := wind != Vector3.ZERO and int(settings["wind"]) != 0
	material.set_shader_parameter("wind_per_ms", wind_per_ms(int(settings["wind"])) if drifting else 0.0)
	material.set_shader_parameter("wind_dir", _axes_to_godot(wind))
	material.set_shader_parameter("metres_per_unit", 1.0 / unit_scale)
	material.set_shader_parameter("origin_ms", origin_ms)
	return material


func _sprite_shader() -> Shader:
	if _shader != null:
		return _shader
	_shader = Shader.new()
	# CUSTOM0 is (slot, column, row, unused); corners as RB_SurfaceSprite / RB_AddQuadStamp (map_flares.gd).
	_shader.code = """shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;
%suniform sampler2D smoke_texture : source_color, %s, repeat_disable;
uniform vec3 smoke_rgb = vec3(1.0);
uniform float alpha_start = 153.0;
uniform float interval_ms = 333.0;
uniform float lifetime_ms = 5000.0;
uniform float slot_count = 16.0;
uniform int entity_index = 0;
uniform int seed_salt = 0;
uniform int cells_y = 1;
uniform int x_tenths = 1;
uniform int y_tenths = 1;
uniform int size_spread = 0;
uniform float size_base = 50.0;
uniform float rise_per_ms = 0.0;
uniform float wind_per_ms = 0.0;
uniform vec3 wind_dir = vec3(0.0);
uniform float metres_per_unit = 0.03125;
uniform float origin_ms = 0.0;
%svarying float sprite_alpha;
uint hash32(uint x) {
	x ^= x >> 16u;
	x *= 0x7feb352du;
	x ^= x >> 15u;
	x *= 0x846ca68bu;
	x ^= x >> 16u;
	return x;
}
float draw(uint key, uint n) {
	return float(hash32(key + n * 0xC2B2AE35u) >> 8u) / 16777216.0;
}
void vertex() {
	float now = floor(stage_time() * 1000.0 + 0.5) - origin_ms;
	float slot = CUSTOM0.x;
	float newest = floor(now / interval_ms);
	float batch = slot + slot_count * floor((newest - slot) / slot_count);
	float age = now - batch * interval_ms;
	// A vertex outside the clip volume makes the triangle vanish: no batch yet, or a dead one.
	sprite_alpha = 0.0;
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	if (batch >= 0.0 && age >= 0.0 && age < lifetime_ms) {
		float fade_out = lifetime_ms - age;
		float alpha = alpha_start;
		float scale = 1.0;
		if (age <= @FADE_IN@) {
			scale = age / @FADE_IN@;
			alpha = alpha_start * scale;
		} else if (fade_out <= @FADE_OUT@) {
			alpha = alpha_start * (fade_out / @FADE_OUT@);
			scale = 1.0 + (@FADE_OUT@ - fade_out) / @FADE_IN@;
		}
		sprite_alpha = mod(floor(alpha), 256.0) / 255.0;
		// This batch's draws for this cell, in CG_Smoke's order: one x per column, then per cell a
		// y, a radius extra and a rotation (batch_sprites).
		uint key = hash32(uint(entity_index) * 0x9E3779B1u + uint(batch) * 0x85EBCA6Bu + uint(seed_salt) * 0x27D4EB2Fu + 0x68E31DA4u);
		uint column_n = uint(int(CUSTOM0.y) * (1 + 3 * cells_y));
		uint cell_n = column_n + 1u + 3u * uint(int(CUSTOM0.z));
		float spawn_x = floor(draw(key, column_n) * float(x_tenths)) / 10.0;
		float spawn_y = floor(draw(key, cell_n) * float(y_tenths)) / 10.0;
		float extra = size_spread > 0 ? floor(draw(key, cell_n + 1u) * float(size_spread)) : 0.0;
		float spawn_rotation = floor(draw(key, cell_n + 2u) * 360.0);
		float radius = (size_base + extra) * scale * metres_per_unit;
		float angle = radians(spawn_rotation + floor(age / @ROT_STEP@));
		float wind_factor = age < @WIND_FADE@ ? age / @WIND_FADE@ : 1.0;
		vec3 local = VERTEX + vec3(-spawn_x, age * rise_per_ms, spawn_y) * metres_per_unit
			+ wind_dir * (age * wind_per_ms * wind_factor) * metres_per_unit;
		vec3 centre = (MODEL_MATRIX * vec4(local, 1.0)).xyz;
		vec3 view_left = -INV_VIEW_MATRIX[0].xyz;
		vec3 view_up = INV_VIEW_MATRIX[1].xyz;
		float s = sin(angle);
		float c = cos(angle);
		vec3 left = view_left * (c * radius) - view_up * (s * radius);
		vec3 up = view_up * (c * radius) + view_left * (s * radius);
		vec3 corner = centre + left * (1.0 - 2.0 * UV.x) + up * (1.0 - 2.0 * UV.y);
		POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(corner, 1.0);
	}
}
void fragment() {
	// wqfx/smoke: rgbGen vertex at identityLight 1, so the stage colour is the sprite's
	// shaderRGBA, alpha included; the texture modulates it and blendFunc is SRC_ALPHA
	// ONE_MINUS_SRC_ALPHA.
	vec4 image = texture(smoke_texture, UV);
	ALBEDO = image.rgb * smoke_rgb;
	ALPHA = image.a * sprite_alpha;
	%s
}
""" % [ByteOutput.declarations(), texture_filter, DeformStages.CLOCK_CODE, ByteOutput.fragment_tail()]
	# The constants are the CPU model's, so the two cannot drift apart.
	_shader.code = _shader.code.replace("@FADE_IN@", _number(FADE_IN_MS)).replace("@FADE_OUT@", _number(FADE_OUT_MS))
	_shader.code = _shader.code.replace("@WIND_FADE@", _number(WIND_FADE_MS)).replace("@ROT_STEP@", _number(ROTATION_STEP_MS))
	return _shader


## Source (x, y, z) in units to this node's space: `tech3_to_gd`, `(-x, z, y) / unit_scale`.
func _to_godot(source: Vector3) -> Vector3:
	return _axes_to_godot(source) / unit_scale


static func _axes_to_godot(source: Vector3) -> Vector3:
	return SourceAxes.to_port_direction(source)


static func _field(fields: Dictionary, key: String, fallback: String) -> String:
	if fields.has(key):
		return str(fields[key])
	for name: Variant in fields:
		if str(name).to_lower() == key:
			return str(fields[name])
	return fallback


static func _origin_of(fields: Dictionary) -> Vector3:
	var parts := _sscanf_floats(_field(fields, "origin", ""), 3)
	return Vector3(parts[0], parts[1], parts[2])


static func _atoi(text: String) -> int:
	var trimmed := text.strip_edges()
	var sign := 1
	var index := 0
	if index < trimmed.length() and (trimmed[index] == "-" or trimmed[index] == "+"):
		sign = -1 if trimmed[index] == "-" else 1
		index += 1
	var value := 0
	while index < trimmed.length() and trimmed[index] >= "0" and trimmed[index] <= "9":
		value = value * 10 + int(trimmed[index])
		index += 1
	return sign * value


## C `atof` for the plain decimals a map holds: the leading number, else 0.
static func _atof(text: String) -> float:
	var trimmed := text.strip_edges()
	var end := 0
	var seen_point := false
	while end < trimmed.length():
		var letter := trimmed[end]
		if (letter == "-" or letter == "+") and end == 0:
			end += 1
		elif letter >= "0" and letter <= "9":
			end += 1
		elif letter == "." and not seen_point:
			seen_point = true
			end += 1
		else:
			break
	return trimmed.substr(0, end).to_float()


## `sscanf(text, "%f %f %f", ...)`: the numbers it reads, the rest left at zero.
static func _sscanf_floats(text: String, count: int) -> PackedFloat32Array:
	var values := PackedFloat32Array()
	values.resize(count)
	var tokens := text.strip_edges().split(" ", false)
	for index in range(mini(count, tokens.size())):
		values[index] = _atof(tokens[index])
	return values


static func _number(value: float) -> String:
	var text := String.num(value, 9)
	return text if "." in text else text + ".0"


## The nearest 32-bit float, as the C holds its `float`s.
static func _f32(value: float) -> float:
	return PackedFloat32Array([value])[0]
