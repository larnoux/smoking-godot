extends Node
## Snap the sun camera to texels to prevent shimmer. Create the pass before converting
## materials and release it last because GL requires the shader globals at compile time.

const SunShadowShader = preload("res://scripts/presentation/shadows/sun_shadow_shader.gd")
const MapModelLightingTags = preload("res://scripts/presentation/maps/map_model_lighting_tags.gd")

## Layer 20: the render layer the sun camera draws.
const CASTER_LAYER := 1 << 19
## Layer 21, drawn only by the sun camera: past the 20 bits (0xFFFFF) a default Camera3D culls with,
## which the Compatibility renderer honours.
const SUN_ONLY_LAYER := 1 << 20
const DEFAULT_RESOLUTION := 2048
const MIN_RESOLUTION := 256
const MAX_RESOLUTION := 8192
## Metres across the sun box, and the share of it the centre sits ahead of the camera.
const DEFAULT_EXTENT := 48.0
const DEFAULT_AHEAD := 0.25
## Metres up the sun line from the box's centre; the camera sees [NEAR, FAR].
const SUN_DISTANCE := 150.0
const NEAR := 1.0
const FAR := 300.0
## The lighting lab's values: depth bias, the sun table's deviance in degrees, blocker search reach
## in metres, the widest penumbra in texels, the row flip its probe chose.
const DEFAULT_BIAS := 0.03
const DEFAULT_DEVIANCE_DEGREES := 1.0
const SEARCH_METRES := 4.0
const MAX_PENUMBRA_TEXELS := 40.0
const DEFAULT_FLIP_ROWS := false
## Late in the frame, so the camera has moved before the box follows it.
const PROCESS_PRIORITY := 1000

const REFUSED_INVALID := "invalid"
const REFUSED_RELEASED := "released"

## Live passes holding the globals: the last one out removes them.
static var _global_users := 0

var _viewport: SubViewport = null
var _camera: Camera3D = null
var _resolution: int = DEFAULT_RESOLUTION
var _extent: float = DEFAULT_EXTENT
var _ahead: float = DEFAULT_AHEAD
var _bias: float = DEFAULT_BIAS
var _deviance_degrees: float = DEFAULT_DEVIANCE_DEGREES
var _flip_rows: bool = DEFAULT_FLIP_ROWS
var _sun: Vector3 = Vector3.ZERO
var _follow: Object = null
var _enabled: bool = true
var _released: bool = false
var _holds_globals: bool = false
var _live: bool = false
var _box_centre: Vector3 = Vector3.ZERO
var _camera_transform: Transform3D = Transform3D.IDENTITY
## Instance id -> {"instance" (untyped: it may be freed), "ready": bool, "materials": Array[int] of
## the material ids it holds a caster swap on}.
var _casters: Dictionary = {}
## Instance id -> the layers the caster had when marked sun-only (neither pass bit).
var _sun_only: Dictionary = {}
## Material id -> {"material", "base": Shader, "variant": Shader, "users": int}.
var _swaps: Dictionary = {}
## Base shader code -> its caster variant, or null when it has none.
var _caster_variants: Dictionary = {}
var _depth_cache: Dictionary = {}
var _ready_count: int = 0
## What this pass last gave the globals: the renderer will not say.
var _globals: Dictionary = {}


func _init() -> void:
	process_priority = PROCESS_PRIORITY
	_viewport = SubViewport.new()
	_viewport.name = "SunShadowViewport"
	_viewport.size = Vector2i(_resolution, _resolution)
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_viewport.own_world_3d = false
	_viewport.msaa_3d = Viewport.MSAA_DISABLED
	_viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_viewport.use_taa = false
	_viewport.scaling_3d_scale = 1.0
	_viewport.transparent_bg = false
	_viewport.positional_shadow_atlas_size = 0
	_viewport.gui_disable_input = true
	_camera = Camera3D.new()
	_camera.name = "SunShadowCamera"
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.keep_aspect = Camera3D.KEEP_HEIGHT
	_camera.cull_mask = CASTER_LAYER | SUN_ONLY_LAYER
	_camera.size = _extent
	_camera.near = NEAR
	_camera.far = FAR
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.0, 0.0, 0.0)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.0, 0.0, 0.0)
	environment.ambient_light_energy = 0.0
	_camera.environment = environment
	_viewport.add_child(_camera)
	_camera.current = true
	add_child(_viewport)


