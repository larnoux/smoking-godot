# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/menu/menu_renderer.gd"
## Place declared setup rows using PLACEMENT for solo play and server screens.
## Every page must fit at 1280×720 without scrolling or shifting controls.

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")
const MenuParts = preload("res://scripts/presentation/menu/menu_parts.gd")
const MapGrid = preload("res://scripts/presentation/menu/match_setup_map_grid.gd")
const Seats = preload("res://scripts/presentation/menu/match_setup_seats.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")

## In tab order. An instance draws those that receive a row.
const PAGES: Array[String] = ["map", "players", "rules", "network"]
const MAP_PAGE: String = "map"
const PAGE_LABELS: Dictionary = {"map": "Map", "players": "Players", "rules": "Rules",
	"network": "Network"}
## Row id -> `header`, a page, a page's second column (`COLUMN_OF`) or `bar`. An unnamed row
## goes to `DEFAULT_PLACEMENT`, so a row added to the declaration later is still on screen.
const PLACEMENT: Dictionary = {
	"gametype": "header", "difficulty": "header",
	"map": "map",
	"bots": "players",
	"frag_limit": "rules", "score_limit": "rules", "duel_limit": "rules", "time_limit": "rules",
	"loadout": "rules", "friendly_fire": "rules", "team_roles": "rules", "rules_note": "rules",
	"bot_explore": "advanced", "bot_plans": "advanced", "sight_cone": "advanced",
	"spawn_kinds": "advanced",
	"explains": "network", "address": "network", "port": "network", "advertised": "network",
	"copy": "network", "outlives": "network",
	"slots": "seats", "players": "seats",
	"status": "bar", "keys_note": "bar", "back": "bar", "start": "bar", "host": "bar",
	"stop": "bar", "quit": "bar",
}
const DEFAULT_PLACEMENT: String = "rules"
## Advanced beside the rules, as the original lays them out in two boxes.
const COLUMN_OF: Dictionary = {"advanced": "rules", "seats": "network"}
## The keys pointer after the stretching status line, so it sits beside the buttons.
const BAR_LEAD: Array[String] = ["status", "keys_note"]
const MAP_ROW: String = "map"
const MODE_ROW: String = "gametype"
const SKILL_ROW: String = "difficulty"
const BOTS_ROW: String = "bots"
const SLOTS_ROW: String = "slots"
## `seat` is the kind of every seat after yours; `counts_you` whether the setting's count
## includes your own seat (a server's player seats) or comes on top of it (bots).
const SEAT_LISTS: Dictionary = {
	BOTS_ROW: {"seat": "bot", "counts_you": false, "add_text": "Add bot",
		"add_name": "AddBotButton", "remove_tip": "Remove this bot"},
	SLOTS_ROW: {"seat": "open", "counts_you": true, "add_text": "Add open seat",
		"add_name": "AddSeatButton", "remove_tip": "Remove this seat"},
}
const PLAYER_NAME_SETTING: String = "player.name"

## Base units (UiScale.space): 501 px at 1280x720, so the whole screen fits 720 with any page
## shown and Advanced open, with slack for a status line.
const PAGE_FLOOR: float = 770.0
## The window less the router frame's margins: the router centres a screen at its minimum
## width, and a row of five tiles needs it.
const SCREEN_WIDTH: float = 1840.0
## Two rows of tiles fit the map page at this size.
const TILE_PREVIEW: Vector2 = Vector2(300.0, 186.0)
## Always reserved, so the blurb never moves the grid above it; more is cut with an ellipsis.
const DETAIL_LINES: int = 3
const TABLE_PREVIEW_ASPECT: float = 16.0 / 9.0

var _w: Write = Write.new()
var _pages: Array[String] = []
var _header_controls: HBoxContainer = null
var _context: Label = null
var _page_tabs: Dictionary = {}
var _page_stack: Dictionary = {}
var _page: String = ""
## placement -> the column its rows go into.
var _columns: Dictionary = {}
var _advanced: Dictionary = {}
var _bar: HBoxContainer = null
var _unplaced: Control = null
var _grid: MapGrid = null
var _map_source: String = ""
var _detail: Label = null
var _notice: Label = null
var _table_layout: bool = false
var _table_panel: PanelContainer
var _table_columns: HBoxContainer
var _table_info: VBoxContainer
var _table_picture_frame: Panel
var _table_picture: TextureRect
var _table_missing_picture: Label
var _table_title: Label
var _table_author: Label
var _table_mode_gap: Control
var _table_mode: Label
var _table_players: Label
var _table_notice: Label
## row id -> its seat list.
var _seat_lists: Dictionary = {}
var _primary_row: String = ""
var _viewer_plays: bool = true


