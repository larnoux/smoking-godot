# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived stage semantics: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/renderer/tr_shader.c (ParseStage defaults, cull), tr_shade.c (ComputeColors,
# ComputeTexCoords), tr_shade_calc.c (RB_CalcEnvironmentTexCoords, RB_CalcRotateTexCoords,
# RB_CalcScrollTexCoords, RB_CalcWaveColor), tr_backend.c (GL_State alpha test),
# tr_image.c (R_SetColorMappings) and tr_bsp.c (R_ColorShiftLightingBytes). Copyright
# 1999-2005 Id Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version
# 2 or later; without warranty.
extends RefCounted
## Composites a shader's whole stage sequence as the original blends it, each stage into the
## framebuffer with its own `blendFunc`. Anything not reproduced exactly returns null.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const AdditiveStages = preload("res://scripts/presentation/maps/map_additive_stages.gd")
const DeformStages = preload("res://scripts/presentation/maps/map_deform_stages.gd")
const VertexLighting = preload("res://scripts/presentation/maps/map_vertex_lighting.gd")
const DEFAULT_FILTER := "filter_linear_mipmap_anisotropic"
const MAX_TEXTURE_STAGES := 4
const MAX_ADDITIVE_GLOWS := 3
## `wave` only with a function `AdditiveStages.WAVE_BODIES` has.
const GLOW_RGB_GENS := ["", "identity", "identitylighting", "vertex", "exactvertex", "const", "wave"]
## R_SetColorMappings forces overbrightBits to 0 in a window, so `1 / (1 << 0)`.
const IDENTITY_LIGHT := 1.0

const SOURCE_FACTORS := ["gl_one", "gl_zero", "gl_src_alpha", "gl_one_minus_src_alpha", "gl_dst_color", "gl_one_minus_dst_color"]
const DESTINATION_FACTORS := ["gl_one", "gl_zero", "gl_src_alpha", "gl_one_minus_src_alpha", "gl_src_color", "gl_one_minus_src_color"]
const SCALAR_FACTORS := ["gl_one", "gl_zero", "gl_src_alpha", "gl_one_minus_src_alpha"]
const RGB_GENS := ["", "identity", "identitylighting", "vertex", "exactvertex", "const"]
const ALPHA_GENS := ["", "identity", "const", "vertex", "oneminusvertex"]
const TC_GENS := ["", "base", "texture", "environment", "lightmap"]
const ALPHA_FUNCS := ["", "gt0", "lt128", "ge128"]
const LIQUID_PARMS := ["water", "slime", "lava"]
## On a GL_ONE or GL_DST_COLOR source these are all 1, the absent one too (tr_shader.c ParseStage).
const UNIT_RGB_GENS := ["", "identity", "identitylighting"]
## Not a sun occluder for sun_edge_builder.gd; meta, not shader text, so shader hooks leave it alone.
const NO_SUN_OCCLUDER_META := &"sg_no_sun_occluder"

static var _shader_cache: Dictionary = {}


