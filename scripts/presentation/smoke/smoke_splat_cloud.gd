extends Node3D
## Write each shot once and animate its splats from the table on the GPU. Store shot
## data in the transform because Compatibility uses half floats for custom data.

const SHADER_PATH := "res://scripts/presentation/smoke/smoke_splat_cloud.gdshader"
const SplatBuffer = preload("res://scripts/presentation/smoke/smoke_splat_buffer.gd")
const BakedPassView = preload("res://scripts/presentation/smoke/smoke_baked_pass_view.gd")
const BakedJet = preload("res://scripts/presentation/smoke/smoke_baked_jet.gd")
const FLOATS: int = 12
const TEXELS_PER_SPLAT: int = 3
const FLAG_LATE: int = 1
const FLAG_MIRROR: int = 2
## No map wind: a shot under a roof or at a wall.
const FLAG_STILL: int = 4
## The shot's light is kept in LIGHT_STEPS steps of darkening above the three flag bits.
const LIGHT_SHIFT: int = 3
const LIGHT_UNIT: int = 1 << LIGHT_SHIFT
const LIGHT_STEPS: int = 255
const DROP_S: float = 0.5
## The shader's uniforms of the same names. The erosion window is open and kept only as a knob.
const LOOK := {
	"noise_cell": 0.12, "noise_aniso": 0.5, "noise_gain": 0.5, "noise_contrast": 2.0, "noise_churn": 0.15,
	"noise_ages": Vector4(0.0, 2.0, 5.0, 10.0), "lump_amp": Vector4(0.15, 0.4, 0.6, 0.7),
	"window_amp": Vector4(0.0, 0.0, 0.0, 0.0), "gain": Vector4(1.0, 1.0, 1.0, 1.0), "window_lo": 0.0, "window_hi": 0.0001,
	"cut_tau": 0.002, "handover_from": 1.5, "handover_len": 0.5, "tail_s": 2.0,
}

var table: Dictionary = {}
var splats: int = 0
var rows: int = 0
var variants: int = 0
var t_end: float = 10.0
var max_shots: int = 0
var instance_writes: int = 0
var time_sets: int = 0
var now_s: float = 0.0
var tail_s: float = float(LOOK["tail_s"])

var _material: ShaderMaterial
var _multimesh: MultiMesh
var _instance: MultiMeshInstance3D
var _birth: PackedFloat32Array = PackedFloat32Array()
## Per slot: the age past which it draws nothing (t_end + tail_s, or a dropped shot's drop age + DROP_S).
var _end_age: PackedFloat32Array = PackedFloat32Array()
var _light: PackedFloat32Array = PackedFloat32Array()
## A frame and a bit, so the ramp's first frame is drawn.
const DRAWS_LEAD_S: float = 0.05
var _records: Array = []
var _used: int = 0
var _texture: ImageTexture
var lowres_factor: int = 1
## Set before configure: half the memory of RGBA32F.
var half_table: bool = false
var _placement: Callable = Callable()
var _image: Image
var _buffer: Node3D
var _owns_buffer: bool = false


## {ok, error, name, splats, rows, variants, t_end, t_first, data ([variant][row][splat][FLOATS]), json}.
static func load_table(json_path: String) -> Dictionary:
	var text: String = FileAccess.get_file_as_string(json_path)
	var parser := JSON.new()
	if text.is_empty() or parser.parse(text) != OK:
		return {"ok": false, "error": "no table at %s" % json_path}
	var meta: Dictionary = parser.data
	var bin_path: String = json_path.get_basename() + ".bin"
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(bin_path)
	var count: int = int(meta["variants_count"]) * int(meta["rows"]) * int(meta["splats"]) * FLOATS
	if bytes.size() != count * 4 or int(meta.get("floats", 0)) != FLOATS:
		return {"ok": false, "error": "%s: %d bytes, expected %d" % [bin_path, bytes.size(), count * 4]}
	return {"ok": true, "error": "", "name": str(meta["name"]), "splats": int(meta["splats"]), "rows": int(meta["rows"]),
		"variants": int(meta["variants_count"]), "t_end": float(meta["t_end"]), "t_first": float(meta.get("t_first", 0.0)),
		"data": bytes.to_float32_array(), "json": meta}


