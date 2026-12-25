# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from SG 1.1 633725a6, renderer/tr_light.c:137-144,363-372,
# tr_shade_calc.c:1374-1421, tr_local.h:39-43, tr_shade.c GL_MODULATE.
# Copyright 1999-2005 Id Software, 2005-2012 Smokin' Guns. No warranty.
extends "res://scripts/presentation/weapons/weapon_light_mode.gd"

const SHADING := """shader_type spatial;
render_mode unshaded, fog_disabled, %s;
#include "res://scripts/presentation/maps/byte_output.gdshaderinc"
uniform sampler2D skin : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 tint : source_color = vec4(1.0);
uniform bool catalogue;
uniform vec3 ambient_bytes;
uniform vec3 directed_bytes;
uniform vec3 local_direction;
varying vec3 modulation;

// catalogue.py decodes MD3 as (X,Z,-Y) at 2pi/255. Recover the two
// angular coordinates and use tr_surface.c:776-789's inclusive table
// instead. Keep fractional coordinates during morph interpolation.
vec3 md3_normal(vec3 n) {
	float radial = length(n.xz);
	if (radial < 0.00001) { return vec3(0.0, sign(n.y), 0.0); }
	float a = atan(-n.z, n.x);
	vec2 angles = vec2(mod(a, TAU), atan(radial, n.y)) * (255.0 / TAU);
	// Remove small octahedral packing errors at an authored frame.
	angles = mix(angles, round(angles), lessThan(abs(angles - round(angles)), vec2(0.01)));
	vec2 s = sin(angles * (4.0 * TAU / 1023.0));
	vec2 c = sin(mod(angles + 64.0, 256.0) * (4.0 * TAU / 1023.0));
	return vec3(c.x * s.y, c.y, -s.x * s.y);
}

void vertex() {
	float incoming = max(0.0, dot(catalogue ? md3_normal(NORMAL) : NORMAL, local_direction));
	modulation = floor(min(ambient_bytes + incoming * directed_bytes, vec3(255.0))) / 255.0;
}

void fragment() {
	vec4 texel = texture(skin, UV) * tint;
	ALBEDO = sg_byte_output(texel.rgb * modulation);
	%s
}
"""

const SKIN_SOURCE := &"original_weapon_skin"

var _entities: Array[Dictionary] = []
var _shaders: Dictionary = {}
var _skins: Dictionary = {}
var _eye: Node3D
var _camera: Node3D
var bound := false


func activate(view: Node3D) -> void:
	set_cameras(view.get("_source_camera"), view.get("_view_camera"))


func set_cameras(eye: Node3D, camera: Node3D) -> void:
	_eye = eye
	_camera = camera
	advance()


func advance() -> void:
	var grid: RefCounted
	if is_instance_valid(_eye) and is_instance_valid(_camera) and _eye.is_inside_tree() and _camera.is_inside_tree():
		grid = rig.light_grid()
	if grid == null or not grid.has_method("sample_original"):
		if bound:
			restore()
		return
	if not bound:
		rig.bind_original(rig.get_parent())
		bound = true
	update(grid, _eye, _camera)


func deactivate() -> void:
	restore()
	_eye = null
	_camera = null
	_skins.clear()
	_shaders.clear()


func _skin(texture: Texture2D) -> Texture2D:
	if texture == null:
		return null
	if not _skins.has(texture):
		# The GLB can carry only level zero. SG builds the other levels
		# on upload. Work on a private image and leave Classic untouched.
		var image := texture.get_image()
		if image != null and not image.has_mipmaps() and not image.is_compressed() and image.generate_mipmaps() == OK:
			_skins[texture] = ImageTexture.create_from_image(image)
		else:
			_skins[texture] = texture
	return _skins[texture]


