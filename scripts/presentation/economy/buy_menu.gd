# SPDX-License-Identifier: GPL-2.0-or-later
class_name DeathmatchBuyMenu
extends Control
## Source-style purchase menu: observes a value snapshot and emits purchase intent only.

signal purchase_requested(item_id: String)
signal close_requested()

const DeathmatchEconomy = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const BuyMenuRows = preload("res://scripts/domain/loadouts/buy_menu_rows.gd")
const BuyMenuCategories = preload("res://scripts/presentation/economy/buy_menu_categories.gd")
const QuakeBitmapFont = preload("res://scripts/adapters/fonts/quake_bitmap_font.gd")
const MenuAudio = preload("res://scripts/presentation/menu/menu_audio.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const PRIVATE_ART_ROOT := "res://assets/_restricted_upstream/sg_pak0/ui/wq3_assets/"
## Kept in `_private_art`, so a caller that stubs the art also stubs the composite.
const HIGHLIGHT_CACHE_KEY := "buy_row_highlight"
const PRIVATE_CONTENT_ROOT := "res://assets/_restricted_upstream/sg_pak0/"
## Deliberate deviation: the original buy menu is silent (`buymenu.menu` has no sound; `buySound`
## is commented out and `buy_sound.wav` is not in the pak). `menu1.wav` is the original's popup
## and list sound. Only an accepted purchase clicks, so the sound means "bought".
const BUY_CLICK_SOUND := "sound/misc/menu1.wav"
const PREVIEW_ASSETS := {
	"weapon_remington58": "hud/weapons/rem58.tga", "weapon_schofield": "hud/weapons/schofield.tga", "weapon_peacemaker": "hud/weapons/peacemaker.tga",
	"weapon_winch66": "hud/weapons/winch66.tga", "weapon_lightning": "hud/weapons/lightning.tga", "weapon_sharps": "hud/weapons/sharps.tga",
	"weapon_shotgun": "hud/weapons/remington.tga", "weapon_sawedoff": "hud/weapons/sawedoff.tga", "weapon_winch97": "hud/weapons/winch97.tga",
	"weapon_gatling": "hud/weapons/gatling.tga", "item_boiler_plate": "hud/weapons/boiler.tga", "item_scope": "hud/weapons/scope.tga",
	"item_belt": "hud/weapons/belt.tga", "weapon_knife": "hud/weapons/knife.tga", "weapon_dynamite": "hud/weapons/dynamite.tga",
	"weapon_molotov": "hud/weapons/molotov.tga", "ammo_bullets": "hud/weapons/coins.tga", "ammo_cartridges": "hud/weapons/coins.tga",
}
## `ui/buymenu.menu` `textscale` values; the row numbers measure at big-font scale against
## the original 800x600 captures.
const ROW_TEXT_SCALE := 0.26
const INFO_TEXT_SCALE := 0.25
const NUMBER_TEXT_SCALE := 0.4
## CG_ITEMBOX card lines, measured from the original glyph widths.
const CARD_TEXT_SCALE := 0.28
## Source `textaligny` in 640x480 units: Quake puts the baseline at `rect.y + textaligny`.
const ROW_TEXT_BASELINE := 19.0
const INFO_TEXT_BASELINE := 5.0
## Measured from the original 800x600 captures.
const NUMBER_TEXT_BASELINE := 21.4
const NUMBER_TEXT_INSET := 2.0
## The measured peak of the original glyphs: grey, not a full ammo route's gold.
const NUMBER_TEXT_COLOR := Color8(196, 190, 181)
## Measured from the original `buy_pistols` capture.
const CARD_COST_BASELINE := 99.0
const CARD_STATUS_BASELINE := 113.5
const CARD_TEXT_X := 35.0
## Card-local 640x480 units, solved from the original capture's sprite extents.
const CARD_PREVIEW_RECT := Rect2(24.0, 32.0, 144.0, 48.0)
## CG_ITEMBOX darkens the inner panel before the picture and text; measured from the
## original capture, whose interior reads 0.39 of the undarkened art.
const CARD_FILL_RECT := Rect2(24.8, 28.0, 141.6, 95.2)
const CARD_FILL_ALPHA := 0.61
## Source `textalignx`.
const CATEGORY_TEXT_INSET := 5.0
const ITEM_TEXT_INSET := 10.0
## 640x480 units, for when the private Quake glyph atlas is absent.
const FALLBACK_TEXT_SIZES := {ROW_TEXT_SCALE: 10, INFO_TEXT_SCALE: 8, NUMBER_TEXT_SCALE: 13, CARD_TEXT_SCALE: 11}
const SOURCE_CATEGORIES: Array[Dictionary] = BuyMenuCategories.SOURCE_CATEGORIES

var _economy: DeathmatchEconomy = DeathmatchEconomy.new()
var _snapshot: Dictionary = {}
var _buying_enabled := true
var _blocked_reason := ""
var _open := false
## Built in `_ready`, so no node is added while a click is dispatched. Null outside a tree.
var _audio: MenuAudio = null
var _feedback := ""
var _rows: Array[Dictionary] = []
## Empty is the source menu's initial state: no item menu or card until a category is chosen.
var _selected_category := ""
var _selected_item_id := ""
## Tracked apart from the selection: the original rail draws no resting highlight.
var _focus_pane := ""
var _focus_index := -1
var _refreshing := false
## Separates "no snapshot yet" from an empty one.
var _snapshot_seeded := false
var _detail_label: Label
var _status_label: Label
var _preview_rect: TextureRect
var _category_host: Control
var _item_host: Control
var _private_art: Dictionary = {}

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = _open
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_ALL
	resized.connect(_layout)
	_audio = MenuAudio.new()
	add_child(_audio)
	_audio.configure({"root": PRIVATE_CONTENT_ROOT, "default": BUY_CLICK_SOUND})
	_rebuild()

func update_snapshot(snapshot: Dictionary, buying_enabled: bool = true, blocked_reason: String = "") -> void:
	# The host republishes an unchanged economy every tick, and a rebuild costs milliseconds.
	if _snapshot_seeded and buying_enabled == _buying_enabled and blocked_reason == _blocked_reason and snapshot == _snapshot:
		return
	_snapshot_seeded = true
	_snapshot = snapshot.duplicate(true)
	_buying_enabled = buying_enabled
	_blocked_reason = blocked_reason
	_rows = BuyMenuRows.rows(_economy, _snapshot, _buying_enabled, _blocked_reason)
	if not _selected_category.is_empty() and (_selected_item_id.is_empty() or _row_by_id(_selected_item_id).is_empty()):
		var rows := _category_rows(_selected_category)
		_selected_item_id = str(rows[0].get("item_id", "")) if not rows.is_empty() else ""
	_refresh_ui()

func show_result(transaction: Dictionary) -> void:
	_feedback = BuyMenuCategories.purchase_feedback(transaction)
	_refresh_ui()

func set_open(value: bool) -> void:
	if _open == value: return
	_open = value
	if value:
		_feedback = ""
		_selected_category = ""
		_selected_item_id = ""
		_clear_focus()
	visible = value
	mouse_filter = Control.MOUSE_FILTER_STOP if value else Control.MOUSE_FILTER_IGNORE
	_rebuild()
	if value: grab_focus()

func is_open() -> bool: return _open
func menu_rows() -> Array[Dictionary]: return _rows.duplicate(true)
func selected_category() -> String: return _selected_category

## Number keys, `0` and the close gestures are original. Cursor keys and Enter are a port
## addition: they move the mouse's highlight and never change what a numbered key does.
func handle_shortcut(keycode: Key) -> bool:
	if not _open:
		return false
	if keycode in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		return _handle_cursor_key(keycode)
	if keycode == KEY_0 and not _selected_category.is_empty():
		_selected_category = ""
		_selected_item_id = ""
		_rebuild()
		return true
	if keycode < KEY_1 or keycode > KEY_9:
		return false
	var item_index := int(keycode) - int(KEY_1)
	if _selected_category.is_empty():
		if item_index == 5:
			_purchase_pressed("ammo_bullets", true)
			return true
		if item_index == 6:
			_purchase_pressed("ammo_cartridges", true)
			return true
		if item_index < SOURCE_CATEGORIES.size():
			select_category(str(SOURCE_CATEGORIES[item_index].id))
		return true
	var rows := _category_rows(_selected_category)
	if item_index >= rows.size():
		return true
	_purchase_pressed(str(rows[item_index].get("item_id", "")), true)
	return true

func _handle_cursor_key(keycode: Key) -> bool:
	var in_items := _focus_pane == "items" and not _selected_category.is_empty()
	var count := _category_rows(_selected_category).size() if in_items else SOURCE_CATEGORIES.size()
	if keycode == KEY_UP or keycode == KEY_DOWN:
		if count <= 0:
			return true
		var step := -1 if keycode == KEY_UP else 1
		var next := 0 if _focus_index < 0 else wrapi(_focus_index + step, 0, count)
		_set_focus("items" if in_items else "categories", next)
		return true
	if keycode == KEY_RIGHT:
		if in_items:
			return true
		if not _selected_category.is_empty():
			_set_focus("items", 0)
		elif _focus_index >= 0:
			# The rail's ammo routes buy directly and open no submenu.
			select_category(str(SOURCE_CATEGORIES[_focus_index].id))
			if not _selected_category.is_empty(): _set_focus("items", 0)
		else:
			_set_focus("categories", 0)
		return true
	if keycode == KEY_LEFT:
		if in_items:
			_set_focus("categories", BuyMenuCategories.category_index(_selected_category))
		return true
	if _focus_index < 0:
		return true
	if in_items:
		var rows := _category_rows(_selected_category)
		if _focus_index < rows.size():
			# Enter matches the mouse: the original only closes on a numbered buy.
			_purchase_pressed(str(rows[_focus_index].get("item_id", "")), false)
		return true
	select_category(str(SOURCE_CATEGORIES[_focus_index].id))
	if not _selected_category.is_empty(): _set_focus("items", 0)
	return true

func _set_focus(pane: String, index: int) -> void:
	_focus_pane = pane
	_focus_index = index
	if pane == "items":
		var rows := _category_rows(_selected_category)
		if index >= 0 and index < rows.size(): _select_item(str(rows[index].get("item_id", "")))
	_refresh_ui()

## Restyling or moving a row inside the input dispatch makes the viewport re-evaluate
## mouse-over and intermittently swallows the click, so the cursor retires on a deferred refresh.
func _hover_row(pane: String, index: int) -> void:
	if not _open: return
	if pane == "items":
		var rows := _category_rows(_selected_category)
		if index >= 0 and index < rows.size(): _selected_item_id = str(rows[index].get("item_id", ""))
	if _focus_index >= 0:
		_focus_pane = ""
		_focus_index = -1
		call_deferred("_refresh_ui")
	else:
		call_deferred("_update_detail")

func _clear_focus() -> void:
	_focus_pane = ""
	_focus_index = -1

func select_category(category_id: String) -> void:
	if not BuyMenuCategories.has_category(category_id): return
	if category_id == "primary_ammo":
		_purchase_pressed("ammo_bullets", false)
		return
	if category_id == "secondary_ammo":
		_purchase_pressed("ammo_cartridges", false)
		return
	var category_changed := category_id != _selected_category
	_selected_category = category_id
	var rows := _category_rows(category_id)
	_selected_item_id = str(rows[0].get("item_id", "")) if not rows.is_empty() else ""
	if category_changed:
		_clear_contextual_menu(get_node_or_null("BuyBackdrop") as Panel)
		if _focus_pane == "items": _clear_focus()
	_rebuild()

func _input(event: InputEvent) -> void:
	# `_input` runs before child GUI dispatch, so no child can swallow the RMB close.
	if not _open or get_viewport().is_input_handled(): return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
		close_requested.emit()
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not event.echo and handle_shortcut(_key_code(event)):
		# Focus follows a clicked Button, so `_gui_input` may never reach this Control.
		get_viewport().set_input_as_handled()

func _gui_input(event: InputEvent) -> void:
	if not _open: return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
		close_requested.emit()
		accept_event()
	elif event is InputEventKey and event.pressed and not event.echo and handle_shortcut(_key_code(event)):
		accept_event()

## Hosts bind combat to physical keys, so prefer the layout-independent code.
func _key_code(event: InputEventKey) -> Key:
	return event.physical_keycode if event.physical_keycode != KEY_NONE else event.keycode

func _rebuild() -> void:
	if not is_inside_tree(): return
	if get_node_or_null("BuyBackdrop") != null:
		if not _selected_category.is_empty() and _item_host == null:
			_build_contextual_menu(get_node_or_null("BuyBackdrop") as Panel)
			_refresh_ui()
			return
		if not _selected_category.is_empty():
			_refresh_ui()
			return
	for child in get_children():
		# Freeing the voice would leave `_audio` comparing equal to null: no more clicks.
		if child == _audio: continue
		remove_child(child)
		child.queue_free()
	_detail_label = null; _status_label = null; _preview_rect = null; _category_host = null; _item_host = null
	if not _open: return
	var backdrop := Panel.new()
	backdrop.name = "BuyBackdrop"
	# The source menuDefs are `fullscreen 0` with no backcolor: only `info_box` fills.
	backdrop.add_theme_stylebox_override("panel", _clear_style())
	add_child(backdrop)
	var category_surface := Panel.new()
	category_surface.name = "BuyCategorySurface"
	category_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	category_surface.add_theme_stylebox_override("panel", _clear_style())
	backdrop.add_child(category_surface)
	var category_top := _art_rect("menu_top.tga")
	category_top.name = "BuyCategoryTopArt"
	backdrop.add_child(category_top)
	for index in SOURCE_CATEGORIES.size():
		var row_art := _art_rect("menu_tex.tga")
		row_art.name = "BuyCategoryRowArt_%d" % index
		backdrop.add_child(row_art)
		var number := _number_label(index + 1)
		number.name = "BuyCategoryNumber_%d" % index
		backdrop.add_child(number)
	_category_host = Control.new(); _category_host.name = "BuyCategories"; backdrop.add_child(_category_host)
	var category_end := _art_rect("menu_end.tga")
	category_end.name = "BuyCategoryEndArt"
	backdrop.add_child(category_end)
	var info_panel := Panel.new()
	info_panel.name = "BuyInfo"
	info_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	info_panel.add_theme_stylebox_override("panel", _panel_style(Color(0.0, 0.0, 0.0, 0.5), Color.TRANSPARENT, 0))
	backdrop.add_child(info_panel)
	_add_info_text(info_panel, "Use number-keys", 15.0)
	_add_info_text(info_panel, "or mouse", 27.0)
	_add_info_text(info_panel, "to navigate", 39.0)
	_add_info_text(info_panel, "Press", 65.0)
	_add_info_text(info_panel, "right mouse-button", 76.0)
	_add_info_text(info_panel, "to close", 87.0)
	if not _selected_category.is_empty():
		_build_contextual_menu(backdrop)
	_layout(); _refresh_ui()

func _add_info_text(panel: Control, text_value: String, y: float) -> void:
	var label := _source_label(text_value, INFO_TEXT_SCALE, Color.WHITE)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.set_meta("source_y", y)
	panel.add_child(label)

func _number_label(number: int) -> Label:
	var label := _source_label(str(number), NUMBER_TEXT_SCALE, NUMBER_TEXT_COLOR)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return label

## Top-aligned, so `_place_baseline` can honour the source `textaligny`.
func _source_label(text_value: String, text_scale: float, color: Color) -> Label:
	var label := Label.new()
	label.text = text_value
	label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.set_meta("text_scale", text_scale)
	var font := _source_font(text_scale)
	if font != null: label.add_theme_font_override("font", font)
	return label

func _source_font(text_scale: float) -> FontFile:
	var selection: Dictionary = QuakeBitmapFont.for_text_scale(text_scale)
	return selection.get("font", null) as FontFile

func _source_font_size(text_scale: float, scale_y: float) -> int:
	var size := QuakeBitmapFont.font_size_for(text_scale, scale_y)
	if size > 0: return size
	return maxi(1, int(round(float(FALLBACK_TEXT_SIZES.get(text_scale, 10)) * scale_y)))

func _place_baseline(label: Label, x: float, baseline: float, width: float) -> void:
	var font_size := label.get_theme_font_size("font_size")
	var font := label.get_theme_font("font")
	var ascent := font.get_ascent(font_size) if font != null else 0.0
	var descent := font.get_descent(font_size) if font != null else 0.0
	label.position = Vector2(x, baseline - ascent)
	label.size = Vector2(width, ascent + descent)

func _build_contextual_menu(backdrop: Panel) -> void:
	if backdrop == null or _selected_category.is_empty(): return
	var item_surface := Panel.new()
	item_surface.name = "BuyItemSurface"
	item_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	item_surface.add_theme_stylebox_override("panel", _clear_style())
	backdrop.add_child(item_surface)
	var item_top := _art_rect("menu_top.tga")
	item_top.name = "BuyItemTopArt"
	backdrop.add_child(item_top)
	for index in _category_rows(_selected_category).size():
		var row_art := _art_rect("menu_tex.tga")
		row_art.name = "BuyItemRowArt_%d" % index
		backdrop.add_child(row_art)
		var number := _number_label(index + 1)
		number.name = "BuyItemNumber_%d" % index
		backdrop.add_child(number)
	_item_host = Control.new()
	_item_host.name = "BuyItems"
	backdrop.add_child(_item_host)
	var item_end := _art_rect("menu_end.tga")
	item_end.name = "BuyItemEndArt"
	backdrop.add_child(item_end)
	var detail_panel := Panel.new()
	detail_panel.name = "BuyDetail"
	detail_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# CG_ITEMBOX draws only its own art; the card has no filled background.
	detail_panel.add_theme_stylebox_override("panel", _clear_style())
	backdrop.add_child(detail_panel)
	var detail_top := _art_rect("menu_top.tga")
	detail_top.name = "BuyDetailTopArt"
	detail_panel.add_child(detail_top)
	var detail_body := _art_rect("menu_tex.tga")
	detail_body.name = "BuyDetailBodyArt"
	detail_panel.add_child(detail_body)
	var detail_end := _art_rect("menu_end.tga")
	detail_end.name = "BuyDetailEndArt"
	detail_panel.add_child(detail_end)
	var detail_fill := ColorRect.new()
	detail_fill.name = "BuyDetailFill"
	detail_fill.color = Color(0.0, 0.0, 0.0, CARD_FILL_ALPHA)
	detail_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	detail_panel.add_child(detail_fill)
	_preview_rect = TextureRect.new()
	_preview_rect.name = "BuyItemPreview"
	_preview_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	# CG_DrawPic stretches an icon into its rect; it does not keep the aspect.
	_preview_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_preview_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	detail_panel.add_child(_preview_rect)
	_detail_label = _source_label("", CARD_TEXT_SCALE, Color.WHITE)
	_detail_label.name = "BuyDetailText"
	detail_panel.add_child(_detail_label)
	_status_label = _source_label("", CARD_TEXT_SCALE, Color.WHITE)
	_status_label.name = "BuyDetailStatus"
	detail_panel.add_child(_status_label)

func _clear_contextual_menu(backdrop: Panel) -> void:
	if backdrop == null: return
	for child in backdrop.get_children():
		if child.name == "BuyDetail" or str(child.name).begins_with("BuyItem"):
			backdrop.remove_child(child)
			child.queue_free()
	_item_host = null
	_detail_label = null
	_status_label = null
	_preview_rect = null

func _refresh_ui() -> void:
	if not is_inside_tree() or not _open: return
	if _refreshing:
		# A nested request (a row built under the pointer emits `mouse_entered`) must land.
		call_deferred("_refresh_ui")
		return
	if get_node_or_null("BuyBackdrop") == null:
		_rebuild()
		return
	_refreshing = true
	_rebuild_buttons(); _update_detail(); _layout()
	_refreshing = false

func _rebuild_buttons() -> void:
	if _category_host == null: return
	# Same Button instances, so a press and release on different frames are one click.
	if _category_host.get_child_count() != SOURCE_CATEGORIES.size():
		_clear_buttons(_category_host)
	for index in SOURCE_CATEGORIES.size():
		var category: Dictionary = SOURCE_CATEGORIES[index]
		var button := _category_host.get_child(index) as Button if index < _category_host.get_child_count() else null
		if button == null:
			button = _row_button("BuyCategory_%s" % str(category.id))
			button.pressed.connect(select_category.bind(str(category.id)))
			button.mouse_entered.connect(_hover_row.bind("categories", index))
			_category_host.add_child(button)
		button.text = str(category.label)
		# Only the row under the pointer or cursor takes the selected art, as in the original.
		_apply_button_style(button, _focus_pane == "categories" and _focus_index == index, false)
		var category_color := BuyMenuCategories.category_color(_rows, str(category.id))
		for color_name: String in ["font_color", "font_hover_color", "font_pressed_color"]:
			_override_color(button, color_name, category_color)
	if _selected_category.is_empty() or _item_host == null:
		return
	var rows := _category_rows(_selected_category)
	var item_structure_changed := _item_host.get_child_count() != rows.size()
	if not item_structure_changed:
		for index in rows.size():
			if str(_item_host.get_child(index).name) != "Buy_%s" % str(rows[index].item_id):
				item_structure_changed = true
				break
	if item_structure_changed:
		_clear_buttons(_item_host)
	for index in rows.size():
		var row: Dictionary = rows[index]
		var button := _item_host.get_child(index) as Button if index < _item_host.get_child_count() else null
		if button == null:
			button = _row_button("Buy_%s" % str(row.item_id))
			button.clip_text = true
			button.pressed.connect(_purchase_pressed.bind(str(row.item_id), false))
			button.mouse_entered.connect(_hover_row.bind("items", index))
			_item_host.add_child(button)
		button.text = str(row.get("display_name", ""))
		button.tooltip_text = str(row.get("detail", "")) if bool(row.get("actionable", false)) else str(row.get("reason_text", "")); button.disabled = not bool(row.get("actionable", false))
		_apply_button_style(button, _focus_pane == "items" and _focus_index == index, button.disabled)
		var item_color := BuyMenuCategories.row_color(row)
		for color_name: String in ["font_color", "font_hover_color", "font_pressed_color", "font_disabled_color"]:
			_override_color(button, color_name, item_color)

## Rows never take Godot focus: the menu owns its highlight, and a focused
## Button would otherwise swallow the number keys after the first click.
func _row_button(node_name: String) -> Button:
	var button := Button.new()
	button.name = node_name
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.focus_mode = Control.FOCUS_NONE
	# A disabled row still reports hover, so the card can say why, as the original does.
	button.mouse_filter = Control.MOUSE_FILTER_STOP
	var font := _source_font(ROW_TEXT_SCALE)
	if font != null: button.add_theme_font_override("font", font)
	return button

func _clear_buttons(host: Control) -> void:
	for child in host.get_children():
		host.remove_child(child)
		child.queue_free()

func _layout() -> void:
	# A 640x480 virtual canvas with independent X/Y scale and a top-left origin, not centred.
	var scale_x := size.x / 640.0
	var scale_y := size.y / 480.0
	var backdrop := get_node_or_null("BuyBackdrop") as Panel
	if backdrop == null: return
	backdrop.position = Vector2.ZERO
	backdrop.size = Vector2(512.0 * scale_x, 325.0 * scale_y)
	var category_top := backdrop.get_node_or_null("BuyCategoryTopArt") as TextureRect
	if category_top != null: category_top.position = Vector2.ZERO; category_top.size = Vector2(128.0 * scale_x, 28.0 * scale_y)
	var item_top := backdrop.get_node_or_null("BuyItemTopArt") as TextureRect
	if item_top != null: item_top.position = Vector2(128.0 * scale_x, 0); item_top.size = Vector2(192.0 * scale_x, 28.0 * scale_y)
	var category_surface := backdrop.get_node_or_null("BuyCategorySurface") as Panel
	if category_surface != null: category_surface.position = Vector2.ZERO; category_surface.size = Vector2(128.0 * scale_x, 220.0 * scale_y)
	var item_surface := backdrop.get_node_or_null("BuyItemSurface") as Panel
	var rows := _category_rows(_selected_category)
	var item_end_y := 28.0 + float(rows.size()) * 24.0
	if item_surface != null: item_surface.position = Vector2(128.0 * scale_x, 0); item_surface.size = Vector2(192.0 * scale_x, (item_end_y + 24.0) * scale_y)
	if _category_host != null:
		_category_host.position = Vector2.ZERO; _category_host.size = Vector2(128.0 * scale_x, 196.0 * scale_y)
		for index in _category_host.get_child_count():
			var row_art := backdrop.get_node_or_null("BuyCategoryRowArt_%d" % index) as TextureRect
			if row_art != null: row_art.position = Vector2(0, (28.0 + float(index) * 24.0) * scale_y); row_art.size = Vector2(128.0 * scale_x, 24.0 * scale_y)
			var category_number := backdrop.get_node_or_null("BuyCategoryNumber_%d" % index) as Label
			if category_number != null: _place_number(category_number, 0.0, 28.0 + float(index) * 24.0, scale_x, scale_y)
			var button := _category_host.get_child(index) as Button; button.position = Vector2(16.0 * scale_x, (28.0 + float(index) * 24.0) * scale_y); button.size = Vector2(96.0 * scale_x, 24.0 * scale_y)
			_align_row_text(button, scale_x, scale_y, CATEGORY_TEXT_INSET)
	if _item_host != null:
		_item_host.position = Vector2(128.0 * scale_x, 0); _item_host.size = Vector2(192.0 * scale_x, item_end_y * scale_y)
		for index in _item_host.get_child_count():
			var item_row_art := backdrop.get_node_or_null("BuyItemRowArt_%d" % index) as TextureRect
			if item_row_art != null: item_row_art.position = Vector2(128.0 * scale_x, (28.0 + float(index) * 24.0) * scale_y); item_row_art.size = Vector2(192.0 * scale_x, 24.0 * scale_y)
			var item_number := backdrop.get_node_or_null("BuyItemNumber_%d" % index) as Label
			if item_number != null: _place_number(item_number, 132.0, 28.0 + float(index) * 24.0, scale_x, scale_y)
			var button := _item_host.get_child(index) as Button; button.position = Vector2(24.0 * scale_x, (28.0 + float(index) * 24.0) * scale_y); button.size = Vector2(144.0 * scale_x, 24.0 * scale_y)
			_align_row_text(button, scale_x, scale_y, ITEM_TEXT_INSET)
	var category_end := backdrop.get_node_or_null("BuyCategoryEndArt") as TextureRect
	if category_end != null: category_end.position = Vector2(0, 196.0 * scale_y); category_end.size = Vector2(128.0 * scale_x, 24.0 * scale_y)
	var item_end := backdrop.get_node_or_null("BuyItemEndArt") as TextureRect
	if item_end != null: item_end.position = Vector2(128.0 * scale_x, item_end_y * scale_y); item_end.size = Vector2(192.0 * scale_x, 24.0 * scale_y)
	var info := backdrop.get_node_or_null("BuyInfo") as Panel
	if info != null:
		info.position = Vector2(0, 220.0 * scale_y); info.size = Vector2(128.0 * scale_x, 105.0 * scale_y)
		for child in info.get_children():
			var label := child as Label
			if label != null:
				_override_font_size(label, _source_font_size(INFO_TEXT_SCALE, scale_y))
				var source_y := float(label.get_meta("source_y", 0.0))
				_place_baseline(label, 5.0 * scale_x, (source_y + INFO_TEXT_BASELINE) * scale_y, 118.0 * scale_x)
	var detail := backdrop.get_node_or_null("BuyDetail") as Panel
	if detail != null:
		detail.position = Vector2(320.0 * scale_x, 0); detail.size = Vector2(192.0 * scale_x, 148.0 * scale_y)
		var detail_top := detail.get_node_or_null("BuyDetailTopArt") as TextureRect
		if detail_top != null: detail_top.position = Vector2.ZERO; detail_top.size = Vector2(192.0 * scale_x, 28.0 * scale_y)
		var detail_body := detail.get_node_or_null("BuyDetailBodyArt") as TextureRect
		if detail_body != null: detail_body.position = Vector2(0, 28.0 * scale_y); detail_body.size = Vector2(192.0 * scale_x, 96.0 * scale_y)
		var detail_end := detail.get_node_or_null("BuyDetailEndArt") as TextureRect
		if detail_end != null: detail_end.position = Vector2(0, 124.0 * scale_y); detail_end.size = Vector2(192.0 * scale_x, 24.0 * scale_y)
		var detail_fill := detail.get_node_or_null("BuyDetailFill") as ColorRect
		if detail_fill != null: detail_fill.position = Vector2(CARD_FILL_RECT.position.x * scale_x, CARD_FILL_RECT.position.y * scale_y); detail_fill.size = Vector2(CARD_FILL_RECT.size.x * scale_x, CARD_FILL_RECT.size.y * scale_y)
		if _preview_rect != null: _preview_rect.position = Vector2(CARD_PREVIEW_RECT.position.x * scale_x, CARD_PREVIEW_RECT.position.y * scale_y); _preview_rect.size = Vector2(CARD_PREVIEW_RECT.size.x * scale_x, CARD_PREVIEW_RECT.size.y * scale_y)
		var card_size := _source_font_size(CARD_TEXT_SCALE, scale_y)
		for pair: Array in [[_detail_label, CARD_COST_BASELINE], [_status_label, CARD_STATUS_BASELINE]]:
			var card_label := pair[0] as Label
			if card_label == null: continue
			_override_font_size(card_label, card_size)
			_place_baseline(card_label, CARD_TEXT_X * scale_x, float(pair[1]) * scale_y, 150.0 * scale_x)

func _place_number(label: Label, source_x: float, source_y: float, scale_x: float, scale_y: float) -> void:
	_override_font_size(label, _source_font_size(NUMBER_TEXT_SCALE, scale_y))
	_place_baseline(label, (source_x + NUMBER_TEXT_INSET) * scale_x, (source_y + NUMBER_TEXT_BASELINE) * scale_y, 16.0 * scale_x)

## Godot centres a Button's label; the source draws it from `textalignx`/`textaligny`.
## Content margins move the text alone, so the art keeps its measured rect.
func _align_row_text(button: Button, scale_x: float, scale_y: float, inset: float) -> void:
	_override_font_size(button, _source_font_size(ROW_TEXT_SCALE, scale_y))
	var font := button.get_theme_font("font")
	if font == null: return
	var font_size := button.get_theme_font_size("font_size")
	var ascent := font.get_ascent(font_size)
	var descent := font.get_descent(font_size)
	var top := 2.0 * ROW_TEXT_BASELINE * scale_y - ascent + descent - button.size.y
	var bottom := 0.0
	if top < 0.0:
		bottom = -top
		top = 0.0
	var left := inset * scale_x
	for style_name: String in ["normal", "hover", "pressed", "disabled"]:
		var style := button.get_theme_stylebox(style_name)
		if style == null: continue
		# Each StyleBox setter emits `changed`, which re-shapes the Button's text.
		if is_equal_approx(style.content_margin_left, left) and is_equal_approx(style.content_margin_right, 0.0) 			and is_equal_approx(style.content_margin_top, top) and is_equal_approx(style.content_margin_bottom, bottom):
			continue
		style.content_margin_left = left
		style.content_margin_right = 0.0
		style.content_margin_top = top
		style.content_margin_bottom = bottom

func _category_rows(category_id: String) -> Array[Dictionary]:
	return BuyMenuCategories.category_rows(_rows, category_id)

func _row_by_id(item_id: String) -> Dictionary:
	return BuyMenuCategories.row_by_id(_rows, item_id)

func _select_item(item_id: String) -> void:
	# No rebuild on hover: the click arrives after it and would lose its button.
	_selected_item_id = item_id
	_update_detail()

func _update_detail() -> void:
	if _detail_label == null: return
	var row := _row_by_id(_selected_item_id)
	if row.is_empty():
		_detail_label.text = ""
		if _status_label != null: _status_label.text = "NO ITEMS AVAILABLE"
		if _preview_rect != null: _preview_rect.texture = null
		return
	if _preview_rect != null: _preview_rect.texture = _private_preview_texture(str(row.get("item_id", "")))
	_detail_label.text = "cost: $%d" % int(row.get("price", 0))
	if _status_label != null: _status_label.text = BuyMenuCategories.card_status(row)

func _purchase_pressed(item_id: String, close_after_request: bool = false) -> void:
	if not _open: return
	_select_item(item_id)
	if bool(_row_by_id(item_id).get("actionable", false)):
		purchase_requested.emit(item_id)
		if _audio != null:
			_audio.play_click("buymenu")
	if close_after_request: close_requested.emit()

func _close_pressed() -> void:
	if _open: close_requested.emit()

## Per-row styleboxes for the Button's life: category and item rows inset differently, so
## they cannot be shared, and re-creating them re-shapes every label.
func _row_styles(button: Button) -> Dictionary:
	if button.has_meta("row_styles"):
		return button.get_meta("row_styles")
	var original_button := _private_texture("button.tga")
	var styles := {
		"resting": _texture_style(original_button) if original_button != null else _panel_style(Color("2a1a0d"), Color("9b6733"), 1),
		"disabled": _texture_style(original_button) if original_button != null else _panel_style(Color("18110c"), Color("4e3a27"), 1),
		"highlight": _highlight_style(),
	}
	button.set_meta("row_styles", styles)
	return styles

func _apply_button_style(button: Button, selected: bool, disabled: bool) -> void:
	var styles := _row_styles(button)
	# Hover carries the highlight, so nothing restyles a row mid-click; the cursor uses `normal`.
	var highlight: StyleBox = styles["highlight"]
	_override_stylebox(button, "normal", highlight if selected else styles["resting"] as StyleBox)
	_override_stylebox(button, "hover", highlight)
	_override_stylebox(button, "pressed", highlight)
	_override_stylebox(button, "disabled", styles["disabled"] as StyleBox)
	_override_color(button, "font_color", Color("f4d18e"))
	_override_color(button, "font_disabled_color", Color("8e7961"))

## Re-assigning an override its current value still re-shapes the text, hence the guard.
func _override_stylebox(button: Button, style_name: String, style: StyleBox) -> void:
	if button.get_theme_stylebox(style_name) == style: return
	button.add_theme_stylebox_override(style_name, style)

func _override_font_size(control: Control, font_size: int) -> void:
	if control.has_theme_font_size_override("font_size") and control.get_theme_font_size("font_size") == font_size: return
	control.add_theme_font_size_override("font_size", font_size)

func _override_color(button: Button, color_name: String, color: Color) -> void:
	if button.has_theme_color_override(color_name) and button.get_theme_color(color_name) == color: return
	button.add_theme_color_override(color_name, color)

func _highlight_style() -> StyleBox:
	var composite := _highlight_texture()
	if composite != null: return _texture_style(composite)
	var original_button := _private_texture("button.tga")
	if original_button != null: return _texture_style(original_button)
	return _panel_style(Color("513016"), Color("ffd16e"), 2)

## `button_selected.tga` is a mostly transparent overlay the source draws over `button.tga`,
## so the two are composited once.
func _highlight_texture() -> Texture2D:
	if _private_art.has(HIGHLIGHT_CACHE_KEY):
		return _private_art[HIGHLIGHT_CACHE_KEY] as Texture2D
	var composite: Texture2D = null
	var plate := _readable_image(_private_texture("button.tga"))
	var lit := _readable_image(_private_texture("button_selected.tga"))
	if plate != null and lit != null:
		if lit.get_size() != plate.get_size(): lit.resize(plate.get_width(), plate.get_height())
		plate.blend_rect(lit, Rect2i(Vector2i.ZERO, lit.get_size()), Vector2i.ZERO)
		composite = ImageTexture.create_from_image(plate)
		composite.resource_name = HIGHLIGHT_CACHE_KEY
	_private_art[HIGHLIGHT_CACHE_KEY] = composite
	return composite

## A writable RGBA8 copy, so blending never mutates the imported texture.
func _readable_image(texture: Texture2D) -> Image:
	if texture == null: return null
	var source := texture.get_image()
	if source == null: return null
	var copy: Image = source.duplicate()
	if copy.is_compressed() and copy.decompress() != OK: return null
	copy.convert(Image.FORMAT_RGBA8)
	return copy

func _art_rect(filename: String) -> TextureRect:
	var art := TextureRect.new()
	art.texture = _private_texture(filename)
	art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	art.stretch_mode = TextureRect.STRETCH_SCALE
	art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return art

func _private_texture(filename: String) -> Texture2D:
	return _private_path_texture(PRIVATE_ART_ROOT + filename)

func _private_preview_texture(item_id: String) -> Texture2D:
	var relative_path := str(PREVIEW_ASSETS.get(item_id, ""))
	return _private_path_texture(PRIVATE_CONTENT_ROOT + relative_path) if not relative_path.is_empty() else null

func _private_path_texture(path: String) -> Texture2D:
	if _private_art.has(path):
		return _private_art[path] as Texture2D
	# `fix_alpha_border`, as the import did. The cache also remembers a miss.
	var texture: Texture2D = ContentImage.load_texture(path, true)
	_private_art[path] = texture
	return texture

func _texture_style(texture: Texture2D) -> StyleBoxTexture:
	var style := StyleBoxTexture.new()
	style.texture = texture
	return style

func _clear_style() -> StyleBoxEmpty:
	return StyleBoxEmpty.new()

func _panel_style(fill: Color, border: Color, width: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = fill; style.border_color = border; style.set_border_width_all(width)
	return style