## Null when this recipe does not apply. `lightmap` is null for a face that has none,
## which the original draws `$lightmap` as white for (tr_shader.c ParseStage).
static func build(resolver: RefCounted, key: String, lightmap: Texture2D) -> ShaderMaterial:
	if resolver == null or not resolver.has_method("passes_for") or not resolver.has_method("texture_for_stage"):
		return null
	var passes: Array = resolver.call("passes_for", key) as Array
	# Before the liquid refusal: `sg_water/water_river` is `surfaceparm water`, but drawn
	# like any opaque surface, with no blend over the frame for a water recipe to evaluate.
	if is_scrolling_opaque(passes) and _undeformed(resolver, key):
		return _scrolling_opaque(resolver, key, passes, lightmap)
	for parm: String in LIQUID_PARMS:
		if resolver.has_method("has_surface_parm") and bool(resolver.call("has_surface_parm", key, parm)):
			return null
	var opaque := is_opaque_environment(passes)
	# A rotating sequence has a tcMod, which `is_opaque_environment` refuses.
	var rotating := not opaque and is_opaque_rotating_additive(passes) and _undeformed(resolver, key)
	if not opaque and not rotating and not is_layered_translucent(passes):
		return null
	var textures: Array[Texture2D] = []
	for raw_pass: Variant in passes:
		var stage := raw_pass as Dictionary
		if bool(stage.get("lightmap", false)):
			continue
		var texture := resolver.call("texture_for_stage", str((stage.get("maps", []) as Array)[0])) as Texture2D
		if texture == null:
			return null
		textures.append(texture)
	var premultiplied := not opaque and not rotating and folds_to_premultiplied(passes)
	var cull := str(resolver.call("cull_for", key)) if resolver.has_method("cull_for") else ""
	var material := ShaderMaterial.new()
	material.shader = _shader(passes, premultiplied, _cull_side(cull), _filter_of(resolver), opaque or rotating, rotating)
	for index in range(textures.size()):
		material.set_shader_parameter("stage_%d_texture" % index, textures[index])
	if lightmap != null:
		material.set_shader_parameter("lightmap_texture", lightmap)
	var recipe := "layered_opaque" if opaque else ("layered_premultiplied" if premultiplied else "layered_screen")
	material.set_meta("sg_recipe", "rotating_additive" if rotating else recipe)
	material.set_meta("sg_pass_count", passes.size())
	material.set_meta("sg_cull", _cull_side(cull))
	if rotating:
		# The rotation and the wave run on `stage_time()`.
		DeformStages.remember(material)
	return material


## The first stage must blend: a Q3 shader whose first stage is opaque draws opaque.
static func is_layered_translucent(passes: Array) -> bool:
	if passes.size() < 2:
		return false
	var texture_stages := 0
	var all_additive := true
	for index in range(passes.size()):
		var stage := passes[index] as Dictionary
		var factors := _factors(stage)
		if index == 0 and (bool(stage.get("lightmap", false)) or (factors[0] == "gl_one" and factors[1] == "gl_zero")):
			return false
		if not _stage_supported(stage):
			return false
		if bool(stage.get("lightmap", false)):
			all_additive = false
			continue
		texture_stages += 1
		if not (factors[0] == "gl_one" and factors[1] == "gl_one"):
			all_additive = false
	if texture_stages == 0 or texture_stages > MAX_TEXTURE_STAGES:
		return false
	# Purely additive stacks already have their own recipe.
	return not all_additive


## A first stage without blendFunc or alphaFunc replaces the framebuffer (ParseStage).
static func is_opaque_environment(passes: Array) -> bool:
	if passes.size() < 2:
		return false
	var first := passes[0] as Dictionary
	var first_factors := _factors(first)
	if bool(first.get("lightmap", false)) or not (first_factors[0] == "gl_one" and first_factors[1] == "gl_zero"):
		return false
	if not str(first.get("alpha_func_mode", "")).is_empty():
		return false
	var texture_stages := 0
	var environment := false
	for raw_pass: Variant in passes:
		var stage := raw_pass as Dictionary
		if not _stage_supported(stage):
			return false
		if bool(stage.get("lightmap", false)):
			continue
		texture_stages += 1
		if str(stage.get("tc_gen", "")) == "environment":
			environment = true
	return environment and texture_stages >= 2 and texture_stages <= MAX_TEXTURE_STAGES