func _enter_tree() -> void:
	if not _released:
		_register_globals()


func _exit_tree() -> void:
	release(true)


func _process(_delta: float) -> void:
	update_now()


## A receiver variant may be compiled only while this is true.
static func globals_registered() -> bool:
	return _global_users > 0


## Towards the sun, in Godot space; zero turns the pass off.
func set_sun(direction: Vector3) -> void:
	_sun = direction.normalized() if direction.length_squared() > 0.000001 else Vector3.ZERO


## The sun table's deviance, which sets how fast penumbrae widen.
func set_deviance(degrees: float) -> void:
	_deviance_degrees = clampf(degrees, 0.0, 10.0)


## Null turns the pass off.
func set_follow(camera: Camera3D) -> void:
	_follow = camera


func set_enabled(enabled: bool) -> void:
	_enabled = enabled
	if not enabled:
		_go_dark()


func is_enabled() -> bool:
	return _enabled


## The square sun texture's side.
func set_resolution(texels: int) -> void:
	_resolution = clampi(texels, MIN_RESOLUTION, MAX_RESOLUTION)
	if is_instance_valid(_viewport):
		_viewport.size = Vector2i(_resolution, _resolution)


func resolution() -> int:
	return _resolution


## `ahead`: the share of the box its centre sits ahead of the camera.
func set_extent(metres: float, ahead: float = DEFAULT_AHEAD) -> void:
	_extent = maxf(1.0, metres)
	_ahead = clampf(ahead, 0.0, 0.5)
	if is_instance_valid(_camera):
		_camera.size = _extent


func extent() -> float:
	return _extent


## Metres.
func texel() -> float:
	return _extent / float(_resolution)


## Z towards the sun, X and Y across its view, as Basis.looking_at(-sun, up) makes it.
static func sun_basis(sun: Vector3) -> Basis:
	var z: Vector3 = sun.normalized()
	var up: Vector3 = Vector3.UP if absf(z.y) < 0.99 else Vector3.RIGHT
	var x: Vector3 = up.cross(z).normalized()
	var y: Vector3 = z.cross(x)
	return Basis(x, y, z)


## Snaps on all three axes, so the depth range moves in whole texels too.
static func snapped_centre(centre: Vector3, basis: Basis, texel_metres: float) -> Vector3:
	var a: float = roundf(basis.x.dot(centre) / texel_metres) * texel_metres
	var b: float = roundf(basis.y.dot(centre) / texel_metres) * texel_metres
	var c: float = roundf(basis.z.dot(centre) / texel_metres) * texel_metres
	return basis.x * a + basis.y * b + basis.z * c


## Before snapping.
func centre_for(camera_transform: Transform3D) -> Vector3:
	return camera_transform.origin - camera_transform.basis.z.normalized() * (_extent * _ahead)


func box_centre() -> Vector3:
	return _box_centre


func sun_camera_transform() -> Transform3D:
	return _camera_transform


## "" when recorded, else why not. It casts once every material it draws with carries the depth branch.
func register_caster(instance: VisualInstance3D) -> String:
	if _released:
		return REFUSED_RELEASED
	if not is_instance_valid(instance):
		return REFUSED_INVALID
	var id: int = instance.get_instance_id()
	if not _casters.has(id):
		_casters[id] = {"instance": instance, "ready": false, "materials": [] as Array[int]}
	_refresh_caster(id)
	_recount()
	return ""


