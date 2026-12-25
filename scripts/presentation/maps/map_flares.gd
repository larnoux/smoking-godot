# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived func_flare glow: SG 1.1, code/game/g_mover.c (SP_func_flare),
# code/cgame/cg_ents.c (CG_Flare), cg_sg_utils.c (CG_IsEntityVisible), cg_predict.c
# (CG_Trace_Flare), code/renderer/tr_surface.c (RB_SurfaceSprite) and tr_shader.c
# (R_FindShader's LIGHTMAP_2D implicit stage). Copyright 1999-2005 Id Software;
# 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without
# warranty.
extends Node3D
## The camera-facing `wqfx/flare` sprite the original draws over each `func_flare` lamp
## while `cg_glowflares` is on (its default).
## `wqfx/flare` has no shader script, so R_FindShader's LIGHTMAP_2D implicit stage draws
## it with depth testing disabled: the glow spills over the lamp shade in front of it.
## Known limit: the occlusion trace tests world brushes only; the original's also stops at
## world patches and other brush entities (doors).

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const NO_GLOW := 1
## MASK_SHOT in SG (bg_public.h): CONTENTS_SOLID | CONTENTS_TRIGGER2 | BODY | CORPSE.
const MASK_SHOT := 0x1 | 0x2 | 0x2000000 | 0x4000000
## cg_local.h: closer than this, CG_IsEntityVisible skips the frustum test.
const FORCE_VISIBILITY_RANGE := 150.0
const DEFAULT_MAX_SIZE := 120
const DEFAULT_MIN_SIZE := 30
const DEFAULT_RADIUS := 20
const DEFAULT_TRANS := 0.6

var unit_scale: float = 32.0
var flare_texture: Texture2D
## Matches the world textures' sampler hint.
var texture_filter: String = "filter_linear_mipmap"

var _flares: Array[Dictionary] = []
var _occluder_planes: Array = []
var _occluder_bounds: Array[AABB] = []
var _bounds_ready := false
var _camera: Camera3D = null
var _camera_transform := Transform3D()
var _shader: Shader = null


## SP_func_flare's defaults. G_SpawnInt reads with atoi and G_SpawnFloat with atof.
static func flare_settings(fields: Dictionary) -> Dictionary:
	var color := Vector3.ONE
	if fields.has("color"):
		var parts := str(fields["color"]).split_floats(" ", false)
		if parts.size() >= 3:
			color = Vector3(parts[0], parts[1], parts[2])
	return {
		"max_size": _atoi(str(fields.get("maxsize", str(DEFAULT_MAX_SIZE)))),
		"min_size": _atoi(str(fields.get("minsize", str(DEFAULT_MIN_SIZE)))),
		"radius": _atoi(str(fields.get("radius", str(DEFAULT_RADIUS)))),
		"trans": str(fields.get("trans", str(DEFAULT_TRANS))).to_float(),
		"color": color,
		"glow": (_atoi(str(fields.get("spawnflags", "0"))) & NO_GLOW) == 0,
	}


## CG_Flare's sprite radius in source units. `64 / radius` is integer division.
static func glow_radius(distance: float, radius_key: int, min_size: int, max_size: int) -> float:
	var divisor: int = 64 / radius_key if radius_key != 0 else 0
	var result: float = distance / float(divisor) if divisor != 0 else INF
	if result < float(min_size):
		result = float(min_size)
	elif result > float(max_size):
		result = float(max_size)
	return result


## The sprite's shaderRGBA: each component `255 * value` stored in a byte.
static func sprite_color(color: Vector3, trans: float) -> Color:
	return Color(_byte(color.x) / 255.0, _byte(color.y) / 255.0, _byte(color.z) / 255.0, _byte(trans) / 255.0)


## A `Vector4`, not a `Color`: Godot drops a `Color` stored in a plain `vec4` uniform when a
## `PackedScene` (a bundle) is saved, and the lamp then draws at the default opaque white.
## A `source_color` hint would also survive, but changes how the value is converted.
static func sprite_color_uniform(color: Vector3, trans: float) -> Vector4:
	var bytes := sprite_color(color, trans)
	return Vector4(bytes.r, bytes.g, bytes.b, bytes.a)


## `centre` and `cull_radius` are in this node's (Godot) space.
func add_flare(centre: Vector3, cull_radius: float, fields: Dictionary) -> void:
	var settings := flare_settings(fields)
	var sprite := MeshInstance3D.new()
	sprite.name = "FlareGlow%d" % _flares.size()
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	sprite.mesh = quad
	# The quad is re-placed in the vertex shader, so its own bounds mean nothing.
	sprite.extra_cull_margin = 16384.0
	sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	sprite.position = centre
	sprite.visible = false
	var material := ShaderMaterial.new()
	material.shader = _sprite_shader()
	material.render_priority = Material.RENDER_PRIORITY_MAX
	material.set_shader_parameter("flare_texture", flare_texture)
	material.set_shader_parameter("flare_color", sprite_color_uniform(settings["color"] as Vector3, float(settings["trans"])))
	sprite.material_override = material
	add_child(sprite)
	settings["centre"] = centre
	settings["cull_radius"] = cull_radius
	settings["sprite"] = sprite
	settings["material"] = material
	_flares.append(settings)


## World brushes that stop the flare trace: each an Array[Plane] in this node's space,
## outward-facing, as the BSP stores them.
func set_occluders(brush_planes: Array) -> void:
	_occluder_planes = brush_planes
	_occluder_bounds = []
	_bounds_ready = false


func flare_count() -> int:
	return _flares.size()


func _ready() -> void:
	set_process(true)


func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera == null:
		return
	if camera == _camera and camera.global_transform.is_equal_approx(_camera_transform):
		return
	_camera = camera
	_camera_transform = camera.global_transform
	update_for_camera(camera)


