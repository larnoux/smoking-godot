# SPDX-License-Identifier: GPL-2.0-or-later
extends VBoxContainer
## The game mode first, then only the maps that play it. Knows neither a host nor what a choice
## leads to: it is given plain values and answers with two signals.

signal mode_chosen(mode: String)
signal map_chosen(map_id: String)

const LoadingScreen = preload("res://scripts/presentation/ui/loading_screen.gd")
const Look = preload("res://scripts/presentation/ui/admin_panel_theme.gd")
const MapTile = preload("res://scripts/presentation/admin/admin_map_tile.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const ModeMaps = preload("res://scripts/domain/match/mode_maps.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")

## More maps than this are left out rather than built later.
const MAX_MAPS := 96
const PREVIEW_SIZE := Vector2(380.0, 236.0)
const MODE_HEADING := "1. Game mode"
const MODE_HINT := "Pick the mode first. The maps below are the ones that can play it."
const MAP_HEADING := "2. Map"
const MAP_HEADING_ALONE := "Map"

var _w: Write
var _mode: String = ""
var _current_map: String = ""
var _chosen_map: String = ""
var _rows: Array[Dictionary] = []
var _mode_buttons: Dictionary = {}
var _mode_section := VBoxContainer.new()
var _map_heading := Label.new()
var _map_count := Label.new()
var _scroll := ScrollContainer.new()
var _tiles: Array[MapTile] = []
var _tile_signature: String = ""
var _is_revealed: bool = false
var _pictures: Dictionary = {}


func build(writer: Write, columns: int) -> void:
	_w = writer
	name = "MapPage"
	add_theme_constant_override("separation", UiScale.gap(10))
	_build_modes()
	_add_head(self, _map_heading, "MapHeading", _map_count, "MapCount")
	_build_grid(columns)


func _build_modes() -> void:
	_mode_section.name = "ModeSection"
	_mode_section.add_theme_constant_override("separation", UiScale.gap(8))
	add_child(_mode_section)
	var heading := Label.new()
	heading.text = MODE_HEADING
	var hint := Label.new()
	hint.text = MODE_HINT
	_add_head(_mode_section, heading, "ModeHeading", hint, "ModeHint")
	var row := HFlowContainer.new()
	row.name = "ModeRow"
	row.add_theme_constant_override("h_separation", UiScale.gap(8))
	row.add_theme_constant_override("v_separation", UiScale.gap(8))
	_mode_section.add_child(row)
	for mode: String in ModeChoice.GAMETYPES:
		var button := Button.new()
		button.name = "Mode_%s" % mode
		button.text = ModeChoice.label_for(mode)
		button.theme_type_variation = MenuLook.PAGE_TAB
		button.toggle_mode = true
		button.pressed.connect(_on_mode_pressed.bind(mode))
		_mode_buttons[mode] = button
		row.add_child(button)


func _build_grid(columns: int) -> void:
	_scroll.name = "MapScroll"
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.follow_focus = true
	add_child(_scroll)
	var grid := GridContainer.new()
	grid.name = "MapGrid"
	grid.columns = columns
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", UiScale.gap(12))
	grid.add_theme_constant_override("v_separation", UiScale.gap(12))
	_scroll.add_child(grid)
	for index: int in MAX_MAPS:
		var tile := MapTile.new()
		tile.build(index, _w, Vector2(UiScale.space(PREVIEW_SIZE.x), UiScale.space(PREVIEW_SIZE.y)))
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.map_chosen.connect(map_chosen.emit)
		grid.add_child(tile)
		_tiles.append(tile)


static func _add_head(parent: Control, title: Label, title_name: String, detail: Label, detail_name: String) -> void:
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", UiScale.gap(14))
	parent.add_child(head)
	title.name = title_name
	title.theme_type_variation = Look.COLUMN_TITLE_FREE
	detail.name = detail_name
	detail.theme_type_variation = Look.DIM_LABEL
	for label: Label in [title, detail]:
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		head.add_child(label)


## The page is being looked at: from the first time on it loads pictures. Scrolls to the map in question.
func reveal() -> void:
	_is_revealed = true
	_draw_tiles()
	_scroll_to_chosen_map()


## `rows` are an admin state's maps. With no `modes` to choose from, every map is shown.
func show_maps(rows: Array, modes: Array[String], mode: String, current_map: String, chosen_map: String) -> void:
	var has_modes: bool = not modes.is_empty()
	var is_other_mode: bool = mode != _mode
	_mode = mode
	_current_map = current_map
	_chosen_map = chosen_map
	_rows.assign(ModeMaps.rows_for(rows, mode) if has_modes else rows)
	_w.shown(_mode_section, has_modes)
	for id: String in _mode_buttons:
		_w.shown(_mode_buttons[id], modes.has(id))
		_w.pressed(_mode_buttons[id], id == mode)
	_w.text(_map_heading, MAP_HEADING if has_modes else MAP_HEADING_ALONE)
	_w.text(_map_count, _count_text() if has_modes else "")
	_draw_tiles()
	if _is_revealed and is_other_mode:
		_scroll_to_chosen_map()


func _count_text() -> String:
	if _rows.is_empty():
		return ModeChoice.no_map_words(_mode)
	return "%d %s can play %s" % [_rows.size(), "map" if _rows.size() == 1 else "maps", ModeChoice.label_for(_mode)]


func _draw_tiles() -> void:
	var shown: Array[Dictionary] = _rows.slice(0, MAX_MAPS)
	_free_tile_names(",".join(PackedStringArray(shown.map(func(row: Dictionary) -> String: return str(row["id"])))))
	for index: int in MAX_MAPS:
		if index >= shown.size():
			_tiles[index].hide_tile()
			continue
		var row: Dictionary = shown[index]
		var id: String = str(row["id"])
		_tiles[index].show_map(row, id == _current_map, id == _chosen_map, _picture(str(row.get("levelshot_path", ""))))


## Tiles about to hold other maps go back to their spare names first, so no two ever share one.
func _free_tile_names(signature: String) -> void:
	if signature == _tile_signature:
		return
	_tile_signature = signature
	for tile: MapTile in _tiles:
		_w.property(tile, "name", StringName("MapTile_pool_%02d" % tile.pool_index))


## Null for a map with no picture; the tile draws a placeholder.
func _picture(path: String) -> Texture2D:
	if not _is_revealed or path.is_empty():
		return null
	if not _pictures.has(path):
		_pictures[path] = LoadingScreen.load_texture(path)
	return _pictures[path] as Texture2D


## In the next frame: the tiles must be laid out before the list can scroll.
func _scroll_to_chosen_map() -> void:
	if is_inside_tree() and not get_tree().process_frame.is_connected(_show_chosen_map):
		get_tree().process_frame.connect(_show_chosen_map, CONNECT_ONE_SHOT)


func _show_chosen_map() -> void:
	for wanted: String in [_chosen_map, _current_map]:
		for tile: MapTile in _tiles:
			if tile.visible and tile.map_id == wanted:
				_scroll.ensure_control_visible(tile)
				return


## A press also toggles the button, which must keep showing the mode it was given.
func _on_mode_pressed(mode: String) -> void:
	(_mode_buttons[mode] as Button).set_pressed_no_signal(mode == _mode)
	if mode != _mode:
		mode_chosen.emit(mode)


## Read from the controls themselves, for suites.
func read_back() -> Dictionary:
	var modes: Array[Dictionary] = []
	for id: String in _mode_buttons:
		var button: Button = _mode_buttons[id]
		if _mode_section.visible and button.visible:
			modes.append({"id": id, "label": button.text, "chosen": button.button_pressed})
	var tiles: Array[Dictionary] = []
	for tile: MapTile in _tiles:
		if tile.visible:
			tiles.append(tile.read_back())
	return {"modes": modes, "map_count": _map_count.text, "tiles": tiles}
