# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from Smokin' Guns 1.1 (633725a6276cf2ab1be878d37fde0c953e79668a): gfx.shader,
# cg_marks.c.
# Copyright (C) 1999-2005 Id Software, Inc.; 2005-2012 Smokin' Guns. GPL version 2 or later,
# WITHOUT ANY WARRANTY.
extends RefCounted
## The scorch a blast or a burning pool leaves: the surface multiplied by one minus the mark's
## colour. `tint` is the source's light factor, 1 in full light. The mark must not fade: alpha
## does nothing in the source's blend, so it stays at full strength until its time is up.

const SHADER_CODE := """
shader_type spatial;
render_mode unshaded, blend_mul, cull_back, depth_draw_never;
uniform sampler2D mark_texture : source_color, repeat_disable, filter_linear_mipmap;
uniform float tint = 1.0;
void fragment() {
	vec3 burn = texture(mark_texture, UV).rgb * tint;
	ALBEDO = vec3(1.0) - burn;
}
"""

static var _shader: Shader = null


static func make(texture: Texture2D, tint: float = 1.0) -> ShaderMaterial:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = SHADER_CODE
	var material := ShaderMaterial.new()
	material.shader = _shader
	material.set_shader_parameter("mark_texture", texture)
	material.set_shader_parameter("tint", tint)
	return material
