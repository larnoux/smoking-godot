# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
signal page_requested(page: String)
signal art_verified
signal fell_back

const Table = preload("res://scripts/presentation/hd_menu/table.gd")
const ClassicArt = preload("res://scripts/presentation/ui/classic_menu_art.gd")
const Assets = preload("res://scripts/presentation/ui/table_menu_assets.gd")
const SCENE = preload("res://scripts/presentation/hd_menu/Table.tscn")
# Same order as the table hit map and glow atlas.
const BOOK := 3
const CARDS := 4
const PAGES := {0: "setup", 1: "multiplayer", 2: "graphics", CARDS: "quit_confirm"}
const LABELS := ["Single Player", "Multiplayer", "Settings", "Classic menu", "Quit game"]
const NO_DEMOS := "Demos: this version does not record or play them"
const TITLE_SHA256 := "de1c3c8299ce2b031ebdc3d4ee82addf2ea7ba4795d32ab542f4a941084958c0"

var table: Table
var classic := false
var original_only := false:
	set(value):
		original_only = value
		classic = classic or value
var _own_active := -1
var _active: int:
	get:
		return table.active if table else _own_active
	set(value):
		if table:
			table.active = value
		else:
			_own_active = value
var _failed := false
var _pressed := -1
var _keyboard_label := Label.new()
var _previous_aspect := Window.CONTENT_SCALE_ASPECT_KEEP


func _ready() -> void:
	name = "HDMenu"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	focus_mode = Control.FOCUS_ALL
	mouse_filter = Control.MOUSE_FILTER_STOP
	_keyboard_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_keyboard_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_keyboard_label.add_theme_color_override("font_color", Color("f5e6c9"))
	_keyboard_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_keyboard_label.add_theme_constant_override("outline_size", 5)
	add_child(_keyboard_label)
	_keyboard_label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_keyboard_label.offset_top = -60
	_keyboard_label.offset_bottom = -12
	hide()


func _read_title() -> Image:
	var path := Assets.verified_path("title", TITLE_SHA256)
	if path.is_empty():
		return null
	var image := Image.new()
	if image.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	return image


func has_art() -> bool:
	return original_only or (is_instance_valid(table) and table.loaded)


func present() -> bool:
	if _failed:
		return false
	if original_only and not ClassicArt.available():
		_failed = true
		return false
	if table == null and not original_only:
		table = SCENE.instantiate() as Table
		table.art.verified.connect(art_verified.emit)
		table.art.checked_by_host = Assets.from_page()
		if not ProjectSettings.has_setting("hd_menu/pack_path"):
			table.art.pack_path = Assets.path_for("home")
		table.title_override = _read_title()
		add_child(table)
		if not table.loaded:
			discard()
			_failed = not Assets.from_page()
			if _failed:
				return false
			original_only = true
			fell_back.emit()
			return present()
		table.set_process_input(false)
	if not visible:
		# Only the table uses overscan for taller and wider windows.
		_previous_aspect = get_window().content_scale_aspect
		get_window().content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
		if table:
			table.set_suspended(classic)
		_active = -1
		queue_redraw()
		_keyboard_label.hide()
		show()
		grab_focus()
		var pointer := get_local_mouse_position()
		if Rect2(Vector2.ZERO, size).has_point(pointer):
			_point(pointer)
	return true


func cover() -> void:
	_pressed = -1
	if visible:
		get_window().content_scale_aspect = _previous_aspect
	hide()
	if table:
		table.set_suspended(true)


func _exit_tree() -> void:
	if visible:
		get_window().content_scale_aspect = _previous_aspect


func discard() -> void:
	cover()
	if table:
		remove_child(table)
		table.queue_free()
		table = null


func _draw() -> void:
	if classic and has_art():
		ClassicArt.draw(self, _active)


func _point(at: Vector2) -> void:
	_keyboard_label.hide()
	if classic:
		var index := ClassicArt.hit(at, size, Table.REGIONS)
		if _active != index:
			_active = index
			queue_redraw()
	else:
		table.point_at(at)
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if _active >= 0 else Control.CURSOR_ARROW


func _get_tooltip(_at: Vector2) -> String:
	return _active_label()


func _active_label() -> String:
	if not has_art() or _active < 0:
		return ""
	if _active == BOOK and classic:
		return NO_DEMOS if original_only else "HD menu"
	return LABELS[_active]


func _gui_input(event: InputEvent) -> void:
	if not visible or not has_art():
		return
	if event is InputEventMouseMotion:
		_point(event.position)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_point(event.position)
		accept_event()
		if event.pressed:
			_pressed = _active
		else:
			var selected := _pressed
			_pressed = -1
			if selected >= 0 and selected == _active:
				_activate(selected)
	elif event.is_action_pressed("ui_accept") and _active >= 0:
		accept_event()
		_activate(_active)
	else:
		var next := event.is_action_pressed("ui_right") or event.is_action_pressed("ui_down") or event.is_action_pressed("ui_focus_next")
		var previous := event.is_action_pressed("ui_left") or event.is_action_pressed("ui_up") or event.is_action_pressed("ui_focus_prev")
		if not (next or previous):
			return
		accept_event()
		var idx := _active
		if idx < 0:
			idx = 0 if next else LABELS.size() - 1
		else:
			idx = posmod(idx + (1 if next else -1), LABELS.size())
		_active = idx
		if classic:
			queue_redraw()
		else:
			table.wake()
		_keyboard_label.text = _active_label()
		_keyboard_label.show()


func _activate(index: int) -> void:
	if index != BOOK:
		page_requested.emit(PAGES[index])
		return
	if original_only:
		_keyboard_label.text = NO_DEMOS
		_keyboard_label.show()
		return
	if not classic and not ClassicArt.available():
		_keyboard_label.text = "Classic artwork unavailable"
		_keyboard_label.show()
		return
	classic = not classic
	table.set_suspended(classic)
	if _keyboard_label.visible:
		_active = BOOK
		_keyboard_label.text = _active_label()
	else:
		_point(get_local_mouse_position())
	queue_redraw()
