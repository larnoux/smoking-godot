# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Arrange the router's existing controls in the table's canvas. No duplicate
## actions, input handlers or reparenting. The original containers take over
## again when this page is covered, including for in-match settings.

const Renderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const Setup = preload("res://scripts/presentation/menu/match_setup.gd")
const Parts = preload("res://scripts/presentation/menu/menu_parts.gd")
const Style = preload("res://scripts/presentation/ui/table_menu_theme.gd")
const Guide = preload("res://scripts/runtime/hd_menu_guide.gd")

var _renderer: Renderer
var _page: String
var _saved: Dictionary = {}
var _canvas: Control
var _title: Label
var _tabs: HBoxContainer
var _footer: Control
var _stack: Control
var _choices: Control
var _context: Label
var _status: Control
var _panel := Rect2()
var _map: Control
var _small := false
var _arrows: Dictionary = {}
var _lights: Dictionary = {}
var _guide: Guide
var _compact := false
var _dialog := false


func _change(control: Control, property: StringName, value: Variant) -> void:
	if not _saved.has(control):
		_saved[control] = {}
	if not _saved[control].has(property):
		_saved[control][property] = control.get(property)
	control.set(property, value)


func _place(control: Control, rect: Rect2) -> void:
	if control == null:
		return
	# Top-level escapes the parent Container's layout but keeps visibility and focus.
	_change(control, "top_level", true)
	_change(control, "position", rect.position.round())
	_change(control, "size", rect.size.round())


func _font_sizes(node: Node) -> void:
	if node.name == &"Row_map":
		return
	if node is Label or node is Button:
		var item := node as Control
		if item.has_theme_font_size_override("font_size"):
			var px := item.get_theme_font_size("font_size")
			_change(item, "theme_override_font_sizes/font_size", 14 if px <= 12 else 16)
	for child in node.get_children():
		_font_sizes(child)


func dialog(canvas: Control, body: Control, skin: Theme) -> void:
	_canvas = canvas
	_dialog = true
	_change(body.get_parent(), "theme", skin)
	_change(body, "theme", skin)
	var title := body.find_child("ScreenTitle", true, false) as Label
	if title:
		_change(title, "uppercase", true)
		_change(title, "theme_override_fonts/font", skin.get_font("title", "TableMenu"))
		_change(title, "theme_override_font_sizes/font_size", 30)