## A first stage with no blendFunc sorts SS_OPAQUE (tr_shader.c:2297-2299). Over an alpha-tested
## one the filters need `depthFunc equal`, or they would darken what shows through the holes.
static func is_scrolling_opaque(passes: Array) -> bool:
	if passes.is_empty() or passes.size() > MAX_TEXTURE_STAGES:
		return false
	var first := passes[0] as Dictionary
	var first_factors := _factors(first)
	if bool(first.get("lightmap", false)) or not (first_factors[0] == "gl_one" and first_factors[1] == "gl_zero"):
		return false
	if not _is_scrolling_image(first) or (first.get("tc_mods", []) as Array).is_empty():
		return false
	var alpha_tested := not str(first.get("alpha_func_mode", "")).is_empty()
	if str(first.get("depth_func", "")) == "equal" or not ALPHA_FUNCS.has(str(first.get("alpha_func_mode", ""))):
		return false
	if not ["", "identity"].has(_alpha_mode(first)):
		return false
	# `rgbGen vertex` is the lone stage's own light, as the generic path draws it.
	if not UNIT_RGB_GENS.has(_rgb_mode(first)) and not (_rgb_mode(first) == "vertex" and passes.size() == 1):
		return false
	var lightmaps := 0
	for index in range(1, passes.size()):
		var stage := passes[index] as Dictionary
		var factors := _factors(stage)
		if factors[0] != "gl_dst_color" or factors[1] != "gl_zero" or not UNIT_RGB_GENS.has(_rgb_mode(stage)):
			return false
		if not str(stage.get("alpha_func_mode", "")).is_empty():
			return false
		if alpha_tested and str(stage.get("depth_func", "")) != "equal":
			return false
		if bool(stage.get("lightmap", false)):
			lightmaps += 1
			if str(stage.get("image", "")).to_lower() != "$lightmap" or not (stage.get("tc_mods", []) as Array).is_empty():
				return false
			if not str(stage.get("tc_gen", "")).is_empty() and str(stage.get("tc_gen", "")) != "lightmap":
				return false
		elif not _is_scrolling_image(stage):
			return false
	return lightmaps <= 1


static func _is_scrolling_image(stage: Dictionary) -> bool:
	if bool(stage.get("lightmap", false)) or bool(stage.get("clamp", false)):
		return false
	if (stage.get("maps", []) as Array).size() != 1 or (stage.get("frames", []) as Array).size() > 1:
		return false
	if not ["", "base", "texture"].has(str(stage.get("tc_gen", ""))) or not (stage.get("tc_vector", []) as Array).is_empty():
		return false
	for raw_mod: Variant in stage.get("tc_mods", []):
		var modifier := raw_mod as Dictionary
		if str(modifier.get("mode", "")).to_lower() != "scroll" or (modifier.get("values", []) as Array).size() < 2:
			return false
	return true


## Admits no `$lightmap` stage; at least one glow must rotate.
static func is_opaque_rotating_additive(passes: Array) -> bool:
	if passes.size() < 2 or passes.size() > 1 + MAX_ADDITIVE_GLOWS:
		return false
	var first := passes[0] as Dictionary
	var first_factors := _factors(first)
	if first_factors[0] != "gl_one" or first_factors[1] != "gl_zero" or not (first.get("tc_mods", []) as Array).is_empty():
		return false
	if not _is_plain_image(first) or not ["", "identity", "identitylighting", "vertex", "exactvertex", "const"].has(_rgb_mode(first)):
		return false
	if not str(first.get("alpha_func_mode", "")).is_empty() or str(first.get("depth_func", "")) == "equal":
		return false
	if not ["", "identity"].has(_alpha_mode(first)):
		return false
	var rotates := false
	for index in range(1, passes.size()):
		var glow := passes[index] as Dictionary
		var factors := _factors(glow)
		if factors[0] != "gl_one" or factors[1] != "gl_one" or not _is_plain_image(glow):
			return false
		if not str(glow.get("alpha_func_mode", "")).is_empty() or str(glow.get("depth_func", "")) == "equal":
			return false
		if not GLOW_RGB_GENS.has(_rgb_mode(glow)) or not ["", "identity"].has(_alpha_mode(glow)):
			return false
		if _rgb_mode(glow) == "wave" and not AdditiveStages.WAVE_BODIES.has(str((glow.get("rgb_gen", {}) as Dictionary).get("wave", ""))):
			return false
		for raw_mod: Variant in glow.get("tc_mods", []):
			var modifier := raw_mod as Dictionary
			var mode := str(modifier.get("mode", "")).to_lower()
			var values := modifier.get("values", []) as Array
			if mode == "rotate" and values.size() == 1:
				rotates = true
			elif not (mode == "scroll" and values.size() >= 2):
				return false
	return rotates


## One texture at the shader's own coordinates (its tcMods are judged by the caller).
static func _is_plain_image(stage: Dictionary) -> bool:
	if bool(stage.get("lightmap", false)) or bool(stage.get("clamp", false)):
		return false
	if (stage.get("maps", []) as Array).size() != 1 or (stage.get("frames", []) as Array).size() > 1:
		return false
	return ["", "base", "texture"].has(str(stage.get("tc_gen", ""))) and (stage.get("tc_vector", []) as Array).is_empty()


