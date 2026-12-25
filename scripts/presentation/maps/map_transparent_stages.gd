# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived environment/turbulence coordinates: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/renderer/tr_shade_calc.c. Lit environment water and its deforms: same revision,
# tr_shader.c (ParseStage, ParseDeform, CollapseMultitexture), tr_shade_calc.c
# (RB_CalcDeformNormals, RB_CalcDeformVertexes), tr_noise.c (R_NoiseGet4f), tr_image.c
# (R_SetColorMappings). Filter-then-add water: same revision, tr_shader.c (ParseStage),
# tr_shade.c (ComputeTexCoords, RB_DeformTessGeometry). Copyright 1999-2005 Id Software; 2000-2003 Iron Claw;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
class_name MapTransparentStages
extends RefCounted
## Narrow Q3 stage translation for the BSP presentation path: additive environment
## glass, Canyon's two-stage water, the lake maps' lit environment water (environment
## added, then `$lightmap` multiplying the frame), alamo_2's fountain water (a filter
## stage, then an added one), and any other all-additive stack.

const AdditiveStages = preload("res://scripts/presentation/maps/map_additive_stages.gd")
const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const DeformStages = preload("res://scripts/presentation/maps/map_deform_stages.gd")

const GL_ONE := "gl_one"
const GL_SRC_COLOR := "gl_src_color"
const GL_DST_COLOR := "gl_dst_color"

## A stage with no `rgbGen` and a GL_ONE/GL_SRC_ALPHA source factor gets
## CGEN_IDENTITY_LIGHTING (ParseStage), `255 * tr.identityLight`, and identityLight is
## `1 / (1 << overbrightBits)`. R_SetColorMappings forces overbrightBits 0 in a window
## ("never overbright in windowed mode") whatever r_overBrightBits says, so it is 1.
const IDENTITY_LIGHT := 1.0
## R_NoiseGet4f's callers scale source positions by this before the lattice lookup.
const NOISE_POSITION_SCALE := 0.98


## `sided` false draws the glass recipe from both sides whatever the shader says; the
## breakable debris uses it for its gib meshes, whose winding is its own.
static func build(resolver: RefCounted, key: String, lightmap: Texture2D = null, sided: bool = true) -> Material:
	if resolver == null or not resolver.has_method("stage_data_for") or not resolver.has_method("texture_for_stage"):
		return null
	var stages: Array = resolver.call("stage_data_for", key) as Array
	if _is_lit_environment(stages, _lightmap_stage(resolver, key)):
		var water_texture := _stage_texture(resolver, stages[0] as Dictionary)
		if water_texture != null:
			var chosen_filter: Variant = resolver.get("texture_filter")
			var texture_filter := str(chosen_filter) if chosen_filter != null else ""
			return _lit_environment(water_texture, lightmap, _deforms(resolver, key), texture_filter)
	if _is_additive_environment(stages):
		var glass_texture := _stage_texture(resolver, stages[0] as Dictionary)
		var cull := "none"
		if sided and resolver.has_method("cull_for"):
			cull = cull_side(str(resolver.call("cull_for", key)))
		return _environment_glass(glass_texture, cull) if glass_texture != null else null
	if _is_water_sequence(stages):
		var first_texture := _stage_texture(resolver, stages[0] as Dictionary)
		var second_texture := _stage_texture(resolver, stages[1] as Dictionary)
		return _water_sequence(first_texture, second_texture, stages[0] as Dictionary, stages[1] as Dictionary) if first_texture != null and second_texture != null else null
	var passes: Array = resolver.call("passes_for", key) as Array if resolver.has_method("passes_for") else []
	if is_filter_then_add(passes):
		var filter_texture := _stage_texture(resolver, passes[0] as Dictionary)
		var add_texture := _stage_texture(resolver, passes[1] as Dictionary)
		if filter_texture == null or add_texture == null:
			return null
		var side := "none"
		if sided and resolver.has_method("cull_for"):
			side = cull_side(str(resolver.call("cull_for", key)))
		var chosen: Variant = resolver.get("texture_filter")
		var filter_name := str(chosen) if chosen != null else ""
		return _filter_then_add(filter_texture, add_texture, passes[0] as Dictionary, passes[1] as Dictionary, _deforms(resolver, key), side, filter_name)
	# Anything else whose stages are all additive is summed, as the original does.
	return AdditiveStages.build(resolver, stages)


