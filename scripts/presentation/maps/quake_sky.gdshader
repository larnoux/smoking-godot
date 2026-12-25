// Quake 3 sky: the outer cube plus the shader's own cloud stages.
// Face order and axes follow Smokin' Guns 1.1 code/renderer/tr_shader.c
// ParseSkyParms and tr_sky.c MakeSkyVec; the cloud layer follows tr_sky.c
// R_InitSkyTexCoords, FillCloudBox and FillCloudySkySide, drawn by
// RB_StageIteratorSky through RB_StageIteratorGeneric (tr_shade.c).
// Those source files are GPL-2.0-or-later; private asset images are loaded
// separately and are not distributed with this shader.
shader_type sky;

#include "res://scripts/presentation/maps/byte_output.gdshaderinc"

// map_sky.gd sets it from map_byte_output.gd's `enabled`.
uniform bool byte_output = false;

// On Compatibility, source_color sampling, sky output and blending stay in the 8-bit
// stored space the original blends in, so the stage equations apply to colours as sampled.
// The faces clamp to their edges: ParseSkyParms loads the outer box with GL_CLAMP_TO_EDGE,
// and repeating blends each face's border with the opposite one along every cube edge.
uniform sampler2D face_rt : source_color, filter_linear, repeat_disable;
uniform sampler2D face_bk : source_color, filter_linear, repeat_disable;
uniform sampler2D face_lf : source_color, filter_linear, repeat_disable;
uniform sampler2D face_ft : source_color, filter_linear, repeat_disable;
uniform sampler2D face_up : source_color, filter_linear, repeat_disable;
uniform sampler2D face_dn : source_color, filter_linear, repeat_disable;

// Cloud stages (map_sky.gd fills these from the shader's own stages). A stage's
// texture coordinates are `cloud_scale * st + cloud_offset`, which is what its
// tcMod scale/scroll sequence reduces to at the current shader time.
uniform int cloud_count = 0;
uniform float cloud_height = 512.0;
uniform sampler2D cloud_texture_0 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D cloud_texture_1 : source_color, filter_linear_mipmap, repeat_enable;
uniform vec2 cloud_scale_0 = vec2(1.0);
uniform vec2 cloud_scale_1 = vec2(1.0);
uniform vec2 cloud_offset_0 = vec2(0.0);
uniform vec2 cloud_offset_1 = vec2(0.0);
// Blend factors, map_sky.gd BLEND_FACTORS order. Default GL_ONE GL_ZERO: a stage
// without blendFunc draws opaque.
uniform int cloud_source_0 = 1;
uniform int cloud_source_1 = 1;
uniform int cloud_destination_0 = 0;
uniform int cloud_destination_1 = 0;

// tr_sky.c: SKY_SUBDIVISIONS 8, and R_InitSkyTexCoords' radiusWorld.
const float HALF_SKY_SUBDIVISIONS = 4.0;
const float RADIUS_WORLD = 4096.0;

vec2 source_uv(vec2 st) {
	// MakeSkyVec flips t, and Godot's imported image has the same row order.
	// DrawSkyBox samples the whole face (sky_min 0, sky_max 1); the 1/256 inset is the
	// cloud layer's.
	return clamp(vec2((st.x + 1.0) * 0.5, (1.0 - st.y) * 0.5), 0.0, 1.0);
}

// The tr_sky.c face (0 +x, 1 -x, 2 +y, 3 -y, 4 +z, 5 -z) a source direction
// falls on, and its MakeSkyVec (s, t) in [-1, 1].
int sky_face(vec3 q, out vec2 st) {
	vec3 a = abs(q);
	if (a.x >= a.y && a.x >= a.z) {
		if (q.x >= 0.0) {
			st = vec2(-q.y, q.z) / a.x;
			return 0;
		}
		st = vec2(q.y, q.z) / a.x;
		return 1;
	}
	if (a.y >= a.z) {
		if (q.y >= 0.0) {
			st = vec2(q.x, q.z) / a.y;
			return 2;
		}
		st = vec2(-q.x, q.z) / a.y;
		return 3;
	}
	if (q.z >= 0.0) {
		st = vec2(-q.y, -q.x) / a.z;
		return 4;
	}
	st = vec2(-q.y, q.x) / a.z;
	return 5;
}

// tr_sky.c MakeSkyVec, st_to_vec, for a unit box.
vec3 make_sky_vec(float s, float t, int axis) {
	if (axis == 0) return vec3(1.0, -s, t);
	if (axis == 1) return vec3(-1.0, s, t);
	if (axis == 2) return vec3(s, 1.0, t);
	if (axis == 3) return vec3(-s, -1.0, t);
	if (axis == 4) return vec3(-t, -s, 1.0);
	return vec3(t, -s, -1.0);
}