## A skin that draws this screen as art keeps the renderer's atlas.
func build(declared: MenuManifest.Screen, store: SettingsStore, skin: RefCounted) -> void:
	_pages = _pages_for(declared)
	super.build(declared, store, skin)
	if _page_stack.is_empty():
		return
	custom_minimum_size = Vector2(UiScale.space(SCREEN_WIDTH), 0.0)
	_arrange_bar(_bar, _bar_ids())
	_reserve_detail_height()
	if not _pages.is_empty():
		select_page(_pages[0])


func refresh() -> void:
	super.refresh()
	if _store == null or _page_stack.is_empty():
		return
	_write_seats()
	_write_map_text()
	_write_context()
	_absorb()


func pages() -> Array[String]:
	return _pages.duplicate()


func select_page(id: String) -> void:
	if not _pages.has(id) or _page_stack.is_empty():
		return
	_page = id
	MenuParts.show_page(_page_tabs, _page_stack, id, _w)
	_absorb()
	if id == MAP_PAGE:
		_show_map_pictures()


func _notification(what: int) -> void:
	if (what == NOTIFICATION_ENTER_TREE or what == NOTIFICATION_VISIBILITY_CHANGED) \
			and _page == MAP_PAGE:
		# Deferred, so the front-end can attach its table layout first.
		_show_map_pictures.call_deferred()


## The router stretches it over the window, as a settings page. False on a skin that draws
## the screen as art.
func lays_out_page() -> bool:
	return _canvas == null


## Levelshots load when the Map page is first shown, not at build: forty pictures for a
## screen nobody opened is start-up time for nothing.
func _show_map_pictures() -> void:
	if _grid == null or _page != MAP_PAGE or not is_visible_in_tree():
		return
	if _table_layout:
		_write_map_text()
	else:
		_grid.load_pictures()
	_grid.reveal_selected(_table_layout)
	_absorb()


## Same scroll view, buttons and host bindings as the gallery.
func set_table_layout(enabled: bool) -> void:
	if _grid == null or _table_layout == enabled:
		return
	_table_layout = enabled
	var frame := row_frame(MAP_ROW)
	if enabled:
		if _table_panel == null:
			_build_table_map(frame)
		_grid.reparent(_table_columns, false)
		_table_columns.move_child(_grid, 0)
		var title_font := get_theme_font("title", "TableMenu")
		_table_title.add_theme_font_override("font", title_font)
	else:
		_grid.reparent(frame, false)
		frame.move_child(_grid, 0)
	_grid.size_flags_stretch_ratio = 2.0 if enabled else 1.0
	_grid.set_table_layout(enabled)
	_table_panel.visible = enabled
	_detail.visible = not enabled
	_write_map_text()
	_write_context()
	_show_map_pictures.call_deferred()
	_absorb()


## For alternate skins, without a node-path contract.
func page_strip() -> HBoxContainer:
	return _page_tabs["strip"]


func page_stack() -> Control:
	return _page_stack["stack"]


func header_controls() -> HBoxContainer:
	return _header_controls


func header_context() -> Label:
	return _context


func setup_bar() -> HBoxContainer:
	return _bar


func current_page() -> String:
	return _page


func page_node(id: String) -> Control:
	return (_page_stack.get("pages", {}) as Dictionary).get(id, null) as Control


func set_advanced_open(open: bool) -> void:
	if _advanced.is_empty():
		return
	MenuParts.set_open(_advanced, open, _w)
	_absorb()


## Closed when the screen is built.
func advanced_open() -> bool:
	return not _advanced.is_empty() and MenuParts.is_open(_advanced)


## False for the dedicated server's console: no seat is yours and the context sentence counts
## the bots alone. Safe before or after `build`.
func set_viewer_plays(plays: bool) -> void:
	if _viewer_plays == plays:
		return
	_viewer_plays = plays
	refresh()