## As `load_table`, its data widened from the half floats the resource stores.
static func load_shipped_table(res_path: String) -> Dictionary:
	if not ResourceLoader.exists(res_path):
		return {"ok": false, "error": "no splat table at %s" % res_path}
	var res: Resource = load(res_path)
	var meta: Variant = res.get("meta") if res != null else null
	var payload: Variant = res.get("payload") if res != null else null
	if not meta is Dictionary or not payload is PackedByteArray:
		return {"ok": false, "error": "%s is not a splat table resource" % res_path}
	var m: Dictionary = meta
	var n: int = int(m.get("splats", 0))
	var height: int = int(m.get("variants_count", 0)) * int(m.get("rows", 0))
	var width: int = n * TEXELS_PER_SPLAT
	var bytes: PackedByteArray = payload
	if n <= 0 or height <= 0 or int(m.get("floats", 0)) != FLOATS or bytes.size() != width * height * 8:
		return {"ok": false, "error": "%s: %d bytes do not fit its index" % [res_path, bytes.size()]}
	var image := Image.create_from_data(width, height, false, Image.FORMAT_RGBAH, bytes)
	image.convert(Image.FORMAT_RGBAF)
	return {"ok": true, "error": "", "name": str(m.get("name", res_path.get_file())), "splats": n, "rows": int(m["rows"]),
		"variants": int(m["variants_count"]), "t_end": float(m["t_end"]), "t_first": float(m.get("t_first", 0.0)),
		"data": image.get_data().to_float32_array(), "json": m}


## The fit's rows are spaced by a square-root warp of age.
static func row_age(r: int, row_count: int, end_s: float) -> float:
	var x: float = float(r) / float(row_count - 1)
	return end_s * x * x


static func age_row(age_s: float, row_count: int, end_s: float) -> float:
	return sqrt(clampf(age_s, 0.0, end_s) / end_s) * float(row_count - 1)


## [world offset, mass factor]: the game's rise and fade up to `hold_s`, held after it.
static func outdoor_placement(age_s: float, hold_s: float = 2.0) -> Array:
	var held: float = minf(age_s, hold_s)
	return [BakedJet.drift_of(held, Vector3.ZERO, false), BakedJet.dilution_of(held, false)]


## (3 * splats + 1) x (rows * variants) RGBA32F; the last column is `placement(age) -> [Vector3 offset, float factor]`.
static func table_image(loaded: Dictionary, placement: Callable = Callable()) -> Image:
	var n: int = int(loaded["splats"])
	var r_count: int = int(loaded["rows"])
	var v_count: int = int(loaded["variants"])
	var width: int = n * TEXELS_PER_SPLAT + 1
	var height: int = r_count * v_count
	var data: PackedFloat32Array = loaded["data"]
	# One blit: a per-float loop here was slow enough to stall a match's start.
	var splat_image := Image.create_from_data(n * TEXELS_PER_SPLAT, height, false, Image.FORMAT_RGBAF, data.to_byte_array())
	var image := Image.create_empty(width, height, false, Image.FORMAT_RGBAF)
	image.blit_rect(splat_image, Rect2i(0, 0, n * TEXELS_PER_SPLAT, height), Vector2i.ZERO)
	for v: int in v_count:
		for r: int in r_count:
			var offset := Vector3.ZERO
			var factor: float = 1.0
			if placement.is_valid():
				var p: Array = placement.call(row_age(r, r_count, float(loaded["t_end"])))
				offset = p[0]
				factor = float(p[1])
			image.set_pixel(width - 1, v * r_count + r, Color(offset.x, offset.y, offset.z, factor))
	return image


## The CPU twin of the vertex shader's lookup, in the shot's frame before placement; never called per frame.
static func splat_local(loaded: Dictionary, variant: int, splat: int, age_s: float) -> Dictionary:
	var n: int = int(loaded["splats"])
	var r_count: int = int(loaded["rows"])
	var f: float = age_row(age_s, r_count, float(loaded["t_end"]))
	var r0: int = mini(int(floor(f)), r_count - 1)
	var r1: int = mini(r0 + 1, r_count - 1)
	var u: float = f - float(r0)
	var data: PackedFloat32Array = loaded["data"]
	var a: int = ((variant * r_count + r0) * n + splat) * FLOATS
	var b: int = ((variant * r_count + r1) * n + splat) * FLOATS
	var c0 := Vector3(data[a], data[a + 1], data[a + 2])
	var c1 := Vector3(data[b], data[b + 1], data[b + 2])
	var q0 := Vector4(data[a + 4], data[a + 5], data[a + 6], data[a + 7])
	var q1 := Vector4(data[b + 4], data[b + 5], data[b + 6], data[b + 7])
	if q0.dot(q1) < 0.0:
		q1 = -q1
	var q: Vector4 = q0.lerp(q1, u).normalized()
	return {"centre": c0.lerp(c1, u), "mass": lerpf(data[a + 3], data[b + 3], u),
		"quat": Quaternion(q.x, q.y, q.z, q.w), "sigma": Vector3(data[a + 8], data[a + 9], data[a + 10]).lerp(Vector3(data[b + 8], data[b + 9], data[b + 10]), u)}


