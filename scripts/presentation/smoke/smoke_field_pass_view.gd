extends Node3D
## Call set_puffs again after moving this node because it uploads world positions.
## Cache indoor light per LIGHT_CELL_M and keep daylight smoke grey. Draw after water
## and windows so smoke can cover both.

const SHADER_PATH := "res://scripts/presentation/smoke/smoke_field_pass.gdshader"
const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")

const STRIDE := 8
const MAX_PUFFS := 96

const LIGHT_CELL_M := 0.5
## Must equal smoke_field.gd FLAG_INDOOR.
const FLAG_INDOOR := 1
const TUNING: Array[String] = ["erosion_contrast", "erosion_holes", "erosion_mult", "lit_bumps", "lit_contrast", "lit_normal", "drift_speed", "edge_sharp"]
const LIGHT_CACHE_LIMIT := 4096

var puff_count: int = 0
## Sampler calls during the last `set_puffs`; the rest came from the cache.
var light_lookups: int = 0
## As the last `set_puffs` gave them to the shader, for a view that draws the same puffs.
var puff_positions := PackedVector4Array()
var puff_aux := PackedVector4Array()

var _instance: MeshInstance3D
var _material: ShaderMaterial
var _light_sampler: Callable = Callable()
var _light_all_puffs: bool = false
var _light_floor: float = 0.0
var _light_cache: Dictionary = {}


func _init() -> void:
	name = "SmokeFieldPassView"
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_material = ShaderMaterial.new()
	_material.shader = load(SHADER_PATH) as Shader
	_instance = MeshInstance3D.new()
	_instance.name = "Quad"
	_instance.mesh = quad
	_instance.material_override = _material
	_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The quad is placed in the vertex shader: never cull it by its own box.
	_instance.custom_aabb = AABB(Vector3(-100000.0, -100000.0, -100000.0), Vector3(200000.0, 200000.0, 200000.0))
	_instance.visible = false
	add_child(_instance)
	_material.set_shader_parameter("byte_exact", ByteOutput.enabled and RenderingServer.get_current_rendering_method() == "gl_compatibility")
	set_look(Color(0.86, 0.85, 0.82), 0.45)
	set_render_priority(127)


## `buffer` holds puff_count * STRIDE floats; puffs past MAX_PUFFS are ignored.
func set_puffs(buffer: PackedFloat32Array) -> void:
	puff_count = mini(buffer.size() / STRIDE, MAX_PUFFS)
	var positions := PackedVector4Array()
	var aux := PackedVector4Array()
	positions.resize(MAX_PUFFS)
	aux.resize(MAX_PUFFS)
	var to_world := global_transform if is_inside_tree() else Transform3D.IDENTITY
	light_lookups = 0
	if _light_cache.size() > LIGHT_CACHE_LIMIT:
		_light_cache.clear()
	for index: int in puff_count:
		var from := index * STRIDE
		var world := to_world * Vector3(buffer[from], buffer[from + 1], buffer[from + 2])
		positions[index] = Vector4(world.x, world.y, world.z, maxf(buffer[from + 3], 0.001))
		aux[index] = Vector4(buffer[from + 4], buffer[from + 6], _packed_light(world, int(buffer[from + 7])), 0.0)
	puff_positions = positions
	puff_aux = aux
	_material.set_shader_parameter("puff_pos", positions)
	_material.set_shader_parameter("puff_aux", aux)
	_material.set_shader_parameter("puff_count", puff_count)
	_instance.visible = puff_count > 0


## `sampler.call(world_position) -> Color` is the ambient light there; an invalid Callable puts
## back the white default. Changing it empties the cache.
func set_light_sampler(sampler: Callable) -> void:
	_light_sampler = sampler
	_light_cache.clear()


## `all_puffs` tints every puff by the sampler, not only the roofed ones; `floor` is the darkest
## any channel of the tint may be. Defaults (false, 0) are the roofed-only behaviour.
func set_light_mode(all_puffs: bool, floor_value: float) -> void:
	_light_all_puffs = all_puffs
	_light_floor = clampf(floor_value, 0.0, 1.0)
	_light_cache.clear()


func has_light_sampler() -> bool:
	return _light_sampler.is_valid()


func light_colour(world: Vector3, flags: int) -> Color:
	if not _light_sampler.is_valid() or ((flags & FLAG_INDOOR) == 0 and not _light_all_puffs):
		return Color.WHITE
	var key := Vector3i((world / LIGHT_CELL_M).round())
	if not _light_cache.has(key):
		var light: Variant = _light_sampler.call(Vector3(key) * LIGHT_CELL_M)
		light_lookups += 1
		var colour: Color = light if light is Color else Color.WHITE
		_light_cache[key] = Color(maxf(colour.r, _light_floor), maxf(colour.g, _light_floor), maxf(colour.b, _light_floor))
	return _light_cache[key]


## The light colour packed r + 256 g + 65536 b in bytes (exact in a float).
func _packed_light(world: Vector3, flags: int) -> float:
	var colour := light_colour(world, flags)
	return float(roundi(clampf(colour.r, 0.0, 1.0) * 255.0) + 256 * roundi(clampf(colour.g, 0.0, 1.0) * 255.0) + 65536 * roundi(clampf(colour.b, 0.0, 1.0) * 255.0))


func set_look(color: Color, noise_strength: float) -> void:
	_material.set_shader_parameter("smoke_color", Vector3(color.r, color.g, color.b))
	_material.set_shader_parameter("noise_strength", maxf(noise_strength, 0.0))


## 0 leaves the smoke its plain colour; 1 is the full greying and darkening (default 0.25).
func set_shading(strength: float) -> void:
	_material.set_shader_parameter("shading", maxf(strength, 0.0))


## A half-byte hash dither on the output alpha and colour, on by default.
func set_dither(enabled: bool) -> void:
	_material.set_shader_parameter("dither_on", enabled)


## Edge erosion of thin smoke, 0..1 (0 off). `curl` > 0 warps the noise over time, in 1/s.
## `scale` multiplies its wavelengths (1.8, 0.8 and 0.35 m).
func set_erosion(strength: float, curl: float = 0.0, scale: float = 1.0) -> void:
	_material.set_shader_parameter("erosion", maxf(strength, 0.0))
	_material.set_shader_parameter("curl_speed", maxf(curl, 0.0))
	_material.set_shader_parameter("erosion_scale", maxf(scale, 0.1))


## True keeps the drawn alpha at or above the model's wherever the model says hidden.
func set_hidden_floor(enabled: bool) -> void:
	_material.set_shader_parameter("hidden_floor", 1.0 if enabled else 0.0)


## 0..1, the pseudo-normal shading against the sun (see the shader).
func set_lighting(strength: float, sun_direction: Vector3 = Vector3(0.35, 0.8, 0.5), rim: float = 0.6, bumps: float = 0.35) -> void:
	_material.set_shader_parameter("lit_bumps", maxf(bumps, 0.0))
	_material.set_shader_parameter("lighting", maxf(strength, 0.0))
	_material.set_shader_parameter("sun_dir", sun_direction.normalized() if sun_direction.length_squared() > 0.000001 else Vector3(0.35, 0.8, 0.5).normalized())
	_material.set_shader_parameter("rim_strength", maxf(rim, 0.0))


func set_tuning(parameter: String, value: Variant) -> void:
	if parameter in TUNING:
		_material.set_shader_parameter(parameter, value)


func set_render_priority(priority: int) -> void:
	_material.render_priority = clampi(priority, -128, 127)


func material() -> ShaderMaterial:
	return _material