// tr_sky.c R_InitSkyTexCoords for one grid vertex: where the ray meets a sphere of
// radius radiusWorld + cloudheight centred radiusWorld below the eye, as the arc
// cosines of that point's direction from the centre. The ray's length cancels out.
vec2 cloud_vertex(int axis, float grid_s, float grid_t) {
	vec3 sky_vec = make_sky_vec(grid_s / HALF_SKY_SUBDIVISIONS - 1.0, grid_t / HALF_SKY_SUBDIVISIONS - 1.0, axis);
	float r = RADIUS_WORLD;
	float h = cloud_height;
	float xy2 = sky_vec.x * sky_vec.x + sky_vec.y * sky_vec.y;
	float z2 = sky_vec.z * sky_vec.z;
	float p = (1.0 / (2.0 * dot(sky_vec, sky_vec))) * (-2.0 * sky_vec.z * r
		+ 2.0 * sqrt(z2 * r * r + (xy2 + z2) * (2.0 * r * h + h * h)));
	vec3 v = normalize(sky_vec * p + vec3(0.0, 0.0, r));
	return vec2(acos(clamp(v.x, -1.0, 1.0)), acos(clamp(v.y, -1.0, 1.0)));
}

// FillCloudySkySide draws each face as an 8x8 grid, two triangles per cell split
// along (s, t+1)-(s+1, t). Interpolating affinely per triangle here reproduces the
// original's coordinates exactly, grid kinks included.
vec2 cloud_st(int axis, vec2 st) {
	vec2 grid = clamp((st + 1.0) * HALF_SKY_SUBDIVISIONS, 0.0, 2.0 * HALF_SKY_SUBDIVISIONS);
	vec2 cell = min(floor(grid), vec2(2.0 * HALF_SKY_SUBDIVISIONS - 1.0));
	vec2 f = grid - cell;
	vec2 v10 = cloud_vertex(axis, cell.x + 1.0, cell.y);
	vec2 v01 = cloud_vertex(axis, cell.x, cell.y + 1.0);
	if (f.x + f.y <= 1.0) {
		vec2 v00 = cloud_vertex(axis, cell.x, cell.y);
		return v00 + f.x * (v10 - v00) + f.y * (v01 - v00);
	}
	vec2 v11 = cloud_vertex(axis, cell.x + 1.0, cell.y + 1.0);
	return v11 + (1.0 - f.x) * (v01 - v11) + (1.0 - f.y) * (v10 - v11);
}

vec3 blend_factor(int factor, vec4 source, vec3 destination) {
	if (factor == 0) return vec3(0.0);
	if (factor == 1) return vec3(1.0);
	if (factor == 2) return vec3(source.a);
	if (factor == 3) return vec3(1.0 - source.a);
	if (factor == 4) return destination;
	if (factor == 5) return vec3(1.0) - destination;
	if (factor == 6) return source.rgb;
	if (factor == 7) return vec3(1.0) - source.rgb;
	// GL_DST_ALPHA / GL_ONE_MINUS_DST_ALPHA: the sky box leaves alpha at 1.
	if (factor == 8) return vec3(1.0);
	return vec3(0.0);
}

// Each stage blends into an 8-bit framebuffer, so the result clamps after every one.
vec3 blend_stage(vec3 destination, vec4 source, int source_factor, int destination_factor) {
	return clamp(source.rgb * blend_factor(source_factor, source, destination)
		+ destination * blend_factor(destination_factor, source, destination), 0.0, 1.0);
}

void sky() {
	// The BSP reader maps Quake (x,y,z) to Godot (-x,z,y).
	vec3 q = vec3(-EYEDIR.x, EYEDIR.z, EYEDIR.y);
	vec2 st;
	int axis = sky_face(q, st);
	vec3 color;
	if (axis == 0) {
		color = texture(face_rt, source_uv(st)).rgb;
	} else if (axis == 1) {
		color = texture(face_lf, source_uv(st)).rgb;
	} else if (axis == 2) {
		color = texture(face_bk, source_uv(st)).rgb;
	} else if (axis == 3) {
		color = texture(face_ft, source_uv(st)).rgb;
	} else if (axis == 4) {
		color = texture(face_up, source_uv(st)).rgb;
	} else {
		color = texture(face_dn, source_uv(st)).rgb;
	}
	// FillCloudBox never draws the bottom face ("still don't want to draw the bottom,
	// even if fullClouds"); every other face is drawn whole.
	if (cloud_count > 0 && axis != 5) {
		vec2 base = cloud_st(axis, st);
		// rgbGen identityLighting is tr.identityLight, 1 in the windowed captures.
		color = blend_stage(color, texture(cloud_texture_0, base * cloud_scale_0 + cloud_offset_0), cloud_source_0, cloud_destination_0);
		if (cloud_count > 1) {
			color = blend_stage(color, texture(cloud_texture_1, base * cloud_scale_1 + cloud_offset_1), cloud_source_1, cloud_destination_1);
		}
	}
	// The stages blend on the colours as sampled; only the final value goes through
	// the byte-exact output, as the original's blended bytes reach its framebuffer.
	COLOR = byte_output ? sg_byte_output(color) : color;
}
