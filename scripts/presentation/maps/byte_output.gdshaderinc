// Byte-exact colour output on the gl_compatibility renderer: returns the value whose inexact sRGB
// round trip in Godot ends at `c`. Apply it last; blending then happens on the stored bytes.
vec3 sg_byte_output(vec3 c) {
	c = clamp(c, vec3(0.0), vec3(1.0));
	vec3 y = pow((c + 0.055) / 1.055, vec3(2.4));
	vec3 x = mix(1.055 * pow(y, vec3(1.0 / 2.4)) - 0.055, y * 12.92, lessThanEqual(y, vec3(0.0031308)));
	for (int i = 0; i < 3; i++) {
		vec3 f = x * (x * (x * 0.305306011 + 0.682171111) + 0.012522878) - y;
		vec3 d = x * (x * 0.915918033 + 1.364342222) + 0.012522878;
		x = clamp(x - f / d, vec3(0.0), vec3(1.0));
	}
	return x;
}
