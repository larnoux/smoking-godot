extends "res://scripts/presentation/smoke/smoke_field_pass_view.gd"
## The baked smoke's single pass: the parent's view of the same puff buffer, drawn with smoke_baked_pass.gdshader (texture
## anchored to each puff, cut skirt, the baked volume's march). Everything else is the parent's, untouched.

const BAKED_SHADER_PATH := "res://scripts/presentation/smoke/smoke_baked_pass.gdshader"
## Must equal the shader's `uniform` defaults.
const BAKED_TUNING := {
	"lump_freq": 1.13,
	"lump_detail": 0.54,
	"lump_big": 0.11,
	"lump_contrast": 2.7,
	"lump_amp": 1.13,
	"window_lo": 0.03,
	"window_hi": 0.3,
	"window_amp": 0.21,
	"warp_amp": 0.53,
	"warp_freq": 0.89,
	"window_soft": 0.09,
	"churn": 0.06,
	"gain": 1.355,
	"hidden_floor": 1.0,
	"old_from": 1.7,
	"old_to": 2.0,
	"old_lump_amp": 0.5,
	"old_window_amp": 0.1,
	"old_window_hi": 0.3,
	"old_warp_amp": 0.3,
	"old_gain": 1.2,
}
const SHARED_TUNING: Array[String] = ["lit_bumps", "lit_contrast", "lit_normal"]
## Not reset with the texture knobs.
const VOLUME_TUNING: Array[String] = ["vol_steps", "vol_shadow", "vol_bump_scale", "vol_core_relief"]
## Must equal the shader's `uniform` defaults. vol_one_read stays off: it is cheaper at about one grey level of grain.
const COST_TUNING := {
	"vol_one_read": false,
	"vol_shadow_fit": 1.0,
}
## The shader's `vol_steps` default.
const DEFAULT_STEPS: int = 16
## The lattice is NOISE_SIZE^3 bytes from a fixed integer hash: the same on every machine, made once, shared by every view.
const NOISE_SIZE: int = 32
static var _lattice: ImageTexture3D = null


static func noise_lattice() -> ImageTexture3D:
	if _lattice != null:
		return _lattice
	var images: Array[Image] = []
	for z: int in NOISE_SIZE:
		var bytes := PackedByteArray()
		bytes.resize(NOISE_SIZE * NOISE_SIZE)
		for y: int in NOISE_SIZE:
			for x: int in NOISE_SIZE:
				bytes[y * NOISE_SIZE + x] = lattice_byte(x, y, z)
		images.append(Image.create_from_data(NOISE_SIZE, NOISE_SIZE, false, Image.FORMAT_R8, bytes))
	var texture := ImageTexture3D.new()
	if texture.create(Image.FORMAT_R8, NOISE_SIZE, NOISE_SIZE, NOISE_SIZE, false, images) != OK:
		return null
	_lattice = texture
	return _lattice


static func lattice_byte(x: int, y: int, z: int) -> int:
	var h: int = (x * 73856093) ^ (y * 19349663) ^ (z * 83492791)
	h = (h ^ (h >> 13)) * 0x5bd1e995
	h &= 0xFFFFFFFF
	h ^= h >> 15
	return (h >> 8) & 0xFF

var _volume_loaded: bool = false
var _volume_weight: float = 0.0
var _volume_centre: Vector3 = Vector3.ZERO  # shot frame
## Per frame of the loaded volume: age^(1/4), box corner and size (shot frame), scale, and first atlas texel.
var _frame_u := PackedFloat32Array()
var _frame_lo: Array[Vector3] = []
var _frame_size: Array[Vector3] = []
var _frame_scale := PackedFloat32Array()
var _frame_tile: Array[Vector3] = []
## The union of the last `set_shot`'s two frame boxes (shot frame), stretched as the shot is: what the quad covers.
var pair_lo := Vector3(-1.0, -1.0, -1.0)
var pair_size := Vector3(2.0, 2.0, 2.0)
var shot_age: float = 0.0
var shot_stretch := Vector3.ONE
var shot_pivot := Vector3.ZERO


func _init() -> void:
	super()
	name = "SmokeBakedPassView"
	_material.shader = load(BAKED_SHADER_PATH) as Shader
	reset_tuning()
	reset_cost()


func reset_cost() -> void:
	for parameter: String in COST_TUNING:
		_material.set_shader_parameter(parameter, COST_TUNING[parameter])