static func shot_basis(frame: Basis, mirror: bool) -> Basis:
	return Basis(-frame.x if mirror else frame.x, frame.y, frame.z)


## [Transform3D, Color custom]. `cross_from` is NAN or the age a late shot's cross-fade starts at; `drop_at` is 0 or the
## age its fade-out starts at.
static func pack_instance(origin: Vector3, frame: Basis, mirror: bool, birth_s: float, mass: float, late: bool, splat: int,
		row_base: int, still: bool = false, cross_from: float = NAN, drop_at: float = 0.0, light: float = 1.0) -> Array:
	var flags: int = (FLAG_LATE if late else 0) + (FLAG_MIRROR if mirror else 0) + (FLAG_STILL if still else 0)
	var basis := Basis(Vector3(birth_s, mass, float(flags + LIGHT_UNIT * light_code(light))), frame.y, frame.z)
	var cross_code: float = 0.0 if is_nan(cross_from) else 1.0 + cross_from
	return [Transform3D(basis, origin), Color(float(splat), float(row_base), cross_code, drop_at)]


## Reads a packed instance as the shader does.
static func unpack_instance(record: Array) -> Dictionary:
	var xf: Transform3D = record[0]
	var custom: Color = record[1]
	var code: int = int(round(xf.basis.x.z))
	var flags: int = code & (LIGHT_UNIT - 1)
	var mirror: bool = (flags & FLAG_MIRROR) != 0
	var x: Vector3 = xf.basis.y.cross(xf.basis.z) * (-1.0 if mirror else 1.0)
	return {"origin": xf.origin, "basis": Basis(x, xf.basis.y, xf.basis.z), "birth": xf.basis.x.x, "mass": xf.basis.x.y,
		"late": (flags & FLAG_LATE) != 0, "mirror": mirror, "still": (flags & FLAG_STILL) != 0, "splat": int(round(custom.r)),
		"row_base": int(round(custom.g)), "cross_from": custom.b - 1.0 if custom.b > 0.25 else NAN, "drop_at": custom.a,
		"light": code_light(code >> LIGHT_SHIFT)}


## 0 at full light.
static func light_code(light: float) -> int:
	return clampi(roundi((1.0 - clampf(light, 0.0, 1.0)) * float(LIGHT_STEPS)), 0, LIGHT_STEPS)


static func code_light(code: int) -> float:
	return 1.0 - float(code) / float(LIGHT_STEPS)


## The shot's volume takes this too, so splats and volume agree.
static func quantized_light(light: float) -> float:
	return code_light(light_code(light))


func _init() -> void:
	name = "SmokeSplatCloud"


func configure(loaded: Dictionary, shot_capacity: int, placement: Callable = Callable()) -> String:
	if not bool(loaded.get("ok", false)):
		return str(loaded.get("error", "no table"))
	table = loaded
	splats = int(loaded["splats"])
	rows = int(loaded["rows"])
	variants = int(loaded["variants"])
	t_end = float(loaded["t_end"])
	max_shots = maxi(1, shot_capacity)
	_placement = placement
	var image: Image = table_image(loaded, placement)
	if half_table:
		image.convert(Image.FORMAT_RGBAH)
	_image = image
	_texture = ImageTexture.create_from_image(image)
	_material = ShaderMaterial.new()
	_material.shader = load(SHADER_PATH) as Shader
	_material.set_shader_parameter("table_tex", _texture)
	_material.set_shader_parameter("noise_tex", BakedPassView.noise_lattice())
	_material.set_shader_parameter("noise_size", float(BakedPassView.NOISE_SIZE))
	_material.set_shader_parameter("splats", splats)
	_material.set_shader_parameter("rows", rows)
	_material.set_shader_parameter("t_end", t_end)
	for key: String in LOOK:
		_material.set_shader_parameter(key, LOOK[key])
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_multimesh = MultiMesh.new()
	_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_multimesh.use_custom_data = true
	_multimesh.mesh = quad
	_multimesh.instance_count = max_shots * splats
	_multimesh.visible_instance_count = 0
	# The shader places the quads in clip space: no culling by the instance's own bounds.
	_multimesh.custom_aabb = AABB(Vector3(-1.0e5, -1.0e5, -1.0e5), Vector3(2.0e5, 2.0e5, 2.0e5))
	if _instance != null:
		_instance.queue_free()
	_instance = MultiMeshInstance3D.new()
	_instance.multimesh = _multimesh
	_instance.material_override = _material
	_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_instance.extra_cull_margin = 16384.0
	add_child(_instance)
	if _buffer != null:
		var b: Node3D = _buffer
		_buffer = null
		var owned: bool = _owns_buffer
		b.unregister(self)
		_buffer = b
		_owns_buffer = owned
		b.register(self)
	_birth.resize(max_shots)
	_birth.fill(-1.0e9)
	_end_age.resize(max_shots)
	_end_age.fill(t_end + tail_s)
	_light.resize(max_shots)
	_light.fill(1.0)
	_material.set_shader_parameter("drop_s", DROP_S)
	_records.resize(max_shots * splats)
	_used = 0
	return ""