## True when `build` wants the surface's own lightmap: the caller must then key its
## material cache by lightmap as well as by shader.
static func uses_lightmap(resolver: RefCounted, key: String) -> bool:
	if resolver == null or not resolver.has_method("stage_data_for"):
		return false
	return _is_lit_environment(resolver.call("stage_data_for", key) as Array, _lightmap_stage(resolver, key))


## The fixed-function RGB result of the lit environment recipe (`sg_water/lake_water`):
## pass one adds the environment stage at identityLight and the 8-bit framebuffer clamps;
## pass two multiplies the whole result, what lay behind the water included, by the lightmap.
static func lit_environment_rgb(background: Color, environment: Color, lightmap: Color, identity_light: float = IDENTITY_LIGHT) -> Color:
	return Color(
		minf(background.r + environment.r * identity_light, 1.0) * lightmap.r,
		minf(background.g + environment.g * identity_light, 1.0) * lightmap.g,
		minf(background.b + environment.b * identity_light, 1.0) * lightmap.b,
		1.0,
	)


## The fixed-function RGB result of water_water4's two authored stages, which the
## water shader evaluates in one pass.
static func water_rgb(background: Color, first_source: Color, second_source: Color) -> Color:
	var after_first := Color(
		first_source.r + background.r * first_source.r,
		first_source.g + background.g * first_source.g,
		first_source.b + background.b * first_source.b,
		1.0,
	)
	return Color(
		after_first.r + after_first.r * second_source.r,
		after_first.g + after_first.g * second_source.g,
		after_first.b + after_first.b * second_source.b,
		1.0,
	)


static func _is_additive_environment(stages: Array) -> bool:
	if stages.size() != 1:
		return false
	var stage := stages[0] as Dictionary
	return bool(stage.get("environment", false)) and _blend_is(stage, GL_ONE, GL_ONE) and not (stage.get("maps", []) as Array).is_empty()


static func _is_water_sequence(stages: Array) -> bool:
	if stages.size() != 2:
		return false
	var first := stages[0] as Dictionary
	var second := stages[1] as Dictionary
	return _blend_is(first, GL_ONE, GL_SRC_COLOR) and _blend_is(second, GL_DST_COLOR, GL_ONE) and not (first.get("maps", []) as Array).is_empty() and not (second.get("maps", []) as Array).is_empty()


## `joekari_water/water_alamo1` and `water_alamo1_f`: a texture at `blendfunc filter`
## (multiplying what lies behind), then one at `blendfunc add`, each with tcMods and no
## colour or texture-coordinate generator. Takes `passes_for`, whose raw `blend_func`
## keeps the filter stage's factors; `stage_data_for` records them only for the stages
## MapMaterials counts as transparent.
static func is_filter_then_add(passes: Array) -> bool:
	if passes.size() != 2:
		return false
	var first := passes[0] as Dictionary
	var second := passes[1] as Dictionary
	if first.get("blend_func", []) != ["gl_dst_color", "gl_zero"] or second.get("blend_func", []) != ["gl_one", "gl_one"]:
		return false
	for stage: Dictionary in [first, second]:
		if bool(stage.get("lightmap", false)) or not str(stage.get("tc_gen", "")).is_empty():
			return false
		if not str(stage.get("alpha_func_mode", "")).is_empty() or str(stage.get("depth_func", "")) == "equal":
			return false
		if (stage.get("maps", []) as Array).size() != 1 or (stage.get("frames", []) as Array).size() > 1:
			return false
		if bool(stage.get("environment", false)) or not (stage.get("tc_vector", []) as Array).is_empty():
			return false
		var rgb_mode := str((stage.get("rgb_gen", {}) as Dictionary).get("mode", "")).to_lower()
		if rgb_mode not in ["", "identity", "identitylighting"]:
			return false
		for raw_mod: Variant in stage.get("tc_mods", []):
			if str((raw_mod as Dictionary).get("mode", "")).to_lower() not in ["scale", "scroll", "turb"]:
				return false
	return true


