# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived fog pass: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a, code/renderer/
# tr_shade.c (RB_FogPass, ComputeColors), tr_shade_calc.c (RB_CalcFogTexCoords, RB_CalcModulate*ByFog),
# tr_image.c (R_InitFogTable, R_FogFactor, R_CreateFogImage), tr_bsp.c (R_LoadFogs) and tr_shader.c
# (FinishShader, GeneratePermanentShader). Copyright 1999-2005 Id Software; 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; without warranty.
extends RefCounted
## The BSP's fog lump, drawn as the original draws it: it fogs surfaces, not space. A
## surface whose shader earns a fog pass blends the fog colour over itself once its stages
## are done (RB_FogPass); the fog shader's own surface is nothing but that pass.
## The coordinates are computed per vertex, as RB_CalcFogTexCoords does; the camera comes
## from the shader's built-ins, so nothing is updated per frame.
## The fog image is evaluated in the shader, not bound: a third sampler with back-face
## culling crashes the Compatibility driver, and these surfaces already have two.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const DeformStages = preload("res://scripts/presentation/maps/map_deform_stages.gd")
const VertexLighting = preload("res://scripts/presentation/maps/map_vertex_lighting.gd")

## The answers of MapMaterials.fog_treatment_for.
const EQUAL := "equal"
const FACE := "le"
const MODULATE_RGB := "modulate_rgb"
const MODULATE_ALPHA := "modulate_alpha"
const MODULATE_RGBA := "modulate_rgba"
const UNMODELLED := "unmodelled"

const FOG_S := 256
const FOG_T := 32
## FOG_TABLE_SIZE, tr_local.h. The table is `pow(i / (size - 1), 0.5)`, R_InitFogTable.
const FOG_TABLE_SIZE := 256
## SS_FOG, between the opaque surfaces and the blends: Godot's transparent pass sorts by this
## first. A blended surface behind the fog face is drawn after it and stays unfogged, as there.
const FACE_RENDER_PRIORITY := -1

const DECLARATIONS := """uniform vec4 sg_fog_surface = vec4(0.0);
uniform float sg_fog_scale = 1.0;
uniform float sg_fog_eye_always = 0.0;
uniform vec3 sg_fog_colour = vec3(0.0);
varying vec2 sg_fog_st;
vec2 sg_fog_coords(vec3 world, float depth, vec3 eye) {
	float s = depth * SG_UNIT * sg_fog_scale + 1.0 / 512.0;
	float t = dot(vec3(-world.x, world.z, world.y) * SG_UNIT, sg_fog_surface.xyz) + sg_fog_surface.w;
	float eye_t = sg_fog_eye_always > 0.5 ? 1.0 : dot(vec3(-eye.x, eye.z, eye.y) * SG_UNIT, sg_fog_surface.xyz) + sg_fog_surface.w;
	if (eye_t < 0.0) {
		t = t < 1.0 ? 1.0 / 32.0 : 1.0 / 32.0 + 30.0 / 32.0 * t / (t - eye_t);
	} else {
		t = t < 0.0 ? 1.0 / 32.0 : 31.0 / 32.0;
	}
	return vec2(s, t);
}
float sg_fog_factor(float s, float t) {
	s -= 1.0 / 512.0;
	if (s < 0.0 || t < 1.0 / 32.0) {
		return 0.0;
	}
	if (t < 31.0 / 32.0) {
		s *= (t - 1.0 / 32.0) / (30.0 / 32.0);
	}
	return sqrt(floor(min(s * 8.0, 1.0) * 255.0) / 255.0);
}
"""

const TEXEL_DECLARATIONS := """float sg_fog_texel(vec2 c) {
	vec2 p = (clamp(c, vec2(0.0), vec2(255.0, 31.0)) + 0.5) / vec2(256.0, 32.0);
	return floor(255.0 * sg_fog_factor(p.x, p.y)) / 255.0;
}
float sg_fog_density(vec2 st) {
	vec2 f = st * vec2(256.0, 32.0) - 0.5;
	vec2 b = floor(f);
	f -= b;
	return mix(mix(sg_fog_texel(b), sg_fog_texel(b + vec2(1.0, 0.0)), f.x), mix(sg_fog_texel(b + vec2(0.0, 1.0)), sg_fog_texel(b + vec2(1.0, 1.0)), f.x), f.y);
}
"""

const KEEP_DECLARATION := "varying float sg_fog_keep;\n"
const VERTEX_STATEMENT := "vec3 sg_fog_world=(MODEL_MATRIX*vec4(VERTEX,1.0)).xyz;sg_fog_st=sg_fog_coords(sg_fog_world,-(VIEW_MATRIX*vec4(sg_fog_world,1.0)).z,CAMERA_POSITION_WORLD);"
const KEEP_STATEMENT := "sg_fog_keep=1.0-sg_fog_factor(sg_fog_st.x,sg_fog_st.y);"

