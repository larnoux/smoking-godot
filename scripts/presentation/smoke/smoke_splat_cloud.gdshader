shader_type spatial;
// Decode pack_instance exactly. Integrate each ray from the eye even inside a splat
// so alpha blending gives the same transmittance in any draw order.
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
#include "res://scripts/presentation/maps/byte_output.gdshaderinc"
#include "res://scripts/presentation/smoke/smoke_common.gdshaderinc"


uniform sampler2D table_tex : filter_nearest, repeat_disable;
uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform int splats = 32;
uniform int rows = 128;
uniform float t_end = 10.0;
uniform float tail_s = 2.0;
uniform float now_s = 0.0;
uniform float handover_from = 1.5;
uniform float handover_len = 0.5;
uniform float drop_s = 0.5;
// Must drift as the wind part of smoke_jet.gd `drift`.
uniform vec3 wind = vec3(0.0);
uniform float wind_tau = 1.0;
uniform float cut_tau = 0.002;
uniform float far_distance = 4000.0;
uniform bool byte_exact = true;
// In a splat buffer: green the distance along the ray over depth_range, red its square, blue the splat's own spread
// (1 / sqrt(a)) over spread_range. The second moment alone cancels badly for one cloud's spread.
uniform bool depth_moments = false;
// The moments take every channel, so a second instance writes the shot's light in red.
instance uniform bool light_pass = false;
uniform float depth_range = 32.0;
uniform float spread_range = 8.0;
uniform vec3 smoke_color = vec3(0.86, 0.85, 0.82);
// noise_cell in metres; noise_aniso 0 gives world cells, 1 cells in sigmas; noise_churn in cells per second.
uniform float noise_size = 32.0;
uniform float noise_cell = 0.12;
uniform float noise_aniso = 0.5;
uniform float noise_gain = 0.5;
uniform float noise_contrast = 2.0;
uniform float noise_churn = 0.15;
uniform vec4 noise_ages = vec4(0.0, 2.0, 5.0, 10.0);
uniform vec4 lump_amp = vec4(0.15, 0.4, 0.6, 0.7);
uniform vec4 window_amp = vec4(0.0);
uniform vec4 gain = vec4(1.0);
uniform float window_lo = 0.0;
uniform float window_hi = 0.0001;
// 1: every instance a full-screen quad at alpha 0.02; 2: the computed quads at alpha 0.3.
uniform int debug_mode = 0;

varying flat vec3 v_c;
varying flat vec3 v_e0;
varying flat vec3 v_e1;
varying flat vec3 v_e2;
varying flat vec3 v_s;
varying flat vec4 v_p;   // x: the column factor m / ((2 pi)^(3/2) s1 s2 s3) (0: nothing), y: age, z: seed, w: the shot's light

float by_age(vec4 values, float age) {
	if (age <= noise_ages.y) {
		return mix(values.x, values.y, clamp((age - noise_ages.x) / max(noise_ages.y - noise_ages.x, 1.0e-4), 0.0, 1.0));
	}
	if (age <= noise_ages.z) {
		return mix(values.y, values.z, (age - noise_ages.y) / max(noise_ages.z - noise_ages.y, 1.0e-4));
	}
	return mix(values.z, values.w, clamp((age - noise_ages.z) / max(noise_ages.w - noise_ages.z, 1.0e-4), 0.0, 1.0));
}

vec4 table_at(int col, int row) {
	return texelFetch(table_tex, ivec2(col, row), 0);
}

mat3 rot_of(vec4 q) {
	q = normalize(q);
	float x = q.x, y = q.y, z = q.z, w = q.w;
	return mat3(vec3(1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y + z * w), 2.0 * (x * z - y * w)),
			vec3(2.0 * (x * y - z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z + x * w)),
			vec3(2.0 * (x * z + y * w), 2.0 * (y * z - x * w), 1.0 - 2.0 * (x * x + y * y)));
}

