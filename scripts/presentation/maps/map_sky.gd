## Resolve a map's own authored skybox declaration into a Godot sky.
##
## The original declares its sky as `skyparms <outerbox> <cloudheight> <innerbox>` on
## a sky-flagged shader, and draws that shader's stages as a cloud layer over the box.
## This is the map-agnostic form, for a loader that cannot know a map's sky shader in
## advance; Canyon keeps its own pinned loader in `canyon_sky.gd`.
extends RefCounted

const SHADER = preload("res://scripts/presentation/maps/quake_sky.gdshader")
const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const FACES: Array[String] = ["rt", "bk", "lf", "ft", "up", "dn"]
const FALLBACK_COLOR := Color("94b5d3")
## Cloud stages the sky shader composites. No shipped sky declares more than one.
const MAX_CLOUD_STAGES := 2
## Blend factor names in the order quake_sky.gdshader's `blend_factor` numbers them.
const BLEND_FACTORS: Array[String] = ["gl_zero", "gl_one", "gl_src_alpha", "gl_one_minus_src_alpha", "gl_dst_color", "gl_one_minus_dst_color", "gl_src_color", "gl_one_minus_src_color", "gl_dst_alpha", "gl_one_minus_dst_alpha"]
## What a cloud stage may use and still be drawn exactly. Identity and identityLighting
## are the same at identityLight 1, its value in a window.
const RGB_GENS: Array[String] = ["", "identity", "identitylighting"]
const ALPHA_GENS: Array[String] = ["", "identity"]
const TC_GENS: Array[String] = ["", "base", "texture"]
const TC_MODS: Array[String] = ["scale", "scroll"]
const CLOUD_META := "map_sky_cloud_tc_mods"


## First candidate shader that declares a source skybox, or "" when none does.
static func resolve(resolver: Object, candidates: PackedStringArray) -> String:
	if resolver == null or not resolver.has_method("sky_box_for"):
		return ""
	for name: String in candidates:
		var sky_box := str(resolver.call("sky_box_for", name))
		if not sky_box.is_empty() and sky_box != "-":
			return name
	return ""


## A missing face leaves the flat fallback colour and returns why. A cloud stage that
## cannot be drawn exactly is left out and named in the status; the rest is drawn.
static func configure(target: Environment, resolver: Object, shader_name: String) -> String:
	if target == null:
		return "map_sky_environment_missing"
	target.background_mode = Environment.BG_COLOR
	target.background_color = FALLBACK_COLOR
	target.sky = null
	if resolver == null or not resolver.has_method("sky_box_for") or not resolver.has_method("texture_for_stage"):
		return "map_sky_resolver_missing"
	if shader_name.is_empty():
		return "map_sky_shader_missing"
	var sky_box := str(resolver.call("sky_box_for", shader_name))
	if sky_box.is_empty() or sky_box == "-":
		return "map_sky_shader_undeclared:%s" % shader_name
	var textures: Dictionary = {}
	for face: String in FACES:
		var texture := resolver.call("texture_for_stage", "%s_%s" % [sky_box, face]) as Texture2D
		if texture == null:
			return "map_sky_face_missing:%s:%s" % [sky_box, face]
		textures[face] = texture
	var material := ShaderMaterial.new()
	material.shader = SHADER
	for face: String in FACES:
		material.set_shader_parameter("face_" + face, textures[face])
	material.set_shader_parameter("byte_output", ByteOutput.enabled)
	var status := _configure_clouds(material, resolver, shader_name)
	var sky := Sky.new()
	sky.sky_material = material
	target.sky = sky
	target.background_mode = Environment.BG_SKY
	return status


## Poses the cloud stages at `seconds` of shader time, `backEnd.refdef.floatTime`
## (cg.time / 1000; a sky shader has no timeOffset). Recomputed here because tcMod scroll
## wraps its offset to [0, 1) itself (tr_shade_calc.c RB_CalcScrollTexCoords).
static func set_time(target: Environment, seconds: float) -> void:
	if target == null or target.sky == null:
		return
	var material := target.sky.sky_material as ShaderMaterial
	if material == null or not material.has_meta(CLOUD_META):
		return
	var stages: Array = material.get_meta(CLOUD_META)
	for index: int in stages.size():
		var transform := stage_transform(stages[index] as Array, seconds)
		material.set_shader_parameter("cloud_scale_%d" % index, transform[0])
		material.set_shader_parameter("cloud_offset_%d" % index, transform[1])


