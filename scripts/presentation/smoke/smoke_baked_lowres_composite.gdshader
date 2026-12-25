shader_type spatial;
// Restore occlusion at full resolution because the low-resolution buffer has no geometry.
// Split optical depth uniformly inside the volume box and by Gaussian weight in puffs.
render_mode unshaded, blend_premul_alpha, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
#include "res://scripts/presentation/maps/byte_output.gdshaderinc"
#include "res://scripts/presentation/smoke/smoke_box_screen.gdshaderinc"
#include "res://scripts/presentation/smoke/smoke_common.gdshaderinc"

const int MAX_PUFFS = 96;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D lowres_tex : filter_linear, repeat_disable;
uniform bool box_on = false;
uniform vec3 shot_origin = vec3(0.0);
uniform mat3 shot_basis = mat3(1.0);
// The union of the two frames' boxes (shot frame, m): smoke_baked_pass_view.gd pair_lo, pair_size.
uniform vec3 box_lo = vec3(-1.0);
uniform vec3 box_size = vec3(2.0);
uniform float far_distance = 4000.0;
uniform bool byte_exact = true;
uniform bool depth_cut = true;
// As the pass has them: puff_pos xyz centre, w sigma; puff_aux x mass.
uniform vec4 puff_pos[MAX_PUFFS];
uniform vec4 puff_aux[MAX_PUFFS];
uniform int puff_count = 0;
uniform float cover_sigmas = 3.0;
// Four bilinear taps, a 3x3 tent that cancels the march's gradient noise. It blurs the smoke layer before occlusion, so
// it cannot spread smoke over a nearer edge.
uniform bool lowres_blur = false;

// Every vertex finds the same.
varying flat vec2 puff_range;

void vertex() {
	vec4 low_high = vec4(1.0e9, 1.0e9, -1.0e9, -1.0e9);
	bool fullscreen = false;
	bool any = false;
	vec2 range = vec2(1.0e9, -1.0e9);
	if (box_on) {
		// Cut in front of the eye: a corner behind it does not make the box the whole screen.
		any = true;
		if (smoke_box_on_screen(box_lo, box_size, shot_origin, shot_basis, VIEW_MATRIX, PROJECTION_MATRIX, INV_VIEW_MATRIX[3].xyz,
				0.02, low_high)) {
			fullscreen = true;
		}
	}
	// Must place the puffs as smoke_baked_pass.gdshader `vertex` does.
	for (int i = 0; i < MAX_PUFFS; i++) {
		if (i >= puff_count) {
			break;
		}
		vec4 pp = puff_pos[i];
		float radius = cover_sigmas * max(pp.w, 0.001);
		vec3 c = (VIEW_MATRIX * vec4(pp.xyz, 1.0)).xyz;
		float d = length(c);
		range = vec2(min(range.x, d - radius), max(range.y, d + radius));
		if (c.z - radius > 0.0) {
			continue;
		}
		any = true;
		if (fullscreen || d < radius * 1.25 + 0.25) {
			fullscreen = true;
			continue;
		}
		vec3 dir = c / d;
		vec3 side = cross(vec3(0.0, 1.0, 0.0), dir);
		side = length(side) < 0.0001 ? vec3(1.0, 0.0, 0.0) : normalize(side);
		vec3 up = cross(dir, side);
		float half_size = 1.03 * radius * d / sqrt(d * d - radius * radius);
		for (int k = 0; k < 4; k++) {
			float sx = (k & 1) == 0 ? -1.0 : 1.0;
			float sy = (k & 2) == 0 ? -1.0 : 1.0;
			vec4 clip = PROJECTION_MATRIX * vec4(c + (side * sx + up * sy) * half_size, 1.0);
			if (clip.w <= 0.0001) {
				fullscreen = true;
			} else {
				vec2 ndc = clip.xy / clip.w;
				low_high = vec4(min(low_high.xy, ndc), max(low_high.zw, ndc));
			}
		}
	}
	puff_range = range;
	if (!any) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	} else if (fullscreen) {
		POSITION = vec4(VERTEX.xy, 0.5, 1.0);
	} else {
		vec2 low = clamp(low_high.xy, vec2(-1.0), vec2(1.0));
		vec2 high = clamp(low_high.zw, vec2(-1.0), vec2(1.0));
		POSITION = vec4(mix(low, high, VERTEX.xy * 0.5 + 0.5), 0.5, 1.0);
	}
}

