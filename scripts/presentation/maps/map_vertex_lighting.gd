extends RefCounted
## Face culling and colour source for single-texture surfaces, decided per shader as the
## original does rather than per material class.

## As tr_backend.c GL_Cull applies it. The default CT_FRONT_SIDED is `cull_back`: the
## opaque world maps the original's front face to Godot's that way.
static func cull_render_mode(cull: String) -> String:
	match cull:
		"none":
			return "cull_disabled"
		"back":
			return "cull_front"
	return "cull_back"


## `identityLight`, which CGEN_IDENTITY_LIGHTING fills a colour with: 1 in a window, where
## R_SetColorMappings (tr_image.c) forces overbrightBits 0.
const IDENTITY_LIGHT := 1.0
## `blendFunc filter`, the multiply a `$lightmap` stage is written with.
const FILTER_BLEND: Array[String] = ["gl_dst_color", "gl_zero"]


## The constant colour a surface the BSP gives no lightmap is drawn with, or null when
## it takes its vertex colours (any shape not accounted for here).
## With a `$lightmap` stage, ParseStage binds it to `tr.whiteImage` when
## `shader.lightmapIndex < 0` (tr_shader.c:628-637), so the surface is its texture times
## the stages' colour generators, not its vertex colours.
static func constant_color(resolver: RefCounted, name: String) -> Variant:
	if not resolver.has_method("representative_rgb_gen"):
		return null
	if not bool(resolver.call("has_lightmap_stage", name)):
		return _generator_colour(resolver.call("representative_rgb_gen", name) as Dictionary, false)
	if not resolver.has_method("passes_for"):
		return null
	var passes: Array = resolver.call("passes_for", name) as Array
	if passes.size() < 2 or bool((passes[0] as Dictionary).get("lightmap", false)):
		return null
	var first := passes[0] as Dictionary
	if not _is_opaque(first):
		return null
	var colour: Variant = _generator_colour(first.get("rgb_gen", {}) as Dictionary, true)
	if colour == null:
		return null
	var result: Color = colour
	for index: int in range(1, passes.size()):
		var stage := passes[index] as Dictionary
		var contribution: Variant = _lightmap_stage_colour(first, stage)
		if contribution == null:
			return null
		result *= contribution as Color
	return Color(result.r, result.g, result.b)


## What one white `$lightmap` stage multiplies the surface by, or null when the stage
## is not a plain `blendFunc filter` lightmap pass. When tr_shader.c CollapseMultitexture
## folds the two stages into one pass, stage 0's colours apply once and this one drops out.
static func _lightmap_stage_colour(first: Dictionary, stage: Dictionary) -> Variant:
	if not bool(stage.get("lightmap", false)):
		return null
	var blend: Array = stage.get("blend_func", [])
	if blend.size() != 2 or str(blend[0]).to_lower() != FILTER_BLEND[0] or str(blend[1]).to_lower() != FILTER_BLEND[1]:
		return null
	var own: Variant = _generator_colour(stage.get("rgb_gen", {}) as Dictionary, true)
	if own == null:
		return null
	if _collapses(first, stage):
		return Color.WHITE
	return own


## The state outside the blend bits must match (GLS_DEPTHMASK_TRUE is masked out of the
## test), and so must the colour generator. An unrecognised generator has already
## returned null before this is asked.
static func _collapses(first: Dictionary, stage: Dictionary) -> bool:
	if str(first.get("alpha_func_mode", "")).to_lower() != str(stage.get("alpha_func_mode", "")).to_lower():
		return false
	if str(first.get("depth_func", "")).to_lower() != str(stage.get("depth_func", "")).to_lower():
		return false
	var a := first.get("rgb_gen", {}) as Dictionary
	var b := stage.get("rgb_gen", {}) as Dictionary
	return _generator_mode(a) == _generator_mode(b)


## A stage the original draws unblended: no `blendFunc`, or `GL_ONE GL_ZERO`, which
## ParseStage turns back into no blending at all (tr_shader.c:1059-1066).
static func _is_opaque(stage: Dictionary) -> bool:
	var blend: Array = stage.get("blend_func", [])
	if blend.is_empty():
		return true
	if blend.size() != 2:
		return false
	return str(blend[0]).to_lower() == "gl_one" and str(blend[1]).to_lower() == "gl_zero"


## A stage that names no generator gets CGEN_IDENTITY_LIGHTING (tr_shader.c:1044-1055).
static func _generator_mode(rgb_gen: Dictionary) -> String:
	var mode := str(rgb_gen.get("mode", "")).to_lower()
	return "identitylighting" if mode.is_empty() else mode


## The flat colour a colour generator fills a stage with, or null when it is not flat.
## `allow_identity` is false for a shader without a lightmap stage: without `rgbGen const`
## it keeps its vertex colours.
static func _generator_colour(rgb_gen: Dictionary, allow_identity: bool) -> Variant:
	match _generator_mode(rgb_gen):
		"const":
			var components: Array = rgb_gen.get("color", [])
			if components.size() < 3:
				return null
			var bytes: Array[float] = []
			for component: Variant in components.slice(0, 3):
				# ParseStage stores `255 * value` in a byte, truncating toward zero.
				bytes.append(float(clampi(int(255.0 * float(component)), 0, 255)) / 255.0)
			return Color(bytes[0], bytes[1], bytes[2])
		"identity":
			return Color.WHITE if allow_identity else null
		"identitylighting":
			return Color(IDENTITY_LIGHT, IDENTITY_LIGHT, IDENTITY_LIGHT) if allow_identity else null
	return null