## The fixed-function RGB result of the filter-then-add sequence: pass one multiplies
## the frame by the first texture at CGEN_IDENTITY (a GL_DST_COLOR source factor,
## tr_shader.c ParseStage), pass two adds the second at identityLight, the 8-bit
## framebuffer clamping after each.
static func filter_then_add_rgb(background: Color, filter_source: Color, add_source: Color, identity_light: float = IDENTITY_LIGHT) -> Color:
	return Color(
		minf(background.r * filter_source.r + add_source.r * identity_light, 1.0),
		minf(background.g * filter_source.g + add_source.g * identity_light, 1.0),
		minf(background.b * filter_source.b + add_source.b * identity_light, 1.0),
		1.0,
	)


## `tcGen environment` added with GL_ONE GL_ONE, then the `$lightmap` stage as
## GL_DST_COLOR GL_ZERO. CollapseMultitexture (tr_shader.c) has no entry for that
## pair, so the original draws two passes and the lightmap multiplies the frame after
## the water was added to it, not just the water.
static func _is_lit_environment(stages: Array, lightmap_stage: Dictionary) -> bool:
	if not _is_additive_environment(stages) or lightmap_stage.is_empty():
		return false
	return int(lightmap_stage.get("position", -1)) == 1 and _blend_is(lightmap_stage, GL_DST_COLOR, "gl_zero")


static func _lightmap_stage(resolver: RefCounted, key: String) -> Dictionary:
	if resolver == null or not resolver.has_method("lightmap_stage_for"):
		return {}
	return resolver.call("lightmap_stage_for", key) as Dictionary


static func _deforms(resolver: RefCounted, key: String) -> Array:
	if resolver == null or not resolver.has_method("deforms_for"):
		return []
	return resolver.call("deforms_for", key) as Array


static func _blend_is(stage: Dictionary, source: String, destination: String) -> bool:
	return str(stage.get("blend_source", "")).to_lower() == source and str(stage.get("blend_destination", "")).to_lower() == destination


static func _stage_texture(resolver: RefCounted, stage: Dictionary) -> Texture2D:
	var maps := stage.get("maps", []) as Array
	if maps.is_empty():
		return null
	return resolver.call("texture_for_stage", str(maps[0])) as Texture2D


## tr_shader.c ParseShader's `cull` keyword: `none`/`twosided`/`disable` draw both
## sides, `back`/`backside`/`backsided` only the back, and anything else, including no
## keyword, is CT_FRONT_SIDED. A pane is a brush with a face on each side of the glass;
## front-sided, the original draws only the one facing the camera, and drawing both
## adds the environment twice.
static func cull_side(cull: String) -> String:
	match cull.to_lower():
		"none", "twosided", "disable":
			return "none"
		"back", "backside", "backsided":
			return "back"
	return "front"


static func _environment_glass(texture: Texture2D, cull: String = "none") -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = _glass_shader(cull)
	material.set_shader_parameter("stage_texture", texture)
	material.set_shader_parameter("identity_light", IDENTITY_LIGHT)
	material.set_meta("sg_recipe", "environment_additive")
	material.set_meta("sg_blend", "gl_one_gl_one")
	material.set_meta("sg_rgb_gen", "identity_lighting")
	material.set_meta("sg_cull", cull)
	return material


static func _water_sequence(first_texture: Texture2D, second_texture: Texture2D, first: Dictionary, second: Dictionary) -> ShaderMaterial:
	# Stage 1 is A + destination * A, stage 2 destination + B * destination. Godot has no
	# fixed pass for "add destination", so the shader evaluates
	# (A + destination * A) * (1 + B) against the screen colour.
	var material := ShaderMaterial.new()
	material.shader = _water_shader(first, second)
	material.set_shader_parameter("first_texture", first_texture)
	material.set_shader_parameter("second_texture", second_texture)
	material.set_meta("sg_recipe", "water_one_src_color_then_dst_color_one")
	material.set_meta("sg_pass_count", 1)
	DeformStages.remember(material)
	return material