func viewer_plays() -> bool:
	return _viewer_plays


## The declaration's `primary`, or "".
func primary_row() -> String:
	return _primary_row


func tile_for(map_id: String) -> Button:
	return null if _grid == null else _grid.tile_for(map_id)


## Empty for a row that is not drawn as a seat list.
func seat_rows(row_id: String = BOTS_ROW) -> Array[Dictionary]:
	var seats := _seat_lists.get(row_id, null) as Seats
	return [] as Array[Dictionary] if seats == null else seats.read_back()


## The map list goes to the tile grid, under the renderer's contract: the same choices again
## write nothing, and a remembered choice that is gone or unplayable falls back to the first
## playable one.
func set_list(source: String, choices: Array[Dictionary], selected_id: String = "") -> bool:
	if _grid == null or source != _map_source:
		return super.set_list(source, choices, selected_id)
	_grid.set_choices(choices, selected_id if not selected_id.is_empty() else _grid.selected_id())
	_write_map_text()
	_write_context()
	_absorb()
	return true


func list_choice(source: String) -> String:
	if _grid == null or source != _map_source:
		return super.list_choice(source)
	return _grid.selected_id()


func list_ids(source: String) -> Array[String]:
	if _grid == null or source != _map_source:
		return super.list_ids(source)
	return _grid.ids()


func list_entry(source: String, choice_id: String) -> Dictionary:
	if _grid == null or source != _map_source:
		return super.list_entry(source, choice_id)
	return _grid.entry(choice_id)


## Refuses an id the grid does not hold or cannot play.
func pick(source: String, choice_id: String) -> bool:
	if _grid == null or source != _map_source:
		return super.pick(source, choice_id)
	if not _grid.select(choice_id):
		return false
	_write_map_text()
	_write_context()
	_absorb()
	list_selected.emit(source, choice_id)
	return true


## The map list draws the `picture` paths given to `set_list`, so it refuses a preview.
func set_list_preview(source: String, texture: Texture2D) -> bool:
	if _grid != null and source == _map_source:
		return false
	return super.set_list_preview(source, texture)


## Enabling gives back only what the current state allows: a full list's add button stays
## disabled, an unplayable map's tile stays dim.
func set_row_enabled(row_id: String, enabled: bool) -> bool:
	var seats := _seat_lists.get(row_id, null) as Seats
	if seats != null:
		seats.set_enabled(enabled)
		_absorb()
		return true
	var built := _built_row(row_id)
	if _grid != null and built != null and built.control == _grid:
		_grid.set_enabled(enabled)
		_absorb()
		return true
	return super.set_row_enabled(row_id, enabled)


func _pages_for(declared: MenuManifest.Screen) -> Array[String]:
	var used: Dictionary = {}
	for row: MenuManifest.Row in declared.rows:
		used[_page_of(_placement_of(row))] = true
	var found: Array[String] = []
	for id: String in PAGES:
		if used.has(id):
			found.append(id)
	return found


func _placement_of(row: MenuManifest.Row) -> String:
	if row.kind == "separator":
		return "unplaced"
	return str(PLACEMENT.get(row.id, DEFAULT_PLACEMENT))


## "" for header, bar and unplaced.
func _page_of(placement: String) -> String:
	var page := str(COLUMN_OF.get(placement, placement))
	return page if PAGES.has(page) else ""


