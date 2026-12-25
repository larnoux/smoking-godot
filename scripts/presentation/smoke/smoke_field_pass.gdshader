shader_type spatial;
// Sum optical depths over intersected puff segments before shading the pixel once.
// Sample one continuous noise field along the ray across all puffs so boundaries do
// not follow individual seeds or widths.
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
#include "res://scripts/presentation/maps/byte_output.gdshaderinc"
#include "res://scripts/presentation/smoke/smoke_common.gdshaderinc"

const int MAX_PUFFS = 96;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
// xyz centre (world), w sigma.
uniform vec4 puff_pos[MAX_PUFFS];
// x mass, y seed01, z ambient light rgb packed as r + 256 g + 65536 b (bytes), w unused.
uniform vec4 puff_aux[MAX_PUFFS];
uniform int puff_count = 0;
uniform vec3 smoke_color = vec3(0.86, 0.85, 0.82);
uniform float noise_strength = 0.45;
uniform float shading = 0.25;
uniform bool dither_on = true;
uniform float cover_sigmas = 3.0;
uniform float far_distance = 4000.0;
uniform bool byte_exact = true;
uniform float drift_speed = 0.12;
// Looks, each off at its default. erosion eats holes out of thin smoke only; curl_speed warps that noise over time.
// hidden_floor keeps the alpha at least the model's where the model says hidden (tau >= 1.386, transmittance <= 0.25).
// lighting shades a pseudo-normal against sun_dir, with a rim on thin backlit smoke.
uniform float erosion = 0.0;
uniform float erosion_scale = 1.0;
uniform float curl_speed = 0.0;
uniform float hidden_floor = 0.0;
uniform float lighting = 0.0;
uniform vec3 sun_dir = vec3(0.35, 0.8, 0.5);
uniform float rim_strength = 0.6;
uniform float lit_bumps = 0.35;
uniform float lit_contrast = 1.0;
uniform float lit_normal = 0.7;
uniform float erosion_contrast = 7.0;
uniform float erosion_holes = 0.5;
uniform vec2 erosion_mult = vec2(0.08, 1.5);
uniform float edge_sharp = 0.0;
// Metres.
uniform float noise_wavelength_big = 3.0;
uniform float noise_wavelength_small = 1.1;

float value_noise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	float c000 = hash31(i);
	float c100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float c010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float c110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float c001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float c101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float c011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float c111 = hash31(i + vec3(1.0, 1.0, 1.0));
	return mix(mix(mix(c000, c100, f.x), mix(c010, c110, f.x), f.y),
			mix(mix(c001, c101, f.x), mix(c011, c111, f.x), f.y), f.z);
}

// Two world-space scales, roughly mean zero, clamped to -1..1.
float billow_noise(vec3 p) {
	float big = value_noise(p / noise_wavelength_big);
	float small_scale = value_noise(p / noise_wavelength_small + 17.1);
	float n = big * 0.65 + small_scale * 0.35;
	return clamp((n - 0.5) * 7.0, -1.0, 1.0);
}

// Roughly 0.5 on average.
float erosion_fbm(vec3 p) {
	float a = value_noise(p / (1.8 * erosion_scale));
	float b = value_noise(p / (0.8 * erosion_scale) + 11.3);
	float c = value_noise(p / (0.35 * erosion_scale) + 27.9);
	return a * 0.5 + b * 0.3 + c * 0.2;
}

// A smooth displacement of up to about a third of a metre that changes over time.
vec3 curl_warp(vec3 p) {
	float t = TIME * curl_speed;
	vec3 q = p * 0.6;
	vec3 w = vec3(value_noise(q + vec3(t, 0.0, 0.0)), value_noise(q + vec3(17.0, t, 3.0)), value_noise(q + vec3(5.0, 9.0, t)));
	return (w - 0.5) * 0.7;
}

