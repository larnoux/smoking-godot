extends Node3D
## Store depth moments beside reduced-resolution smoke for full-resolution occlusion.
## Run the second light pass only when shots have different lighting.

const COMPOSITE_SHADER_PATH := "res://scripts/presentation/smoke/smoke_splat_composite.gdshader"
## In bytes, 1/255 of it is the step of the mean distance.
const DEPTH_RANGE_M: float = 32.0

var factor: int = 3
var light_pass_frames: int = 0
var _sub: SubViewport
var _camera: Camera3D
var _light_sub: SubViewport
var _light_camera: Camera3D
var _composite: MeshInstance3D
var _material: ShaderMaterial
var _clouds: Array[Node3D] = []
var _mmis: Array[MultiMeshInstance3D] = []
## Per cloud, in the light pass's world.
var _light_mmis: Array[MultiMeshInstance3D] = []
var _shot_light: float = 1.0
var _light_mixed: bool = false


func _init() -> void:
	name = "SmokeSplatBuffer"
	_sub = _make_viewport("SplatBuffer")
	_camera = _sub.get_child(0) as Camera3D
	_light_sub = _make_viewport("SplatLight")
	_light_camera = _light_sub.get_child(0) as Camera3D
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_material = ShaderMaterial.new()
	_material.shader = load(COMPOSITE_SHADER_PATH) as Shader
	_material.render_priority = 127
	_material.set_shader_parameter("lowres_tex", _sub.get_texture())
	_material.set_shader_parameter("light_tex", _light_sub.get_texture())
	_material.set_shader_parameter("depth_range", DEPTH_RANGE_M)
	_composite = MeshInstance3D.new()
	_composite.name = "SplatComposite"
	_composite.mesh = quad
	_composite.material_override = _material
	_composite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_composite.custom_aabb = AABB(Vector3(-1.0e5, -1.0e5, -1.0e5), Vector3(2.0e5, 2.0e5, 2.0e5))
	_composite.visible = false
	add_child(_composite)


## The camera is its first child.
func _make_viewport(viewport_name: String) -> SubViewport:
	var sub := SubViewport.new()
	sub.name = viewport_name
	sub.own_world_3d = true
	sub.transparent_bg = true
	sub.use_hdr_2d = true
	sub.msaa_3d = Viewport.MSAA_DISABLED
	sub.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	sub.render_target_update_mode = SubViewport.UPDATE_DISABLED
	sub.size = Vector2i(2, 2)
	add_child(sub)
	var camera := Camera3D.new()
	camera.name = "Camera"
	sub.add_child(camera)
	return sub


static func lowres_size(screen: Vector2i, f: int) -> Vector2i:
	var d: int = maxi(f, 1)
	return Vector2i(maxi(ceili(float(screen.x) / float(d)), 1), maxi(ceili(float(screen.y) / float(d)), 1))


func set_factor(f: int) -> void:
	factor = clampi(f, 2, 8)
	sync()


func viewport() -> SubViewport:
	return _sub


func composite() -> MeshInstance3D:
	return _composite


func material() -> ShaderMaterial:
	return _material


func clouds() -> Array[Node3D]:
	return _clouds


func set_occlusion(on: bool) -> void:
	_material.set_shader_parameter("occlusion", on)


## Bytes cost less fill but round a faint splat's distance share to 0, so a cloud's faint edge shows on a wall before it.
func set_float(on: bool) -> void:
	_sub.use_hdr_2d = on
	# Bytes round the second moment less the squared mean to metres (1/255 of 32 m squared is 4 m^2).
	_material.set_shader_parameter("between_floor", 1.0 if on else 9.0)


## The cloud's MultiMesh moves into the buffer's world.
func register(cloud: Node3D) -> void:
	if cloud in _clouds:
		return
	var mmi: MultiMeshInstance3D = cloud.call("multimesh_instance")
	_clouds.append(cloud)
	_mmis.append(mmi)
	var light: MultiMeshInstance3D = null
	if mmi != null:
		if mmi.get_parent() != _sub:
			if mmi.get_parent() != null:
				mmi.get_parent().remove_child(mmi)
			_sub.add_child(mmi)
		light = MultiMeshInstance3D.new()
		light.name = "%sLight" % mmi.name
		light.multimesh = mmi.multimesh
		light.material_override = mmi.material_override
		light.cast_shadow = mmi.cast_shadow
		light.extra_cull_margin = mmi.extra_cull_margin
		light.set_instance_shader_parameter("light_pass", true)
		_light_sub.add_child(light)
	_light_mmis.append(light)
	cloud.call("_set_buffer_material", true)
	sync()