static func _undeformed(resolver: RefCounted, key: String) -> bool:
	return not resolver.has_method("deforms_for") or (resolver.call("deforms_for", key) as Array).is_empty()


static func _stage_supported(stage: Dictionary) -> bool:
	var factors := _factors(stage)
	if not SOURCE_FACTORS.has(factors[0]) or not DESTINATION_FACTORS.has(factors[1]):
		return false
	if not (stage.get("tc_mods", []) as Array).is_empty():
		return false
	if str(stage.get("depth_func", "")) == "equal":
		return false
	if not ALPHA_FUNCS.has(str(stage.get("alpha_func_mode", ""))):
		return false
	if not RGB_GENS.has(_rgb_mode(stage)) or not ALPHA_GENS.has(_alpha_mode(stage)):
		return false
	if not TC_GENS.has(str(stage.get("tc_gen", ""))):
		return false
	if bool(stage.get("lightmap", false)):
		var image := str(stage.get("image", ""))
		return not (image.begins_with("$") and image.to_lower() != "$lightmap")
	if (stage.get("maps", []) as Array).size() != 1 or (stage.get("frames", []) as Array).size() > 1:
		return false
	return (stage.get("tc_vector", []) as Array).is_empty()


## Scalar factors fold the sequence to `C + destination * k`, one premultiplied pass.
static func folds_to_premultiplied(passes: Array) -> bool:
	for raw_pass: Variant in passes:
		var stage := raw_pass as Dictionary
		if bool(stage.get("lightmap", false)):
			return false
		var factors := _factors(stage)
		if not SCALAR_FACTORS.has(factors[0]) or not SCALAR_FACTORS.has(factors[1]):
			return false
	return true


## No blendFunc replaces the framebuffer (GL_ONE, GL_ZERO).
static func _factors(stage: Dictionary) -> Array[String]:
	var raw := stage.get("blend_func", []) as Array
	var factors: Array[String] = ["gl_one", "gl_zero"]
	if raw.size() == 2:
		factors[0] = str(raw[0]).to_lower()
		factors[1] = str(raw[1]).to_lower()
	return factors


static func _rgb_mode(stage: Dictionary) -> String:
	return str((stage.get("rgb_gen", {}) as Dictionary).get("mode", "")).to_lower()


static func _alpha_mode(stage: Dictionary) -> String:
	return str((stage.get("alpha_gen", {}) as Dictionary).get("mode", "")).to_lower()


static func _cull_side(cull: String) -> String:
	match cull.to_lower():
		"none", "twosided", "disable":
			return "none"
		"back", "backside", "backsided":
			return "back"
	return "front"


static func _filter_of(resolver: RefCounted) -> String:
	var chosen: Variant = resolver.get("texture_filter") if resolver != null else null
	return str(chosen) if chosen != null and not str(chosen).is_empty() else DEFAULT_FILTER


## R_ColorShiftLightingBytes runs per vertex (tr_bsp.c:352, 419, 485); the `* 0.25` is undone by
## the fragment's `vertex_light`. Not spelt `.rgb`, which world_capsule_shadows.gd rewrites by text.
const PER_VERTEX_LIGHT := "COLOR.xyz=vertex_light(COLOR.xyz)*0.25;"

## tr_shade_calc.c RB_CalcRotateTexCoords and RB_CalcTransformTexCoords. The original's
## `tr.sinTable` steps 0.35 degrees; this uses the exact functions.
const ROTATE_CODE := """vec2 rotate_tex_coords(vec2 st, float degrees_per_second) {
	float angle = radians(-degrees_per_second * stage_time());
	float sine = sin(angle);
	float cosine = cos(angle);
	return vec2(
		st.x * cosine - st.y * sine + 0.5 - 0.5 * cosine + 0.5 * sine,
		st.x * sine + st.y * cosine + 0.5 - 0.5 * sine - 0.5 * cosine);
}
"""


