extends Node3D
## Compatibility needs a separate World3D for reduced resolution. Viewports cannot read
## each other's depth, so restore occlusion when compositing into the main scene.

const PassView = preload("res://scripts/presentation/smoke/smoke_baked_pass_view.gd")
const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const COMPOSITE_SHADER_PATH := "res://scripts/presentation/smoke/smoke_baked_lowres_composite.gdshader"
const FACTORS: Array[int] = [1, 2, 3, 4]

var factor: int = 2

var _sub: SubViewport
var _camera: Camera3D
var _pass: PassView
var _quad: MeshInstance3D
var _material: ShaderMaterial
var _shot_on: bool = false
var _puffs_on: bool = false


func _init() -> void:
	name = "SmokeBakedLowresView"
	_sub = SubViewport.new()
	_sub.name = "LowresSmoke"
	_sub.own_world_3d = true
	_sub.transparent_bg = true
	_sub.msaa_3d = Viewport.MSAA_DISABLED
	_sub.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_sub.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_sub.size = Vector2i(2, 2)
	add_child(_sub)
	_camera = Camera3D.new()
	_camera.name = "Camera"
	_sub.add_child(_camera)
	_pass = PassView.new()
	_pass.top_level = true
	_sub.add_child(_pass)
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_material = ShaderMaterial.new()
	_material.shader = load(COMPOSITE_SHADER_PATH) as Shader
	_material.render_priority = 127
	_material.set_shader_parameter("byte_exact", ByteOutput.enabled and RenderingServer.get_current_rendering_method() == "gl_compatibility")
	_material.set_shader_parameter("lowres_tex", _sub.get_texture())
	_quad = MeshInstance3D.new()
	_quad.name = "Composite"
	_quad.mesh = quad
	_quad.material_override = _material
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_quad.custom_aabb = AABB(Vector3(-100000.0, -100000.0, -100000.0), Vector3(200000.0, 200000.0, 200000.0))
	_quad.visible = false
	# Over the full-resolution smoke pass it shares the render priority with: a puff layer drawn after it would cover it.
	_quad.sorting_offset = 1.0
	add_child(_quad)


func _ready() -> void:
	sync()


func _process(_delta: float) -> void:
	sync()


## Configure it as any SmokeBakedPassView.
func pass_view() -> PassView:
	return _pass


func material() -> ShaderMaterial:
	return _material


func lowres_viewport() -> SubViewport:
	return _sub


## Divides the screen's width and height; 1 is full resolution, for checking the route.
func set_factor(value: int) -> void:
	factor = value if value in FACTORS else 2
	sync()


static func lowres_size(screen: Vector2i, f: int) -> Vector2i:
	var divisor: int = maxi(f, 1)
	return Vector2i(maxi(ceili(float(screen.x) / float(divisor)), 1), maxi(ceili(float(screen.y) / float(divisor)), 1))


## Called every frame; call it after moving the camera when a frame must be exact at once.
func sync() -> void:
	if not is_inside_tree():
		return
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return
	var wanted: Vector2i = lowres_size(Vector2i(viewport.get_visible_rect().size), factor)
	if _sub.size != wanted:
		_sub.size = wanted
	var source: Camera3D = viewport.get_camera_3d()
	if source == null:
		return
	_camera.projection = source.projection
	_camera.keep_aspect = source.keep_aspect
	_camera.fov = source.fov
	_camera.size = source.size
	_camera.near = source.near
	_camera.far = source.far
	_camera.h_offset = source.h_offset
	_camera.v_offset = source.v_offset
	_camera.global_transform = source.global_transform
	_camera.current = true


func set_volume(volume: Dictionary) -> void:
	_pass.set_volume(volume)


## As SmokeBakedPassView.set_shot; the composite occludes against the union of the two frames' boxes.
func set_shot(origin: Vector3, frame: Basis, mass: float, age_s: float, weight: float, stretch: Vector3 = Vector3.ONE, pivot: Vector3 = Vector3.ZERO) -> void:
	_pass.set_shot(origin, frame, mass, age_s, weight, stretch, pivot)
	_material.set_shader_parameter("shot_origin", origin)
	_material.set_shader_parameter("shot_basis", frame)
	_material.set_shader_parameter("box_lo", _pass.pair_lo)
	_material.set_shader_parameter("box_size", _pass.pair_size)
	_shot_on = weight > 0.0
	_material.set_shader_parameter("box_on", _shot_on)
	_update_drawn()


func clear_volume() -> void:
	_pass.clear_volume()
	_shot_on = false
	_material.set_shader_parameter("box_on", false)
	_update_drawn()


## As SmokeBakedPassView.set_puffs; the composite is given the same puffs for their occlusion.
func set_puffs(buffer: PackedFloat32Array) -> void:
	_pass.set_puffs(buffer)
	_material.set_shader_parameter("puff_pos", _pass.puff_positions)
	_material.set_shader_parameter("puff_aux", _pass.puff_aux)
	_material.set_shader_parameter("puff_count", _pass.puff_count)
	_puffs_on = _pass.puff_count > 0
	_update_drawn()


func _update_drawn() -> void:
	var on: bool = _shot_on or _puffs_on
	_quad.visible = on
	_sub.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on else SubViewport.UPDATE_DISABLED


func drawing() -> bool:
	return _shot_on or _puffs_on


## A 4-tap tent instead of one bilinear tap.
func set_blur(enabled: bool) -> void:
	_material.set_shader_parameter("lowres_blur", enabled)


## false: no occlusion at all.
func set_depth_cut(value: bool) -> void:
	_material.set_shader_parameter("depth_cut", value)
