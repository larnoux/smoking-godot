# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Presentation only. A fixed reading area keeps hints from resizing the active row.

const Renderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const Style = preload("res://scripts/presentation/ui/table_menu_theme.gd")
const HELP_HEIGHT := 48.0
const HEADER := 29.0

var _canvas: Control
var _font: Font
var _headings: Array
var _links: Array[Callable] = []
var _signals: Array[Signal] = []
var _hint := ""


static func wrap_help(description: String) -> String:
	var result := PackedStringArray()
	var line := ""
	for word in description.split(" ", false):
		if not line.is_empty() and line.length() + word.length() > 70:
			result.append(line)
			line = ""
		line += (" " if not line.is_empty() else "") + word
	result.append(line)
	return "\n".join(result)


func bind_rows(canvas: Control, renderer: Renderer, page: String, skin: Theme) -> void:
	_canvas = canvas
	_font = skin.default_font
	_headings = renderer.screen.column_titles
	var fallback := "Choose Apply to use these changes." if page == "graphics" else "Changes take effect immediately."
	_hint = fallback
	for row in renderer.screen.rows:
		if row.kind != "control":
			continue
		var target := renderer.row_control(row.id)
		if not target:
			continue
		var summary: String = row.short_help if not row.short_help.is_empty() else row.help
		if summary.length() > 135:
			var end := summary.find(". ")
			if end > 0 and end < 135:
				summary = summary.left(end + 1)
			else:
				summary = summary.left(128).rsplit(" ", true, 1)[0] + "…"
		var hint := row.label + "   ·   " + summary if not summary.is_empty() else fallback
		var update := _set_hint.bind(hint)
		for event: Signal in [target.focus_entered, target.mouse_entered]:
			event.connect(update)
			_signals.append(event)
			_links.append(update)
		if target.has_focus():
			_hint = hint


func _set_hint(text: String) -> void:
	if text != _hint:
		_hint = text
		_canvas.queue_redraw()


func body_rect(inner: Rect2, compact: bool) -> Rect2:
	var top := 0.0 if compact or _headings.is_empty() else HEADER
	return inner.grow_individual(0, -top, 0, -HELP_HEIGHT)


func paint(inner: Rect2, compact: bool) -> void:
	if not compact:
		for index in _headings.size():
			var x := inner.position.x + index * (inner.size.x / 2.0 + 10.0)
			_canvas.draw_string(_font, Vector2(x, inner.position.y + 19),
					_headings[index].to_upper(), HORIZONTAL_ALIGNMENT_LEFT, inner.size.x / 2.0, 17, Style.GOLD)
	var y := inner.end.y - HELP_HEIGHT + 5
	_canvas.draw_line(Vector2(inner.position.x, y), Vector2(inner.end.x, y), Color("dba35180"))
	_canvas.draw_multiline_string(_font, Vector2(inner.position.x, y + 23),
			_hint, HORIZONTAL_ALIGNMENT_LEFT, inner.size.x, 15, 2, Color("f1dfc2"))


func release() -> void:
	for index in _signals.size():
		if _signals[index].is_connected(_links[index]):
			_signals[index].disconnect(_links[index])
	_signals.clear()
	_links.clear()