## `[scale, offset]` so that st' = st * scale + offset. tr_shade.c ComputeTexCoords
## applies the tcMods in authored order: scale multiplies what came before, scroll adds
## speed * time with its whole part dropped.
static func stage_transform(tc_mods: Array, seconds: float) -> Array:
	var scale := Vector2.ONE
	var offset := Vector2.ZERO
	for tc_mod: Dictionary in tc_mods:
		var values: Array = tc_mod.get("values", [])
		var amount := Vector2(str(values[0]).to_float(), str(values[1]).to_float()) if values.size() >= 2 else Vector2.ZERO
		match str(tc_mod.get("mode", "")):
			"scale":
				scale *= amount
				offset *= amount
			"scroll":
				var shift := amount * seconds
				offset += shift - shift.floor()
	return [scale, offset]


## tr_sky.c RB_StageIteratorSky: after the box, R_BuildCloudData tessellates the cloud
## dome when cloudHeight is non-zero, and RB_StageIteratorGeneric draws every stage of
## the sky shader over it with that stage's own blendFunc and tcMods.
static func _configure_clouds(material: ShaderMaterial, resolver: Object, shader_name: String) -> String:
	material.set_shader_parameter("cloud_count", 0)
	if not resolver.has_method("passes_for") or not resolver.has_method("sky_cloud_height_for"):
		return ""
	var height := float(resolver.call("sky_cloud_height_for", shader_name))
	if height <= 0.0:
		return ""
	var drawn: Array = []
	var problems: PackedStringArray = PackedStringArray()
	var passes: Array = resolver.call("passes_for", shader_name)
	for index: int in passes.size():
		var stage := passes[index] as Dictionary
		var reason := _unsupported_reason(stage)
		var texture: Texture2D = null
		if reason.is_empty():
			var image := str((stage.get("maps", []) as Array)[0])
			texture = resolver.call("texture_for_stage", image) as Texture2D
			if texture == null:
				reason = "image_missing:%s" % image
		if reason.is_empty() and drawn.size() >= MAX_CLOUD_STAGES:
			reason = "too_many_stages"
		if not reason.is_empty():
			problems.append("%d:%s" % [index, reason])
			continue
		var slot := drawn.size()
		var blend_func: Array = stage.get("blend_func", [])
		var source := "gl_one" if blend_func.size() < 2 else str(blend_func[0])
		var destination := "gl_zero" if blend_func.size() < 2 else str(blend_func[1])
		material.set_shader_parameter("cloud_texture_%d" % slot, texture)
		material.set_shader_parameter("cloud_source_%d" % slot, BLEND_FACTORS.find(source))
		material.set_shader_parameter("cloud_destination_%d" % slot, BLEND_FACTORS.find(destination))
		drawn.append((stage.get("tc_mods", []) as Array).duplicate(true))
	material.set_shader_parameter("cloud_count", drawn.size())
	material.set_shader_parameter("cloud_height", height)
	material.set_meta(CLOUD_META, drawn)
	for slot: int in drawn.size():
		var transform := stage_transform(drawn[slot] as Array, 0.0)
		material.set_shader_parameter("cloud_scale_%d" % slot, transform[0])
		material.set_shader_parameter("cloud_offset_%d" % slot, transform[1])
	if problems.is_empty():
		return ""
	return "map_sky_cloud_stage_skipped:%s:%s" % [shader_name, ",".join(problems)]


static func _unsupported_reason(stage: Dictionary) -> String:
	if bool(stage.get("lightmap", false)):
		return "lightmap"
	var maps: Array = stage.get("maps", [])
	if maps.is_empty():
		return "no_image"
	if not (stage.get("frames", []) as Array).is_empty():
		return "animmap"
	var rgb_gen := str((stage.get("rgb_gen", {}) as Dictionary).get("mode", ""))
	if rgb_gen not in RGB_GENS:
		return "rgbgen_%s" % rgb_gen
	var alpha_gen := str((stage.get("alpha_gen", {}) as Dictionary).get("mode", ""))
	if alpha_gen not in ALPHA_GENS:
		return "alphagen_%s" % alpha_gen
	if str(stage.get("tc_gen", "")) not in TC_GENS:
		return "tcgen_%s" % stage.get("tc_gen", "")
	if not str(stage.get("alpha_func_mode", "")).is_empty():
		return "alphafunc"
	for tc_mod: Dictionary in stage.get("tc_mods", []):
		if str(tc_mod.get("mode", "")) not in TC_MODS:
			return "tcmod_%s" % tc_mod.get("mode", "")
	var blend_func: Array = stage.get("blend_func", [])
	for factor: Variant in blend_func:
		if str(factor) not in BLEND_FACTORS:
			return "blend_%s" % factor
	return ""