func _material(base: BaseMaterial3D, catalogue: bool) -> ShaderMaterial:
	var cull: String = ["cull_back", "cull_front", "cull_disabled"][base.cull_mode]
	var alpha := ""
	match base.transparency:
		BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS:
			alpha = "ALPHA = texel.a;"
		BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.TRANSPARENCY_ALPHA_HASH:
			alpha = "if (texel.a < %f) { discard; }" % base.alpha_scissor_threshold
	var key := cull + alpha
	if not _shaders.has(key):
		var shader := Shader.new()
		shader.code = SHADING % [cull, alpha]
		_shaders[key] = shader
	var material := ShaderMaterial.new()
	material.shader = _shaders[key]
	material.set_meta(SKIN_SOURCE, 0)
	material.set_shader_parameter("catalogue", catalogue)
	material.set_shader_parameter("skin", _skin(base.albedo_texture) if catalogue else base.albedo_texture)
	material.set_shader_parameter("tint", base.albedo_color)
	return material


func bind(top: Node, wrapped: Dictionary, own_material: StringName) -> void:
	for node in top.find_children("*", "MeshInstance3D", true, false):
		var instance := node as MeshInstance3D
		if instance.mesh == null or instance.material_override != null:
			continue
		var surfaces: Array[Dictionary] = []
		for slot in instance.mesh.get_surface_count():
			var base := instance.mesh.surface_get_material(slot) as BaseMaterial3D
			var wrap := instance.get_surface_override_material(slot)
			var catalogue := not instance.has_meta(own_material)
			if catalogue:
				if wrap == null or base == null or wrapped.get(base) != wrap:
					continue
			else:
				if wrap != null:
					base = wrap as BaseMaterial3D
				if base == null or base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED \
						or base.blend_mode != BaseMaterial3D.BLEND_MODE_MIX or base.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
					continue
			var shader := _material(base, catalogue)
			instance.set_surface_override_material(slot, shader)
			surfaces.append({"slot": slot, "shader": shader, "wrap": wrap})
		if not surfaces.is_empty():
			_entities.append({"mesh": instance, "surfaces": surfaces})


static func with_skin(source: ShaderMaterial, texture: Texture2D) -> ShaderMaterial:
	var copy := source.duplicate() as ShaderMaterial
	copy.set_shader_parameter("skin", texture)
	copy.set_meta(SKIN_SOURCE, source.get_instance_id())
	return copy


func _active(instance: MeshInstance3D, entry: Dictionary) -> ShaderMaterial:
	if entry.slot >= instance.mesh.get_surface_count():
		return null
	var drawn := instance.get_surface_override_material(entry.slot) as ShaderMaterial
	if drawn != null and (drawn == entry.shader or drawn.get_meta(SKIN_SOURCE, 0) == entry.shader.get_instance_id()):
		return drawn
	return null


func restore() -> void:
	for entity in _entities:
		var instance: MeshInstance3D = entity.mesh if is_instance_valid(entity.mesh) else null
		if instance == null or instance.mesh == null:
			continue
		for entry: Dictionary in entity.surfaces:
			if _active(instance, entry) != null:
				instance.set_surface_override_material(entry.slot, entry.wrap)
	_entities.clear()
	bound = false


func update(grid: RefCounted, eye: Node3D, camera: Node3D) -> void:
	var to_world := eye.global_transform * camera.global_transform.affine_inverse()
	for i in range(_entities.size() - 1, -1, -1):
		var entity := _entities[i]
		if not is_instance_valid(entity.mesh):
			_entities.remove_at(i)
			continue
		var instance: MeshInstance3D = entity.mesh
		if not instance.is_inside_tree() or not instance.is_visible_in_tree():
			continue
		# cg_weapons.c:1585,1724-29,2159 copies lightingOrigin but does
		# not set RF_LIGHTING_ORIGIN. The drawn transform includes the
		# two-unit setback, FOV drop and the current pose.
		var pose := to_world * instance.global_transform
		var light: Dictionary = grid.call("sample_original", pose.origin)
		var local := pose.basis.orthonormalized().transposed() * (light.direction as Vector3)
		var ambient: Color = light.ambient
		var directed: Color = light.directed
		for entry: Dictionary in entity.surfaces:
			var shader := _active(instance, entry)
			if shader == null:
				continue
			shader.set_shader_parameter("ambient_bytes", Vector3(ambient.r, ambient.g, ambient.b) * 255.0)
			shader.set_shader_parameter("directed_bytes", Vector3(directed.r, directed.g, directed.b) * 255.0)
			shader.set_shader_parameter("local_direction", local)
