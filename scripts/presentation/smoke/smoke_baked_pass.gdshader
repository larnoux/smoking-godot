shader_type spatial;
// Anchor noise to each puff and avoid TIME so identical buffers render identically.
// Interpolate baked density by shot age and discard pixels outside the smoke.
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
#include "res://scripts/presentation/maps/byte_output.gdshaderinc"
#include "res://scripts/presentation/smoke/smoke_box_screen.gdshaderinc"
#include "res://scripts/presentation/smoke/smoke_common.gdshaderinc"

const int MAX_PUFFS = 96;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
// xyz centre (world), w sigma.
uniform vec4 puff_pos[MAX_PUFFS];
// x mass, y seed01, z ambient light rgb packed as r + 256 g + 65536 b (bytes), w age in seconds.
uniform vec4 puff_aux[MAX_PUFFS];
uniform int puff_count = 0;
uniform vec3 smoke_color = vec3(0.86, 0.85, 0.82);
uniform float shading = 0.25;
uniform bool dither_on = true;
uniform float cover_sigmas = 3.0;
uniform float far_distance = 4000.0;
uniform bool byte_exact = true;
uniform float hidden_floor = 1.0;
uniform float lighting = 0.0;
uniform vec3 sun_dir = vec3(0.35, 0.8, 0.5);
uniform float rim_strength = 0.6;
uniform float lit_bumps = 0.35;
uniform float lit_contrast = 1.0;
uniform float lit_normal = 0.7;
// Lengths in sigmas of the puff that carries the noise. lump_freq: cycles per sigma of the coarse octave; lump_detail
// weighs the octave 2.7 times finer, lump_big the one 0.4 times as coarse, which bends a whole bead's outline.
uniform float lump_freq = 1.13;
uniform float lump_detail = 0.54;
uniform float lump_big = 0.11;
// A value noise hugs 0.5, hence the contrast.
uniform float lump_contrast = 2.7;
uniform float lump_amp = 1.13;
// The window reads q = g * (1 + window_amp * noise), g = exp(-d2 / 2 sigma^2).
uniform float window_lo = 0.03;
uniform float window_hi = 0.3;
uniform float window_amp = 0.21;
// Bends the outline by up to warp_amp sigmas: this is what keeps a bead from being a disc.
uniform float warp_amp = 0.53;
uniform float warp_freq = 0.89;
// window_hi grows by window_soft as the puff ages to 2 s; the noise slides through it by churn sigmas per second.
uniform float window_soft = 0.09;
uniform float churn = 0.06;
// Puts back the mass the window takes from the skirt.
uniform float gain = 1.355;
// Puffs older than old_to take the old_* knobs, smoothstepped from old_from.
uniform float old_from = 1.7;
uniform float old_to = 2.0;
uniform float old_lump_amp = 0.5;
uniform float old_window_amp = 0.1;
uniform float old_window_hi = 0.3;
uniform float old_warp_amp = 0.3;
uniform float old_gain = 1.2;
// A measuring switch only; never off in a picture.
uniform bool noise_on = true;

