extends Node
## Six world-aligned faces draw the main world from the eye. The private
## sky reads a blended atlas after the face viewports finish.

const LEGACY_FACE_SIZE := 64
const FACE_SIZE := 32
const FACES_PER_FRAME := 1
const FILL_FRAMES := 3
const FACES_PER_SECOND := 120.0
const BLEND_SECONDS := 0.03
const ATLAS_HZ := 60.0
const NEAR := 0.05
const FAR := 120.0
const CULL_MASK := 0xFFFFF
const CULLER_GROUP := &"map_vis_culler"
const FACES := [
	["px", Vector3(1, 0, 0), Vector3(0, 1, 0)],
	["nx", Vector3(-1, 0, 0), Vector3(0, 1, 0)],
	["py", Vector3(0, 1, 0), Vector3(0, 0, 1)],
	["ny", Vector3(0, -1, 0), Vector3(0, 0, -1)],
	["pz", Vector3(0, 0, 1), Vector3(0, 1, 0)],
	["nz", Vector3(0, 0, -1), Vector3(0, 1, 0)],
]
const ACCUM_SHADER := """
shader_type canvas_item;
render_mode blend_disabled, unshaded;
uniform sampler2D face_0 : filter_linear, repeat_disable;
uniform sampler2D face_1 : filter_linear, repeat_disable;
uniform sampler2D face_2 : filter_linear, repeat_disable;
uniform sampler2D face_3 : filter_linear, repeat_disable;
uniform sampler2D face_4 : filter_linear, repeat_disable;
uniform sampler2D face_5 : filter_linear, repeat_disable;
uniform sampler2D prev : filter_nearest, repeat_disable;
uniform float alpha = 1.0;
uniform float min_step = 0.0039216;

void fragment() {
	float x = UV.x * 6.0;
	int index = clamp(int(floor(x)), 0, 5);
	vec2 uv = vec2(x - float(index), UV.y);
	vec3 s;
	if (index == 0) {
		s = texture(face_0, uv).rgb;
	} else if (index == 1) {
		s = texture(face_1, uv).rgb;
	} else if (index == 2) {
		s = texture(face_2, uv).rgb;
	} else if (index == 3) {
		s = texture(face_3, uv).rgb;
	} else if (index == 4) {
		s = texture(face_4, uv).rgb;
	} else {
		s = texture(face_5, uv).rgb;
	}
	vec3 p = texture(prev, UV).rgb;
	vec3 d = s - p;
	vec3 move = sign(d) * max(abs(d) * alpha, min(abs(d), vec3(min_step)));
	COLOR = vec4(p + move, 1.0);
}
"""

static var faces_per_frame := FACES_PER_FRAME
static var headless_allowed := false
static var box_yaw_deg := 0.0
static var release_culler_frustum := true
static var atlas_hz := ATLAS_HZ
static var _accum_shader: Shader

var eye: Node3D
var legacy := false
var face_size := FACE_SIZE
var faces_per_second := FACES_PER_SECOND
var blend_seconds := BLEND_SECONDS
var _viewports: Array[SubViewport] = []
var _cameras: Array[Camera3D] = []
var _accum: Array[SubViewport] = []
var _accum_materials: Array[ShaderMaterial] = []
var _accum_rects: Array[ColorRect] = []
var _written := 0
var _next := 0
var _carry := 0.0
var _started := false
var _refill := FILL_FRAMES
var _fill_left := 0
var faces_rendered := 0
var frames := 0
var last_rendered: Array[int] = [-1, -1, -1, -1, -1, -1]
var last_asked: Array[int] = []
var last_alpha := -1.0
var revision := 0
var _released: Array[WeakRef] = []
var _atlas_clock := 0.0
var _since_write := 0.0


static func unavailable_reason(world: World3D) -> String:
	if DisplayServer.get_name() == "headless" and not headless_allowed:
		return "headless"
	if world == null:
		return "no main world"
	return ""


static func box_turn() -> Basis:
	return Basis(Vector3.UP, deg_to_rad(box_yaw_deg)) if box_yaw_deg != 0.0 else Basis.IDENTITY


static func blend_alpha(delta: float, seconds: float) -> float:
	if seconds <= 0.0:
		return 1.0
	return clampf(1.0 - exp(-maxf(delta, 0.0) / seconds), 0.0, 1.0)