// A macro because POSITION exists only in vertex().
#define COLLAPSE POSITION = vec4(2.0, 2.0, 2.0, 1.0); v_p = vec4(0.0)

void vertex() {
	vec3 packed = MODEL_MATRIX[0].xyz;
	int code = int(packed.z + 0.5);
	int flags = code & 7;
	float light = 1.0 - float(code >> 3) / 255.0;
	bool late = (flags & 1) != 0;
	float mirror = (flags & 2) != 0 ? -1.0 : 1.0;
	int splat = int(INSTANCE_CUSTOM.x + 0.5);
	int row_base = int(INSTANCE_CUSTOM.y + 0.5);
	float shot_mass = packed.y;
	float age = now_s - packed.x;
	float life = 1.0;
	if (age > t_end) {
		life = 1.0 - (age - t_end) / max(tail_s, 1.0e-4);
	}
	if (late) {
		float from = INSTANCE_CUSTOM.z > 0.25 ? INSTANCE_CUSTOM.z - 1.0 : handover_from;
		life *= handover_len > 0.0 ? smoothstep(from, from + handover_len, age) : step(from, age);
	}
	if (INSTANCE_CUSTOM.w > 0.0) {
		life *= 1.0 - smoothstep(INSTANCE_CUSTOM.w, INSTANCE_CUSTOM.w + max(drop_s, 1.0e-4), age);
	}
	if (debug_mode >= 3) {
		POSITION = vec4(VERTEX.xy, 0.5, 1.0);
		v_p = vec4(debug_mode == 3 ? 1.0 : shot_mass, age, 0.0, light);
	} else if (age <= 0.0 || life <= 0.0) {
		COLLAPSE;
	} else {
		float f = sqrt(clamp(age, 0.0, t_end) / t_end) * float(rows - 1);
		int r0 = min(int(floor(f)), rows - 1);
		int r1 = min(r0 + 1, rows - 1);
		float u = f - float(r0);
		int col = splat * 3;
		vec4 a0 = mix(table_at(col, row_base + r0), table_at(col, row_base + r1), u);
		vec4 q0 = table_at(col + 1, row_base + r0);
		vec4 q1 = table_at(col + 1, row_base + r1);
		vec4 qa = normalize(mix(q0, dot(q0, q1) < 0.0 ? -q1 : q1, u));
		vec3 s = max(mix(table_at(col + 2, row_base + r0).xyz, table_at(col + 2, row_base + r1).xyz, u), vec3(0.005));
		vec4 place = mix(table_at(splats * 3, row_base + r0), table_at(splats * 3, row_base + r1), u);
		float mass = a0.w * place.w * shot_mass * life;
		vec3 fy = MODEL_MATRIX[1].xyz;
		vec3 fz = MODEL_MATRIX[2].xyz;
		mat3 model = mat3(mirror * cross(fy, fz), fy, fz);
		vec3 centre_world = MODEL_MATRIX[3].xyz + model * a0.xyz + place.xyz;
		if ((flags & 4) == 0) {
			centre_world += wind * (age - wind_tau * (1.0 - exp(-age / max(wind_tau, 1.0e-4))));
		}
		mat3 vm = mat3(VIEW_MATRIX[0].xyz, VIEW_MATRIX[1].xyz, VIEW_MATRIX[2].xyz) * model;
		mat3 R = rot_of(qa);
		vec3 e0 = normalize(vm * R[0]);
		vec3 e1 = normalize(vm * R[1]);
		vec3 e2 = normalize(vm * R[2]);
		vec3 c = (VIEW_MATRIX * vec4(centre_world, 1.0)).xyz;
		v_c = c;
		v_e0 = e0;
		v_e1 = e1;
		v_e2 = e2;
		v_s = s;
		float norm = mass / (15.7496099 * s.x * s.y * s.z);
		v_p = vec4(norm, age, fract(float(splat) * 0.61803399 + float(row_base) * 0.1234567), light);
		// k: where the largest column depth, along the longest axis, falls to cut_tau.
		float smax = max(s.x, max(s.y, s.z));
		float peak = mass / (6.28318531 * (s.x * s.y * s.z / smax));
		float k2 = clamp(2.0 * log(max(peak / cut_tau, 1.0)), 1.0, 16.0);
		if (debug_mode >= 5) {
			POSITION = vec4(VERTEX.xy, 0.5, 1.0);
			float probe = debug_mode == 5 ? a0.w : (debug_mode == 6 ? place.w : (debug_mode == 7 ? s.x : peak - cut_tau));
			v_p = vec4(probe, age, 0.0, light);
		} else if (mass <= 0.0 || peak < cut_tau) {
			COLLAPSE;
		} else {
			// The ellipsoid (p - c)^T Sigma^-1 (p - c) <= k2 in view space; K = k2 Sigma.
			mat3 K = k2 * (s.x * s.x * outerProduct(e0, e0) + s.y * s.y * outerProduct(e1, e1) + s.z * s.z * outerProduct(e2, e2));
			vec3 qc = vec3(dot(e0, c) / s.x, dot(e1, c) / s.y, dot(e2, c) / s.z);
			bool inside = dot(qc, qc) < k2 * 1.05;
			float z_reach = c.z + sqrt(K[2][2]);
			vec2 lo = vec2(-1.0);
			vec2 hi = vec2(1.0);
			if (!inside && z_reach < -0.05) {
				// planes x + s z = 0 (and y + s z = 0) tangent to the ellipsoid: (K22 - cz^2) s^2 + 2 (K02 - cx cz) s + K00 - cx^2 = 0
				bool ok = true;
				vec2 sl[2];
				for (int axis = 0; axis < 2; axis++) {
					float ca = axis == 0 ? c.x : c.y;
					float qa2 = K[2][2] - c.z * c.z;
					float qb = K[2][axis] - ca * c.z;
					float qcc = K[axis][axis] - ca * ca;
					float disc = qb * qb - qa2 * qcc;
					if (disc < 0.0 || abs(qa2) < 1.0e-8) {
						ok = false;
						sl[axis] = vec2(0.0);
					} else {
						float r = sqrt(disc);
						float s1 = (-qb - r) / qa2;
						float s2 = (-qb + r) / qa2;
						sl[axis] = vec2(min(s1, s2), max(s1, s2));
					}
				}
				if (ok) {
					// ndc x = P00 x / (-z) + P20 z / (-z) = P00 s' - P20, with s' = x / (-z) = s (the plane x + s z = 0)
					// min and max: the projection may flip y (a render target in Compatibility)
					vec2 p0 = vec2(PROJECTION_MATRIX[0][0] * sl[0].x - PROJECTION_MATRIX[2][0], PROJECTION_MATRIX[1][1] * sl[1].x - PROJECTION_MATRIX[2][1]);
					vec2 p1 = vec2(PROJECTION_MATRIX[0][0] * sl[0].y - PROJECTION_MATRIX[2][0], PROJECTION_MATRIX[1][1] * sl[1].y - PROJECTION_MATRIX[2][1]);
					lo = min(p0, p1);
					hi = max(p0, p1);
					vec2 pad = 0.01 * (hi - lo) + 0.002;
					lo -= pad;
					hi += pad;
					lo = max(lo, vec2(-1.0));
					hi = min(hi, vec2(1.0));
				}
			}
			if (any(greaterThanEqual(lo, hi))) {
				COLLAPSE;
			} else {
				vec2 corner = VERTEX.xy * 0.5 + 0.5;
				POSITION = vec4(mix(lo, hi, corner), 0.5, 1.0);
				if (debug_mode == 1) {
					POSITION = vec4(VERTEX.xy, 0.5, 1.0);
				}
			}
		}
	}
}