## Untyped, so a freed object can be passed: it forgets every freed caster, since a freed object no
## longer says which it was.
func unregister_caster(instance: Variant) -> void:
	if not is_instance_valid(instance):
		for id: int in _casters.keys():
			if not is_instance_valid((_casters[id] as Dictionary)["instance"]):
				_drop_caster(id)
		_recount()
		return
	var id: int = (instance as Object).get_instance_id()
	if _casters.has(id):
		_drop_caster(id)
		_recount()


## Drawn by the sun camera alone, or given back the layers it had. False, changing nothing, for an
## instance that is not registered.
func set_sun_only(instance: VisualInstance3D, on: bool) -> bool:
	if _released or not is_instance_valid(instance):
		return false
	var id: int = instance.get_instance_id()
	if not _casters.has(id):
		return false
	if on == _sun_only.has(id):
		return true
	if on:
		_sun_only[id] = instance.layers & ~(CASTER_LAYER | SUN_ONLY_LAYER)
	else:
		instance.layers = int(_sun_only[id])
		_sun_only.erase(id)
	_place_on_layers(id, instance, bool((_casters[id] as Dictionary)["ready"]))
	return true


func is_sun_only(instance: VisualInstance3D) -> bool:
	return is_instance_valid(instance) and _sun_only.has(instance.get_instance_id())


## Registered, ready or not.
func casters() -> int:
	return _casters.size()


func ready_casters() -> int:
	return _ready_count


## Whether the pass drew its last frame.
func is_live() -> bool:
	return _live


func viewport() -> SubViewport:
	return _viewport


## The per-frame work: rechecks every caster, places the box and tells the receivers whether to read.
func update_now() -> void:
	if _released:
		return
	for id: int in _casters.keys():
		_refresh_caster(id)
	_recount()
	var camera: Camera3D = _follow_camera()
	var live: bool = _enabled and _holds_globals and _sun != Vector3.ZERO and camera != null and _ready_count > 0
	if not live:
		_go_dark()
		return
	_place(camera.global_transform)
	_live = true
	if is_instance_valid(_viewport):
		_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_set_global(SunShadowShader.GLOBAL_CTL, _ctl(true))


## `exiting` leaves the viewport to be freed with this node. Safe to call twice.
func release(exiting: bool = false) -> void:
	if _released:
		return
	for id: int in _casters.keys():
		_drop_caster(id)
	_casters.clear()
	_sun_only.clear()
	_swaps.clear()
	_caster_variants.clear()
	_depth_cache.clear()
	_ready_count = 0
	_live = false
	_follow = null
	if is_instance_valid(_viewport):
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		if not exiting:
			remove_child(_viewport)
			_viewport.queue_free()
	_viewport = null
	_camera = null
	_unregister_globals()
	_released = true


func is_released() -> bool:
	return _released


func diagnostics() -> Dictionary:
	return {
		"released": _released,
		"enabled": _enabled,
		"live": _live,
		"casters": _casters.size(),
		"ready_casters": _ready_count,
		"sun_only_casters": _sun_only.size(),
		"swapped_materials": _swaps.size(),
		"caster_variants": _caster_variants.size(),
		"resolution": _resolution,
		"extent": _extent,
		"texel": texel(),
		"box_centre": _box_centre,
		"globals_registered": _holds_globals,
		"global_users": _global_users,
		"globals": _globals.duplicate(),
	}


func _follow_camera() -> Camera3D:
	if _follow == null or not is_instance_valid(_follow):
		return null
	var camera := _follow as Camera3D
	if camera == null or not camera.is_inside_tree():
		return null
	return camera


func _place(camera_transform: Transform3D) -> void:
	var basis: Basis = sun_basis(_sun)
	_box_centre = snapped_centre(centre_for(camera_transform), basis, texel())
	_camera_transform = Transform3D(basis, _box_centre + basis.z * SUN_DISTANCE)
	if is_instance_valid(_camera):
		_camera.size = _extent
		_camera.near = NEAR
		_camera.far = FAR
		_camera.transform = _camera_transform
	_set_global(SunShadowShader.GLOBAL_VIEW, Projection(_camera_transform.affine_inverse()))
	_set_global(SunShadowShader.GLOBAL_BOX, Vector4(_extent * 0.5, NEAR, FAR, float(_resolution)))
	_set_global(SunShadowShader.GLOBAL_CTL2, Vector4(MAX_PENUMBRA_TEXELS, 1.0 if _flip_rows else 0.0, 0.0, 0.0))