## Settles every glow for this camera without waiting for a frame.
func update_for_camera(camera: Camera3D) -> void:
	var eye := global_transform.affine_inverse() * camera.global_position
	var frustum: Array[Plane] = camera.get_frustum()
	var yaw := view_yaw_degrees(camera)
	for flare: Dictionary in _flares:
		var sprite := flare["sprite"] as MeshInstance3D
		var centre := flare["centre"] as Vector3
		var shown := bool(flare["glow"]) and flare_texture != null
		if shown:
			shown = _in_view(global_transform * centre, float(flare["cull_radius"]), camera.global_position, frustum)
		if shown:
			shown = not segment_blocked(eye, centre)
		sprite.visible = shown
		if not shown:
			continue
		var distance := eye.distance_to(centre) * unit_scale
		var radius := glow_radius(distance, int(flare["radius"]), int(flare["min_size"]), int(flare["max_size"]))
		var material := flare["material"] as ShaderMaterial
		material.set_shader_parameter("radius", radius / unit_scale)
		material.set_shader_parameter("rotation_degrees", yaw)


## `cg.refdefViewAngles[YAW]` for a Godot camera: the heading of its forward vector in
## source coordinates, where source is (-x, z, y) of Godot.
static func view_yaw_degrees(camera: Node3D) -> float:
	var forward := -camera.global_transform.basis.z
	return rad_to_deg(atan2(forward.z, -forward.x))


## True when a world brush lies on the segment from `start` to `end`, including a
## start inside one: CG_Trace_Flare then reports the world, and the glow is dropped.
func segment_blocked(start: Vector3, end: Vector3) -> bool:
	_prepare_bounds()
	for index in range(_occluder_planes.size()):
		var bounds := _occluder_bounds[index]
		if not bounds.has_point(start) and bounds.intersects_segment(start, end) == null:
			continue
		if _segment_hits_brush(start, end, _occluder_planes[index] as Array):
			return true
	return false


static func _segment_hits_brush(start: Vector3, end: Vector3, planes: Array) -> bool:
	var enter := 0.0
	var leave := 1.0
	for raw_plane: Variant in planes:
		var plane := raw_plane as Plane
		var from_start := plane.distance_to(start)
		var from_end := plane.distance_to(end)
		if from_start > 0.0 and from_end > 0.0:
			return false
		if from_start <= 0.0 and from_end <= 0.0:
			continue
		var t := from_start / (from_start - from_end)
		if from_start > 0.0:
			enter = maxf(enter, t)
		else:
			leave = minf(leave, t)
		if enter > leave:
			return false
	return true


func _prepare_bounds() -> void:
	if _bounds_ready:
		return
	_occluder_bounds = []
	for raw_planes: Variant in _occluder_planes:
		var planes: Array[Plane] = []
		for raw_plane: Variant in raw_planes as Array:
			planes.append(raw_plane as Plane)
		var points := Geometry3D.compute_convex_mesh_points(planes)
		var bounds := AABB()
		if points.is_empty():
			# A degenerate brush encloses nothing; an empty box never matches.
			bounds = AABB(Vector3(INF, INF, INF), Vector3.ZERO)
		else:
			bounds = AABB(points[0], Vector3.ZERO)
			for point: Vector3 in points:
				bounds = bounds.expand(point)
			bounds = bounds.grow(0.001)
		_occluder_bounds.append(bounds)
	_bounds_ready = true


## CG_IsEntityVisible for an ET_FLARE: near enough, or its bounding sphere is not
## wholly outside the frustum.
func _in_view(centre: Vector3, cull_radius: float, eye: Vector3, frustum: Array[Plane]) -> bool:
	if eye.distance_to(centre) * unit_scale < FORCE_VISIBILITY_RANGE:
		return true
	for plane: Plane in frustum:
		if plane.distance_to(centre) > cull_radius:
			return false
	return true


func _sprite_shader() -> Shader:
	if _shader != null:
		return _shader
	_shader = Shader.new()
	_shader.code = """shader_type spatial;
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled;
%suniform sampler2D flare_texture : source_color, %s, repeat_disable;
uniform vec4 flare_color = vec4(1.0);
uniform float radius = 1.0;
uniform float rotation_degrees = 0.0;
void vertex() {
	// RB_SurfaceSprite: left and up are the view's axis[1] (left) and axis[2] (up),
	// turned by `rotation` degrees; RB_AddQuadStamp puts s=0,t=0 at centre+left+up.
	vec3 view_left = -INV_VIEW_MATRIX[0].xyz;
	vec3 view_up = INV_VIEW_MATRIX[1].xyz;
	float angle = radians(rotation_degrees);
	float s = sin(angle);
	float c = cos(angle);
	vec3 left = view_left * (c * radius) - view_up * (s * radius);
	vec3 up = view_up * (c * radius) + view_left * (s * radius);
	vec3 centre = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 corner = centre + left * (1.0 - 2.0 * UV.x) + up * (1.0 - 2.0 * UV.y);
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(corner, 1.0);
}
void fragment() {
	// LIGHTMAP_2D implicit stage: rgbGen vertex, alphaGen vertex, drawn at the
	// entity's shaderRGBA (identityLight 1 leaves vertex colours as they are).
	vec4 image = texture(flare_texture, UV);
	ALBEDO = image.rgb * flare_color.rgb;
	ALPHA = image.a * flare_color.a;
	%s
}
""" % [ByteOutput.declarations(), texture_filter, ByteOutput.fragment_tail()]
	return _shader


static func _byte(value: float) -> float:
	return float(clampi(int(255.0 * value), 0, 255))


## C atoi: optional sign, then leading digits; anything else ends the number.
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
