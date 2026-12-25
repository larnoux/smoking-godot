// Byte-exact colour output on the gl_compatibility renderer (MAP-STAGES-001).
//
// Godot 4.7's Compatibility scene and sky shaders treat the colour a shader writes
// (ALBEDO, a sky's COLOR) as sRGB-encoded: they decode it to linear with the cubic
// approximation c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878), then encode
// that for the 8-bit framebuffer with 1.055 * pow(c, 1 / 2.4) - 0.055, which has no
// linear toe. The two are not inverses below about 64/255: a written 10/255 is stored
// as 4, 16 as 11, 32 as 30, and 5 or less as 0; above 64/255 the round trip is exact.
// Measured on the capture renderer, see the task's 2026-09-22 work log.
//
// The original writes its byte products straight to the framebuffer (tr_shade.c
// GL_MODULATE; windowed captures have an identity gamma table, tr_image.c
// R_SetColorMappings). sg_byte_output returns the value Godot's round trip turns back
// into `c`: undo the encode exactly, then solve the cubic with Newton's method started
// from the exact sRGB encode. Two steps already round-trip every byte 0..255; the
// third is margin. Blending happens after the encode, on the stored bytes, so this is
// right for opaque, additive and alpha-blended output, and a shader that reads the
// frame back through hint_screen_texture reads the stored bytes.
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