func _ctl(on: bool) -> Vector4:
	var tan_deviance: float = tan(deg_to_rad(_deviance_degrees))
	var search: float = maxf(2.0, SEARCH_METRES * tan_deviance / texel())
	return Vector4(1.0 if on else 0.0, _bias, tan_deviance, search)


## The receivers are told to stop reading, so a stale texture is never read.
func _go_dark() -> void:
	_live = false
	if is_instance_valid(_viewport):
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	if _holds_globals:
		_set_global(SunShadowShader.GLOBAL_CTL, _ctl(false))


func _refresh_caster(id: int) -> void:
	var record: Dictionary = _casters[id]
	var raw: Variant = record["instance"]
	if not is_instance_valid(raw):
		_drop_caster(id)
		return
	var instance := raw as VisualInstance3D
	var materials: Array[Material] = _materials_of(instance)
	# One use per caster per material.
	var before: Array[int] = record["materials"]
	var held: Array[int] = []
	var ready: bool = not materials.is_empty()
	for material: Material in materials:
		var shader_material := material as ShaderMaterial
		if shader_material == null or shader_material.shader == null:
			ready = false
			continue
		var material_id: int = shader_material.get_instance_id()
		if _swaps.has(material_id) and shader_material.shader == (_swaps[material_id] as Dictionary)["variant"]:
			if not before.has(material_id):
				var shared: Dictionary = _swaps[material_id]
				shared["users"] = int(shared["users"]) + 1
			held.append(material_id)
			continue
		if _carries_depth(shader_material.shader):
			# A receiver variant (a door), or a variant somebody else made: it casts as it is.
			continue
		if not shader_material.has_meta(MapModelLightingTags.META_SOURCE):
			# Only a grid-lit model material gets a caster variant; others would write colour, not depth.
			ready = false
			continue
		var variant: Shader = _caster_variant_for(shader_material.shader.code)
		if variant == null:
			ready = false
			continue
		if _swaps.has(material_id):
			# Its shader was replaced under the swap: the swap is made again on the new one.
			var swap: Dictionary = _swaps[material_id]
			swap["base"] = shader_material.shader
			swap["variant"] = variant
			if not before.has(material_id):
				swap["users"] = int(swap["users"]) + 1
		else:
			_swaps[material_id] = {"material": shader_material, "base": shader_material.shader, "variant": variant, "users": 1}
		shader_material.shader = variant
		held.append(material_id)
	# Swaps this caster no longer draws with (a material replaced, a surface gone).
	for material_id: int in before:
		if not held.has(material_id):
			_give_back_swap(material_id)
	record["materials"] = held
	record["ready"] = ready
	_place_on_layers(id, instance, ready)


## A sun-only caster gets SUN_ONLY_LAYER or nothing, so no game camera ever draws it and the sun
## camera draws it only while it writes depth.
func _place_on_layers(id: int, instance: VisualInstance3D, ready: bool) -> void:
	if _sun_only.has(id):
		instance.layers = SUN_ONLY_LAYER if ready else 0
	elif ready:
		instance.layers = instance.layers | CASTER_LAYER
	else:
		instance.layers = instance.layers & ~CASTER_LAYER


static func _materials_of(instance: VisualInstance3D) -> Array[Material]:
	var out: Array[Material] = []
	var geometry := instance as GeometryInstance3D
	if geometry != null and geometry.material_override != null:
		out.append(geometry.material_override)
		return out
	var mesh_instance := instance as MeshInstance3D
	if mesh_instance == null or mesh_instance.mesh == null:
		return out
	for surface: int in mesh_instance.mesh.get_surface_count():
		var material: Material = mesh_instance.get_active_material(surface)
		if material == null:
			# Drawn with the default material: colour, not depth.
			return [] as Array[Material]
		if not out.has(material):
			out.append(material)
	return out


