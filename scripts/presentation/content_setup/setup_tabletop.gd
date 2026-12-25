# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Visual resources for portable setup. The launcher supplies the verified art directory.

const MenuLook := preload("res://scripts/presentation/ui/menu_look.gd")

const PAPER := Color("fff2dc")
const GOLD := Color("ffda93")
const AMBER := Color("f3bd65")
const MUTED := Color("d5c9b8")
const PANEL := Color("0a0908f8")
const INSET := Color("231f1a")
const FOOTER := Color("0b0908")
const QUIET := &"SetupQuietButton"

var _art_dir: String
var _display_font: FontFile
var _control_font: FontFile
var _previous: Texture2D
var _next: Texture2D


func _init(art_dir: String) -> void:
	_art_dir = art_dir
	if _art_dir.is_absolute_path():
		_display_font = _font("anton.ttf")
		_control_font = _font("oswald.ttf")
		_previous = _texture("previous.png")
		_next = _texture("next.png")


func build_backdrop(parent: Control) -> void:
	var fallback := ColorRect.new()
	fallback.name = "Backdrop"
	fallback.color = Color("21170f")
	fallback.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fallback.set_anchors_preset(Control.PRESET_FULL_RECT)
	parent.add_child(fallback)
	var art := _texture("table.webp")
	if art != null:
		var tabletop := TextureRect.new()
		tabletop.name = "Tabletop"
		tabletop.texture = art
		tabletop.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tabletop.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		tabletop.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tabletop.set_anchors_preset(Control.PRESET_FULL_RECT)
		parent.add_child(tabletop)
	var shade := TextureRect.new()
	shade.name = "TabletopShade"
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shade.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	shade.set_anchors_preset(Control.PRESET_FULL_RECT)
	var gradient := Gradient.new()
	gradient.colors = PackedColorArray([Color(0.04, 0.02, 0.01, 0.04), Color(0.04, 0.02, 0.01, 0.75)])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill_to = Vector2(0, 1)
	shade.texture = texture
	parent.add_child(shade)


func theme() -> Theme:
	var themed := MenuLook.theme().duplicate() as Theme
	themed.default_font_size = 17
	themed.set_color("font_color", "Label", PAPER)
	themed.set_color("font_color", MenuLook.MUTED_LABEL, MUTED)
	themed.set_color("font_color", MenuLook.ACCENT_LABEL, GOLD)
	for kind: StringName in [&"Button", MenuLook.PRIMARY_BUTTON, QUIET]:
		themed.set_color("font_color", kind, PAPER)
		themed.set_color("font_hover_color", kind, PAPER)
		themed.set_color("font_focus_color", kind, PAPER)
		themed.set_color("font_pressed_color", kind, PAPER)
		themed.set_color("font_disabled_color", kind, Color("a39583"))
		if _control_font != null:
			themed.set_font("font", kind, _control_font)
			themed.set_font_size("font_size", kind, 19)
	themed.set_type_variation(QUIET, &"Button")
	_set_button_styles(themed, &"Button", Color("312b24"), Color("5b412c"), Color("433324"))
	_set_button_styles(themed, MenuLook.PRIMARY_BUTTON, Color("854812"), Color("9b5516"), Color("6b3911"))
	_set_button_styles(themed, QUIET, Color("1a1511"), Color("3b2b1d"), Color("2c2118"))
	themed.set_stylebox("normal", "TextEdit", box(INSET, 11, 7))
	themed.set_stylebox("read_only", "TextEdit", box(INSET, 11, 7))
	themed.set_stylebox("focus", "TextEdit", _focus_box())
	themed.set_stylebox("focus", "CheckBox", _focus_box())
	themed.set_stylebox("focus", MenuLook.DISCLOSURE_TOGGLE, _focus_box())
	themed.set_stylebox("background", "ProgressBar", box(INSET))
	themed.set_stylebox("fill", "ProgressBar", box(AMBER))
	themed.set_stylebox("panel", "PopupPanel", box(PANEL, 16, 14))
	themed.set_stylebox("panel", "ItemList", box(INSET, 8, 5))
	themed.set_stylebox("panel", "Tree", box(INSET, 8, 5))
	themed.set_stylebox("panel", MenuLook.DIALOG, box(PANEL, 16, 12))
	var dialog_frame := themed.get_stylebox("embedded_border", MenuLook.DIALOG).duplicate() as StyleBoxFlat
	dialog_frame.bg_color = Color("2d251c")
	for item: String in ["embedded_border", "embedded_unfocused_border"]:
		themed.set_stylebox(item, MenuLook.DIALOG, dialog_frame)
	return themed


