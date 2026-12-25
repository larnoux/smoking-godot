// Bound the projected smoke box in NDC, including edge intersections with the eye cut.
// Return full screen when the eye is too close or the projection cannot be bounded.
// Design: cutting at half the minimum visible depth keeps every on-screen hit.
bool smoke_box_on_screen(vec3 lo, vec3 size, vec3 origin, mat3 basis, mat4 view, mat4 proj, vec3 eye, float margin, inout vec4 low_high) {
	bool ortho = proj[2][3] == 0.0;
	vec3 e = transpose(basis) * (eye - origin);
	float dist = length(max(max(lo - e, e - (lo + size)), vec3(0.0)));
	float fx = (1.0 + abs(proj[2][0])) / proj[0][0];
	float fy = (1.0 + abs(proj[2][1])) / proj[1][1];
	float cut = ortho ? 0.05 : min(0.05, 0.5 * dist / sqrt(1.0 + fx * fx + fy * fy));
	if (cut < 1.0e-4) {
		return true;
	}
	vec3 c[8];
	for (int k = 0; k < 8; k++) {
		vec3 corner = lo + size * vec3(float(k & 1), float((k >> 1) & 1), float((k >> 2) & 1));
		c[k] = (view * vec4(origin + basis * corner, 1.0)).xyz;
		if (ortho && c[k].z > -cut) {
			return true;
		}
	}
	bool any = false;
	for (int k = 0; k < 8; k++) {
		if (c[k].z <= -cut) {
			vec4 clip = proj * vec4(c[k], 1.0);
			vec2 ndc = clip.xy / clip.w;
			low_high = vec4(min(low_high.xy, ndc - margin), max(low_high.zw, ndc + margin));
			any = true;
		}
		for (int bit = 1; bit < 8; bit <<= 1) {
			if ((k & bit) != 0) {
				continue;
			}
			vec3 a = c[k];
			vec3 b = c[k | bit];
			if ((a.z + cut) * (b.z + cut) < 0.0) {
				vec3 p = mix(a, b, (-cut - a.z) / (b.z - a.z));
				vec4 clip = proj * vec4(p, 1.0);
				vec2 ndc = clip.xy / clip.w;
				low_high = vec4(min(low_high.xy, ndc - margin), max(low_high.zw, ndc + margin));
			}
		}
	}
	return !any;
}