static var _shader_cache: Dictionary = {}


## One volume's fog_t, as tr_bsp.c R_LoadFogs reads it. `plane` is the visible side's plane in
## the original's coordinates, as a Vector4 (normal, dist), or null for `visibleSide == -1`.
static func volume(parms: Dictionary, plane: Variant) -> Dictionary:
	var colour: Array = parms.get("color", [0.0, 0.0, 0.0])
	# `d = depthForOpaque < 1 ? 1 : depthForOpaque; tcScale = 1 / (d * 8)`.
	var depth := maxf(float(parms.get("depth", 0.0)), 1.0)
	var result := {
		"colour": Vector3(float(colour[0]), float(colour[1]), float(colour[2])),
		"tc_scale": 1.0 / (depth * 8.0),
		"has_surface": plane != null,
		"surface": Vector4.ZERO,
	}
	if plane != null:
		var side := plane as Vector4
		# `surface = -normal`, `surface[3] = -dist`, and RB_CalcFogTexCoords then adds
		# `-surface[3]` for a world surface. Stored as that fogDepthVector.
		result["surface"] = Vector4(-side.x, -side.y, -side.z, side.w)
	return result


## RB_CalcFogTexCoords for one vertex, the shader's `sg_fog_coords`. `position` and `eye` in
## the original's coordinates, `depth` its distance along the view axis.
static func tex_coords(fog: Dictionary, position: Vector3, eye: Vector3, depth: float) -> Vector2:
	var s := depth * float(fog["tc_scale"]) + 1.0 / 512.0
	var surface: Vector4 = fog["surface"]
	var normal := Vector3(surface.x, surface.y, surface.z)
	var t := normal.dot(position) + surface.w
	var eye_t := normal.dot(eye) + surface.w if bool(fog["has_surface"]) else 1.0
	if eye_t < 0.0:
		t = 1.0 / 32.0 if t < 1.0 else 1.0 / 32.0 + 30.0 / 32.0 * t / (t - eye_t)
	else:
		t = 1.0 / 32.0 if t < 0.0 else 31.0 / 32.0
	return Vector2(s, t)


## tr_image.c R_FogFactor.
static func factor(s: float, t: float) -> float:
	s -= 1.0 / 512.0
	if s < 0.0 or t < 1.0 / 32.0:
		return 0.0
	if t < 31.0 / 32.0:
		s *= (t - 1.0 / 32.0) / (30.0 / 32.0)
	s = minf(s * 8.0, 1.0)
	return sqrt(float(int(s * float(FOG_TABLE_SIZE - 1))) / float(FOG_TABLE_SIZE - 1))


## One texel of R_CreateFogImage's alpha, as a byte over 255.
static func texel(x: int, y: int) -> float:
	var d := factor((clampi(x, 0, FOG_S - 1) + 0.5) / FOG_S, (clampi(y, 0, FOG_T - 1) + 0.5) / FOG_T)
	return floorf(255.0 * d) / 255.0


## `tr.fogImage` sampled GL_LINEAR and GL_CLAMP_TO_EDGE at `st`: the shader's `sg_fog_density`.
static func density(st: Vector2) -> float:
	var fx := st.x * FOG_S - 0.5
	var fy := st.y * FOG_T - 0.5
	var bx := floori(fx)
	var by := floori(fy)
	fx -= bx
	fy -= by
	var low := lerpf(texel(bx, by), texel(bx + 1, by), fx)
	var high := lerpf(texel(bx, by + 1), texel(bx + 1, by + 1), fx)
	return lerpf(low, high, fy)


## A copy of `base` with this volume's treatment written in. Null when the original draws no
## fog on this shader or the treatment is not modelled: the caller keeps `base`, and reports
## the second.
static func fogged(base: Material, fog: Dictionary, treatment: String, unit_scale: float) -> ShaderMaterial:
	var source := base as ShaderMaterial
	if source == null or source.shader == null:
		return null
	if treatment not in [EQUAL, MODULATE_RGB, MODULATE_ALPHA, MODULATE_RGBA]:
		return null
	var code := fogged_code(source.shader.code, treatment, unit_scale)
	if code.is_empty():
		return null
	if not _shader_cache.has(code):
		var shader := Shader.new()
		shader.code = code
		_shader_cache[code] = shader
	var result := source.duplicate() as ShaderMaterial
	result.shader = _shader_cache[code]
	_apply(result, fog)
	# A posed clock is held per material (map_deform_stages.gd), and this is another material.
	if code.contains(DeformStages.TIME_UNIFORM):
		DeformStages.remember(result)
	return result