static func atlas_tick(clock: float, delta: float, hz: float) -> Array:
	if hz <= 0.0:
		return [true, 0.0]
	var period := 1.0 / hz
	var now := clock + maxf(delta, 0.0)
	if now + 1e-6 < period:
		return [false, now]
	return [true, minf(now - period, period)]


static func accum_size_for(size: int) -> int:
	return maxi(size / 2, 4)


func accum_size() -> int:
	return accum_size_for(face_size)


func configure(world: World3D, eye_node: Node3D, legacy_mode: bool = false) -> void:
	eye = eye_node
	legacy = legacy_mode
	if legacy:
		face_size = LEGACY_FACE_SIZE
	# The rig needs this frame's atlas revision before updating the sky.
	process_priority = -1
	for face: Array in FACES:
		var viewport := SubViewport.new()
		viewport.name = "Face_" + str(face[0])
		viewport.size = Vector2i(face_size, face_size)
		viewport.own_world_3d = false
		viewport.world_3d = world
		viewport.transparent_bg = false
		viewport.msaa_3d = Viewport.MSAA_DISABLED
		viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
		viewport.use_taa = false
		viewport.use_debanding = false
		viewport.use_occlusion_culling = false
		viewport.positional_shadow_atlas_size = 0
		viewport.mesh_lod_threshold = 4.0
		viewport.gui_disable_input = true
		viewport.audio_listener_enable_3d = false
		viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		var camera := Camera3D.new()
		camera.name = "Eye"
		camera.fov = 90.0
		camera.keep_aspect = Camera3D.KEEP_HEIGHT
		camera.near = NEAR
		camera.far = FAR
		camera.cull_mask = CULL_MASK
		camera.basis = box_turn() * Basis.looking_at(face[1], face[2])
		viewport.add_child(camera)
		add_child(viewport)
		camera.current = true
		_viewports.append(viewport)
		_cameras.append(camera)
	_place()
	if not legacy:
		_build_atlas()
		# The first frame now: all six faces and the atlas at alpha 1 render in the frame E is
		# chosen, so the sky never samples an empty atlas.
		_step(0.0)


func _build_atlas() -> void:
	if _accum_shader == null:
		_accum_shader = Shader.new()
		_accum_shader.code = ACCUM_SHADER
	var raw := textures()
	for which: int in 2:
		var viewport := SubViewport.new()
		viewport.name = "Accum_" + ("a" if which == 0 else "b")
		viewport.disable_3d = true
		viewport.transparent_bg = false
		viewport.gui_disable_input = true
		viewport.audio_listener_enable_2d = false
		viewport.render_target_clear_mode = SubViewport.CLEAR_MODE_NEVER
		viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		var material := ShaderMaterial.new()
		material.shader = _accum_shader
		for index: int in raw.size():
			material.set_shader_parameter("face_%d" % index, raw[index])
		var rect := ColorRect.new()
		rect.name = "Copy"
		rect.material = material
		rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		viewport.add_child(rect)
		add_child(viewport)
		_accum.append(viewport)
		_accum_materials.append(material)
		_accum_rects.append(rect)
	# Each reads the other.
	_accum_materials[0].set_shader_parameter(&"prev", _accum[1].get_texture())
	_accum_materials[1].set_shader_parameter(&"prev", _accum[0].get_texture())
	_size_atlas()


func _size_atlas() -> void:
	var tile := accum_size()
	for which: int in _accum.size():
		_accum[which].size = Vector2i(tile * FACES.size(), tile)
		_accum_rects[which].position = Vector2.ZERO
		_accum_rects[which].size = Vector2(tile * FACES.size(), tile)


