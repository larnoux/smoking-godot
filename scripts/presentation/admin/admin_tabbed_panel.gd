# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## The frame of a panel that changes a running match: players, mode and map, match options, each on
## its tab. A subclass says where a command goes (`_send`) and what state to draw (`refresh`).
## Everything is built once, because freeing a button mid-click swallows the event.

signal closed

const Copy = preload("res://scripts/presentation/admin/admin_panel_copy.gd")
const Look = preload("res://scripts/presentation/ui/admin_panel_theme.gd")
const MatchPage = preload("res://scripts/presentation/admin/admin_match_page.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const ModeMapPage = preload("res://scripts/presentation/admin/admin_mode_map_page.gd")
const Picker = preload("res://scripts/presentation/ui/admin_picker.gd")
const SeatBoard = preload("res://scripts/presentation/admin/admin_seat_board.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")

const TABS: Array[String] = ["players", "map", "match"]
const TAB_LABELS: Dictionary = {"players": "Players", "map": "Mode & map", "match": "Match"}
const TAB_NODES: Dictionary = {"players": "TabPlayers", "map": "TabMap", "match": "TabMatch"}

## Counts every property the panel changed. A refresh over an unchanged state leaves it be.
var writes: int:
	get:
		return _w.writes

var _w := Write.new()
var _is_open: bool = false
var _tab: String = TABS[0]
var _mouse_before: Input.MouseMode = Input.MOUSE_MODE_VISIBLE
var _summary := Label.new()
var _tab_buttons: Dictionary = {}
var _pages: Dictionary = {}
var _seats := SeatBoard.new()
var _mode_map := ModeMapPage.new()
var _match := MatchPage.new()
## Holds the header, `_middle` and whatever a subclass puts under them.
var _body := VBoxContainer.new()
## Holds the pages and whatever a subclass puts beside them.
var _middle := HBoxContainer.new()
var _popup := PopupMenu.new()
var _popup_picker: Picker = null


func _init(title: String, panel_size: Vector2, seat_ops: Array[String], map_columns: int) -> void:
	# Before the tree: anchors set later are not applied under a Window parent, and the panel
	# would be zero-sized.
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = Look.build()
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	_build_frame(panel_size)
	_body.add_child(_build_header(title))
	_middle.name = "Middle"
	_middle.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_middle.add_theme_constant_override("separation", UiScale.gap(14))
	_body.add_child(_middle)
	_build_pages(seat_ops, map_columns)
	_popup.name = "PickerPopup"
	_popup.index_pressed.connect(func(index: int) -> void: _popup_picker.choose(index))
	_popup.popup_hide.connect(_on_popup_hidden)
	add_child(_popup)
	_show_tab(_tab)


func is_open() -> bool:
	return _is_open


func open() -> void:
	if _is_open:
		return
	_is_open = true
	_mouse_before = MouseCapture.get_mode()
	MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
	visible = true
	refresh()
	select_tab(_tab)


func close() -> void:
	if not _is_open:
		return
	_is_open = false
	visible = false
	_popup.hide()
	MouseCapture.set_mode(_mouse_before)
	closed.emit()


func select_tab(id: String) -> void:
	if not TABS.has(id):
		return
	_show_tab(id)
	if id == "map":
		_mode_map.reveal()
	var button: Button = _tab_buttons[id]
	if _is_open and button.is_visible_in_tree():
		button.grab_focus()


func current_tab() -> String:
	return _tab


## Draws the state as it is now.
func refresh() -> void:
	pass


func _send(_command: Dictionary) -> void:
	pass


# Building.

func _build_frame(panel_size: Vector2) -> void:
	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = MenuLook.scrim()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)
	var centre := CenterContainer.new()
	centre.name = "Centre"
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(centre)
	var panel := PanelContainer.new()
	panel.name = "Panel"
	panel.theme_type_variation = MenuLook.OVERLAY_PANEL
	panel.custom_minimum_size = Vector2(UiScale.space(panel_size.x), UiScale.space(panel_size.y))
	centre.add_child(panel)
	_body.name = "Body"
	_body.add_theme_constant_override("separation", UiScale.gap(12))
	panel.add_child(_body)