## `frame_u` is each frame's age^(1/4), ascending. i0 is the last frame the age's u reaches (0 before the first), i1 the
## next (held at the last), blend is linear in u, and early = clamp(u / u_first)^4.
static func frame_pair(frame_u: PackedFloat32Array, age_s: float) -> Dictionary:
	var count: int = frame_u.size()
	if count == 0:
		return {"i0": 0, "i1": 0, "blend": 0.0, "early": 0.0}
	# In 32-bit float, as the frames' u are held: in 64 bits an age at a frame's own u fell a hair below it and picked the
	# frame before.
	var rounded := PackedFloat32Array([pow(maxf(age_s, 1.0e-4), 0.25)])
	var u_age: float = rounded[0]
	var i0: int = 0
	for k: int in range(1, count):
		if u_age >= frame_u[k]:
			i0 = k
	var i1: int = mini(i0 + 1, count - 1)
	var blend: float = 0.0 if i1 == i0 else clampf((u_age - frame_u[i0]) / (frame_u[i1] - frame_u[i0]), 0.0, 1.0)
	var early: float = clampf(u_age / maxf(frame_u[0], 1.0e-4), 0.0, 1.0)
	return {"i0": i0, "i1": i1, "blend": blend, "early": early * early * early * early}


func reset_tuning() -> void:
	for parameter: String in BAKED_TUNING:
		_material.set_shader_parameter(parameter, BAKED_TUNING[parameter])


## The parent's upload, plus the puff's age (seconds, the buffer's field 5) in aux.w.
func set_puffs(buffer: PackedFloat32Array) -> void:
	super(buffer)
	for index: int in puff_count:
		var entry: Vector4 = puff_aux[index]
		entry.w = maxf(buffer[index * STRIDE + 5], 0.0)
		puff_aux[index] = entry
	_material.set_shader_parameter("puff_aux", puff_aux)
	_instance.visible = puff_count > 0 or _volume_weight > 0.0


## Nothing is drawn from it until `set_shot`.
func set_volume(volume: Dictionary) -> void:
	var layered: bool = bool(volume.get("layered", false))
	_material.set_shader_parameter("vol_is_layered", layered)
	_material.set_shader_parameter("vol_tex", null if layered else volume["texture"])
	_material.set_shader_parameter("vol_layers", volume["texture"] if layered else null)
	_material.set_shader_parameter("vol_texels", volume["texels"])
	_material.set_shader_parameter("vol_atlas", volume["atlas"])
	_volume_centre = (volume["bound_lo"] as Vector3) + (volume["bound_size"] as Vector3) * 0.5
	_volume_loaded = true
	_read_frames(volume)


func _read_frames(volume: Dictionary) -> void:
	_frame_u = PackedFloat32Array()
	_frame_scale = PackedFloat32Array()
	_frame_lo.clear()
	_frame_size.clear()
	_frame_tile.clear()
	var index: Dictionary = volume.get("index", {})
	var frames: Array = index.get("frames", [])
	var texels: Vector3 = volume["texels"]
	var cols: int = maxi(int(volume["cols"]), 1)
	for f: int in frames.size():
		var frame: Dictionary = frames[f]
		_frame_u.append(pow(float(frame["t"]), 0.25))
		_frame_lo.append(Vector3(float(frame["lo"][0]), float(frame["lo"][1]), float(frame["lo"][2])))
		_frame_size.append(Vector3(float(frame["size"][0]), float(frame["size"][1]), float(frame["size"][2])))
		_frame_scale.append(float(frame["scale"]))
		_frame_tile.append(Vector3(float(f % cols) * (texels.x + 2.0) + 1.0, float(f / cols) * (texels.y + 2.0) + 1.0, 1.0))


## `frame` has z along the bore. `mass` is in units the volume holds one of, dilution included. `weight` is the volume's
## share of the picture against the puffs' noise. `stretch` scales the density about `pivot` (shot frame, m), mass kept.
func set_shot(origin: Vector3, frame: Basis, mass: float, age_s: float, weight: float, stretch: Vector3 = Vector3.ONE, pivot: Vector3 = Vector3.ZERO) -> void:
	shot_age = age_s
	shot_stretch = stretch
	shot_pivot = pivot
	# Its own light, taken at the box's middle as open-air smoke, so it never takes the colour of other smoke on the ray.
	var centre: Vector3 = origin + frame * (pivot + (_volume_centre - pivot) * stretch)
	_material.set_shader_parameter("vol_light", _packed_light(centre, 0))
	_material.set_shader_parameter("shot_origin", origin)
	_material.set_shader_parameter("shot_basis", frame)
	_material.set_shader_parameter("vol_mass", mass)
	_material.set_shader_parameter("vol_stretch", stretch)
	_material.set_shader_parameter("vol_pivot", pivot)
	_upload_frame_pair(age_s)
	_volume_weight = weight if _volume_loaded else 0.0
	_material.set_shader_parameter("vol_weight", _volume_weight)
	_material.set_shader_parameter("vol_on", _volume_weight > 0.0)
	_instance.visible = puff_count > 0 or _volume_weight > 0.0