func set_tuning(per_second: float, seconds: float, size: int) -> void:
	if legacy:
		return
	faces_per_second = maxf(per_second, 0.0)
	blend_seconds = maxf(seconds, 0.0)
	if size != face_size:
		face_size = size
		for viewport: SubViewport in _viewports:
			viewport.size = Vector2i(face_size, face_size)
		_size_atlas()
		if _started:
			# This frame's render already asked for: every face again and the atlas copied at alpha 1,
			# so no frame shows a resized (undefined) target.
			for index: int in _viewports.size():
				_viewports[index].render_target_update_mode = SubViewport.UPDATE_ONCE
				last_rendered[index] = frames
			faces_rendered += _viewports.size()
			_accum_materials[_written].set_shader_parameter(&"alpha", 1.0)
			_accum[_written].render_target_update_mode = SubViewport.UPDATE_ONCE
			last_alpha = 1.0
			# And the next frames too, as when E starts.
			_refill = FILL_FRAMES
			_fill_left = FILL_FRAMES


func textures() -> Array[ViewportTexture]:
	var out: Array[ViewportTexture] = []
	for viewport: SubViewport in _viewports:
		out.append(viewport.get_texture())
	return out


func atlas_texture() -> ViewportTexture:
	return _accum[_written].get_texture() if not _accum.is_empty() else null


func viewports() -> Array[SubViewport]:
	return _viewports


func accumulation_viewports() -> Array[SubViewport]:
	return _accum


func cameras() -> Array[Camera3D]:
	return _cameras


func filled() -> bool:
	return not last_rendered.has(-1)


func advance(delta: float) -> Array[int]:
	frames += 1
	var count := 0
	if legacy:
		count = clampi(faces_per_frame, 1, FACES.size())
	elif not _started:
		_started = true
		_carry = 0.0
		_fill_left = FILL_FRAMES
		count = FACES.size()
	else:
		_carry += maxf(delta, 0.0) * faces_per_second
		# The small allowance keeps a sum of float deltas (600 x 0.15) from missing its last face.
		count = mini(int(floor(_carry + 1e-6)), FACES.size())
		_carry = maxf(_carry - count, 0.0)
		if count == FACES.size():
			_carry = minf(_carry, 1.0)
	if not legacy and _fill_left > 0:
		# The first FILL_FRAMES frames all six: a viewport made this frame may not draw until the next.
		_fill_left -= 1
		count = FACES.size()
	var asked: Array[int] = []
	for step: int in count:
		asked.append(_next)
		last_rendered[_next] = frames
		faces_rendered += 1
		_next = (_next + 1) % FACES.size()
	last_asked = asked
	return asked


func _process(delta: float) -> void:
	_step(delta)


func _step(delta: float) -> void:
	if _viewports.is_empty() or not is_instance_valid(eye) or not eye.is_inside_tree():
		return
	_place()
	var asked := advance(delta)
	for index: int in asked:
		_viewports[index].render_target_update_mode = SubViewport.UPDATE_ONCE
	if legacy:
		revision += 1
		return
	_release_cullers()
	_since_write += maxf(delta, 0.0)
	var tick := atlas_tick(_atlas_clock, delta, atlas_hz)
	_atlas_clock = float(tick[1])
	if _refill <= 0 and not bool(tick[0]):
		# Not due: the faces asked this frame still render, and the next write copies them.
		return
	var alpha := 1.0 if _refill > 0 else blend_alpha(_since_write, blend_seconds)
	_since_write = 0.0
	_refill = maxi(_refill - 1, 0)
	_written = 1 - _written
	_accum_materials[_written].set_shader_parameter(&"alpha", alpha)
	_accum[_written].render_target_update_mode = SubViewport.UPDATE_ONCE
	last_alpha = alpha
	revision += 1


func _release_cullers() -> void:
	if not release_culler_frustum or not is_inside_tree():
		return
	for culler: Node in get_tree().get_nodes_in_group(CULLER_GROUP):
		if bool(culler.get("leaf_frustum")):
			culler.set("leaf_frustum", false)
			_released.append(weakref(culler))


func restore_cullers() -> void:
	for ref: WeakRef in _released:
		var culler := ref.get_ref() as Node
		if culler != null and not bool(culler.get("leaf_frustum")):
			culler.set("leaf_frustum", true)
	_released.clear()


func released_cullers() -> int:
	var count := 0
	for ref: WeakRef in _released:
		if ref.get_ref() != null:
			count += 1
	return count


func _exit_tree() -> void:
	restore_cullers()


func _place() -> void:
	if not is_instance_valid(eye) or not eye.is_inside_tree():
		return
	var at := eye.global_position
	for camera: Camera3D in _cameras:
		camera.position = at