void vertex() {
	vec4 low_high = vec4(1.0e9, 1.0e9, -1.0e9, -1.0e9);
	bool fullscreen = false;
	bool has_puff = false;
	for (int i = 0; i < MAX_PUFFS; i++) {
		if (i >= puff_count) {
			break;
		}
		vec4 pp = puff_pos[i];
		float radius = cover_sigmas * max(pp.w, 0.001);
		vec3 c = (VIEW_MATRIX * vec4(pp.xyz, 1.0)).xyz;
		float d = length(c);
		if (c.z - radius > 0.0) {
			continue;
		}
		has_puff = true;
		if (d < radius * 1.25 + 0.25) {
			fullscreen = true;
			break;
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
	if (!has_puff) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	} else if (fullscreen) {
		POSITION = vec4(VERTEX.xy, 0.5, 1.0);
	} else {
		vec2 low = clamp(low_high.xy, vec2(-1.0), vec2(1.0));
		vec2 high = clamp(low_high.zw, vec2(-1.0), vec2(1.0));
		POSITION = vec4(mix(low, high, VERTEX.xy * 0.5 + 0.5), 0.5, 1.0);
	}
}

void fragment() {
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
	vec3 ray = normalize(near_point.xyz / near_point.w);
	float t_end = far_distance;
	if (!is_sky) {
		vec4 scene_point = INV_PROJECTION_MATRIX * vec4(ndc, ndc_z, 1.0);
		t_end = min(length(scene_point.xyz / scene_point.w), far_distance);
	}
	vec3 origin = INV_VIEW_MATRIX[3].xyz;
	vec3 dir = normalize((INV_VIEW_MATRIX * vec4(ray, 0.0)).xyz);

	float tau_total = 0.0;
	float weighted_s = 0.0;
	float weighted_s2 = 0.0;
	float weighted_sigma2 = 0.0;
	float weighted_centre_y = 0.0;
	vec3 weighted_light = vec3(0.0);
	vec3 weighted_out = vec3(0.0);
	for (int i = 0; i < MAX_PUFFS; i++) {
		if (i >= puff_count) {
			break;
		}
		vec4 pp = puff_pos[i];
		float sigma = max(pp.w, 0.001);
		float reach = cover_sigmas * sigma;
		vec3 w = pp.xyz - origin;
		float s = dot(w, dir);
		if (s + reach < 0.0 || s - reach > t_end) {
			continue;
		}
		float d2 = dot(w, w) - s * s;
		if (d2 > reach * reach) {
			continue;
		}
		float inv = 1.0 / (sigma * 1.41421356);
		float along = 0.5 * (erf_approx((t_end - s) * inv) - erf_approx(-s * inv));
		float tau = puff_aux[i].x / (6.28318531 * sigma * sigma) * exp(-max(d2, 0.0) / (2.0 * sigma * sigma)) * along;
		tau_total += tau;
		if (lighting > 0.0) {
			// Outward from the puff centre, in sigmas: minus the gradient of this puff's tau.
			weighted_out += tau * (dir * s - w) / sigma;
		}
		float sc = clamp(s, 0.0, t_end);
		weighted_s += tau * sc;
		weighted_s2 += tau * sc * sc;
		weighted_sigma2 += tau * sigma * sigma;
		weighted_centre_y += tau * pp.y;
		weighted_light += tau * unpack_light(puff_aux[i].z);
	}
	if (tau_total < 0.0005) {
		discard;
	}
	float inv_total = 1.0 / tau_total;
	float mean_s = weighted_s * inv_total;
	float mean_sigma = sqrt(weighted_sigma2 * inv_total);
	float spread = sqrt(max(weighted_s2 * inv_total - mean_s * mean_s, 0.0) + weighted_sigma2 * inv_total);
	float tau_final = tau_total;
	if (noise_strength > 0.0) {
		// Four slices across the smoke on this ray, jittered per pixel so they do not band.
		float jitter_slice = fract(52.9829189 * fract(dot(FRAGCOORD.xy + vec2(17.0, 31.0), vec2(0.06711056, 0.00583715))));
		vec3 drift = vec3(0.0, TIME * drift_speed, 0.0);
		float sum = 0.0;
		for (int k = 0; k < 4; k++) {
			float z = (float(k) - 1.5 + (jitter_slice - 0.5)) * 0.8;
			float sk = clamp(mean_s + spread * z, 0.0, t_end);
			sum += billow_noise(origin + dir * sk + drift);
		}
		tau_final *= max(1.0 + noise_strength * 0.25 * sum, 0.0);
	}
	vec3 warp = vec3(0.0);
	if (curl_speed > 0.0) {
		warp = curl_warp(origin + dir * mean_s);
	}
	float edge_weight = 1.0 - smoothstep(0.7, 1.7, tau_total);
	// Four slices, not one sample at the mean distance, which draws whorls where the mean jumps between puffs.
	float nc = 0.5;
	bool eroding = erosion > 0.0 && edge_weight > 0.0;
	if (eroding || lighting > 0.0) {
		vec3 drift = vec3(0.0, TIME * drift_speed * 1.5, 0.0);
		float jitter_slice = fract(52.9829189 * fract(dot(FRAGCOORD.xy + vec2(53.0, 7.0), vec2(0.06711056, 0.00583715))));
		float sum = 0.0;
		for (int k = 0; k < 4; k++) {
			float z = (float(k) - 1.5 + (jitter_slice - 0.5)) * 0.8;
			float sk = clamp(mean_s + spread * z, 0.0, t_end);
			sum += erosion_fbm(origin + dir * sk + warp + drift);
		}
		// The average of fbm samples hugs 0.5: stretch it over 0..1.
		nc = clamp((sum * 0.25 - 0.5) * erosion_contrast + 0.5, 0.0, 1.0);
	}
	if (eroding) {
		float w = erosion * edge_weight;
		// Thin smoke varies by an order of magnitude with the noise; the thinnest parts are cut out.
		tau_final *= mix(1.0, mix(erosion_mult.x, erosion_mult.y, nc), w);
		tau_final = max(tau_final - w * erosion_holes * (1.0 - nc), 0.0);
	}
	float alpha = 1.0 - exp(-tau_final);
	if (edge_sharp > 0.0) {
		// Cuts the faint skirt away; never raises alpha.
		alpha *= mix(1.0, smoothstep(0.03, 0.4, alpha), edge_sharp);
	}
	if (hidden_floor > 0.0) {
		float model_alpha = 1.0 - exp(-tau_total);
		float held = smoothstep(0.9, 1.386, tau_total);
		alpha = mix(alpha, max(alpha, model_alpha), held);
	}
	vec3 colour = smoke_color * (weighted_light * inv_total);
	if (shading > 0.0) {
		// Thick lines of sight read slightly greyer, and the underside of the cloud darker.
		float thick = smoothstep(0.5, 6.0, tau_total);
		float mean_y = origin.y + dir.y * mean_s;
		float height = clamp((mean_y - weighted_centre_y * inv_total) / (2.0 * max(mean_sigma, 0.001)), -1.0, 1.0);
		float under = clamp(0.5 - 0.5 * height, 0.0, 1.0);
		colour *= 1.0 - shading * (0.28 * thick + 0.22 * under);
	}
	if (lighting > 0.0) {
		vec3 sun = normalize(sun_dir);
		vec3 outward = weighted_out * inv_total;
		vec3 normal = normalize(outward * lit_normal - dir * 1.0 + vec3(0.0, 0.05, 0.0));
		float lit = clamp(dot(normal, sun) * 0.5 + 0.5, 0.0, 1.0);
		// The billows: dense lobes catch the light, the hollows between them are darker.
		float presence = 1.0 - exp(-tau_total);
		lit = clamp(lit + (nc - 0.5) * lit_bumps * presence, 0.0, 1.0);
		lit = smoothstep(0.1, 0.9, lit);
		float thick = smoothstep(0.8, 6.0, tau_total);
		vec3 shade = mix(vec3(0.76, 0.77, 0.80), vec3(1.04, 1.02, 0.97), lit);
		shade = mix(shade, shade * vec3(0.90, 0.92, 0.95), thick);
		shade = mix(vec3(1.0), shade, lit_contrast);
		float against = pow(clamp(dot(dir, sun), 0.0, 1.0), 3.0);
		float thin = 1.0 - smoothstep(0.15, 2.0, tau_total);
		float edge = 1.0 - abs(dot(normal, -dir));
		vec3 rim = vec3(1.0, 0.96, 0.86) * rim_strength * against * thin * (0.35 + 0.65 * edge);
		// Thin smoke keeps its plain colour: a few wisps shaded like spheres read as whorls.
		colour = mix(colour, colour * shade + rim, lighting * smoothstep(0.05, 1.0, tau_total));
	}
	if (dither_on) {
		float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
		alpha += jitter / 255.0;
		colour += vec3(jitter / 255.0);
	}
	alpha = clamp(alpha, 0.0, 1.0);
	ALBEDO = byte_exact ? sg_byte_output(colour) : colour;
	ALPHA = alpha;
}