## The cloud draws straight into the scene again.
func unregister(cloud: Node3D) -> void:
	if not cloud in _clouds:
		return
	var i: int = _clouds.find(cloud)
	var mmi: MultiMeshInstance3D = _mmis[i]
	_free_light_instance(i)
	_clouds.remove_at(i)
	_mmis.remove_at(i)
	if mmi != null and is_instance_valid(mmi) and mmi.get_parent() == _sub:
		_sub.remove_child(mmi)
		mmi.visible = true
		cloud.add_child(mmi)
	cloud.call("_set_buffer_material", false)
	sync()


func _process(_delta: float) -> void:
	sync()


func sync() -> void:
	if not is_inside_tree():
		return
	var on: bool = false
	var lights := PackedFloat32Array()
	for i: int in range(_clouds.size() - 1, -1, -1):
		var cloud: Node3D = _clouds[i]
		var mmi: MultiMeshInstance3D = _mmis[i]
		if not is_instance_valid(cloud) or cloud.is_queued_for_deletion():
			# A freed cloud's MultiMesh lives in the buffer's world and must be freed here.
			if mmi != null and is_instance_valid(mmi):
				mmi.queue_free()
			_free_light_instance(i)
			_clouds.remove_at(i)
			_mmis.remove_at(i)
			continue
		if mmi == null or not is_instance_valid(mmi):
			continue
		# A volume shot's late splats show no smoke before the hand-over.
		var drawn: PackedFloat32Array = PackedFloat32Array()
		if cloud.is_inside_tree() and cloud.is_visible_in_tree() and int(cloud.call("drawn_instances")) > 0:
			drawn = cloud.call("drawn_lights")
		var shown: bool = not drawn.is_empty()
		mmi.visible = shown
		_light_mmis[i].visible = shown
		if cloud.is_inside_tree():
			mmi.transform = cloud.global_transform
			_light_mmis[i].transform = cloud.global_transform
		on = on or shown
		for light: float in drawn:
			if not lights.has(light):
				lights.append(light)
	var viewport: Viewport = get_viewport()
	var wanted: Vector2i = lowres_size(Vector2i(viewport.get_visible_rect().size), factor)
	if _sub.size != wanted:
		_sub.size = wanted
		_light_sub.size = wanted
	on = on and is_visible_in_tree()
	_composite.visible = on
	_sub.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on else SubViewport.UPDATE_DISABLED
	_set_lights(lights if on else PackedFloat32Array())
	_light_sub.render_target_update_mode = SubViewport.UPDATE_ALWAYS if _light_mixed else SubViewport.UPDATE_DISABLED
	if _light_mixed:
		light_pass_frames += 1
	var source: Camera3D = viewport.get_camera_3d()
	if source == null:
		return
	for camera: Camera3D in [_camera, _light_camera]:
		camera.projection = source.projection
		camera.keep_aspect = source.keep_aspect
		camera.fov = source.fov
		camera.size = source.size
		camera.near = source.near
		camera.far = source.far
		camera.h_offset = source.h_offset
		camera.v_offset = source.v_offset
		camera.global_transform = source.global_transform
		camera.current = true


## More than one light turns the light pass on; `shot_light` is then the brightest, for pixels the light pass leaves empty.
func _set_lights(lights: PackedFloat32Array) -> void:
	var mixed: bool = lights.size() > 1
	var light: float = 1.0
	if not lights.is_empty():
		light = lights[0]
		for value: float in lights:
			light = maxf(light, value)
	if light != _shot_light:
		_shot_light = light
		_material.set_shader_parameter("shot_light", light)
	if mixed != _light_mixed:
		_light_mixed = mixed
		_material.set_shader_parameter("light_mixed", mixed)


func light_state() -> Dictionary:
	return {"mixed": _light_mixed, "shot_light": _shot_light}


func light_viewport() -> SubViewport:
	return _light_sub


func _free_light_instance(i: int) -> void:
	var light: MultiMeshInstance3D = _light_mmis[i]
	_light_mmis.remove_at(i)
	if light != null and is_instance_valid(light):
		light.queue_free()
