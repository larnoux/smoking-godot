# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The table's text and controls. A shallow copy preserves the user's settings
## theme for other hosts. Only the new resources are edited.

const Assets = preload("res://scripts/presentation/ui/table_menu_assets.gd")
const Look = preload("res://scripts/presentation/ui/menu_look.gd")
const TEXT := Color("fff2dc")
const GOLD := Color("ffda93")
const INK := Color("110c07c4")
const FONTS := {
	"oswald": "5b38c246e255a12f5712d640d56bcced0472466fc68983d2d0410ec0457c2817",
	"anton": "a4ba3a92350ebb031da0cb47630ac49eb265082ca1bc0450442f4a83ab947cab",
}


static func draw_bands(canvas: Control, extent: Vector2) -> void:
	var colours := [Color("311a07a6"), Color("c18738a3"), Color("a96d2887"), Color("391c0685")]
	var stops := [0.0, 0.4, 0.7, 1.0]
	for strip: Vector2 in [Vector2(0.04, 0.122), Vector2(0.89, 0.965)]:
		for i in 3:
			var a: float = stops[i] * extent.x
			var b: float = stops[i + 1] * extent.x
			var p := PackedVector2Array([Vector2(a, extent.y * strip.x), Vector2(b, extent.y * strip.x),
				Vector2(b, extent.y * strip.y), Vector2(a, extent.y * strip.y)])
			canvas.draw_polygon(p, PackedColorArray([colours[i], colours[i + 1], colours[i + 1], colours[i]]))


static func _face(key: String, fallback: Font) -> Font:
	var path := Assets.verified_path(key, FONTS[key])
	if path.is_empty():
		return fallback
	var file := FontFile.new()
	file.data = FileAccess.get_file_as_bytes(path)
	var face := FontVariation.new()
	face.base_font = file
	if key == "oswald":
		face.variation_opentype = {TextServerManager.get_primary_interface().name_to_tag("wght"): 700}
	face.spacing_glyph = 1
	return face


static func fill(tone: Color, horizontal := 0, vertical := 0) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = tone
	box.content_margin_left = horizontal
	box.content_margin_right = horizontal
	box.content_margin_top = vertical
	box.content_margin_bottom = vertical
	return box


static func _button(skin: Theme, kind: StringName, pad: int, height: int) -> void:
	var tab := kind == Look.PAGE_TAB or kind == Look.SUB_PAGE_TAB
	var check := kind == &"CheckBox" or kind == &"CheckButton"
	var normal := Color("0c080584") if check or kind == Look.ROW_BUTTON else INK
	var active := Color("8f501bd9")
	var pressed := fill(active, pad, height)
	if tab:
		pressed.border_width_bottom = 3
		pressed.border_color = Color("f5bf60")
	var focus := fill(Color.TRANSPARENT, pad, height)
	focus.border_color = Color("f4c681")
	focus.set_border_width_all(2)
	skin.set_stylebox("normal", kind, fill(normal, pad, height))
	skin.set_stylebox("hover", kind, fill(Color("965a22cd"), pad, height))
	skin.set_stylebox("pressed", kind, pressed)
	skin.set_stylebox("hover_pressed", kind, pressed)
	skin.set_stylebox("focus", kind, focus)
	skin.set_stylebox("disabled", kind, fill(Color("130e0a7f"), pad, height))
	for state in ["font_color", "font_hover_color", "font_focus_color"]:
		skin.set_color(state, kind, TEXT)
	for state in ["font_pressed_color", "font_hover_pressed_color"]:
		skin.set_color(state, kind, GOLD)
	skin.set_color("font_disabled_color", kind, Color("deccb1"))


static func make(base: Theme) -> Theme:
	var skin := base.duplicate() as Theme
	var oswald := _face("oswald", ThemeDB.fallback_font)
	var anton := _face("anton", oswald)
	skin.default_font = oswald
	skin.default_font_size = 16
	skin.set_font("title", "TableMenu", anton)
	for kind in ["Label", "Button", "OptionButton", "CheckBox", "CheckButton", "LineEdit", "PopupMenu"]:
		skin.set_font("font", kind, oswald)
		skin.set_font_size("font_size", kind, 16)
		skin.set_color("font_color", kind, TEXT)
	for kind in [&"Button", &"OptionButton", Look.PRIMARY_BUTTON, Look.PICKER_BUTTON, Look.DISCLOSURE_TOGGLE]:
		_button(skin, kind, 14, 3 if kind == &"OptionButton" else 5)
	for kind in [&"CheckBox", &"CheckButton", Look.ROW_BUTTON]:
		_button(skin, kind, 8, 1 if kind == &"CheckBox" else 3)
	_button(skin, Look.PAGE_TAB, 19, 6)
	_button(skin, Look.SUB_PAGE_TAB, 9, 4)
	skin.set_stylebox("normal", "LineEdit", fill(Color("0c0805c0"), 12, 6))
	skin.set_stylebox("panel", Look.FOOTER_BAND, StyleBoxEmpty.new())
	skin.set_stylebox("panel", Look.MENU_PANEL, fill(Color("0d0805dd"), 30, 24))
	skin.set_stylebox("normal", Look.PRIMARY_BUTTON, fill(Color("8c521bcf"), 14, 5))
	skin.set_color("font_color", Look.MUTED_LABEL, Color("eddcc3"))
	skin.set_color("font_shadow_color", "Label", Color("000000dd"))
	skin.set_constant("shadow_offset_x", "Label", 1)
	skin.set_constant("shadow_offset_y", "Label", 2)
	return skin