// The share of the puffs' noiseless optical depth on the ray in front of t_end; 1 where no puff reaches the ray. Each
// puff's weight is its optical depth on the ray, mass / sigma^2 times the Gaussian of the ray's distance (2 pi cancels).
float puffs_in_front(vec3 o, vec3 d, float t_end) {
	float front = 0.0;
	float whole = 0.0;
	for (int i = 0; i < MAX_PUFFS; i++) {
		if (i >= puff_count) {
			break;
		}
		vec4 pp = puff_pos[i];
		float sigma = max(pp.w, 0.001);
		float reach = cover_sigmas * sigma;
		vec3 w = pp.xyz - o;
		float s = dot(w, d);
		if (s + reach < 0.0) {
			continue;
		}
		float d2 = dot(w, w) - s * s;
		if (d2 > reach * reach) {
			continue;
		}
		float inv = 1.0 / (sigma * 1.41421356);
		float g = puff_aux[i].x * exp(-max(d2, 0.0) / (2.0 * sigma * sigma)) / (sigma * sigma);
		float behind = erf_approx(-s * inv);
		front += g * max(erf_approx((t_end - s) * inv) - behind, 0.0);
		whole += g * (1.0 - behind);
	}
	return whole > 1.0e-12 ? clamp(front / whole, 0.0, 1.0) : 1.0;
}

void fragment() {
	vec4 s = texture(lowres_tex, SCREEN_UV);
	if (lowres_blur) {
		vec2 px = 0.5 / vec2(textureSize(lowres_tex, 0));
		s = 0.25 * (texture(lowres_tex, SCREEN_UV + vec2(-px.x, -px.y)) + texture(lowres_tex, SCREEN_UV + vec2(px.x, -px.y))
				+ texture(lowres_tex, SCREEN_UV + vec2(-px.x, px.y)) + texture(lowres_tex, SCREEN_UV + vec2(px.x, px.y)));
	}
	if (s.a < 0.5 / 255.0) {
		discard;
	}
	vec3 premul = s.rgb;
	float a = s.a;
	if (depth_cut) {
		float depth = texture(depth_texture, SCREEN_UV).x;
		vec2 ndc = SCREEN_UV * 2.0 - 1.0;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		float ndc_z = depth * 2.0 - 1.0;
		float ndc_near = -1.0;
		bool is_sky = depth >= 0.99999;
#else
		float ndc_z = depth;
		float ndc_near = 1.0;
		bool is_sky = depth <= 0.00001;
#endif
		if (!is_sky) {
			vec4 near_point = INV_PROJECTION_MATRIX * vec4(ndc, ndc_near, 1.0);
			vec3 ray = normalize(near_point.xyz / near_point.w);
			vec4 scene_point = INV_PROJECTION_MATRIX * vec4(ndc, ndc_z, 1.0);
			float t_end = min(length(scene_point.xyz / scene_point.w), far_distance);
			vec3 eye = INV_VIEW_MATRIX[3].xyz;
			vec3 dir = normalize((INV_VIEW_MATRIX * vec4(ray, 0.0)).xyz);
			float kept = 1.0;
			bool through_box = false;
			if (box_on) {
				vec3 o = transpose(shot_basis) * (eye - shot_origin);
				vec3 d = transpose(shot_basis) * dir;
				vec3 inv = 1.0 / (sign(d + vec3(1.0e-9)) * max(abs(d), vec3(1.0e-6)));
				vec3 t0 = (box_lo - o) * inv;
				vec3 t1 = (box_lo + box_size - o) * inv;
				vec3 tmin = min(t0, t1);
				vec3 tmax = max(t0, t1);
				float t_lo = max(max(max(tmin.x, tmin.y), tmin.z), 0.0);
				float t_hi = min(min(tmax.x, tmax.y), tmax.z);
				through_box = t_hi > t_lo;
				if (through_box && t_end < t_hi) {
					kept = clamp((t_end - t_lo) / max(t_hi - t_lo, 1.0e-4), 0.0, 1.0);
				}
			}
			if (puff_count > 0 && t_end < puff_range.y) {
				float share = t_end <= puff_range.x ? 0.0 : puffs_in_front(eye, dir, t_end);
				// The volume and the puffs are one cloud around a shot: keep the smaller share.
				kept = through_box ? min(kept, share) : share;
			}
			if (kept <= 0.0) {
				discard;
			}
			if (kept < 1.0) {
				// alpha = 1 - exp(-tau): keeping a share of tau is 1 - (1 - a)^kept; the colour per unit alpha stays.
				float a_kept = 1.0 - pow(max(1.0 - a, 1.0e-6), kept);
				premul *= a_kept / max(a, 1.0e-6);
				a = a_kept;
			}
		}
	}
	ALBEDO = byte_exact ? sg_byte_output(premul) : premul;
	ALPHA = a;
}