## `birth_s` is on now_s's clock. Returns the slot, or -1 when every slot is live. `still` takes no map wind.
func add_shot(origin: Vector3, frame: Basis, birth_s: float, variant: int, mirror: bool, mass: float, late: bool = false,
		still: bool = false, light: float = 1.0) -> int:
	if _multimesh == null:
		return -1
	var slot: int = -1
	for s: int in max_shots:
		if now_s - _birth[s] > _end_age[s] or _birth[s] < -1.0e8:
			slot = s
			break
	if slot < 0:
		return -1
	_birth[slot] = birth_s
	_end_age[slot] = t_end + tail_s
	_light[slot] = quantized_light(light)
	var row_base: int = clampi(variant, 0, variants - 1) * rows
	for k: int in splats:
		var i: int = slot * splats + k
		var record: Array = pack_instance(origin, frame, mirror, birth_s, mass, late, k, row_base, still, NAN, 0.0, light)
		_multimesh.set_instance_transform(i, record[0])
		_multimesh.set_instance_custom_data(i, record[1])
		_records[i] = record
		instance_writes += 1
	_used = maxi(_used, slot + 1)
	_multimesh.visible_instance_count = _used * splats
	return slot


## The ramp is put `handover_len` before the present age, so the shot is never drawn by neither. False for a slot not
## live or not late.
func cross_now(slot: int) -> bool:
	if not _slot_live(slot):
		return false
	var first: Dictionary = unpack_instance(_records[slot * splats])
	if not bool(first["late"]):
		return false
	var length: float = float(_material.get_shader_parameter("handover_len"))
	_rewrite_custom(slot, now_s - _birth[slot] - length, NAN)
	return true


## Fades the shot out over DROP_S, then frees its slot. False for a slot not live or already going.
func drop(slot: int) -> bool:
	if not _slot_live(slot) or is_going(slot):
		return false
	var at: float = maxf(now_s - _birth[slot], 0.001)
	_end_age[slot] = at + DROP_S
	_rewrite_custom(slot, INF, at)
	return true


## Fading slots included, oldest first.
func live_slots() -> Array[int]:
	var out: Array[int] = []
	for s: int in _used:
		if _slot_live(s):
			out.append(s)
	out.sort_custom(func(a: int, b: int) -> bool: return _birth[a] < _birth[b])
	return out


func is_going(slot: int) -> bool:
	return _slot_live(slot) and _end_age[slot] < t_end + tail_s


func slot_age(slot: int) -> float:
	return now_s - _birth[slot] if slot >= 0 and slot < _birth.size() else -1.0


## The wind part of smoke_jet.gd `drift`, for every shot not added `still`.
func set_wind(value: Vector3, tau_s: float) -> void:
	if _material != null:
		_material.set_shader_parameter("wind", value)
		_material.set_shader_parameter("wind_tau", tau_s)


func _slot_live(slot: int) -> bool:
	if slot < 0 or slot >= _used or _birth[slot] < -1.0e8:
		return false
	var age: float = now_s - _birth[slot]
	# -1 ms: _birth keeps 32 bits, so a birth of 16 ms reads 0.0160000008, past now_s.
	return age >= -1.0e-3 and age <= _end_age[slot]


## `cross_from`: INF keeps it, NAN clears it. `drop_at`: NAN keeps it.
func _rewrite_custom(slot: int, cross_from: float, drop_at: float) -> void:
	for k: int in splats:
		var i: int = slot * splats + k
		var record: Array = _records[i]
		var custom: Color = record[1]
		if not is_inf(cross_from):
			custom.b = 0.0 if is_nan(cross_from) else 1.0 + cross_from
		if not is_nan(drop_at):
			custom.a = drop_at
		_records[i] = [record[0], custom]
		_multimesh.set_instance_custom_data(i, custom)
		instance_writes += 1