## "" when `code` has no fragment function. The statement goes before the byte-exact tail
## and nothing else is respelt: world_capsule_shadows.gd and sun_edge_builder.gd match the
## fragment by its text.
static func fogged_code(code: String, treatment: String, unit_scale: float) -> String:
	var fragment := _function_body(code, "fragment")
	if fragment.is_empty():
		return ""
	var statement := ""
	match treatment:
		EQUAL:
			statement = "ALBEDO=mix(clamp(ALBEDO,0.0,1.0),sg_fog_colour,sg_fog_density(sg_fog_st));"
		MODULATE_RGB:
			statement = "ALBEDO*=sg_fog_keep;"
		MODULATE_ALPHA:
			statement = "ALPHA*=sg_fog_keep;"
		MODULATE_RGBA:
			statement = "ALBEDO*=sg_fog_keep;ALPHA*=sg_fog_keep;"
		_:
			return ""
	var keep := treatment != EQUAL
	# The later edit first, so the first edit's offsets still hold.
	var tail := ByteOutput.fragment_tail()
	var end: int = fragment["end"]
	var at := end
	var before := code.substr(0, end).strip_edges(false, true)
	if not tail.is_empty() and before.ends_with(tail):
		at = before.length() - tail.length()
	var result := code.substr(0, at) + statement + code.substr(at)
	var vertex_statement := VERTEX_STATEMENT + (KEEP_STATEMENT if keep else "")
	var vertex := _function_body(result, "vertex")
	if vertex.is_empty():
		var head: int = _function_body(result, "fragment")["start"]
		result = result.substr(0, head) + "void vertex(){" + vertex_statement + "}\n" + result.substr(head)
	else:
		result = result.substr(0, int(vertex["end"])) + vertex_statement + result.substr(int(vertex["end"]))
	return _insert_declarations(result, DECLARATIONS.replace("SG_UNIT", _number(unit_scale)) + (KEEP_DECLARATION if keep else TEXEL_DECLARATIONS))


## A fog shader's own surface: RB_FogPass alone, depth-tested as FP_LE, blended
## `GLS_SRCBLEND_SRC_ALPHA | GLS_DSTBLEND_ONE_MINUS_SRC_ALPHA`, front-sided unless its
## shader says otherwise.
static func face_material(fog: Dictionary, cull: String, unit_scale: float) -> ShaderMaterial:
	var code := "shader_type spatial;\nrender_mode unshaded, %s, blend_mix, depth_draw_never;\n" % VertexLighting.cull_render_mode(cull)
	code += ByteOutput.declarations()
	code += DECLARATIONS.replace("SG_UNIT", _number(unit_scale)) + TEXEL_DECLARATIONS
	code += "void vertex(){" + VERTEX_STATEMENT + "}\n"
	code += "void fragment(){ALBEDO=sg_fog_colour;ALPHA=sg_fog_density(sg_fog_st);" + ByteOutput.fragment_tail() + "}\n"
	if not _shader_cache.has(code):
		var shader := Shader.new()
		shader.code = code
		_shader_cache[code] = shader
	var material := ShaderMaterial.new()
	material.shader = _shader_cache[code]
	material.render_priority = FACE_RENDER_PRIORITY
	material.set_meta("sg_recipe", "fog_face")
	_apply(material, fog)
	return material


static func _apply(material: ShaderMaterial, fog: Dictionary) -> void:
	material.set_shader_parameter("sg_fog_surface", fog["surface"])
	material.set_shader_parameter("sg_fog_scale", fog["tc_scale"])
	material.set_shader_parameter("sg_fog_eye_always", 0.0 if bool(fog["has_surface"]) else 1.0)
	material.set_shader_parameter("sg_fog_colour", fog["colour"])


## `{start, open, end}` with `end` at the closing brace. Empty when the function is absent
## or unbalanced.
static func _function_body(code: String, name: String) -> Dictionary:
	var pattern := RegEx.new()
	pattern.compile("void\\s+%s\\s*\\(\\s*\\)\\s*\\{" % name)
	var found := pattern.search(code)
	if found == null:
		return {}
	var depth := 1
	var at := found.get_end()
	while at < code.length():
		var character := code[at]
		if character == "{":
			depth += 1
		elif character == "}":
			depth -= 1
			if depth == 0:
				return {"start": found.get_start(), "open": found.get_end() - 1, "end": at}
		at += 1
	return {}


## Before whichever of vertex() and fragment() comes first, past the shader's own declarations.
static func _insert_declarations(code: String, declarations: String) -> String:
	var first := code.length()
	for name: String in ["vertex", "fragment"]:
		var body := _function_body(code, name)
		if not body.is_empty():
			first = mini(first, int(body["start"]))
	return code.substr(0, first) + declarations + code.substr(first)


static func _number(value: float) -> String:
	var text := String.num(value, 9)
	return text if "." in text else text + ".0"