func apply(canvas: Control, renderer: Renderer, page: String, skin: Theme) -> void:
	_renderer = renderer
	_page = page
	_canvas = canvas
	_change(renderer, "theme", skin)
	_font_sizes(renderer)
	_small = renderer.drawn_as_column()
	_title = renderer.title_label()
	_change(_title, "uppercase", true)
	_change(_title, "vertical_alignment", VERTICAL_ALIGNMENT_CENTER)
	_change(_title, "theme_override_fonts/font", skin.get_font("title", "TableMenu"))
	_change(_title, "theme_override_font_sizes/font_size", 31)
	var setup := renderer as Setup
	var bar := setup.setup_bar() if setup else renderer.foot_region()
	if bar:
		_footer = bar.get_parent() as Control
		_change(bar, "theme_override_constants/separation", 18)
	_tabs = renderer.tab_strip()
	if setup:
		setup.set_table_layout(true)
		_stack = setup.page_stack()
		_map = setup.page_node("map")
		_change(_stack, "custom_minimum_size", Vector2.ZERO)
		_tabs = setup.page_strip()
		_choices = setup.header_controls()
		_context = setup.header_context()
		_status = renderer.row_frame("status")
		_change(Parts.bar_notes(bar), "alignment", BoxContainer.ALIGNMENT_END)
		_status.visibility_changed.connect(_layout)
		_change(_context, "visible", not _status.visible)
		_map.visibility_changed.connect(_layout)
	elif _small:
		_change(renderer.get_parent(), "self_modulate", Color.TRANSPARENT)
		_change(renderer, "theme_override_constants/separation", 12)
		# Retain the declaration's reason below the unavailable browser.
		for row in renderer.screen.rows:
			if row.kind == "list" and not row.unavailable.is_empty():
				var list := renderer.row_control(row.id) as OptionButton
				if list and list.item_count == 0:
					_change(list, "text", "Unavailable")
		renderer.minimum_size_changed.connect(_layout)
	elif renderer.screen.group == "settings" and page != "controls":
		_guide = Guide.new()
		_guide.bind_rows(canvas, renderer, page, skin)
		var empty := renderer.empty_body_column()
		_compact = empty != null
		if _compact:
			_change(empty, "visible", false)
			renderer.body_content().minimum_size_changed.connect(_layout)
		var captions: Array[Label] = []
		var widest := 0.0
		for row in renderer.screen.rows:
			var frame := renderer.row_frame(row.id)
			if frame is Label and not row.compact_label.is_empty():
				_change(frame, "text", row.compact_label)
			if frame == null or row.kind != "control":
				continue
			if _compact:
				_change(frame, "custom_minimum_size", Vector2(frame.custom_minimum_size.x, 48))
			elif frame.get_parent() is VBoxContainer:
				_change(frame.get_parent(), "theme_override_constants/separation", 4)
			var label := renderer.row_caption(row.id)
			if label:
				captions.append(label)
				widest = maxf(widest, label.get_combined_minimum_size().x)
			if not row.help.is_empty() and renderer.row_control(row.id):
				_change(renderer.row_control(row.id), "tooltip_text", Guide.wrap_help(row.help))
		for label in captions:
			_change(label, "custom_minimum_size", Vector2(widest, label.custom_minimum_size.y))
	for id in renderer.row_ids():
		var slider := renderer.row_control(id) as HSlider
		if slider:
			_change(slider, "size_flags_vertical", Control.SIZE_SHRINK_CENTER)
	_canvas.resized.connect(_layout)
	_layout()
	_layout.call_deferred()
	if _guide:
		# The router assigned focus before switching from its plain layout. Its
		# scroll offset belongs to that layout, not the new position of the body.
		_canvas.get_tree().process_frame.connect(_reveal_focus, CONNECT_ONE_SHOT)


func _reveal_focus() -> void:
	if not is_instance_valid(_renderer):
		return
	var body := _renderer.body_region()
	var focus := _canvas.get_viewport().gui_get_focus_owner()
	if focus == _renderer.first_focusable():
		body.scroll_vertical = 0
	elif focus and body.is_ancestor_of(focus):
		body.ensure_control_visible(focus)


func _layout() -> void:
	if not is_instance_valid(_renderer) or not is_instance_valid(_canvas):
		return
	var w := _canvas.size.x
	var h := _canvas.size.y
	if w <= 0 or h <= 0:
		return
	var left := w * 0.04
	var narrow := w / h < 1.48
	var bar_height := h * 0.082
	var centre := h * 0.081
	_place(_title, Rect2(left, h * 0.04, w * 0.4, bar_height))
	if _tabs:
		var dim := _tabs.get_combined_minimum_size()
		_place(_tabs, Rect2(w - left - dim.x, centre - dim.y / 2.0, dim.x, dim.y))
	if _footer:
		_place(_footer, Rect2(w * 0.02, h * 0.9275 - 30, w * 0.96, 60))
	_panel = Rect2()
	if _stack:
		_place(_choices, Rect2(left, h * 0.16, w * 0.65, h * 0.053))
		_change(_context, "visible", not _status.visible)
		_place(_context, Rect2(w * 0.02 + 216, h * 0.9275 - 20, w * 0.40, 40))
		var rect := Rect2(left, h * 0.233, w * (0.62 if narrow else 0.54), h * 0.52)
		if not _map.visible:
			_panel = Rect2(left, h * 0.22, w * 0.92, h * 0.63)
			rect = _panel.grow(-14)
		_place(_stack, rect)
	elif _small:
		var minimum := _renderer.get_combined_minimum_size()
		var width := minf(w * 0.92, maxf(w * (0.46 if narrow else 0.37), minimum.x + 52))
		var height := minimum.y + 52
		_panel = Rect2(left, h * 0.24, width, height)
		_place(_renderer, _panel.grow(-26))
		for button: Button in _arrows:
			var span := button.get_combined_minimum_size().x
			var x := w * 0.02 if _arrows[button] == "previous" else w * 0.98 - span
			_place(button, Rect2(x, h * 0.9275 - 30, span, 60))
	else:
		var body := _renderer.body_region()
		if body == null:
			return
		_panel = Rect2(left, h * 0.16, w * 0.92, h * 0.69)
		if _page == "controls":
			_panel.size.x = maxf(822, w * (0.70 if narrow else 0.58))
		elif _compact:
			var needed := _renderer.body_content().get_combined_minimum_size()
			_panel.size.x = minf(w * 0.92, maxf(needed.x + 32, w * (0.55 if narrow else 0.45)))
			_panel.size.y = minf(_panel.size.y, needed.y + 32 + Guide.HELP_HEIGHT)
			_panel.position.y = minf(h * 0.25, h * 0.85 - _panel.size.y)
		var inner := _panel.grow(-16)
		if _guide:
			inner = _guide.body_rect(inner, _compact)
		_place(body, inner)
	_canvas.queue_redraw()