static func _filter_then_add(filter_texture: Texture2D, add_texture: Texture2D, first: Dictionary, second: Dictionary, all_deforms: Array, side: String, texture_filter: String) -> ShaderMaterial:
	# Only `wave`: the noise lattice `normal` needs lives in the lit environment shader.
	var deforms: Array = []
	for raw: Variant in all_deforms:
		if str((raw as Dictionary).get("mode", "")) == "wave":
			deforms.append(raw)
	var material := ShaderMaterial.new()
	material.shader = _filter_then_add_shader(first, second, deforms, side, texture_filter)
	material.set_shader_parameter("filter_texture", filter_texture)
	material.set_shader_parameter("add_texture", add_texture)
	material.set_shader_parameter("identity_light", IDENTITY_LIGHT)
	material.set_meta("sg_recipe", "filter_then_add")
	material.set_meta("sg_pass_count", 2)
	material.set_meta("sg_cull", side)
	material.set_meta("sg_deforms", ported_deforms(deforms))
	DeformStages.remember(material)
	return material


static func _filter_then_add_shader(first: Dictionary, second: Dictionary, deforms: Array, side: String, texture_filter: String) -> Shader:
	var filter := texture_filter if not texture_filter.is_empty() else "filter_linear_mipmap"
	var side_test := ""
	if side == "front":
		side_test = "\tif (!FRONT_FACING) { discard; }\n"
	elif side == "back":
		side_test = "\tif (FRONT_FACING) { discard; }\n"
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;
%suniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;
uniform sampler2D filter_texture : source_color, %s, repeat_enable;
uniform sampler2D add_texture : source_color, %s, repeat_enable;
uniform float identity_light = 1.0;
varying vec2 filter_uv;
varying vec2 add_uv;
%s%s
%s
void vertex() {
	vec3 world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	vec3 source_position = vec3(-world_position.x, world_position.z, world_position.y) * 32.0;
	vec3 source_normal = normalize(vec3(-world_normal.x, world_normal.z, world_normal.y));
	// RB_DeformTessGeometry (tr_shade.c) runs before the stages compute coordinates.
%s
	world_position = vec3(-source_position.x, source_position.z, source_position.y) / 32.0;
	VERTEX = (inverse(MODEL_MATRIX) * vec4(world_position, 1.0)).xyz;
	// tr_shade.c ComputeTexCoords: per vertex, the tcMods in authored order, turb
	// reading the deformed tess.xyz (tr_shade_calc.c RB_CalcTurbulentTexCoords).
	filter_uv = apply_filter_tc(UV, source_position);
	add_uv = apply_add_tc(UV, source_position);
}
void fragment() {
%s	// Godot cannot draw the two passes back to back; both are evaluated against the
	// frame drawn so far, clamping as the 8-bit framebuffer does after each pass.
	vec3 destination = texture(screen_texture, SCREEN_UV).rgb;
	// Pass 1, GL_DST_COLOR GL_ZERO at CGEN_IDENTITY: the frame times the texture.
	destination = clamp(destination * texture(filter_texture, filter_uv).rgb, 0.0, 1.0);
	// Pass 2, GL_ONE GL_ONE at CGEN_IDENTITY_LIGHTING.
	destination = clamp(destination + texture(add_texture, add_uv).rgb * identity_light, 0.0, 1.0);
	ALBEDO = destination;
	ALPHA = 1.0;
	%s
}
""" % [ByteOutput.declarations(), filter, filter, DeformStages.CLOCK_CODE, _tc_mod_function("filter", first), _tc_mod_function("add", second), _deform_code(deforms), side_test, ByteOutput.fragment_tail()]
	return shader


static func _lit_environment(texture: Texture2D, lightmap: Texture2D, deforms: Array, texture_filter: String) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = _lit_environment_shader(deforms, texture_filter)
	material.set_shader_parameter("stage_texture", texture)
	# A surface without a BSP lightmap of its own draws `$lightmap` with
	# `tr.whiteImage` (tr_shader.c ParseStage), which the sampler's white default is.
	if lightmap != null:
		material.set_shader_parameter("stage_lightmap", lightmap)
	material.set_shader_parameter("identity_light", IDENTITY_LIGHT)
	material.set_meta("sg_recipe", "environment_additive_then_lightmap")
	material.set_meta("sg_pass_count", 1)
	material.set_meta("sg_rgb_gen", "identity_lighting")
	material.set_meta("sg_has_lightmap", lightmap != null)
	material.set_meta("sg_deforms", ported_deforms(deforms))
	DeformStages.remember(material)
	return material


## The `deformVertexes` modes the shaders reproduce, in authored order.
static func ported_deforms(deforms: Array) -> Array[String]:
	var ported: Array[String] = []
	for raw: Variant in deforms:
		var deform := raw as Dictionary
		var mode := str(deform.get("mode", ""))
		var values := deform.get("values", []) as Array
		if mode == "normal" and values.size() >= 2:
			ported.append("normal")
		elif mode == "wave" and values.size() >= 6 and str(values[1]).to_lower() == "sin":
			ported.append("wave")
	return ported


static func _deform_code(deforms: Array) -> String:
	var lines: Array[String] = []
	for raw: Variant in deforms:
		var deform := raw as Dictionary
		var values := deform.get("values", []) as Array
		match str(deform.get("mode", "")):
			"normal":
				if values.size() >= 2:
					# RB_CalcDeformNormals: each component gains amplitude * R_NoiseGet4f(offset
					# + position * 0.98, time * frequency), offsets 0/100/200 on x. The noise
					# table is seeded from OS random bytes (tr_noise.c:48-49, common.c:2613-2642),
					# so only its lattice, scale, offsets and rates can be reproduced.
					lines.append("\tfloat noise_time = stage_time() * %f;" % _number(values[1]))
					lines.append("\tvec3 noise_position = source_position * %f;" % NOISE_POSITION_SCALE)
					lines.append("\tsource_normal += %f * vec3(noise4(noise_position, noise_time), noise4(noise_position + vec3(100.0, 0.0, 0.0), noise_time), noise4(noise_position + vec3(200.0, 0.0, 0.0), noise_time));" % _number(values[0]))
					lines.append("\tsource_normal = normalize(source_normal);")
			"wave":
				# `wave <div> sin <base> <amplitude> <phase> <frequency>`: RB_CalcDeformVertexes
				# moves each vertex along its already deformed normal by
				# base + sin(2pi (phase + (x + y + z) / div + time * frequency)) * amplitude.
				if values.size() >= 6 and str(values[1]).to_lower() == "sin":
					var divisor := _number(values[0])
					# tr_shader.c ParseDeform: a zero divisor means a spread of 100.
					var spread := 1.0 / divisor if divisor != 0.0 else 100.0
					lines.append("\tfloat wave_scale = %f + sin(6.28318530718 * (%f + (source_position.x + source_position.y + source_position.z) * %.8f + stage_time() * %f)) * %f;" % [_number(values[2]), _number(values[4]), spread, _number(values[5]), _number(values[3])])
					lines.append("\tsource_position += source_normal * wave_scale;")
	return "\n".join(lines)


static func _lit_environment_shader(deforms: Array, texture_filter: String) -> Shader:
	var filter := texture_filter if not texture_filter.is_empty() else "filter_linear_mipmap"
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;
%suniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;
uniform sampler2D stage_texture : source_color, %s, repeat_enable;
// Not `lightmap_texture`: upstream material_from_path writes that uniform on every
// ShaderMaterial it is handed, which would put an external lm_ image where the
// original draws tr.whiteImage.
uniform sampler2D stage_lightmap : hint_default_white, filter_linear, repeat_enable;
uniform float identity_light = 1.0;
varying vec2 stage_environment_uv;
%sfloat noise_lattice(vec4 cell) {
	return fract(sin(dot(cell, vec4(12.9898, 78.233, 37.719, 4.581))) * 43758.5453) * 2.0 - 1.0;
}
float noise_slice(vec4 c, vec3 f) {
	float front = mix(mix(noise_lattice(c), noise_lattice(c + vec4(1.0, 0.0, 0.0, 0.0)), f.x), mix(noise_lattice(c + vec4(0.0, 1.0, 0.0, 0.0)), noise_lattice(c + vec4(1.0, 1.0, 0.0, 0.0)), f.x), f.y);
	float back = mix(mix(noise_lattice(c + vec4(0.0, 0.0, 1.0, 0.0)), noise_lattice(c + vec4(1.0, 0.0, 1.0, 0.0)), f.x), mix(noise_lattice(c + vec4(0.0, 1.0, 1.0, 0.0)), noise_lattice(c + vec4(1.0, 1.0, 1.0, 0.0)), f.x), f.y);
	return mix(front, back, f.z);
}
// R_NoiseGet4f's shape: values in [-1, 1] on an integer lattice in space and time,
// interpolated linearly along each of the four axes.
float noise4(vec3 position, float time) {
	vec4 cell = floor(vec4(position, time));
	vec4 f = vec4(position, time) - cell;
	return mix(noise_slice(cell, f.xyz), noise_slice(cell + vec4(0.0, 0.0, 0.0, 1.0), f.xyz), f.w);
}
void vertex() {
	vec3 world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	vec3 source_position = vec3(-world_position.x, world_position.z, world_position.y) * 32.0;
	vec3 source_normal = normalize(vec3(-world_normal.x, world_normal.z, world_normal.y));
	// RB_DeformTessGeometry runs before any stage computes its coordinates.
%s
	world_position = vec3(-source_position.x, source_position.z, source_position.y) / 32.0;
	VERTEX = (inverse(MODEL_MATRIX) * vec4(world_position, 1.0)).xyz;
	vec3 source_viewer = normalize(vec3(-CAMERA_POSITION_WORLD.x, CAMERA_POSITION_WORLD.z, CAMERA_POSITION_WORLD.y) * 32.0 - source_position);
	vec3 reflected = source_normal * (2.0 * dot(source_normal, source_viewer)) - source_viewer;
	// SG 1.1 RB_CalcEnvironmentTexCoords, X projection for plain `tcGen environment`,
	// once per vertex and interpolated, as in the glass recipe.
	stage_environment_uv = vec2(0.5 - reflected.y * 0.5, 0.5 - reflected.z * 0.5);
}
void fragment() {
	// Pass 1: GL_ONE GL_ONE at identityLight, clamped by the 8-bit framebuffer.
	// Pass 2: `$lightmap` GL_DST_COLOR GL_ZERO multiplies that whole result. Godot
	// cannot draw the two passes back to back, so both are evaluated here against the
	// frame already drawn; the gl_compatibility framebuffer holds the same unconverted
	// 8-bit values the original's does, so the arithmetic carries over unchanged.
	vec3 destination = texture(screen_texture, SCREEN_UV).rgb;
	vec3 added = min(destination + texture(stage_texture, stage_environment_uv).rgb * identity_light, vec3(1.0));
	ALBEDO = added * texture(stage_lightmap, UV2).rgb;
	ALPHA = 1.0;
	%s
}
""" % [ByteOutput.declarations(), filter, DeformStages.CLOCK_CODE, _deform_code(deforms), ByteOutput.fragment_tail()]
	return shader


