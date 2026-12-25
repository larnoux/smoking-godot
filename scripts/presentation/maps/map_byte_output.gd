extends RefCounted
## Byte-exact colour output for the generated map shaders: it undoes Godot's inexact sRGB round
## trip, which darkens colours below about 64/255. The correction is only right on gl_compatibility.
## `enabled` is process-wide and is read when a shader's code is generated.

const INCLUDE_PATH := "res://scripts/presentation/maps/byte_output.gdshaderinc"

static var enabled := true


## Goes after the render_mode line and before any function that uses it.
static func declarations() -> String:
	return "#include \"%s\"\n" % INCLUDE_PATH if enabled else ""


## Must run after the last write to ALBEDO.
static func fragment_tail() -> String:
	return "ALBEDO = sg_byte_output(ALBEDO);" if enabled else ""