static func _tc_mod_list(stage: Dictionary) -> Array:
	return stage.get("tc_mods", []) as Array


static func _has_rotation(stage: Dictionary) -> bool:
	for raw_mod: Variant in _tc_mod_list(stage):
		if str((raw_mod as Dictionary).get("mode", "")).to_lower() == "rotate":
			return true
	return false


## Each tcMod applies to what the one before left (tr_shade.c ComputeTexCoords).
static func _tc_mod_expression(stage: Dictionary, uv: String) -> String:
	var expression := uv
	for raw_mod: Variant in _tc_mod_list(stage):
		var modifier := raw_mod as Dictionary
		var values := modifier.get("values", []) as Array
		match str(modifier.get("mode", "")).to_lower():
			"rotate":
				expression = "rotate_tex_coords(%s, %f)" % [expression, str(values[0]).to_float()]
			"scroll":
				expression = "(%s + fract(stage_time() * vec2(%f, %f)))" % [expression, str(values[0]).to_float(), str(values[1]).to_float()]
	return expression


## `ComputeColors`. Vertex colours are the BSP's raw bytes; `vertex_light` is R_ColorShiftLightingBytes.
static func _rgb_expression(stage: Dictionary, blend_source: String, pass_index: int = -1) -> String:
	var generator := stage.get("rgb_gen", {}) as Dictionary
	match _rgb_mode(stage):
		"wave":
			# tr_shade_calc.c RB_CalcWaveColor: clamped, then `myftol(255 * glow)`; alpha stays 255.
			return "vec3(floor(clamp(stage_%d_wave() * %f, 0.0, 1.0) * 255.0) / 255.0)" % [pass_index, IDENTITY_LIGHT]
		"identity":
			return "vec3(1.0)"
		"identitylighting":
			return "vec3(%f)" % IDENTITY_LIGHT
		"vertex":
			return "vertex_light(COLOR.rgb) * %f" % IDENTITY_LIGHT
		"exactvertex":
			return "vertex_light(COLOR.rgb)"
		"const":
			var color := generator.get("color", [1.0, 1.0, 1.0]) as Array
			return "vec3(%f, %f, %f)" % [float(color[0]), float(color[1]), float(color[2])]
	# No rgbGen (ParseStage): CGEN_IDENTITY_LIGHTING for a GL_ONE / GL_SRC_ALPHA / absent source,
	# else CGEN_IDENTITY.
	if blend_source in ["gl_one", "gl_src_alpha"]:
		return "vec3(%f)" % IDENTITY_LIGHT
	return "vec3(1.0)"


## An absent alphaGen is AGEN_IDENTITY, which `rgbGen vertex` turns into AGEN_VERTEX.
static func _alpha_expression(stage: Dictionary) -> String:
	var generator := stage.get("alpha_gen", {}) as Dictionary
	match _alpha_mode(stage):
		"const":
			return "%f" % float(generator.get("value", 1.0))
		"vertex":
			return "COLOR.a"
		"oneminusvertex":
			return "(1.0 - COLOR.a)"
	if _rgb_mode(stage) == "vertex":
		return "COLOR.a"
	return "1.0"


static func _alpha_test(stage: Dictionary, alpha: String) -> String:
	match str(stage.get("alpha_func_mode", "")):
		"gt0":
			return "%s > 0.0" % alpha
		"lt128":
			return "%s < 0.5" % alpha
		"ge128":
			return "%s >= 0.5" % alpha
	return "true"


static func _factor(name: String, source: String, destination: String, alpha: String) -> String:
	match name:
		"gl_one":
			return "vec3(1.0)"
		"gl_zero":
			return "vec3(0.0)"
		"gl_src_alpha":
			return "vec3(%s)" % alpha
		"gl_one_minus_src_alpha":
			return "vec3(1.0 - %s)" % alpha
		"gl_dst_color":
			return destination
		"gl_one_minus_dst_color":
			return "(vec3(1.0) - %s)" % destination
		"gl_src_color":
			return source
		"gl_one_minus_src_color":
			return "(vec3(1.0) - %s)" % source
	return "vec3(0.0)"


