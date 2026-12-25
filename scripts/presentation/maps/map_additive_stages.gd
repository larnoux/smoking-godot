# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived waveform and animMap timing: SG 1.1, code/renderer/tr_shade_calc.c
# (RB_CalcWaveColor, table lookups) and tr_shader.c (ParseStage animMap). Copyright
# 1999-2005 Id Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version
# 2 or later; without warranty.
extends RefCounted
## Composites an authored stack of purely additive stages (`blendFunc GL_ONE GL_ONE`),
## which the original draws as their sum over whatever is already on screen. Each stage
## may be an `animMap` sequence and may be scaled by an `rgbGen wave`.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const MapBundleFormat = preload("res://scripts/adapters/maps/map_bundle_format.gd")
const DeformStages = preload("res://scripts/presentation/maps/map_deform_stages.gd")
const MAX_STAGES := 4

## One Shader per distinct generated source, so the driver compiles each program once.
static var _shader_cache: Dictionary = {}

## Q3 waveforms over one period, keyed by the shader keyword.
const WAVE_BODIES := {
	"sawtooth": "return fract(t);",
	"inversesawtooth": "return 1.0 - fract(t);",
	"sin": "return sin(t * 6.28318530718);",
	"square": "return fract(t) < 0.5 ? 1.0 : -1.0;",
	"triangle": "float f = fract(t); return f < 0.5 ? f * 2.0 : (1.0 - f) * 2.0;",
}


## Null when this is not an additive stack that can be composited: the caller keeps its
## own path.
static func build(resolver: RefCounted, stages: Array) -> ShaderMaterial:
	if not is_additive_stack(stages):
		return null
	var layers: Array[Texture2DArray] = []
	var counts: Array[int] = []
	var rates: Array[float] = []
	for raw_stage: Variant in stages:
		var stage := raw_stage as Dictionary
		var frames := _frame_names(stage)
		var array := _texture_array(resolver, frames)
		if array == null:
			return null
		layers.append(array)
		counts.append(array.get_layers())
		# A non-positive rate holds frame 0.
		rates.append(float(stage.get("frame_rate", 0.0)))
	var material := ShaderMaterial.new()
	material.shader = _shader(stages)
	for index in range(layers.size()):
		material.set_shader_parameter("stage_%d_frames" % index, layers[index])
		material.set_shader_parameter("stage_%d_count" % index, counts[index])
		material.set_shader_parameter("stage_%d_rate" % index, rates[index])
	material.set_meta("sg_recipe", "additive_stack")
	material.set_meta("sg_stage_count", stages.size())
	DeformStages.remember(material)
	return material


## An environment-mapped stage belongs to the environment-glass recipe instead.
static func is_additive_stack(stages: Array) -> bool:
	if stages.is_empty() or stages.size() > MAX_STAGES:
		return false
	for raw_stage: Variant in stages:
		var stage := raw_stage as Dictionary
		if bool(stage.get("environment", false)):
			return false
		if not bool(stage.get("additive", false)):
			return false
		if _frame_names(stage).is_empty():
			return false
	return true


## The value an `rgbGen wave` multiplies its stage by at time `seconds`.
static func wave_value(generator: Dictionary, seconds: float) -> float:
	if str(generator.get("mode", "")) != "wave":
		return 1.0
	var base := float(generator.get("base", 0.0))
	var amplitude := float(generator.get("amplitude", 1.0))
	var t := float(generator.get("phase", 0.0)) + seconds * float(generator.get("frequency", 0.0))
	var fraction: float = fposmod(t, 1.0)
	var shape := 0.0
	match str(generator.get("wave", "")):
		"sawtooth": shape = fraction
		"inversesawtooth": shape = 1.0 - fraction
		"sin": shape = sin(t * TAU)
		"square": shape = 1.0 if fraction < 0.5 else -1.0
		"triangle": shape = fraction * 2.0 if fraction < 0.5 else (1.0 - fraction) * 2.0
		_: return 1.0
	return base + amplitude * shape