func headline(label: Label) -> void:
	if _display_font != null:
		label.add_theme_font_override("font", _display_font)
	label.add_theme_font_size_override("font_size", 32)
	label.uppercase = true
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART


func kicker(label: Label) -> void:
	if _control_font != null:
		label.add_theme_font_override("font", _control_font)
	label.add_theme_font_size_override("font_size", 16)
	label.add_theme_color_override("font_color", GOLD)
	label.uppercase = true


func style_action(button: Button, primary: bool, previous: bool = false) -> void:
	button.theme_type_variation = MenuLook.PRIMARY_BUTTON if primary else QUIET
	button.icon = _next if primary else _previous if previous else null
	button.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT if primary else HORIZONTAL_ALIGNMENT_LEFT
	button.add_theme_constant_override("icon_max_width", 64)
	button.add_theme_constant_override("h_separation", 10)


func dress_dialog(dialog: AcceptDialog, themed: Theme, primary: bool = false) -> void:
	dialog.theme = themed
	dialog.theme_type_variation = MenuLook.DIALOG
	dialog.get_ok_button().theme_type_variation = MenuLook.PRIMARY_BUTTON if primary else QUIET


static func place_panel(panel: Control, available: Vector2, dimensions: Vector2) -> void:
	var inset := Vector2(20, 16)
	var extent := dimensions.min(available - inset * 2).max(Vector2.ZERO)
	panel.size = extent
	panel.position = Vector2(floorf((available.x - panel.size.x) * 0.5),
		maxf(inset.y, available.y - panel.size.y - inset.y))


static func box(color: Color, horizontal: float = 0, vertical: float = 0) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.content_margin_left = horizontal
	style.content_margin_right = horizontal
	style.content_margin_top = vertical
	style.content_margin_bottom = vertical
	return style


static func _set_button_styles(themed: Theme, kind: StringName, normal: Color, hover: Color, pressed: Color) -> void:
	var states := {"normal": normal, "hover": hover, "pressed": pressed, "hover_pressed": pressed, "disabled": Color("251f1a")}
	for state: String in states:
		var color: Color = states[state]
		var style := box(color, 14, 8)
		if kind == MenuLook.PRIMARY_BUTTON:
			style.border_width_left = 3
			style.border_color = AMBER
		themed.set_stylebox(state, kind, style)
	themed.set_stylebox("focus", kind, _focus_box())


static func _focus_box() -> StyleBoxFlat:
	var focus := box(Color.TRANSPARENT)
	focus.set_border_width_all(2)
	focus.border_color = GOLD
	return focus


func _font(filename: String) -> FontFile:
	var bytes := FileAccess.get_file_as_bytes(_art_dir.path_join(filename))
	if bytes.is_empty():
		return null
	var font := FontFile.new()
	font.data = bytes
	return font


func _texture(filename: String) -> Texture2D:
	if not _art_dir.is_absolute_path():
		return null
	var bytes := FileAccess.get_file_as_bytes(_art_dir.path_join(filename))
	if bytes.is_empty():
		return null
	var image := Image.new()
	var error := image.load_webp_from_buffer(bytes) if filename.ends_with(".webp") else image.load_png_from_buffer(bytes)
	return ImageTexture.create_from_image(image) if error == OK else null