func decorate(button: Button, direction: String, normal: Texture2D, lit: Texture2D) -> void:
	if button == null or button.icon != null or normal == null:
		return
	_change(button, "mouse_default_cursor_shape", Control.CURSOR_POINTING_HAND)
	# Join and Create are peer choices. Keep both labels in the list.
	if _page == "multiplayer" and direction == "next":
		_change(button, "icon_alignment", HORIZONTAL_ALIGNMENT_RIGHT)
		_change(button, "theme_override_constants/icon_max_width", 85)
		_wire_light(button, normal, lit)
		return
	_arrows[button] = direction
	# Keep the verb visible, including Apply, Start and play and Connect.
	var back := direction == "previous"
	_change(button, "icon_alignment", HORIZONTAL_ALIGNMENT_LEFT if back else HORIZONTAL_ALIGNMENT_RIGHT)
	_change(button, "alignment", HORIZONTAL_ALIGNMENT_RIGHT if back else HORIZONTAL_ALIGNMENT_LEFT)
	_change(button, "theme_override_constants/h_separation", 10)
	_change(button, "custom_minimum_size", Vector2(188, 60))
	_change(button, "theme_override_constants/icon_max_width", 140)
	_change(button, "texture_filter", CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS)
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		_change(button, "theme_override_styles/" + state, StyleBoxEmpty.new())
	_wire_light(button, normal, lit)
	if _small:
		_layout()


func _wire_light(button: Button, normal: Texture2D, lit: Texture2D) -> void:
	_change(button, "icon", normal)
	if lit != null:
		var update := _light.bind(button, normal, lit)
		_lights[button] = update
		for event: Signal in [button.mouse_entered, button.mouse_exited, button.focus_entered, button.focus_exited]:
			event.connect(update)
		_light(button, normal, lit)


func _light(button: Button, normal: Texture2D, lit: Texture2D) -> void:
	button.icon = lit if not button.disabled and (button.is_hovered() or button.has_focus()) else normal


func restore() -> void:
	if _canvas.resized.is_connected(_layout):
		_canvas.resized.disconnect(_layout)
	if _guide:
		_guide.release()
		_guide = null
	if _compact:
		_renderer.body_content().minimum_size_changed.disconnect(_layout)
	if _small:
		_renderer.minimum_size_changed.disconnect(_layout)
	if _map:
		_map.visibility_changed.disconnect(_layout)
		_status.visibility_changed.disconnect(_layout)
		(_renderer as Setup).set_table_layout(false)
	for button: Button in _lights:
		for event: Signal in [button.mouse_entered, button.mouse_exited, button.focus_entered, button.focus_exited]:
			event.disconnect(_lights[button])
	_lights.clear()
	for control: Control in _saved:
		for property: StringName in _saved[control]:
			control.set(property, _saved[control][property])
		if control.get_parent() is Container:
			control.get_parent().queue_sort()
	_saved.clear()
	_arrows.clear()
	_canvas.queue_redraw()
	_renderer = null


func paint() -> void:
	var w := _canvas.size.x
	var h := _canvas.size.y
	_canvas.draw_rect(Rect2(0, 0, w, h), Color("140a0424"))
	if _panel.has_area():
		_canvas.draw_rect(_panel, Color("090603aa"))
	if not _dialog:
		Style.draw_bands(_canvas, Vector2(w, h))
	if _guide:
		_guide.paint(_panel.grow(-16), _compact)