static func _number(value: Variant) -> float:
	return str(value).to_float()


static func _glass_shader(cull: String = "none") -> Shader:
	# Per fragment rather than by a cull render mode, with map_layered_stages.gd's
	# FRONT_FACING convention.
	var side_test := ""
	if cull == "front":
		side_test = "\tif (!FRONT_FACING) { discard; }\n"
	elif cull == "back":
		side_test = "\tif (FRONT_FACING) { discard; }\n"
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;
%suniform sampler2D stage_texture : source_color;
uniform float identity_light : hint_range(0.0, 1.0) = 1.0;
varying vec2 stage_environment_uv;
void vertex() {
	vec3 world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	vec3 source_position = vec3(-world_position.x, world_position.z, world_position.y) * 32.0;
	vec3 source_normal = normalize(vec3(-world_normal.x, world_normal.z, world_normal.y));
	vec3 source_viewer = normalize(vec3(-CAMERA_POSITION_WORLD.x, CAMERA_POSITION_WORLD.z, CAMERA_POSITION_WORLD.y) * 32.0 - source_position);
	vec3 reflected = source_normal * (2.0 * dot(source_normal, source_viewer)) - source_viewer;
	// SG 1.1 tr_shade_calc.c:946-960: `tcGen environment` selects X projection.
	// RB_CalcEnvironmentTexCoords runs once per tess vertex and the rasteriser
	// interpolates the result, so this stays in vertex(). Recomputing the
	// reflection per fragment concentrates the highlight into a bright blob the
	// original never shows on a flat window pane.
	stage_environment_uv = vec2(0.5 - reflected.y * 0.5, 0.5 - reflected.z * 0.5);
}
void fragment() {
%s	// The stage carries no authored rgbGen, so it is drawn at identityLight.
	ALBEDO = texture(stage_texture, stage_environment_uv).rgb * identity_light;
	%s
}
""" % [ByteOutput.declarations(), side_test, ByteOutput.fragment_tail()]
	return shader


static func _water_shader(first_stage: Dictionary, second_stage: Dictionary) -> Shader:
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;
%suniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;
uniform sampler2D first_texture : source_color;
uniform sampler2D second_texture : source_color;
varying vec3 stage_world_position;
void vertex() { stage_world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
%s%s
%s
void fragment() {
	vec3 destination = texture(screen_texture, SCREEN_UV).rgb;
	vec3 source_position = vec3(-stage_world_position.x, stage_world_position.z, stage_world_position.y) * 32.0;
	vec3 first = texture(first_texture, apply_first_tc(UV, source_position)).rgb;
	vec3 second = texture(second_texture, apply_second_tc(UV, source_position)).rgb;
	ALBEDO = (first + destination * first) * (vec3(1.0) + second);
	ALPHA = 1.0;
	%s
}
""" % [ByteOutput.declarations(), DeformStages.CLOCK_CODE, _tc_mod_function("first", first_stage), _tc_mod_function("second", second_stage), ByteOutput.fragment_tail()]
	return shader