static func _frame_names(stage: Dictionary) -> Array:
	var frames := stage.get("frames", []) as Array
	return frames if not frames.is_empty() else (stage.get("maps", []) as Array)


## One Texture2DArray per stage, so an eight-frame flame costs one sampler. Frames that
## disagree about size or format are converted to the first one's, since an array
## demands they match.
static func _texture_array(resolver: RefCounted, frames: Array) -> Texture2DArray:
	var images: Array[Image] = []
	var width := 0
	var height := 0
	var format := Image.FORMAT_RGBA8
	for raw_name: Variant in frames:
		var texture := resolver.call("texture_for_stage", str(raw_name)) as Texture2D
		if texture == null:
			continue
		var image := texture.get_image()
		if image == null or image.is_empty():
			continue
		if images.is_empty():
			width = image.get_width()
			height = image.get_height()
			format = image.get_format()
		else:
			if image.get_format() != format:
				image.convert(format)
			if image.get_width() != width or image.get_height() != height:
				image.resize(width, height, Image.INTERPOLATE_BILINEAR)
		images.append(image)
	if images.is_empty():
		return null
	var array := Texture2DArray.new()
	if array.create_from_images(images) != OK:
		return null
	# The headless dummy renderer answers `get_layer_data` with nothing, so the bundle
	# format saves these images instead of the array.
	array.set_meta(MapBundleFormat.LAYER_FRAMES_META, images)
	return array


static func _shader(stages: Array) -> Shader:
	var uniforms: Array[String] = []
	var sums: Array[String] = []
	var waves: Array[String] = []
	for index in range(stages.size()):
		var stage := stages[index] as Dictionary
		uniforms.append("uniform sampler2DArray stage_%d_frames : source_color, filter_linear_mipmap, repeat_enable;" % index)
		uniforms.append("uniform int stage_%d_count = 1;" % index)
		uniforms.append("uniform float stage_%d_rate = 0.0;" % index)
		var generator := stage.get("rgb_gen", {}) as Dictionary
		waves.append(_wave_function(index, generator))
		sums.append("\ttotal += texture(stage_%d_frames, vec3(UV, stage_frame(stage_%d_count, stage_%d_rate))).rgb * stage_%d_wave();" % [index, index, index, index])
	var code := """shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;
%s%s
%s// tr_shader.c holds an animMap on frame `int(time * fps) %% frames`; a
// non-positive rate is a still image and stays on frame 0.
float stage_frame(int count, float rate) {
	if (count <= 1 || rate <= 0.0) { return 0.0; }
	return float(int(stage_time() * rate) %% count);
}
%s
void fragment() {
	vec3 total = vec3(0.0);
%s
	ALBEDO = total;
	%s
}
""" % [
		ByteOutput.declarations(),
		"\n".join(uniforms),
		DeformStages.CLOCK_CODE,
		"\n".join(waves),
		"\n".join(sums),
		ByteOutput.fragment_tail(),
	]
	if not _shader_cache.has(code):
		var shader := Shader.new()
		shader.code = code
		_shader_cache[code] = shader
	return _shader_cache[code]


static func _wave_function(index: int, generator: Dictionary) -> String:
	var name := "stage_%d_wave" % index
	if str(generator.get("mode", "")) != "wave":
		# An rgbGen this does not model draws the stage unscaled.
		return "float %s() { return 1.0; }" % name
	var body: String = str(WAVE_BODIES.get(str(generator.get("wave", "")), ""))
	if body.is_empty():
		return "float %s() { return 1.0; }" % name
	return "float %s_shape(float t) { %s }\nfloat %s() { return %f + %f * %s_shape(%f + stage_time() * %f); }" % [
		name, body, name,
		float(generator.get("base", 0.0)), float(generator.get("amplitude", 1.0)), name,
		float(generator.get("phase", 0.0)), float(generator.get("frequency", 0.0)),
	]
