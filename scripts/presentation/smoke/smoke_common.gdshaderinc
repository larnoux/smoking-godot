// The smoke shaders' shared helpers (WPN-SMOKE-SIM-001): pure functions of their arguments, no uniform and no built-in,
// so any stage of any includer may call them. Included by smoke_baked_pass.gdshader, smoke_baked_lowres_composite.gdshader,
// smoke_splat_cloud.gdshader and smoke_field_pass.gdshader.

// The error function erf(x), by Abramowitz and Stegun 7.1.26: absolute error below 1.5e-7, odd in x. Dimensionless.
// The same formula as SmokeField.erf_approx (scripts/domain/smoke/smoke_field.gd) and tools/smoke/muzzle_puff_bake.py.
float erf_approx(float x) {
	float a = abs(x);
	float t = 1.0 / (1.0 + 0.3275911 * a);
	float poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t;
	return sign(x) * (1.0 - poly * exp(-a * a));
}

// A hash of a 3D lattice point to 0..1 (the value noises' lattice values).
float hash31(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

// An ambient light packed in one float as r + 256 g + 65536 b (bytes 0..255 each), as 0..1 rgb.
vec3 unpack_light(float bits) {
	float b = floor(bits / 65536.0);
	float rest = bits - b * 65536.0;
	float g = floor(rest / 256.0);
	float r = rest - g * 256.0;
	return vec3(r, g, b) / 255.0;
}
