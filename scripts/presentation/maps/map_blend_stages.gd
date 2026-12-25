# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived stage semantics: SG 1.1, code/renderer/tr_shader.c (ParseStage
# alphaGen vertex / oneMinusVertex) and tr_shade.c stage iteration. Copyright
# 1999-2005 Id Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL
# version 2 or later; without warranty.
extends RefCounted
## Composites an authored terrain blend: a base texture, a second blended over it by the
## mesh's per-vertex alpha (`blendFunc GL_SRC_ALPHA GL_ONE_MINUS_SRC_ALPHA` with
## `alphaGen vertex` or `oneminusvertex`), then the lightmap, as
## `textures/pardner/stone_to_sand2` does.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const LayeredStages = preload("res://scripts/presentation/maps/map_layered_stages.gd")
const BLEND_SOURCE := "gl_src_alpha"
const BLEND_DESTINATION := "gl_one_minus_src_alpha"
## `oneminusvertex` inverts the vertex alpha; the wrong way round swaps the two terrains.
const VERTEX_ALPHA := "vertex"
const INVERSE_VERTEX_ALPHA := "oneminusvertex"
const DEFAULT_FILTER := "filter_linear_mipmap_anisotropic"

## One Shader per distinct generated source: a blended terrain spans hundreds of
## visibility clusters and would otherwise compile the same program once per cluster.
static var _shader_cache: Dictionary = {}


static func is_vertex_blend(stages: Array) -> bool:
	if stages.size() < 2:
		return false
	var base := stages[0] as Dictionary
	var overlay := stages[1] as Dictionary
	if (base.get("maps", []) as Array).is_empty() or (overlay.get("maps", []) as Array).is_empty():
		return false
	if bool(base.get("blend", false)) or bool(base.get("environment", false)):
		return false
	if str(overlay.get("blend_source", "")).to_lower() != BLEND_SOURCE:
		return false
	if str(overlay.get("blend_destination", "")).to_lower() != BLEND_DESTINATION:
		return false
	return _alpha_mode(overlay) != ""


## Null when this is not a blend that can be composited. `lightmap` is null for a surface
## that carries none. The shader's `cull` decides which side is drawn; without a
## `shader_name` the surface is front-sided, as a shader with no `cull` is (ParseShader).
static func build(resolver: RefCounted, stages: Array, lightmap: Texture2D, shader_name: String = "") -> ShaderMaterial:
	if resolver == null or not resolver.has_method("texture_for_stage") or not is_vertex_blend(stages):
		return null
	var base := _stage_texture(resolver, stages[0] as Dictionary)
	var overlay := _stage_texture(resolver, stages[1] as Dictionary)
	if base == null or overlay == null:
		return null
	var cull := ""
	if not shader_name.is_empty() and resolver.has_method("cull_for"):
		cull = str(resolver.call("cull_for", shader_name))
	var cull_side: String = LayeredStages._cull_side(cull)
	var material := ShaderMaterial.new()
	material.shader = _shader(_alpha_mode(stages[1] as Dictionary), lightmap != null, _filter_of(resolver), cull_side)
	material.set_shader_parameter("base_texture", base)
	material.set_shader_parameter("overlay_texture", overlay)
	_set_projection(material, "base", stages[0] as Dictionary)
	_set_projection(material, "overlay", stages[1] as Dictionary)
	if lightmap != null:
		material.set_shader_parameter("lightmap_texture", lightmap)
	material.set_meta("sg_recipe", "vertex_alpha_blend")
	material.set_meta("sg_alpha_gen", _alpha_mode(stages[1] as Dictionary))
	material.set_meta("sg_lightmap", lightmap != null)
	material.set_meta("sg_cull", cull_side)
	return material


## `tcGen vector` takes a stage's UVs from the source-space vertex position instead of
## the baked ones; the rotated terrain variants (`stone_to_sand2_90`, `_180`, `_270`)
## lay their overlay at another angle only this way.
static func _set_projection(material: ShaderMaterial, label: String, stage: Dictionary) -> void:
	var vectors := stage.get("tc_vector", []) as Array
	var projected := vectors.size() == 2
	material.set_shader_parameter("%s_projected" % label, projected)
	if projected:
		var s := vectors[0] as Array
		var t := vectors[1] as Array
		material.set_shader_parameter("%s_s" % label, Vector3(float(s[0]), float(s[1]), float(s[2])))
		material.set_shader_parameter("%s_t" % label, Vector3(float(t[0]), float(t[1]), float(t[2])))