## Kept on the CPU because a headless MultiMesh keeps nothing.
func instance_record(i: int) -> Array:
	return _records[i] if i >= 0 and i < _records.size() else []


func set_time(t_s: float) -> void:
	now_s = t_s
	time_sets += 1
	if _material != null:
		_material.set_shader_parameter("now_s", t_s)


func clear() -> void:
	_birth.fill(-1.0e9)
	_end_age.fill(t_end + tail_s)
	for i: int in _used * splats:
		var record: Array = pack_instance(Vector3.ZERO, Basis.IDENTITY, false, 1.0e9, 0.0, false, 0, 0)
		_multimesh.set_instance_transform(i, record[0])
	_used = 0
	if _multimesh != null:
		_multimesh.visible_instance_count = 0


func live_shots() -> int:
	var n: int = 0
	for s: int in _used:
		var age: float = now_s - _birth[s]
		if age > 0.0 and age <= _end_age[s]:
			n += 1
	return n


func drawn_instances() -> int:
	return _multimesh.visible_instance_count if _multimesh != null else 0


## A late shot shows no smoke before its ramp, so a buffer holding only such shots need not render.
func draws_now() -> bool:
	if _multimesh == null or _material == null:
		return false
	var from_default: float = float(_material.get_shader_parameter("handover_from"))
	for s: int in _used:
		if _slot_draws(s, from_default):
			return true
	return false


## Each distinct light among the shots that show smoke now.
func drawn_lights() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if _multimesh == null or _material == null:
		return out
	var from_default: float = float(_material.get_shader_parameter("handover_from"))
	for s: int in _used:
		if _slot_draws(s, from_default) and not out.has(_light[s]):
			out.append(_light[s])
	return out


func _slot_draws(s: int, from_default: float) -> bool:
	if not _slot_live(s):
		return false
	var first: Dictionary = unpack_instance(_records[s * splats])
	if not bool(first["late"]):
		return true
	var from: float = from_default if is_nan(float(first["cross_from"])) else float(first["cross_from"])
	return now_s - _birth[s] >= from - DRAWS_LEAD_S


func set_look(key: String, value: Variant) -> void:
	if key == "tail_s":
		tail_s = float(value)
	if _material != null:
		_material.set_shader_parameter(key, value)


func material() -> ShaderMaterial:
	return _material


## Through a private buffer; 1 draws straight into the scene. For several clouds, share one buffer with `use_buffer`.
func set_lowres(factor: int) -> void:
	var wanted: int = clampi(factor, 1, 8)
	if wanted <= 1:
		use_buffer(null)
		return
	if _buffer == null or not _owns_buffer:
		use_buffer(null)  # sets lowres_factor to 1, so `wanted` is kept apart
		var own: Node3D = SplatBuffer.new()
		add_child(own)
		_buffer = own
		_owns_buffer = true
		own.register(self)
	lowres_factor = wanted
	_buffer.set_factor(wanted)


## null draws straight into the scene.
func use_buffer(buffer: Node3D) -> void:
	if _buffer != null:
		var old: Node3D = _buffer
		_buffer = null
		old.unregister(self)
		if _owns_buffer:
			old.queue_free()
	_owns_buffer = false
	if buffer != null:
		_buffer = buffer
		lowres_factor = int(buffer.factor)
		buffer.register(self)
	elif lowres_factor > 1 and not _owns_buffer:
		lowres_factor = 1


func buffer() -> Node3D:
	return _buffer


func multimesh_instance() -> MultiMeshInstance3D:
	return _instance


## Called by the buffer: in one, the splats write their distance moments.
func _set_buffer_material(on: bool) -> void:
	if _material != null:
		_material.set_shader_parameter("depth_moments", on)
		_material.set_shader_parameter("depth_range", SplatBuffer.DEPTH_RANGE_M)


func set_half_table(on: bool) -> void:
	half_table = on
	if _material == null:
		return
	var image: Image = table_image(table, _placement)
	if half_table:
		image.convert(Image.FORMAT_RGBAH)
	_image = image
	_texture = ImageTexture.create_from_image(image)
	_material.set_shader_parameter("table_tex", _texture)


## The image is kept on the CPU: a headless renderer keeps no texture data.
func table_texture_info() -> Dictionary:
	if _texture == null or _image == null:
		return {}
	return {"format": _texture.get_format(), "bytes": _image.get_data().size(), "width": _image.get_width(),
		"height": _image.get_height(), "image": _image}


func lowres_viewport() -> SubViewport:
	return _buffer.viewport() if _buffer != null else null


static func lowres_size(screen: Vector2i, factor: int) -> Vector2i:
	return SplatBuffer.lowres_size(screen, factor)