uniform bool vol_on = false;
uniform sampler3D vol_tex : filter_linear, repeat_disable;
uniform vec3 vol_texels = vec3(48.0, 48.0, 96.0);
uniform vec3 vol_atlas = vec3(400.0, 50.0, 98.0);
uniform float vol_mass = 1.0;
uniform float vol_weight = 1.0;
// Packed like puff_aux.z.
uniform float vol_light = 16777215.0;
uniform float vol_shot_light = 1.0;
// true: the volume's optical depth is added to the puffs'; the caller leaves that shot's own beads out of the buffer.
// false: it replaces the puffs' picture, weighted by vol_weight.
uniform bool vol_additive = false;
uniform int vol_steps = 16;
uniform vec3 shot_origin = vec3(0.0);
uniform mat3 shot_basis = mat3(1.0);
uniform float vol_shadow = 0.9;
// A share of lit_bumps: at full strength a dense blob seen end-on read as a bright hollow ring.
uniform float vol_bump_scale = 0.4;
// The share of the darker-core shading the volume is spared.
uniform float vol_core_relief = 0.85;
// Per frame: box_lo xyz the corner (shot frame, m), w the scale (smoke per m^3); tile the first atlas texel, guard included.
uniform int vol_i0 = 0;
uniform int vol_i1 = 0;
uniform float vol_blend = 0.0;
uniform float vol_early = 1.0;
uniform vec4 vol_box0_lo = vec4(-1.0, -1.0, -1.0, 0.0);
uniform vec3 vol_box0_size = vec3(2.0);
uniform vec3 vol_tile0 = vec3(1.0);
uniform vec4 vol_box1_lo = vec4(-1.0, -1.0, -1.0, 0.0);
uniform vec3 vol_box1_size = vec3(2.0);
uniform vec3 vol_tile1 = vec3(1.0);
// Shot frame, m, unstretched: what the quad covers. The march never leaves it.
uniform vec3 vol_pair_lo = vec3(-1.0);
uniform vec3 vol_pair_size = vec3(2.0);
// The lingering shape: the frame stretched per axis of the shot frame about vol_pivot (m).
uniform vec3 vol_stretch = vec3(1.0);
uniform vec3 vol_pivot = vec3(0.0);
// One frame read a step, picked by its blend weight: cheaper at about one grey level of grain.
uniform bool vol_one_read = false;
// Overrides vol_steps and vol_one_read while the box fills the screen.
uniform bool vol_lean = false;
uniform int vol_lean_steps = 8;
// The optical depth toward the sun is vol_shadow_fit * the density-weighted mean density on the ray * 0.6 m.
uniform float vol_shadow_fit = 1.0;
// BC4 as a Texture2DArray, one layer per z slice: Compatibility refuses compressed 3D textures.
uniform bool vol_is_layered = false;
uniform sampler2DArray vol_layers : filter_linear, repeat_disable;
// The start offsets, off by default: interleaved gradient noise. vol_quad_jitter stratifies the 2x2 pixel quad from the
// blue-noise tile; vol_quad_blur averages the quad's estimate through screen derivatives.
uniform bool vol_quad_jitter = false;
uniform sampler2D vol_jitter_tex : filter_nearest, repeat_enable;
uniform float vol_jitter_size = 64.0;
uniform bool vol_quad_blur = false;

float vol_layered_read(vec3 at) {
	float zf = clamp(at.z * vol_atlas.z, 0.5, vol_atlas.z - 0.5) - 0.5;
	float z0 = floor(zf);
	return mix(texture(vol_layers, vec3(at.xy, z0)).r, texture(vol_layers, vec3(at.xy, min(z0 + 1.0, vol_atlas.z - 1.0))).r, zf - z0);
}

// Read at the smoothstepped point, one trilinear tap of the lattice is the same value noise as eight hashes, on another
// lattice that repeats every noise_size cells.
uniform bool noise_from_texture = false;
uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform float noise_size = 32.0;

float value_noise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	if (noise_from_texture) {
		return texture(noise_tex, (i + f + 0.5) / noise_size).r;
	}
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

vec3 puff_warp(vec3 u, float seed01, float age) {
	vec3 off = vec3(41.3, 97.9, 13.1) * seed01 + age * churn * vec3(0.6, 1.0, 0.8);
	float a = value_noise(u * warp_freq + off);
	float b = value_noise(u * warp_freq + off + vec3(31.7, 5.3, 71.9));
	float c = value_noise(u * warp_freq + off + vec3(8.1, 63.7, 22.9));
	return clamp((vec3(a, b, c) - 0.5) * lump_contrast, -1.0, 1.0);
}

// `u` in sigmas from the puff's centre; -1..1, mean about zero.
float puff_noise(vec3 u, float seed01, float age) {
	// Each octave on its own turned lattice: value noise on the axes of the screen draws squares.
	const mat3 turn_a = mat3(vec3(0.36, 0.48, -0.80), vec3(-0.80, 0.60, 0.0), vec3(0.48, 0.64, 0.60));
	const mat3 turn_b = mat3(vec3(0.0, 0.80, 0.60), vec3(0.60, 0.48, -0.64), vec3(-0.80, 0.36, -0.48));
	const mat3 turn_c = mat3(vec3(0.60, 0.0, 0.80), vec3(-0.64, 0.60, 0.48), vec3(-0.48, -0.80, 0.36));
	vec3 off = vec3(127.1, 311.7, 74.7) * seed01 + age * churn * vec3(1.0, 0.7, 0.5);
	float big = value_noise(turn_c * u * (lump_freq * 0.4) + off + 7.7);
	float coarse = value_noise(turn_a * u * lump_freq + off);
	float fine = value_noise(turn_b * u * (lump_freq * 2.7) + off + 19.3);
	float wc = max(1.0 - lump_big - lump_detail, 0.05);
	float n = (big * lump_big + coarse * wc + fine * lump_detail) / (lump_big + wc + lump_detail);
	return clamp((n - 0.5) * lump_contrast, -1.0, 1.0);
}