static func _scalar_factor(name: String, alpha: String) -> String:
	match name:
		"gl_one":
			return "1.0"
		"gl_zero":
			return "0.0"
		"gl_src_alpha":
			return alpha
		"gl_one_minus_src_alpha":
			return "(1.0 - %s)" % alpha
	return "0.0"


## On Compatibility, back-face culling with a third sampler crashes the driver.
static func _side_guard(cull_side: String) -> Array[String]:
	if cull_side == "front":
		return ["\tif (!FRONT_FACING) { discard; }"]
	if cull_side == "back":
		return ["\tif (FRONT_FACING) { discard; }"]
	return []


## The reader's own uniform names, so the shadow and sun hooks take this material too.
static func _scrolling_opaque(resolver: RefCounted, key: String, passes: Array, lightmap: Texture2D) -> ShaderMaterial:
	var textures: Array[Texture2D] = []
	var lit := false
	for raw_pass: Variant in passes:
		var stage := raw_pass as Dictionary
		if bool(stage.get("lightmap", false)):
			lit = true
			continue
		var texture := resolver.call("texture_for_stage", str((stage.get("maps", []) as Array)[0])) as Texture2D
		if texture == null:
			return null
		textures.append(texture)
	var cull := _cull_side(str(resolver.call("cull_for", key)) if resolver.has_method("cull_for") else "")
	var material := ShaderMaterial.new()
	material.shader = _scrolling_shader(passes, cull, _filter_of(resolver))
	material.set_shader_parameter("albedo_texture", textures[0])
	for index in range(1, textures.size()):
		material.set_shader_parameter("stage_%d_texture" % index, textures[index])
	if lit and lightmap != null:
		material.set_shader_parameter("lightmap_texture", lightmap)
	material.set_meta("sg_recipe", "scrolling_opaque")
	material.set_meta("sg_pass_count", passes.size())
	material.set_meta("sg_cull", cull)
	if resolver.has_method("has_surface_parm") and bool(resolver.call("has_surface_parm", key, "trans")):
		material.set_meta(NO_SUN_OCCLUDER_META, true)
	DeformStages.remember(material)
	return material


## RB_CalcScrollTexCoords, per scroll in turn.
static func _scroll_terms(stage: Dictionary) -> String:
	var terms := ""
	for raw_mod: Variant in stage.get("tc_mods", []):
		var values := (raw_mod as Dictionary).get("values", []) as Array
		terms += "+fract(stage_time()*vec2(%f,%f))" % [str(values[0]).to_float(), str(values[1]).to_float()]
	return terms


## The fragment opens with the reader's template to the character (`world_capsule_shadows.gd`
## SIGNATURE), so shadows and marks still fall on it (design, "The scrolling opaque material").
static func _scrolling_shader(passes: Array, cull_side: String, filter: String) -> Shader:
	var first := passes[0] as Dictionary
	var uniforms: Array[String] = ["uniform sampler2D albedo_texture : source_color, %s, repeat_enable;" % filter]
	var vertex_lines: Array[String] = []
	var filters := ""
	var lit := false
	var texture_index := 0
	for pass_index in range(1, passes.size()):
		var stage := passes[pass_index] as Dictionary
		if bool(stage.get("lightmap", false)):
			lit = true
			continue
		texture_index += 1
		uniforms.append("uniform sampler2D stage_%d_texture : source_color, %s, repeat_enable;" % [texture_index, filter])
		uniforms.append("varying vec2 stage_%d_uv;" % texture_index)
		vertex_lines.append("\tstage_%d_uv=UV%s;" % [texture_index, _scroll_terms(stage)])
		filters += "ALBEDO*=texture(stage_%d_texture,stage_%d_uv).rgb;" % [texture_index, texture_index]
	vertex_lines.append("\tUV=UV%s;" % _scroll_terms(first))
	var fragment := "void fragment(){ vec4 tex=texture(albedo_texture,UV); ALBEDO=tex.rgb*texture(lightmap_texture,UV2).rgb;"
	# As the template does: a later assignment replaces the light of a surface without `$lightmap`.
	if _rgb_mode(first) == "vertex":
		fragment += "ALBEDO=tex.rgb*vertex_light(COLOR.rgb);"
	elif not lit:
		fragment += "ALBEDO=tex.rgb*%.1f;" % IDENTITY_LIGHT
	fragment += filters
	# Two samplers cull by render mode, for the sun edges; a third cannot meet back-face culling.
	var render_cull := VertexLighting.cull_render_mode(cull_side)
	if texture_index > 0:
		render_cull = "cull_disabled"
		for guard: String in _side_guard(cull_side):
			fragment += guard.strip_edges()
	if not str(first.get("alpha_func_mode", "")).is_empty():
		fragment += "if(!(%s)){discard;}" % _alpha_test(first, "tex.a")
	var code := "shader_type spatial; render_mode unshaded, %s;\n" % render_cull
	code += ByteOutput.declarations()
	code += "\n".join(uniforms) + "\n"
	code += "uniform sampler2D lightmap_texture : hint_default_white, filter_linear, repeat_enable;\n"
	code += DeformStages.CLOCK_CODE
	code += "vec3 vertex_light(vec3 c){c*=4.0; return c/max(1.0,max(c.r,max(c.g,c.b)));}\n"
	code += "void vertex(){\n" + "\n".join(vertex_lines) + "\n}\n"
	code += fragment + ByteOutput.fragment_tail() + "}\n"
	if not _shader_cache.has(code):
		var shader := Shader.new()
		shader.code = code
		_shader_cache[code] = shader
	return _shader_cache[code]