## Called by `build` before any row exists, so the whole layout is made here.
func _place_head(title: Label, subtitle: Label) -> void:
	# The context line is this screen's sentence, so the screens declare no subtitle: one
	# would be drawn as a second context line, which the menu consistency suite refuses.
	_context = MenuParts.context_line()
	var header := MenuParts.header(title, subtitle if subtitle != null else _context)
	if subtitle != null:
		header.add_child(_context)
		header.move_child(_context, subtitle.get_index() + 1)
	add_child(header)
	_header_controls = header.get_node("HeaderControls") as HBoxContainer

	var tabs: Array[Dictionary] = []
	for id: String in _pages:
		tabs.append({"id": id, "label": PAGE_LABELS[id]})
	_page_tabs = MenuParts.page_tabs(tabs, select_page)
	add_child(_page_tabs["strip"] as Control)
	_page_stack = MenuParts.page_stack(_pages, UiScale.space(PAGE_FLOOR))
	add_child(_page_stack["stack"] as Control)

	# One column would put each label and its control the window's width apart.
	if _pages.has("rules"):
		var rules := _two_columns("rules", "RulesColumns", "RulesColumn", "AdvancedColumn")
		_columns["rules"] = rules[0]
		_advanced = MenuParts.collapsible("AdvancedToggle", "AdvancedRows", "Advanced")
		(_advanced["toggle"] as Button).toggled.connect(set_advanced_open)
		rules[1].add_child(_advanced["toggle"] as Control)
		rules[1].add_child(_advanced["rows"] as Control)
		_columns["advanced"] = _advanced["rows"]
	if _pages.has("network"):
		var network := _two_columns("network", "NetworkColumns", "NetworkColumn", "SeatsColumn")
		_columns["network"] = network[0]
		_columns["seats"] = network[1]

	_bar = MenuParts.action_bar("ActionBar")
	var band := MenuParts.footer_band(_bar)
	# On the window's bottom edge once the router stretches the screen (`lays_out_page`).
	band.size_flags_vertical = Control.SIZE_EXPAND | Control.SIZE_SHRINK_END
	add_child(band)
	_unplaced = Control.new()
	_unplaced.name = "Unplaced"
	_unplaced.visible = false
	add_child(_unplaced)


## Returned left then right.
func _two_columns(page_id: String, holder_name: String, left_name: String, right_name: String) -> Array[VBoxContainer]:
	var holder := HBoxContainer.new()
	holder.name = holder_name
	holder.add_theme_constant_override("separation", UiScale.gap(40))
	page_node(page_id).add_child(holder)
	var made: Array[VBoxContainer] = []
	for column_name: String in [left_name, right_name]:
		var column := VBoxContainer.new()
		column.name = column_name
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.add_theme_constant_override("separation", UiScale.gap(10))
		holder.add_child(column)
		made.append(column)
	return made


func _place_row(built: Built) -> void:
	var section := _placement_of(built.row)
	match section:
		"header":
			_place_in_header(built)
			return
		"bar":
			_place_in_bar(built)
			return
		"unplaced":
			_unplaced.add_child(built.frame)
			return
	var column := _columns.get(section, null) as Control
	if column == null:
		column = page_node(section)
	column.add_child(built.frame)
	if built.frame is Button:
		built.frame.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN


## The picker moves into the header and its frame into `Unplaced`, so the renderer still finds
## the picker by row id.
func _place_in_header(built: Built) -> void:
	if built.control == null or built.control == built.frame:
		_header_controls.add_child(built.frame)
		return
	built.control.get_parent().remove_child(built.control)
	_unplaced.add_child(built.frame)
	var caption := Label.new()
	caption.name = "Caption_" + built.row.id
	caption.text = built.row.label
	caption.theme_type_variation = MenuLook.MUTED_LABEL
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_header_controls.add_child(caption)
	built.control.custom_minimum_size = Vector2(UiScale.space(250.0), 0.0)
	built.control.size_flags_horizontal = Control.SIZE_FILL
	built.control.tooltip_text = built.row.label
	_header_controls.add_child(built.control)


## A status line that reports a fault says so in its words, not in a second colour.
func _place_in_bar(built: Built) -> void:
	_bar.add_child(built.frame)
	match built.row.id:
		"status":
			var status := built.frame as Label
			if status != null:
				status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				status.size_flags_vertical = Control.SIZE_FILL
				status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		"keys_note":
			var note := built.frame as Label
			if note != null:
				note.autowrap_mode = TextServer.AUTOWRAP_OFF
				note.custom_minimum_size = Vector2.ZERO
				note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	if built.row.kind == "action" and built.row.id == screen.primary:
		_primary_row = built.row.id
	if built.frame is Button:
		built.frame.size_flags_vertical = Control.SIZE_SHRINK_CENTER


## `BAR_LEAD`, then declaration order; `_arrange_bar` still puts the way out left and the
## primary action right.
func _bar_ids() -> Array[String]:
	var order: Array[String] = []
	for id: String in BAR_LEAD:
		var frame := row_frame(id)
		if frame != null and frame.get_parent() == _bar:
			order.append(id)
	for built: Built in _built:
		if built.frame.get_parent() == _bar and not order.has(built.row.id):
			order.append(built.row.id)
	return order