float fbm(vec3 p) {
	float n = texture(noise_tex, p / noise_size).r;
	float n2 = texture(noise_tex, (p * 2.03 + vec3(17.1, 5.3, 9.7)) / noise_size).r;
	float n3 = texture(noise_tex, (p * 4.11 + vec3(41.7, 23.9, 2.1)) / noise_size).r;
	float g2 = noise_gain;
	float g3 = noise_gain * noise_gain;
	float v = (n + g2 * n2 + g3 * n3) / (1.0 + g2 + g3);
	return clamp((v - 0.5) * noise_contrast, -1.0, 1.0);
}

void fragment() {
	if (v_p.x <= 0.0 && debug_mode == 0) {
		discard;
	}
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
	vec4 near_point = INV_PROJECTION_MATRIX * vec4(ndc, ndc_near, 1.0);
	vec3 d = normalize(near_point.xyz / near_point.w);
	float t_far = far_distance;
	if (!is_sky) {
		vec4 scene_point = INV_PROJECTION_MATRIX * vec4(ndc, ndc_z, 1.0);
		t_far = min(length(scene_point.xyz / scene_point.w), far_distance);
	}
	vec3 ad = vec3(dot(v_e0, d) / v_s.x, dot(v_e1, d) / v_s.y, dot(v_e2, d) / v_s.z);
	vec3 ac = vec3(dot(v_e0, v_c) / v_s.x, dot(v_e1, v_c) / v_s.y, dot(v_e2, v_c) / v_s.z);
	float a = max(dot(ad, ad), 1.0e-12);
	float b = dot(ad, ac);
	float c0 = dot(ac, ac);
	float t_star = b / a;
	float d2 = max(c0 - b * t_star, 0.0);
	float g = exp(-0.5 * d2);
	float h = sqrt(0.5 * a);
	float along = 0.5 * (erf_approx(h * (t_far - t_star)) - erf_approx(-h * t_star));
	float tau = v_p.x * g * sqrt(6.28318531 / a) * along;
	// At the ray's closest approach, cells stretched as the splat is.
	float tc = clamp(t_star, 0.0, t_far);
	vec3 local = ad * tc - ac;                      // in sigmas
	vec3 metres = local * v_s;
	float s_mean = (v_s.x + v_s.y + v_s.z) / 3.0;
	vec3 cell = noise_cell * pow(v_s / s_mean, vec3(noise_aniso));
	float age = v_p.y;
	vec3 np = metres / cell + vec3(v_p.z * 91.7, v_p.z * 37.3, v_p.z * 13.1) + vec3(0.0, 0.0, age * noise_churn);
	float nz = fbm(np);
	float shaped = tau * smoothstep(window_lo, window_hi, g * (1.0 + by_age(window_amp, age) * nz))
			* max(1.0 + by_age(lump_amp, age) * nz, 0.0) * by_age(gain, age);
	float alpha = 1.0 - exp(-shaped);
	if (debug_mode > 0) {
		alpha = debug_mode == 2 ? 0.3 : (v_p.x > 0.0 ? 0.02 : 0.0);
	}
	if (alpha < 0.0005) {
		discard;
	}
	vec3 colour = smoke_color * mix(1.0, 0.8, smoothstep(0.3, 3.0, shaped)) * v_p.w;
	if (light_pass) {
		colour = vec3(v_p.w);
	} else if (depth_moments) {
		// The mean of the truncated normal on [0, t_far], so a splat reaching behind the camera is not put at the lens.
		float sig = inversesqrt(a);
		float phi_near = exp(-0.5 * a * t_star * t_star);
		float phi_far = exp(-0.5 * a * (t_far - t_star) * (t_far - t_star));
		float t_mean = clamp(t_star + sig * 0.39894228 * (phi_near - phi_far) / max(along, 1.0e-6), 0.0, t_far);
		float zn = clamp(t_mean / depth_range, 0.0, 1.0);
		float sn = clamp(inversesqrt(a) / spread_range, 0.0, 1.0);
		// The composite rebuilds the colour from the alpha.
		colour = vec3(zn * zn, zn, sn);
	}
	ALBEDO = byte_exact ? sg_byte_output(colour) : colour;
	ALPHA = alpha;
}