static func _shader(passes: Array, premultiplied: bool, cull_side: String, filter: String, opaque: bool = false, per_vertex_light: bool = false) -> Shader:
	var uniforms: Array[String] = []
	var body: Array[String] = []
	var uses_environment := false
	var uses_lightmap := false
	var uses_clock := false
	var uses_rotation := false
	var uses_vertex_light := false
	var waves: Array[String] = []
	var texture_index := 0
	for pass_index in range(passes.size()):
		var stage := passes[pass_index] as Dictionary
		var factors := _factors(stage)
		uses_vertex_light = uses_vertex_light or ["vertex", "exactvertex"].has(_rgb_mode(stage))
		var rgb := "stage_rgb_%d" % pass_index
		var alpha := "stage_alpha_%d" % pass_index
		if bool(stage.get("lightmap", false)):
			uses_lightmap = true
			# Lightmaps are uploaded with alpha 255 (tr_bsp.c R_LoadLightmaps).
			body.append("\tvec3 %s = texture(lightmap_texture, UV2).rgb * %s;" % [rgb, _rgb_expression(stage, factors[0])])
			body.append("\tfloat %s = 1.0;" % alpha)
		else:
			var repeat := "repeat_disable" if bool(stage.get("clamp", false)) else "repeat_enable"
			uniforms.append("uniform sampler2D stage_%d_texture : source_color, %s, %s;" % [texture_index, filter, repeat])
			var tc := str(stage.get("tc_gen", ""))
			var uv := "UV"
			if tc == "environment":
				uses_environment = true
				uv = "environment_uv"
			elif tc == "lightmap":
				uv = "UV2"
			var modified := _tc_mod_expression(stage, uv)
			if modified != uv:
				uses_clock = true
				uses_rotation = uses_rotation or _has_rotation(stage)
				body.append("\tvec2 stage_uv_%d = %s;" % [pass_index, modified])
				uv = "stage_uv_%d" % pass_index
			if _rgb_mode(stage) == "wave":
				uses_clock = true
				waves.append(AdditiveStages._wave_function(pass_index, stage.get("rgb_gen", {}) as Dictionary))
			var sampled := "stage_sample_%d" % pass_index
			body.append("\tvec4 %s = texture(stage_%d_texture, %s);" % [sampled, texture_index, uv])
			body.append("\tvec3 %s = %s.rgb * %s;" % [rgb, sampled, _rgb_expression(stage, factors[0], pass_index)])
			body.append("\tfloat %s = %s.a * %s;" % [alpha, sampled, _alpha_expression(stage)])
			texture_index += 1
		body.append("\tif (%s) {" % _alpha_test(stage, alpha))
		if premultiplied:
			var fs := _scalar_factor(factors[0], alpha)
			var fd := _scalar_factor(factors[1], alpha)
			body.append("\t\tcomposite = %s * %s + composite * %s;" % [rgb, fs, fd])
			body.append("\t\tkeep *= %s;" % fd)
		else:
			var fs := _factor(factors[0], rgb, "destination", alpha)
			var fd := _factor(factors[1], rgb, "destination", alpha)
			# Each stage lands in an 8-bit framebuffer before the next reads it.
			body.append("\t\tdestination = clamp(%s * %s + destination * %s, 0.0, 1.0);" % [rgb, fs, fd])
		body.append("\t}")
	var blend := "blend_premul_alpha" if premultiplied else "blend_mix"
	var lines: Array[String] = []
	lines.append("shader_type spatial;")
	if opaque:
		# Opaque and depth-writing, as the original sorts it (SS_OPAQUE).
		lines.append("render_mode unshaded, cull_disabled;")
	else:
		lines.append("render_mode unshaded, cull_disabled, %s, depth_draw_never;" % blend)
	var declarations := ByteOutput.declarations()
	if not declarations.is_empty():
		lines.append(declarations.strip_edges())
	if not premultiplied and not opaque:
		lines.append("uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;")
	lines.append_array(uniforms)
	if uses_lightmap:
		lines.append("uniform sampler2D lightmap_texture : hint_default_white, filter_linear, repeat_enable;")
	if uses_clock:
		lines.append(DeformStages.CLOCK_CODE.strip_edges())
	if uses_rotation:
		lines.append(ROTATE_CODE.strip_edges())
	lines.append_array(waves)
	if uses_environment:
		lines.append("varying vec2 environment_uv;")
		lines.append("""void vertex() {
	vec3 world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	vec3 source_position = vec3(-world_position.x, world_position.z, world_position.y) * 32.0;
	vec3 source_normal = normalize(vec3(-world_normal.x, world_normal.z, world_normal.y));
	vec3 source_viewer = normalize(vec3(-CAMERA_POSITION_WORLD.x, CAMERA_POSITION_WORLD.z, CAMERA_POSITION_WORLD.y) * 32.0 - source_position);
	vec3 reflected = source_normal * (2.0 * dot(source_normal, source_viewer)) - source_viewer;
	// tr_shade_calc.c RB_CalcEnvironmentTexCoords: once per vertex, X projection.
	environment_uv = vec2(0.5 - reflected.y * 0.5, 0.5 - reflected.z * 0.5);
}""")
	lines.append("vec3 vertex_light(vec3 c) { c *= 4.0; return c / max(1.0, max(c.r, max(c.g, c.b))); }")
	# The rotating recipe admits no `tcGen environment`, so no other vertex() to merge into.
	if per_vertex_light and uses_vertex_light and not uses_environment:
		lines.append("void vertex() { %s }" % PER_VERTEX_LIGHT)
	lines.append("void fragment() {")
	lines.append_array(_side_guard(cull_side))
	if premultiplied:
		lines.append("\tvec3 composite = vec3(0.0);")
		lines.append("\tfloat keep = 1.0;")
	elif opaque:
		# Stage 0 is GL_ONE GL_ZERO, so what lay behind never reaches the result.
		lines.append("\tvec3 destination = vec3(0.0);")
	else:
		lines.append("\tvec3 destination = texture(screen_texture, SCREEN_UV).rgb;")
	lines.append_array(body)
	if premultiplied:
		# blend_premul_alpha: framebuffer = ALBEDO + framebuffer * (1 - ALPHA).
		lines.append("\tALBEDO = composite;")
		lines.append("\tALPHA = 1.0 - keep;")
	elif opaque:
		lines.append("\tALBEDO = destination;")
	else:
		lines.append("\tALBEDO = destination;")
		lines.append("\tALPHA = 1.0;")
	var tail := ByteOutput.fragment_tail()
	if not tail.is_empty():
		lines.append("\t" + tail)
	lines.append("}")
	var code := "\n".join(lines) + "\n"
	if not _shader_cache.has(code):
		var shader := Shader.new()
		shader.code = code
		_shader_cache[code] = shader
	return _shader_cache[code]