// x: the start offset, y: the frame pick.
vec2 vol_quad_offsets(vec2 frag) {
	vec2 cell = floor(frag);
	vec2 par = mod(cell, 2.0);
	// 2x2 Bayer order; the pick takes the next quarter round.
	float order = par.y < 0.5 ? (par.x < 0.5 ? 0.0 : 2.0) : (par.x < 0.5 ? 3.0 : 1.0);
	vec2 quad = floor(cell * 0.5);
	vec2 r = vec2(texture(vol_jitter_tex, (quad + 0.5) / vol_jitter_size).r,
			texture(vol_jitter_tex, (quad + vec2(29.0, 41.0) + 0.5) / vol_jitter_size).r);
	return vec2((order + r.x) * 0.25, (mod(order + 1.0, 4.0) + r.y) * 0.25);
}

// Smoke per m^3 at lp (shot frame, unstretched); 0 outside the frame's box.
float vol_density(bool second, vec3 lp) {
	vec4 lo = second ? vol_box1_lo : vol_box0_lo;
	vec3 size = second ? vol_box1_size : vol_box0_size;
	vec3 tile = second ? vol_tile1 : vol_tile0;
	vec3 uvw = (lp - lo.xyz) / size;
	if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) {
		return 0.0;
	}
	vec3 p = clamp(uvw * vol_texels, vec3(0.5), vol_texels - 0.5);
	vec3 at = (tile + p) / vol_atlas;
	float v = vol_is_layered ? vol_layered_read(at) : texture(vol_tex, at).r;
	return lo.w * v * v;
}

// (t near, t far); near >= far when the ray misses.
vec2 vol_box_hit(vec3 lo, vec3 size, vec3 o, vec3 d, float t_end) {
	vec3 inv = 1.0 / (sign(d + vec3(1.0e-9)) * max(abs(d), vec3(1.0e-6)));
	vec3 t0 = (lo - o) * inv;
	vec3 t1 = (lo + size - o) * inv;
	vec3 tmin = min(t0, t1);
	vec3 tmax = max(t0, t1);
	return vec2(max(max(max(tmin.x, tmin.y), tmin.z), 0.0), min(min(min(tmax.x, tmax.y), tmax.z), t_end));
}