func _upload_frame_pair(age_s: float) -> void:
	if _frame_u.is_empty():
		return
	var pair: Dictionary = frame_pair(_frame_u, age_s)
	var i0: int = int(pair["i0"])
	var i1: int = int(pair["i1"])
	_material.set_shader_parameter("vol_i0", i0)
	_material.set_shader_parameter("vol_i1", i1)
	_material.set_shader_parameter("vol_blend", float(pair["blend"]))
	_material.set_shader_parameter("vol_early", float(pair["early"]))
	_material.set_shader_parameter("vol_box0_lo", Vector4(_frame_lo[i0].x, _frame_lo[i0].y, _frame_lo[i0].z, _frame_scale[i0]))
	_material.set_shader_parameter("vol_box0_size", _frame_size[i0])
	_material.set_shader_parameter("vol_tile0", _frame_tile[i0])
	_material.set_shader_parameter("vol_box1_lo", Vector4(_frame_lo[i1].x, _frame_lo[i1].y, _frame_lo[i1].z, _frame_scale[i1]))
	_material.set_shader_parameter("vol_box1_size", _frame_size[i1])
	_material.set_shader_parameter("vol_tile1", _frame_tile[i1])
	var lo: Vector3 = _frame_lo[i0].min(_frame_lo[i1])
	var size: Vector3 = (_frame_lo[i0] + _frame_size[i0]).max(_frame_lo[i1] + _frame_size[i1]) - lo
	_material.set_shader_parameter("vol_pair_lo", lo)
	_material.set_shader_parameter("vol_pair_size", size)
	pair_lo = shot_pivot + (lo - shot_pivot) * shot_stretch
	pair_size = size * shot_stretch


## true: the volume's optical depth is added to the puffs'. false, the shader's default: it replaces the puffs' picture,
## weighted by the shot's weight.
func set_additive(value: bool) -> void:
	_material.set_shader_parameter("vol_additive", value)


## Multiplies the volume's smoke by `light` 0..1.
func set_shot_light(light: float) -> void:
	_material.set_shader_parameter("vol_shot_light", light)


## true: at most `set_lean_steps` steps with one frame read a step; false, the default: the whole march.
func set_lean(engaged: bool) -> void:
	_material.set_shader_parameter("vol_lean", engaged)


func set_lean_steps(steps: int) -> void:
	_material.set_shader_parameter("vol_lean_steps", steps)


## The 2x2 pixel quad stratified by offsets from `tile`, and its optical depth averaged when `quad_blur`. The shader's
## defaults are the per-pixel gradient noise.
func set_start_offsets(quad_jitter: bool, tile: Texture2D, tile_size: float, quad_blur: bool) -> void:
	_material.set_shader_parameter("vol_quad_jitter", quad_jitter)
	_material.set_shader_parameter("vol_jitter_tex", tile)
	_material.set_shader_parameter("vol_jitter_size", tile_size)
	_material.set_shader_parameter("vol_quad_blur", quad_blur)


func clear_volume() -> void:
	_volume_weight = 0.0
	_material.set_shader_parameter("vol_on", false)
	_material.set_shader_parameter("vol_weight", 0.0)
	_instance.visible = puff_count > 0


## true: one texture read of `noise_lattice()` replaces eight hashes. Answers whether it is in force (a lattice that could
## not be made leaves the hash).
func set_noise_lattice(enabled: bool) -> bool:
	var lattice: ImageTexture3D = noise_lattice() if enabled else null
	_material.set_shader_parameter("noise_tex", lattice)
	_material.set_shader_parameter("noise_size", float(NOISE_SIZE))
	_material.set_shader_parameter("noise_from_texture", lattice != null)
	return lattice != null


func set_tuning(parameter: String, value: Variant) -> void:
	if BAKED_TUNING.has(parameter) or parameter in SHARED_TUNING or parameter in VOLUME_TUNING or COST_TUNING.has(parameter):
		_material.set_shader_parameter(parameter, value)
