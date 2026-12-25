# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived stage defaults: SG 1.1, code/renderer/tr_shader.c (ParseStage's
# CGEN_BAD default, FinishShader's lightmap binding) and tr_image.c (R_SetColorMappings).
# Copyright 1999-2005 Id Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL
# version 2 or later; without warranty.
extends RefCounted
## Recognises the two authored lamp recipes.
##
## Lit base plus glow (`sg_glass/glass_lamp`, `glass_boclamp`, `sg_wood2/wood_window*_glow`):
## `$lightmap`, the texture with `blendFunc filter`, a glow with `blendFunc add`. The
## original draws `texture * lightmap + glow`.
## Unlit single stage (`sg_sfx/lwhite`, `sg_other/lampion*`): one opaque stage and no
## lightmap stage. A stage with no `rgbGen` and no blend gets `CGEN_IDENTITY_LIGHTING`
## (ParseStage) and no lightmap is bound, so the original draws the image at `identityLight`.

## `1 / (1 << overbrightBits)`; R_SetColorMappings forces `overbrightBits` to 0 in a window.
const IDENTITY_LIGHT := 1.0
## More overlay samplers than this and the surface keeps its other path.
const MAX_OVERLAYS := 2
## Identity and identityLight are the same at identityLight 1. Any other `rgbGen` (wave,
## vertex, entity) is not modelled here, so such a shader keeps its other path.
const IDENTITY_RGB_GENS := ["", "identity", "identitylighting"]


## The image names to add over a lightmap-modulated base, in stage order, or empty
## when `stages` is not exactly "base, then additive overlays drawn after the lightmap".
static func overlay_maps(stages: Array, has_lightmap_stage: bool) -> Array[String]:
	var result: Array[String] = []
	if not has_lightmap_stage or stages.size() < 2 or stages.size() > MAX_OVERLAYS + 1:
		return result
	if not _is_plain_base(stages[0] as Dictionary):
		return result
	for index in range(1, stages.size()):
		var stage := stages[index] as Dictionary
		if not bool(stage.get("additive", false)) or not bool(stage.get("after_lightmap", false)):
			result.clear()
			return result
		if not _uses_base_coordinates(stage) or not _identity_colour(stage):
			result.clear()
			return result
		var maps := stage.get("maps", []) as Array
		var frames := stage.get("frames", []) as Array
		if maps.is_empty() or frames.size() > 1:
			result.clear()
			return result
		result.append(str(maps[0]))
	return result


## True when the original draws this shader's one stage as the plain image, with no
## lightmap or vertex light.
static func is_unlit(stages: Array, has_lightmap_stage: bool) -> bool:
	if has_lightmap_stage or stages.size() != 1:
		return false
	var stage := stages[0] as Dictionary
	if bool(stage.get("blend", false)) or bool(stage.get("alpha_func", false)):
		return false
	return _uses_base_coordinates(stage) and _identity_colour(stage) \
		and not (stage.get("maps", []) as Array).is_empty()


## An opaque stage or a `filter` over the lightmap.
static func _is_plain_base(stage: Dictionary) -> bool:
	if bool(stage.get("blend", false)) or bool(stage.get("alpha_func", false)):
		return false
	return _uses_base_coordinates(stage) and _identity_colour(stage) \
		and not (stage.get("maps", []) as Array).is_empty()


static func _uses_base_coordinates(stage: Dictionary) -> bool:
	return not bool(stage.get("environment", false)) \
		and (stage.get("tc_mods", []) as Array).is_empty() \
		and (stage.get("tc_vector", []) as Array).is_empty()


static func _identity_colour(stage: Dictionary) -> bool:
	var generator := stage.get("rgb_gen", {}) as Dictionary
	return IDENTITY_RGB_GENS.has(str(generator.get("mode", "")))