func _build_row(row: MenuManifest.Row) -> Built:
	if row.id == MAP_ROW and row.kind == "list" and _grid == null:
		return _build_map_row(row)
	if SEAT_LISTS.has(row.id) and row.kind == "control" and _store.entry(row.setting) != null:
		return _build_seat_row(row)
	return super._build_row(row)


## No large preview picture: the tiles carry the pictures.
func _build_map_row(row: MenuManifest.Row) -> Built:
	var built := Built.new()
	built.row = row
	_map_source = row.source
	var frame := VBoxContainer.new()
	frame.name = "Row_" + row.id
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.add_theme_constant_override("separation", UiScale.gap(8))
	_grid = MapGrid.new()
	_grid.build(_w, Vector2(UiScale.space(TILE_PREVIEW.x), UiScale.space(TILE_PREVIEW.y)))
	_grid.picked.connect(func(choice_id: String) -> void: pick(_map_source, choice_id))
	frame.add_child(_grid)
	_detail = Label.new()
	_detail.name = "Detail"
	_detail.theme_type_variation = MenuLook.MUTED_LABEL
	_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	frame.add_child(_detail)
	_notice = Label.new()
	_notice.name = "Notice"
	_notice.theme_type_variation = MenuLook.WARNING_LABEL
	_notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice.visible = false
	frame.add_child(_notice)
	built.frame = frame
	built.control = _grid
	return built


func _build_table_map(frame: Control) -> void:
	var surface := StyleBoxFlat.new()
	surface.bg_color = Color("08060399")
	surface.content_margin_left = UiScale.space(32.0)
	surface.content_margin_right = UiScale.space(32.0)
	surface.content_margin_top = UiScale.space(27.0)
	surface.content_margin_bottom = UiScale.space(27.0)
	_table_panel = PanelContainer.new()
	_table_panel.name = "TableMapPanel"
	_table_panel.add_theme_stylebox_override("panel", surface)
	_table_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.add_child(_table_panel)
	_table_columns = HBoxContainer.new()
	_table_columns.add_theme_constant_override("separation", UiScale.gap(54))
	_table_panel.add_child(_table_columns)
	_table_info = VBoxContainer.new()
	_table_info.name = "MapPreviewDetails"
	_table_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_table_info.size_flags_stretch_ratio = 3.0
	_table_info.add_theme_constant_override("separation", UiScale.gap(6))
	_table_columns.add_child(_table_info)
	_table_info.resized.connect(_fit_table_picture)
	var picture_inset := Control.new()
	picture_inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
	picture_inset.custom_minimum_size.y = UiScale.space(5.0)
	_table_info.add_child(picture_inset)

	_table_picture_frame = Panel.new()
	_table_picture_frame.name = "MapPreviewFrame"
	_table_picture_frame.mouse_filter = Control.MOUSE_FILTER_PASS
	var picture_background := StyleBoxFlat.new()
	picture_background.bg_color = Color("252019bc")
	_table_picture_frame.add_theme_stylebox_override("panel", picture_background)
	_table_info.add_child(_table_picture_frame)
	_table_picture = TextureRect.new()
	_table_picture.name = "MapPreview"
	_table_picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_table_picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_table_picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_table_picture.modulate = Color("f3e5d1")
	_table_picture_frame.add_child(_table_picture)
	_table_picture.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_table_missing_picture = Label.new()
	_table_missing_picture.text = "No picture"
	_table_missing_picture.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_table_missing_picture.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_table_picture_frame.add_child(_table_missing_picture)
	_table_missing_picture.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_table_title = _table_label("MapPreviewTitle", 32, Color("f9ca77"))
	_table_title.mouse_filter = Control.MOUSE_FILTER_PASS
	_table_author = _table_label("MapPreviewAuthor", 20, Color("fff1d7"))
	_table_mode_gap = Control.new()
	_table_mode_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_table_mode_gap.custom_minimum_size.y = UiScale.space(16.0)
	_table_info.add_child(_table_mode_gap)
	_table_mode = _table_label("MapPreviewMode", 22, Color("fff6df"))
	_table_players = _table_label("MapPreviewPlayers", 20, Color("fff1d7"))
	_table_notice = _table_label("MapPreviewNotice", 20, Color("ffce89"))
	_table_notice.visible = false