// The ray in the shot frame, d_l a unit vector so t is metres. Returns the shot's optical depth; `bump` is the
// self-shadow factor, -1 where the ray holds no smoke.
float vol_march(vec3 o_l, vec3 d_l, float t_end, vec2 frag, out float bump) {
	bump = -1.0;
	// Into the frame's own (unstretched) coordinates: q(t) = pivot + (p(t) - pivot) / stretch, with the same t.
	vec3 o = vol_pivot + (o_l - vol_pivot) / vol_stretch;
	vec3 d = d_l / vol_stretch;
	bool pair = vol_i1 != vol_i0;
	vec2 hit0 = vol_box_hit(vol_box0_lo.xyz, vol_box0_size, o, d, t_end);
	vec2 hit1 = vol_box_hit(vol_box1_lo.xyz, vol_box1_size, o, d, t_end);
	float t_lo = 1.0e9;
	float t_hi = -1.0e9;
	if (hit0.x < hit0.y) {
		t_lo = min(t_lo, hit0.x);
		t_hi = max(t_hi, hit0.y);
	}
	if (pair && hit1.x < hit1.y) {
		t_lo = min(t_lo, hit1.x);
		t_hi = max(t_hi, hit1.y);
	}
	if (t_hi <= t_lo) {
		return 0.0;
	}
	// The stretched shape holds the frame's smoke in stretch.x * stretch.y * stretch.z times the room.
	float scale = vol_mass * vol_early / (vol_stretch.x * vol_stretch.y * vol_stretch.z);
	float jitter = fract(52.9829189 * fract(dot(frag, vec2(0.06711056, 0.00583715))));
	float pick = fract(52.9829189 * fract(dot(frag + vec2(37.0, 17.0), vec2(0.06711056, 0.00583715))));
	if (vol_quad_jitter) {
		vec2 offsets = vol_quad_offsets(frag);
		jitter = offsets.x;
		pick = offsets.y;
	}
	int steps = vol_lean ? min(vol_steps, vol_lean_steps) : vol_steps;
	bool one_read = vol_one_read || vol_lean;
	float dt = (t_hi - t_lo) / float(steps);
	float tau = 0.0;
	float dens_sq = 0.0;
	for (int k = 0; k < 64; k++) {
		if (k >= steps) {
			break;
		}
		vec3 q = o + d * (t_lo + (float(k) + jitter) * dt);
		float dens;
		if (one_read) {
			dens = vol_density(pair && fract(float(k) * 0.618034 + pick) < vol_blend, q);
		} else {
			float d0 = vol_density(false, q);
			dens = pair ? mix(d0, vol_density(true, q), vol_blend) : d0;
		}
		dens *= dt;
		tau += dens;
		dens_sq += dens * dens;
	}
	if (tau > 1.0e-9) {
		// The density-weighted mean density on the ray over the 0.6 m that taps toward the sun would cover.
		float tau_sun = vol_shadow_fit * 0.6 * (dens_sq / (tau * dt)) * scale;
		bump = exp(-vol_shadow * tau_sun);
	}
	return tau * scale;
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
	if (vol_on && vol_weight > 0.0) {
		// Cut in front of the eye, so a corner behind it does not make the box the whole screen.
		has_puff = true;
		vec3 box_a = vol_pivot + (vol_pair_lo - vol_pivot) * vol_stretch;
		vec3 box_b = vol_pivot + (vol_pair_lo + vol_pair_size - vol_pivot) * vol_stretch;
		if (smoke_box_on_screen(min(box_a, box_b), abs(box_b - box_a), shot_origin, shot_basis, VIEW_MATRIX, PROJECTION_MATRIX,
				INV_VIEW_MATRIX[3].xyz, 0.02, low_high)) {
			fullscreen = true;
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
	float tau_shaped = 0.0;
	float weighted_s = 0.0;
	float weighted_sigma2 = 0.0;
	float weighted_centre_y = 0.0;
	float weighted_bump = 0.0;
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
		float g = exp(-max(d2, 0.0) / (2.0 * sigma * sigma));
		float tau = puff_aux[i].x / (6.28318531 * sigma * sigma) * g * along;
		// At the ray's closest approach to the centre, in sigmas.
		vec3 offset = (dir * s - w) / sigma;
		float age = puff_aux[i].w;
		float nz = noise_on ? puff_noise(offset, puff_aux[i].y, age) : 0.0;
		float old = smoothstep(old_from, old_to, age);
		vec3 bent = offset + (noise_on ? mix(warp_amp, old_warp_amp, old) * puff_warp(offset, puff_aux[i].y, age) : vec3(0.0));
		bent -= dir * dot(bent, dir);
		float q = exp(-0.5 * dot(bent, bent)) * (1.0 + mix(window_amp, old_window_amp, old) * nz);
		float hi = mix(window_hi, old_window_hi, old) + window_soft * smoothstep(0.0, 2.0, age);
		float shaped = tau * smoothstep(window_lo, hi, q) * max(1.0 + mix(lump_amp, old_lump_amp, old) * nz, 0.0) * mix(gain, old_gain, old);
		tau_total += tau;
		tau_shaped += shaped;
		weighted_out += tau * offset;
		weighted_s += tau * clamp(s, 0.0, t_end);
		weighted_sigma2 += tau * sigma * sigma;
		weighted_centre_y += tau * pp.y;
		weighted_bump += tau * (0.5 + 0.5 * nz);
		weighted_light += tau * unpack_light(puff_aux[i].z);
	}
	if (tau_total < 0.0005 && !vol_on) {
		discard;
	}
	float inv_total = 1.0 / max(tau_total, 1.0e-6);
	float mean_s = weighted_s * inv_total;
	float mean_sigma = sqrt(weighted_sigma2 * inv_total);
	float alpha = 1.0 - exp(-tau_shaped);
	float volume_bump = -1.0;
	float tau_seen = tau_total;
	float bump_mix = 0.0;
	// Each light weighted by its own optical depth, in the share of the picture it is.
	float light_puffs = 1.0;
	float light_volume = 0.0;
	if (vol_on && vol_weight > 0.0) {
		vec3 o_l = transpose(shot_basis) * (origin - shot_origin);
		vec3 d_l = transpose(shot_basis) * dir;
		float tau_vol = vol_march(o_l, d_l, t_end, FRAGCOORD.xy, volume_bump);
		if (vol_quad_blur) {
			// The neighbour in x is v + sx dFdx(v), sx +1 on an even column and -1 on an odd one; the diagonal likewise in y.
			vec2 sgn = vec2(1.0) - 2.0 * mod(floor(FRAGCOORD.xy), 2.0);
			vec2 v = vec2(tau_vol, tau_vol * max(volume_bump, 0.0));
			vec2 vx = v + sgn.x * dFdx(v);
			vec2 vy = v + sgn.y * dFdy(v);
			vec2 vxy = vx + sgn.y * dFdy(vx);
			vec2 mean = (v + vx + vy + vxy) * 0.25;
			tau_vol = max(mean.x, 0.0);
			volume_bump = mean.x > 1.0e-9 ? clamp(mean.y / mean.x, 0.0, 1.0) : -1.0;
		}
		if (vol_additive) {
			alpha = 1.0 - exp(-(tau_shaped + vol_weight * tau_vol));
			tau_seen = tau_total + vol_weight * tau_vol;
			bump_mix = vol_weight * tau_vol / max(tau_seen, 1.0e-6);
			light_volume = vol_weight * tau_vol;
		} else {
			alpha = mix(alpha, 1.0 - exp(-tau_vol), vol_weight);
			tau_seen = mix(tau_total, tau_vol, vol_weight);
			bump_mix = vol_weight;
			light_puffs = 1.0 - vol_weight;
			light_volume = vol_weight * tau_vol;
		}
	}
	if (tau_seen < 0.0005) {
		discard; // the volume's march must not leave a dither behind
	}
	if (hidden_floor > 0.0) {
		float model_alpha = 1.0 - exp(-tau_total);
		float held = smoothstep(0.9, 1.386, tau_total);
		if (vol_on && !vol_additive) {
			// The beads' floor would only show their satellites, round white dots, where the volume is thinner.
			held *= 1.0 - vol_weight;
		}
		alpha = mix(alpha, max(alpha, model_alpha), held);
	}
	float light_weight = tau_total * light_puffs + light_volume;
	vec3 light_sum = weighted_light * light_puffs + unpack_light(vol_light) * vol_shot_light * light_volume;
	vec3 colour = smoke_color * (light_weight > 1.0e-4 ? light_sum / light_weight : vec3(1.0));
	if (shading > 0.0) {
		// Darkening the volume's dense core against a thin edge made a hollow ring: it is mostly spared.
		float thick = smoothstep(0.5, 6.0, tau_seen) * (1.0 - vol_core_relief * bump_mix);
		float mean_y = origin.y + dir.y * mean_s;
		float height = clamp((mean_y - weighted_centre_y * inv_total) / (2.0 * max(mean_sigma, 0.001)), -1.0, 1.0);
		// The underside comes in with the puffs' share, so a near-massless puff handed over does not switch it on at once.
		float under = clamp(0.5 - 0.5 * height, 0.0, 1.0) * (1.0 - bump_mix);
		colour *= 1.0 - shading * (0.28 * thick + 0.22 * under);
	}
	if (lighting > 0.0) {
		vec3 sun = normalize(sun_dir);
		// Where the volume is the picture its self-shadow lights it: the beads' normal tilts away at the rim into a hollow ring.
		vec3 outward = weighted_out * inv_total * (1.0 - bump_mix);
		vec3 normal = normalize(outward * lit_normal - dir * 1.0 + vec3(0.0, 0.05, 0.0));
		float lit = clamp(dot(normal, sun) * 0.5 + 0.5, 0.0, 1.0);
		float presence = 1.0 - exp(-tau_seen);
		float bump = weighted_bump * inv_total;
		if (volume_bump >= 0.0) {
			bump = mix(bump, volume_bump, bump_mix);
		}
		lit = clamp(lit + (bump - 0.5) * lit_bumps * mix(1.0, vol_bump_scale, bump_mix) * presence, 0.0, 1.0);
		lit = smoothstep(0.1, 0.9, lit);
		float thick = smoothstep(0.8, 6.0, tau_seen) * (1.0 - vol_core_relief * bump_mix);
		vec3 shade = mix(vec3(0.76, 0.77, 0.80), vec3(1.04, 1.02, 0.97), lit);
		shade = mix(shade, shade * vec3(0.90, 0.92, 0.95), thick);
		shade = mix(vec3(1.0), shade, lit_contrast);
		float against = pow(clamp(dot(dir, sun), 0.0, 1.0), 3.0);
		float thin = 1.0 - smoothstep(0.15, 2.0, tau_seen);
		float edge = 1.0 - abs(dot(normal, -dir));
		vec3 rim = vec3(1.0, 0.96, 0.86) * rim_strength * against * thin * (0.35 + 0.65 * edge);
		// The puffs' slow fade-in read as a hollow ring on the volume, whose edge is shaded like its core.
		float light_fade = mix(smoothstep(0.05, 1.0, tau_seen), smoothstep(0.0, 0.15, tau_seen), bump_mix);
		colour = mix(colour, colour * shade + rim, lighting * light_fade);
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
