# SPDX-License-Identifier: GPL-2.0-or-later
extends ScrollContainer
## A press emits picked(id). Only the owner calls select so clicks and programmatic
## choices follow the same path.

signal picked(choice_id: String)

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")
const MapTile = preload("res://scripts/presentation/admin/admin_map_tile.gd")
const LoadingScreen = preload("res://scripts/presentation/ui/loading_screen.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

## The gallery's pool size, the admin panel's; the table list can grow past it.
const MAX_TILES: int = 96
const COLUMNS: int = 5
const TABLE_ROWS: float = 9.0
const TABLE_ROW_FLOOR: float = 48.0
## Two lists that agree on these draw the same grid, whatever else they carry.
const DRAWN_FIELDS: Array[String] = ["id", "label", "enabled", "detail", "notice", "picture"]

var _w: Write = null
var _grid: GridContainer
var _tiles: Array[MapTile] = []
var _preview_size: Vector2
var _tile_minimum: Vector2
var _table_layout: bool = false
## A page has no system font to take the sign from, and the row is coloured as well.
var _chosen_mark := "" if BrowserPage.is_here() else "  ✓"
var _row_minimum: Vector2
var _table_styles: Dictionary = {}
var _choices: Array[Dictionary] = []
var _selected: String = ""
var _pictures_loaded: bool = false
var _enabled: bool = true
## Waits for a layout in which the chosen tile has its place.
var _reveal_pending: bool = false
var _entry_reveal: bool = false
var _layout_stale: bool = true
## picture path -> Texture2D, or null.
var _pictures: Dictionary = {}


## One tile to measure the gallery; the pool grows to fit each catalogue and is reused.
func build(writer: Write, preview_size: Vector2) -> void:
	_w = writer
	_preview_size = preview_size
	name = "MapGrid"
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_grid = GridContainer.new()
	_grid.name = "Tiles"
	_grid.columns = COLUMNS
	_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grid.add_theme_constant_override("h_separation", UiScale.gap(10))
	_grid.add_theme_constant_override("v_separation", UiScale.gap(10))
	_grid.sort_children.connect(_on_tiles_sorted)
	resized.connect(_on_resized)
	add_child(_grid)
	_grow_pool(1)
	_tile_minimum = _tiles[0].custom_minimum_size


func _grow_pool(count: int) -> void:
	for index: int in range(_tiles.size(), count):
		var tile := MapTile.new()
		tile.build(index, _w, _preview_size)
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.map_chosen.connect(_on_tile_pressed)
		_grid.add_child(tile)
		_tiles.append(tile)
		if _table_layout:
			_set_row_layout(tile, true)


func set_table_layout(enabled: bool) -> void:
	if _table_layout == enabled:
		return
	_table_layout = enabled
	_layout_stale = true
	_grid.columns = 1 if enabled else COLUMNS
	_grid.add_theme_constant_override("v_separation", 0 if enabled else UiScale.gap(10))
	follow_focus = enabled
	if enabled:
		if _table_styles.is_empty():
			_build_table_styles()
		_row_minimum = _table_row_minimum()
	for tile: MapTile in _tiles:
		_set_row_layout(tile, enabled)
	if enabled:
		_grow_pool(_choices.size())
	_draw_tiles()
	reveal_selected()


func _set_row_layout(tile: MapTile, enabled: bool) -> void:
	(tile.get_node("Card") as Control).visible = not enabled
	tile.custom_minimum_size = _row_minimum if enabled else _tile_minimum
	tile.alignment = HORIZONTAL_ALIGNMENT_LEFT if enabled else HORIZONTAL_ALIGNMENT_CENTER
	tile.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS if enabled else TextServer.OVERRUN_NO_TRIMMING
	# Invalidate the tile and its Card once for the whole change of skin.
	tile.begin_bulk_theme_override()
	if enabled:
		tile.add_theme_font_size_override("font_size", UiScale.font(25))
		for state: String in ["hover", "pressed", "hover_pressed", "focus"]:
			tile.add_theme_stylebox_override(state, _table_styles[state])
	else:
		tile.text = ""
		tile.remove_theme_font_size_override("font_size")
		for state: String in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
			tile.remove_theme_stylebox_override(state)
		for state: String in ["font_color", "font_hover_color", "font_focus_color"]:
			tile.remove_theme_color_override(state)
	tile.end_bulk_theme_override()


func _build_table_styles() -> void:
	_table_styles = {
		"plain": _row_style(Color.TRANSPARENT),
		"band": _row_style(Color(0, 0, 0, 0.20)),
		"chosen": _row_style(Color("83501cc7"), Color("ffca6b")),
		"chosen_hover": _row_style(Color("965f26dd"), Color("ffca6b")),
		"hover": _row_style(Color("734d2bac")),
		"pressed": _row_style(Color("a06927d9"), Color("ffca6b")),
		"focus": _row_style(Color(1.0, 0.82, 0.50, 0.16), Color("ffe2ab")),
	}
	_table_styles["hover_pressed"] = _table_styles["pressed"]


static func _row_style(fill: Color, mark: Color = Color.TRANSPARENT) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.border_width_left = UiScale.gap(5)
	box.border_color = mark
	box.content_margin_left = UiScale.space(20.0)
	box.content_margin_right = UiScale.space(20.0)
	box.content_margin_top = 0.0
	box.content_margin_bottom = 0.0
	return box


func _table_row_minimum() -> Vector2:
	return Vector2(0.0, maxf(UiScale.space(TABLE_ROW_FLOOR), floorf(size.y / TABLE_ROWS)))


func _on_resized() -> void:
	if _table_layout:
		var wanted := _table_row_minimum()
		if wanted != _row_minimum:
			_row_minimum = wanted
			_layout_stale = true
			for tile: MapTile in _tiles:
				tile.custom_minimum_size = wanted
			reveal_selected()
	_reveal_if_laid_out()


## The same list again writes nothing. An absent or unplayable `selected_id` falls back to
## the first playable choice. Returns true when the choices changed.
func set_choices(choices: Array[Dictionary], selected_id: String) -> bool:
	var changed := not _same(choices)
	if changed:
		var count_changed := choices.size() != _choices.size() if _table_layout \
			else mini(choices.size(), MAX_TILES) != mini(_choices.size(), MAX_TILES)
		if count_changed:
			_layout_stale = true
		_choices.assign(choices.duplicate(true))
		_w.writes += 1
		# Reassigned tiles go back to their spare names first, so no two ever share one.
		for tile: MapTile in _tiles:
			_w.property(tile, "name", StringName("MapTile_pool_%02d" % tile.pool_index))
		_grow_pool(_choices.size() if _table_layout else mini(_choices.size(), MAX_TILES))
		if not _table_layout and _pictures_loaded:
			_load_missing_pictures()
	var wanted := selected_id if _playable(selected_id) else _first_playable()
	var moved := _selected != wanted
	if moved:
		_selected = wanted
		_w.writes += 1
	_draw_tiles()
	if changed or moved:
		reveal_selected()
	return changed


## False, changing nothing, when no playable choice has that id.
func select(id: String) -> bool:
	if not _playable(id):
		return false
	if _selected != id:
		_selected = id
		_w.writes += 1
		_draw_tiles()
		reveal_selected()
	elif _table_layout:
		reveal_selected()
	return true


## Enabling re-disables exactly the unplayable tiles; `select` still works while disabled.
func set_enabled(enabled: bool) -> void:
	if _enabled == enabled:
		return
	_enabled = enabled
	_draw_tiles()


func is_enabled() -> bool:
	return _enabled


func selected_id() -> String:
	return _selected


func ids() -> Array[String]:
	var found: Array[String] = []
	for choice: Dictionary in _choices:
		found.append(str(choice.get("id", "")))
	return found


func entry(id: String) -> Dictionary:
	for choice: Dictionary in _choices:
		if str(choice.get("id", "")) == id:
			return choice.duplicate(true)
	return {}


func tile_for(id: String) -> Button:
	for tile: MapTile in _tiles:
		if tile.visible and tile.map_id == id:
			return tile
	return null


## Once; later lists load only the paths not yet seen.
func load_pictures() -> void:
	if not _table_layout and _load_missing_pictures():
		_draw_tiles()


## The table view's on-demand load, sharing the gallery's cache.
func picture_for(path: String) -> Texture2D:
	if not path.is_empty() and not _pictures.has(path):
		_pictures[path] = LoadingScreen.load_texture(path)
	return _pictures.get(path, null) as Texture2D


## Now if laid out and on screen, else at the next sort or resize. At most one scroll per call.
func reveal_selected(entering: bool = false) -> void:
	_reveal_pending = true
	_entry_reveal = _entry_reveal or (_table_layout and entering)
	_reveal_if_laid_out()


func _on_tiles_sorted() -> void:
	_layout_stale = false
	_reveal_if_laid_out()


func _reveal_if_laid_out() -> void:
	if not _reveal_pending:
		return
	var tile := tile_for(_selected)
	if tile == null:
		_reveal_pending = false
		_entry_reveal = false
		return
	# Not before the view is a tile tall: on a screen's first frame it is shorter than its page,
	# and a tile scrolled to then ends above the view once it grows downwards.
	if _layout_stale or not is_visible_in_tree() or tile.size.y <= 0.0 or size.y < tile.size.y:
		return
	_reveal_pending = false
	if _table_layout and _entry_reveal:
		# On entry, align the top to a complete row and leave two preceding choices in view.
		scroll_vertical = maxi(0, roundi(tile.position.y - 2.0 * tile.size.y))
	else:
		if not get_global_rect().encloses(tile.get_global_rect()):
			ensure_control_visible(tile)
		if _table_layout:
			_snap_table_scroll(tile)
	_entry_reveal = false


func _snap_table_scroll(tile: Button) -> void:
	# Snap a partial top row to the next full one, keeping the selected row wholly in view.
	var step := tile.size.y
	var next_top := ceilf(float(scroll_vertical) / step) * step
	var earliest := maxf(0.0, ceilf((tile.position.y + step - size.y) / step) * step)
	scroll_vertical = roundi(clampf(next_top, earliest, tile.position.y))


func _load_missing_pictures() -> bool:
	var before := _pictures.size()
	var first := not _pictures_loaded
	_pictures_loaded = true
	for index: int in mini(_choices.size(), MAX_TILES):
		picture_for(str(_choices[index].get("picture", "")))
	return first or before != _pictures.size()


func _draw_tiles() -> void:
	var count := _choices.size() if _table_layout else mini(_choices.size(), MAX_TILES)
	for index: int in _tiles.size():
		var tile: MapTile = _tiles[index]
		if index >= count:
			tile.hide_tile()
			continue
		var choice: Dictionary = _choices[index]
		if _table_layout:
			_draw_table_row(tile, choice, index)
			continue
		var id := str(choice.get("id", ""))
		var playable := bool(choice.get("enabled", true))
		var picture: Texture2D = _pictures.get(str(choice.get("picture", "")), null) as Texture2D
		tile.show_map({
			"id": id, "label": str(choice.get("label", id)), "playable": playable,
			"reason": str(choice.get("notice", "")), "missing_for": [],
		}, false, id == _selected, picture)
		_w.disabled(tile, not (playable and _enabled))


func _draw_table_row(tile: MapTile, choice: Dictionary, index: int) -> void:
	var id := str(choice.get("id", ""))
	var label := str(choice.get("label", id))
	var chosen := id == _selected and not id.is_empty()
	_w.property(tile, "map_id", id)
	_w.property(tile, "name", StringName("MapTile_" + id))
	_w.shown(tile, true)
	_w.disabled(tile, not (_enabled and bool(choice.get("enabled", true))))
	_w.text(tile, label + _chosen_mark if chosen else label)
	var detail := str(choice.get("detail", ""))
	var tooltip := label if detail.is_empty() else detail
	var notice := str(choice.get("notice", ""))
	if not notice.is_empty() and not tooltip.ends_with(notice):
		tooltip += "\n" + notice
	_w.tooltip(tile, tooltip)
	var stripe: StyleBox = _table_styles["plain" if index % 2 == 0 else "band"]
	var fill: StyleBox = _table_styles["chosen"] if chosen else stripe
	_w.stylebox(tile, "normal", fill)
	_w.stylebox(tile, "disabled", fill)
	_w.stylebox(tile, "hover", _table_styles["chosen_hover" if chosen else "hover"])
	var ink := Color("ffe2a5") if chosen else Color("fff2d9")
	for state: String in ["font_color", "font_hover_color", "font_focus_color"]:
		_w.colour(tile, state, ink)


func _on_tile_pressed(id: String) -> void:
	if _enabled and _playable(id):
		picked.emit(id)


func _playable(id: String) -> bool:
	if id.is_empty():
		return false
	for choice: Dictionary in _choices:
		if str(choice.get("id", "")) == id:
			return bool(choice.get("enabled", true))
	return false


func _first_playable() -> String:
	for choice: Dictionary in _choices:
		if bool(choice.get("enabled", true)):
			return str(choice.get("id", ""))
	return ""


func _same(wanted: Array[Dictionary]) -> bool:
	if wanted.size() != _choices.size():
		return false
	for index: int in wanted.size():
		for field: String in DRAWN_FIELDS:
			if _choices[index].get(field, null) != wanted[index].get(field, null):
				return false
	return true