func _table_label(node_name: String, point_size: int, ink: Color) -> Label:
	var label := Label.new()
	label.name = node_name
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.add_theme_font_size_override("font_size", UiScale.font(point_size))
	label.add_theme_color_override("font_color", ink)
	label.add_theme_color_override("font_shadow_color", Color.BLACK)
	label.add_theme_constant_override("shadow_offset_y", 1)
	_table_info.add_child(label)
	label.minimum_size_changed.connect(_fit_table_picture)
	return label


func _fit_table_picture() -> void:
	if not _table_layout or _table_picture_frame == null:
		return
	var available := _table_columns.size.y
	var gap := float(_table_info.get_theme_constant("separation"))
	for child: Control in _table_info.get_children():
		if child != _table_picture_frame and child.visible:
			available -= child.get_combined_minimum_size().y + gap
	var in_aspect := floorf(_table_info.size.x / TABLE_PREVIEW_ASPECT)
	_table_picture_frame.custom_minimum_size.y = clampf(available, 0.0, in_aspect)


## The control is the add button, so `row_control(<row>)` reaches something a player presses.
func _build_seat_row(row: MenuManifest.Row) -> Built:
	var spec: Dictionary = SEAT_LISTS[row.id]
	var built := Built.new()
	built.row = row
	var seats := Seats.new()
	seats.build(_w, "Row_" + row.id, str(spec["add_text"]), str(spec["add_name"]),
		str(spec["remove_tip"]))
	seats.add_requested.connect(_step_seats.bind(row.id, 1))
	seats.remove_requested.connect(func(_seat: int) -> void: _step_seats(row.id, -1))
	_seat_lists[row.id] = seats
	built.frame = seats
	built.control = seats.add_button()
	return built


## A seat row's control is a Button, not the declared slider; `_write_seats` draws it.
func _refresh_control(built: Built, current: Dictionary) -> void:
	if _seat_lists.get(built.row.id, null) == built.frame:
		return
	super._refresh_control(built, current)


## Through the clamped path, so a value past the setting's bounds snaps back.
func _step_seats(row_id: String, delta: int) -> void:
	var setting := _setting_of(row_id)
	if setting.is_empty():
		return
	_edited_clamped(setting, float(int(_store.value(setting)) + delta))


func _write_seats() -> void:
	for row_id: Variant in _seat_lists:
		var setting := _setting_of(str(row_id))
		var declared: SettingsRegistry.Entry = _store.entry(setting)
		if declared == null:
			continue
		var count := int(_store.value(setting))
		(_seat_lists[row_id] as Seats).show_rows(_seats_for(str(row_id), count),
			count < int(declared.maximum), count > int(declared.minimum))


## You first when you play, then the bots or the open seats.
func _seats_for(row_id: String, count: int) -> Array[Dictionary]:
	var spec: Dictionary = SEAT_LISTS[row_id]
	var rows: Array[Dictionary] = []
	var others := count
	if _viewer_plays:
		rows.append({"kind": "you", "name": _your_name()})
		if bool(spec["counts_you"]):
			others = count - 1
	var skill := _option_text(SKILL_ROW)
	for index: int in maxi(0, others):
		if str(spec["seat"]) == "bot":
			rows.append({"kind": "bot", "name": "Bot %d" % (index + 1), "skill": skill})
		else:
			rows.append({"kind": "open", "name": "Open seat"})
	return rows


func _your_name() -> String:
	var player := str(_store.value(PLAYER_NAME_SETTING)) if _store.has(PLAYER_NAME_SETTING) else ""
	return "You" if player.is_empty() else player + " (you)"


func _write_map_text() -> void:
	if _grid == null:
		return
	var chosen := _grid.entry(_grid.selected_id())
	var notice := str(chosen.get("notice", ""))
	var detail := _without_rules(str(chosen.get("detail", "")))
	_writer.text(_detail, detail)
	_writer.text(_notice, notice)
	_writer.shown(_notice, not _table_layout and not notice.is_empty())
	if _table_layout:
		_write_table_map(chosen, detail, notice)