static func _tc_mod_function(label: String, stage: Dictionary) -> String:
	var lines: Array[String] = ["vec2 apply_%s_tc(vec2 input_uv, vec3 source_position) {" % label, "\tvec2 result = input_uv;"]
	var turbulence_id := 0
	for raw_mod: Variant in stage.get("tc_mods", []):
		var modifier := raw_mod as Dictionary
		var values := modifier.get("values", []) as Array
		match str(modifier.get("mode", "")).to_lower():
			"scale":
				if values.size() >= 2:
					lines.append("\tresult *= vec2(%f, %f);" % [_number(values[0]), _number(values[1])])
			"scroll":
				if values.size() >= 2:
					lines.append("\tresult += stage_time() * vec2(%f, %f);" % [_number(values[0]), _number(values[1])])
			"turb":
				if values.size() >= 4:
					# tr_shade_calc.c:1128-1137: phase + time * frequency, oscillating per axis
					# on source-space vertex positions.
					var now_name := "now_%d" % turbulence_id
					turbulence_id += 1
					lines.append("\tfloat %s = %f + stage_time() * %f;" % [now_name, _number(values[2]), _number(values[3])])
					lines.append("\tresult += vec2(sin(6.28318530718 * ((source_position.x + source_position.z) * 0.0009765625 + %s)), sin(6.28318530718 * (source_position.y * 0.0009765625 + %s))) * %f;" % [now_name, now_name, _number(values[1])])
	lines.append("\treturn result;")
	lines.append("}")
	return "\n".join(lines)
