extends RefCounted
## Byte-exact colour output for the generated map shaders.
##
## On gl_compatibility, Godot decodes a shader's colour output from sRGB with a cubic
## approximation and re-encodes it with a pow curve that has no linear toe, which crushes
## everything below about 64/255 (10/255 is stored as 4). `sg_byte_output` in
## `byte_output.gdshaderinc` undoes that round trip for every byte. Only right on
## gl_compatibility. On by default; SMOKING_GODOT_OUTPUT turns it off in the reference
## captures. Shaders are cached by their code, so the two variants never share one.

const INCLUDE_PATH := "res://scripts/presentation/maps/byte_output.gdshaderinc"

static var enabled := true


## Goes after the render_mode line and before any function that uses it.
static func declarations() -> String:
	return "#include \"%s\"\n" % INCLUDE_PATH if enabled else ""


## Must run after the last write to ALBEDO.
static func fragment_tail() -> String:
	return "ALBEDO = sg_byte_output(ALBEDO);" if enabled else ""