func _write_table_map(chosen: Dictionary, detail: String, notice: String) -> void:
	var title := str(chosen.get("label", "No playable maps"))
	var lines := detail.split("\n", false, 2)
	var author := ""
	# Catalogue blurbs start with the map title. The list keeps the diagnostic suffix.
	if not lines.is_empty() and (title == lines[0] or title.begins_with(lines[0] + " (")):
		title = lines[0]
		lines.remove_at(0)
		if not lines.is_empty() and lines[0].begins_with("by "):
			author = lines[0]
			lines.remove_at(0)
		detail = "\n".join(lines)
	_writer.text(_table_title, title.to_upper())
	_writer.text(_table_author, author)
	_writer.shown(_table_author, not author.is_empty())
	_w.tooltip(_table_title, detail)
	_w.tooltip(_table_picture_frame, detail)
	_writer.text(_table_notice, notice)
	_writer.shown(_table_notice, not notice.is_empty())
	if _table_panel.is_visible_in_tree():
		var picture := _grid.picture_for(str(chosen.get("picture", "")))
		_w.texture(_table_picture, picture)
		_w.shown(_table_missing_picture, picture == null)
	_fit_table_picture()


## Drops lines that are only a rule ("-----" in an arena file): the look groups by space,
## never by a drawn line, and the blurb has three lines only.
static func _without_rules(text: String) -> String:
	var kept: PackedStringArray = []
	for line: String in text.split("\n"):
		var bare := line.strip_edges()
		if bare.length() >= 3 and bare.lstrip("-=_*~#").is_empty():
			continue
		kept.append(line)
	return "\n".join(kept).strip_edges()


## "Deathmatch on Canyon · you and 4 bots · 8 player seats", each part only when the screen
## has its row.
func _write_context() -> void:
	if _context == null:
		return
	var parts: Array[String] = []
	var map_id := "" if _grid == null else _grid.selected_id()
	var asked := str(_value_of(MODE_ROW))
	# The mode that will run: a du_ map plays Duel and a br_ map Bank Robbery whatever is asked.
	var mode := ModeChoice.label_for(asked if map_id.is_empty() else ModeChoice.effective_gametype(map_id, asked))
	var map_label := "" if _grid == null else str(_grid.entry(map_id).get("label", ""))
	parts.append(mode if map_label.is_empty() else "%s on %s" % [mode, map_label])
	if not _setting_of(BOTS_ROW).is_empty():
		parts.append(_who_plays(int(_value_of(BOTS_ROW))))
	if not _setting_of(SLOTS_ROW).is_empty():
		var seats := int(_value_of(SLOTS_ROW))
		parts.append("1 player seat" if seats == 1 else "%d player seats" % seats)
	_writer.text(_context, " · ".join(parts))
	if _table_layout:
		var players := " · ".join(parts.slice(1))
		_writer.text(_table_mode, mode)
		_writer.text(_table_players, players.left(1).to_upper() + players.substr(1))
		_writer.shown(_table_mode_gap, not map_id.is_empty())
		_writer.shown(_table_mode, not map_id.is_empty())
		_writer.shown(_table_players, not map_id.is_empty() and not players.is_empty())


func _who_plays(bots: int) -> String:
	var counted := "no bots" if bots == 0 else ("1 bot" if bots == 1 else "%d bots" % bots)
	if not _viewer_plays:
		return counted
	return "you alone" if bots == 0 else "you and " + counted


func _reserve_detail_height() -> void:
	if _detail == null:
		return
	var font := _detail.get_theme_font("font")
	var font_size := _detail.get_theme_font_size("font_size")
	var line: float = font.get_height(font_size) + float(_detail.get_theme_constant("line_spacing"))
	_detail.custom_minimum_size = Vector2(0.0, ceilf(line * float(DETAIL_LINES)))


## One `writes` counter for the whole screen.
func _absorb() -> void:
	writes += _w.writes
	_w.writes = 0


## "" when the screen has no such control row.
func _setting_of(row_id: String) -> String:
	var built := _built_row(row_id)
	return "" if built == null or built.row.kind != "control" else built.row.setting


func _value_of(row_id: String) -> Variant:
	var setting := _setting_of(row_id)
	return null if setting.is_empty() else _store.value(setting)


## "Easy", or "".
func _option_text(row_id: String) -> String:
	var setting := _setting_of(row_id)
	if setting.is_empty():
		return ""
	return _option_label(_store.entry(setting), _store.value(setting))