## "" when the overlay is not vertex-driven.
static func _alpha_mode(stage: Dictionary) -> String:
	var mode := str((stage.get("alpha_gen", {}) as Dictionary).get("mode", "")).to_lower()
	if mode == VERTEX_ALPHA or mode == INVERSE_VERTEX_ALPHA:
		return mode
	return ""


static func _stage_texture(resolver: RefCounted, stage: Dictionary) -> Texture2D:
	var maps := stage.get("maps", []) as Array
	if maps.is_empty():
		return null
	return resolver.call("texture_for_stage", str(maps[0])) as Texture2D


## The resolver's texture filter: anisotropic for a player, the original's plain
## trilinear when a reference capture reproduces its texture treatment.
static func _filter_of(resolver: RefCounted) -> String:
	var chosen: Variant = resolver.get("texture_filter") if resolver != null else null
	return str(chosen) if chosen != null and not str(chosen).is_empty() else DEFAULT_FILTER


## `cull_side` is `LayeredStages._cull_side`'s answer: "front" (the default), "back" or
## "none".
static func _shader(alpha_mode: String, with_lightmap: bool, filter: String = DEFAULT_FILTER, cull_side: String = "front") -> Shader:
	# COLOR.a is the BSP's per-vertex alpha, times the overlay texel's alpha as the
	# original's GL_MODULATE stage does. The texel is read on its own line: the capsule
	# and sun hooks slice the `ALBEDO=mix(` statement up to its `;`.
	var factor := "COLOR.a" if alpha_mode == VERTEX_ALPHA else "(1.0 - COLOR.a)"
	var discard_line := ""
	if cull_side == "front":
		discard_line = "\tif (!FRONT_FACING) { discard; }\n"
	elif cull_side == "back":
		discard_line = "\tif (FRONT_FACING) { discard; }\n"
	var lightmap_uniform := ""
	var lightmap_term := ""
	if with_lightmap:
		lightmap_uniform = "uniform sampler2D lightmap_texture : hint_default_white, filter_linear, repeat_enable;\n"
		lightmap_term = "*texture(lightmap_texture,UV2).rgb"
	# `cull_disabled`, with the culling done by `FRONT_FACING` and `discard`: on
	# Compatibility, this shader with back-face culling and a third sampler crashes the
	# driver (0xC0000005).
	# Keep the spelling of `void fragment(){`, `ALBEDO=mix(base,overlay,`,
	# `texture(lightmap_texture,UV2)` and the byte-output tail before the closing brace:
	# `world_capsule_shadows.gd` rewrites this shader by those exact strings.
	var code := """shader_type spatial;
render_mode unshaded, cull_disabled;
%suniform sampler2D base_texture : source_color, %s, repeat_enable;
uniform sampler2D overlay_texture : source_color, %s, repeat_enable;
uniform bool base_projected = false;
uniform vec3 base_s = vec3(0.0);
uniform vec3 base_t = vec3(0.0);
uniform bool overlay_projected = false;
uniform vec3 overlay_s = vec3(0.0);
uniform vec3 overlay_t = vec3(0.0);
%svarying vec3 source_position;
void vertex() {
	// Back into the map's own axes and units, which is the space `tcGen vector` is
	// authored in: Godot (x, y, z) is source (-x, z, y), and one metre is 32 units.
	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	source_position = vec3(-world.x, world.z, world.y) * 32.0;
}
vec2 stage_uv(bool projected, vec3 s, vec3 t, vec2 baked) {
	return projected ? vec2(dot(source_position, s), dot(source_position, t)) : baked;
}
void fragment(){
%s	vec3 base = texture(base_texture, stage_uv(base_projected, base_s, base_t, UV)).rgb;
	vec4 overlay_texel = texture(overlay_texture, stage_uv(overlay_projected, overlay_s, overlay_t, UV));
	vec3 overlay = overlay_texel.rgb;
	ALBEDO=mix(base,overlay,overlay_texel.a*%s)%s;%s}
""" % [ByteOutput.declarations(), filter, filter, lightmap_uniform, discard_line, factor, lightmap_term, ByteOutput.fragment_tail()]
	if not _shader_cache.has(code):
		var shader := Shader.new()
		shader.code = code
		_shader_cache[code] = shader
	return _shader_cache[code]