func _build_header(title_text: String) -> Control:
	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", UiScale.gap(10))
	var title := Label.new()
	title.name = "Title"
	title.text = title_text
	title.theme_type_variation = Look.TITLE_LABEL
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	header.add_child(title)
	var gap := Control.new()
	gap.custom_minimum_size.x = UiScale.space(16.0)
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(gap)
	for id: String in TABS:
		var tab := Button.new()
		tab.name = TAB_NODES[id]
		tab.text = TAB_LABELS[id]
		tab.theme_type_variation = MenuLook.PAGE_TAB
		tab.toggle_mode = true
		tab.pressed.connect(select_tab.bind(id))
		_tab_buttons[id] = tab
		header.add_child(tab)
	_summary.name = "Summary"
	_summary.theme_type_variation = Look.DIM_LABEL
	_summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_summary.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_summary.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_summary.clip_text = true
	_summary.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	header.add_child(_summary)
	var close_button := Button.new()
	close_button.name = "CloseButton"
	close_button.text = "Close"
	close_button.pressed.connect(close)
	header.add_child(close_button)
	return header


func _build_pages(seat_ops: Array[String], map_columns: int) -> void:
	var pages := VBoxContainer.new()
	pages.name = "Pages"
	pages.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_middle.add_child(pages)
	_seats.build(_w, seat_ops)
	_mode_map.build(_w, map_columns)
	_match.build(_w)
	for page: Control in [_seats, _match]:
		page.connect("command_requested", _send)
		page.connect("picker_requested", _open_picker)
	_mode_map.mode_chosen.connect(func(mode: String) -> void:
		_send({"op": "set_option", "id": Copy.OPTION_MODE, "value": mode}))
	_mode_map.map_chosen.connect(func(map_id: String) -> void: _send({"op": "set_map", "map": map_id}))
	_pages = {"players": _seats, "map": _mode_map, "match": _match}
	for id: String in TABS:
		(_pages[id] as Control).size_flags_vertical = Control.SIZE_EXPAND_FILL
		pages.add_child(_pages[id])


func _show_tab(id: String) -> void:
	_tab = id
	for page: String in TABS:
		_w.shown(_pages[page], page == id)
		_w.pressed(_tab_buttons[page], page == id)


# The one drop-down every picker shares. Its items are not nodes, so nothing is built here.

func _open_picker(picker: Picker) -> void:
	_popup_picker = picker
	_popup.clear()
	for index: int in picker.labels.size():
		_popup.add_radio_check_item(picker.labels[index])
		_popup.set_item_checked(index, index == picker.selected_index())
	# A popup is placed in screen pixels, which the content scale separates from the picker's own.
	var on_screen: Rect2 = picker.get_screen_transform() * Rect2(0.0, picker.size.y, picker.size.x, 0.0)
	_popup.popup(Rect2i(on_screen))


func _on_popup_hidden() -> void:
	if _is_open and _popup_picker != null and _popup_picker.is_visible_in_tree():
		_popup_picker.grab_focus()


# Drawing.

## `next_mode` and `next_map` are what the changes lined up so far lead to; `notes` as in
## `SeatBoard.show_state`.
func _draw_pages(state: Dictionary, next_mode: String, next_map: String, options: Array[Dictionary],
		notes: Dictionary = {}) -> void:
	_w.text(_summary, Copy.summary(state, bool(state.get("has_teams", false))))
	_seats.show_state(state, notes)
	_mode_map.show_maps(state.get("maps", []), Copy.mode_ids(state), next_mode, str(state.get("map_id", "")), next_map)
	_match.show_options(options)


## What is drawn, read from the controls themselves and not from the state, for suites.
func view() -> Dictionary:
	var tabs: Dictionary = {}
	for id: String in TABS:
		tabs[id] = (_tab_buttons[id] as Button).button_pressed
	var drawn: Dictionary = {"open": _is_open, "tab": _tab, "tabs": tabs, "summary": _summary.text}
	for page: Control in _pages.values():
		drawn.merge(page.call("read_back"))
	return drawn
