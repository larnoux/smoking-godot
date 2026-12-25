shader_type spatial;
// Read alpha-weighted distance moments from green and red and local spread from blue.
// Include spread between splats or dense smoke behind walls can erase foreground smoke.
render_mode unshaded, blend_premul_alpha, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
#include "res://scripts/presentation/maps/byte_output.gdshaderinc"

uniform sampler2D lowres_tex : filter_linear, repeat_disable;
uniform sampler2D light_tex : filter_linear, repeat_disable;
uniform float shot_light = 1.0;
uniform bool light_mixed = false;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform bool byte_exact = true;
uniform bool occlusion = true;
uniform float depth_range = 32.0;
uniform float spread_range = 8.0;
uniform float far_distance = 4000.0;
uniform vec3 smoke_color = vec3(0.86, 0.85, 0.82);
// Metres: an 8-bit second moment cannot hold less.
uniform float min_spread = 0.15;
// m^2 of spread between splats taken as rounding and ignored, so one cloud's own depth stays cut sharply.
uniform float between_floor = 1.0;

void vertex() {
	POSITION = vec4(VERTEX.xy, 0.5, 1.0);
}

float erf_approx(float x) {
	// Abramowitz-Stegun 7.1.26
	float t = 1.0 / (1.0 + 0.3275911 * abs(x));
	float y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-x * x);
	return sign(x) * y;
}

void fragment() {
	vec4 s = texture(lowres_tex, SCREEN_UV);
	if (s.a < 0.5 / 255.0) {
		discard;
	}
	float a = s.a;
	// Shaded as smoke_splat_cloud.gdshader shades a splat, from the pixel's whole optical depth.
	float r = smoke_color.r * mix(1.0, 0.8, smoothstep(0.3, 3.0, -log(max(1.0 - a, 1.0e-6)))) * a;
	if (occlusion) {
		float depth = texture(depth_texture, SCREEN_UV).x;
		vec2 ndc = SCREEN_UV * 2.0 - 1.0;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		float ndc_z = depth * 2.0 - 1.0;
		bool is_sky = depth >= 0.99999;
#else
		float ndc_z = depth;
		bool is_sky = depth <= 0.00001;
#endif
		if (!is_sky) {
			vec4 p = INV_PROJECTION_MATRIX * vec4(ndc, ndc_z, 1.0);
			float surface = min(length(p.xyz / p.w), far_distance);
			float m1 = s.g / a;
			float mean = m1 * depth_range;
			float within = max(s.b / a * spread_range, min_spread);
			// m^2: smoke on both sides of a surface makes one wide Gaussian, not a narrow one past it that cuts both.
			float between = max((s.r / a - m1 * m1) * depth_range * depth_range - between_floor, 0.0);
			float spread = sqrt(within * within + between);
			float kept = 0.5 * (1.0 + erf_approx((surface - mean) / (spread * 1.41421356)));
			if (kept <= 0.001) {
				discard;
			}
			// alpha = 1 - exp(-tau): keeping a share of tau is 1 - (1 - a)^kept.
			float a_kept = 1.0 - pow(max(1.0 - a, 1.0e-6), kept);
			r *= a_kept / max(a, 1.0e-6);
			a = a_kept;
		}
	}
	float light = shot_light;
	if (light_mixed) {
		vec4 l = texture(light_tex, SCREEN_UV);
		light = l.a > 0.5 / 255.0 ? clamp(l.r / l.a, 0.0, 1.0) : shot_light;
	}
	r *= light;
	vec3 premul = vec3(r, r * smoke_color.g / smoke_color.r, r * smoke_color.b / smoke_color.r);
	ALBEDO = byte_exact ? sg_byte_output(premul) : premul;
	ALPHA = a;
}