func _carries_depth(shader: Shader) -> bool:
	var id: int = shader.get_instance_id()
	if not _depth_cache.has(id):
		_depth_cache[id] = SunShadowShader.has_depth_branch(shader.code)
	return bool(_depth_cache[id])


func _caster_variant_for(code: String) -> Shader:
	if _caster_variants.has(code):
		return _caster_variants[code] as Shader
	var text: String = SunShadowShader.caster_code(code)
	var variant: Shader = null
	if not text.is_empty():
		variant = Shader.new()
		variant.code = text
	_caster_variants[code] = variant
	return variant


func _recount() -> void:
	_ready_count = 0
	for id: int in _casters:
		if bool((_casters[id] as Dictionary)["ready"]):
			_ready_count += 1


func _give_back_swap(material_id: int) -> void:
	if not _swaps.has(material_id):
		return
	var swap: Dictionary = _swaps[material_id]
	swap["users"] = int(swap["users"]) - 1
	if int(swap["users"]) > 0:
		return
	_swaps.erase(material_id)
	var raw: Variant = swap["material"]
	if not is_instance_valid(raw):
		return
	var material := raw as ShaderMaterial
	if material.shader == swap["variant"]:
		material.shader = swap["base"] as Shader


func _drop_caster(id: int) -> void:
	if not _casters.has(id):
		return
	var record: Dictionary = _casters[id]
	_casters.erase(id)
	var held: Array[int] = record["materials"]
	for material_id: int in held:
		_give_back_swap(material_id)
	var raw: Variant = record["instance"]
	var kept: Variant = _sun_only.get(id)
	_sun_only.erase(id)
	if is_instance_valid(raw):
		var instance := raw as VisualInstance3D
		# A sun-only caster leaving the pass is given back the layers it had, never left drawn by nobody.
		instance.layers = int(kept) if kept != null else instance.layers & ~CASTER_LAYER


func _set_global(name: StringName, value: Variant) -> void:
	if not _holds_globals:
		return
	if _globals.has(name) and _globals[name] == value:
		return
	_globals[name] = value
	RenderingServer.global_shader_parameter_set(name, value)


func _register_globals() -> void:
	if _holds_globals or not is_instance_valid(_viewport):
		return
	_holds_globals = true
	var map: RID = _viewport.get_texture().get_rid()
	var defaults: Dictionary = {
		SunShadowShader.GLOBAL_VIEW: [RenderingServer.GLOBAL_VAR_TYPE_MAT4, Projection.IDENTITY],
		SunShadowShader.GLOBAL_BOX: [RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(_extent * 0.5, NEAR, FAR, float(_resolution))],
		SunShadowShader.GLOBAL_CTL: [RenderingServer.GLOBAL_VAR_TYPE_VEC4, _ctl(false)],
		SunShadowShader.GLOBAL_CTL2: [RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(MAX_PENUMBRA_TEXELS, 1.0 if _flip_rows else 0.0, 0.0, 0.0)],
		SunShadowShader.GLOBAL_MAP: [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, map],
	}
	for name: StringName in defaults:
		var entry: Array = defaults[name]
		if _global_users == 0:
			RenderingServer.global_shader_parameter_add(name, entry[0] as RenderingServer.GlobalShaderParameterType, entry[1])
		else:
			RenderingServer.global_shader_parameter_set(name, entry[1])
		_globals[name] = entry[1]
	_global_users += 1


func _unregister_globals() -> void:
	if not _holds_globals:
		return
	_holds_globals = false
	_globals.clear()
	_global_users -= 1
	if _global_users <= 0:
		_global_users = 0
		for name: StringName in [SunShadowShader.GLOBAL_MAP, SunShadowShader.GLOBAL_VIEW, SunShadowShader.GLOBAL_BOX,
				SunShadowShader.GLOBAL_CTL, SunShadowShader.GLOBAL_CTL2]:
			RenderingServer.global_shader_parameter_remove(name)
