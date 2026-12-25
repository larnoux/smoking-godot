# SPDX-License-Identifier: GPL-2.0-or-later
class_name WeaponInventoryHud
extends Control
## Read-only reconstruction of the opened Smokin' Guns selector.

signal weapon_selected(id: String)
signal instance_selected(instance_id: String)
signal pistol_pair_selected(left_instance_id: String, right_instance_id: String)

const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const MAX_WEAPONS := 13
const FIELD := Vector2(135.0, 47.0)
const TOP_HEIGHT := 24.0
const ROOT := "res://assets/_restricted_upstream/sg_pak0/hud/"
const CATEGORIES: Array[String] = ["melee", "pistols", "guns", "other"]
const LABELS := {"melee": "1  MELEE", "pistols": "2  PISTOL", "guns": "3  GUN", "other": "4  OTHER"}
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const ItemIcons = preload("res://scripts/presentation/hud/weapon_item_icons.gd")
## A family not here, an undeclared id and a `wp_*` id are all "other".
const CATEGORY_OF_FAMILY := {"melee": "melee", "pistol": "pistols", "rifle": "guns", "shotgun": "guns", "automatic": "guns"}
## Short ids in the original's weapon order (WP_KNIFE 1 to WP_MOLOTOV 13), built from the
## registry at load: a static var only for that reason.
static var SOURCE_ORDER: Array[String] = _source_order()
static var ICONS: Dictionary = _icons_by_short_id()

class Tab extends Button:
	var title := ""
	var active := false
	var texture: Texture2D
	func _init() -> void:
		flat = true
		focus_mode = Control.FOCUS_NONE
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		for state in ["normal", "hover", "pressed"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
	func _draw() -> void:
		if texture != null:
			draw_texture_rect(texture, Rect2(Vector2.ZERO, size), false)
		else:
			draw_rect(Rect2(Vector2.ZERO, size), Color("302112"), true)
			draw_rect(Rect2(Vector2.ZERO, size), Color("a77843"), false)
		if active:
			draw_rect(Rect2(Vector2.ONE, size - Vector2(2, 2)), Color(0.4, 0.4, 0.4, 0.55), true)
		draw_string(ThemeDB.fallback_font, Vector2(6, 16), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color("ffd775") if active else Color(0.9, 0.9, 0.9, 0.78))

class Card extends Button:
	var row: Dictionary = {}
	var source_style := false
	var selected := false
	var frame: Texture2D
	var quad: Texture2D
	var source_icon: Texture2D
	var secondary_source_icon: Texture2D
	func _init() -> void:
		flat = true
		focus_mode = Control.FOCUS_NONE
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		for state in ["normal", "hover", "pressed"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
	func setup(value: Dictionary, normal: Texture2D, square: Texture2D, icon_texture: Texture2D, is_selected: bool, secondary_icon_texture: Texture2D = null) -> void:
		row = value.duplicate(true)
		frame = normal
		quad = square
		source_icon = icon_texture
		secondary_source_icon = secondary_icon_texture
		selected = is_selected
		custom_minimum_size.y = 135.0 if is_square() else 47.0
		queue_redraw()
	func is_square() -> bool:
		return str(row.get("id", "")) == "gatling"
	func is_pair() -> bool:
		return str(row.get("selection_kind", "")) == "pistol_pair"
	func _draw() -> void:
		var field_size := Vector2(135, 135 if is_square() else 47)
		var field := Rect2(Vector2.ZERO, field_size)
		var owned := bool(row.get("owned", false))
		draw_rect(field.grow(-2), Color(0.4, 0.4, 0.4, 0.75) if selected else Color(0, 0, 0, 0.75), true)
		if source_icon != null and is_pair():
			var tint := Color.WHITE if owned else Color(0.42, 0.42, 0.42, 0.82)
			var source_icon_size := field_size - Vector2(4, 8)
			draw_texture_rect(source_icon, Rect2(Vector2(2, 4), source_icon_size), false, tint)
			if secondary_source_icon != null:
				# CG_DrawWeaponSelect draws the right pistol from the lower-right with a negative
				# size; Godot's Rect2 cannot, so mirror the canvas about that anchor.
				draw_set_transform(Vector2(field_size.x - 2, field_size.y - 4), 0.0, Vector2(-1, -1))
				draw_texture_rect(secondary_source_icon, Rect2(Vector2.ZERO, source_icon_size), false, tint)
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		elif source_icon != null:
			draw_texture_rect(source_icon, Rect2(Vector2(2, 4), field_size - Vector2(4, 8)), false, Color.WHITE if owned else Color(0.42, 0.42, 0.42, 0.82))
		else:
			draw_string(ThemeDB.fallback_font, Vector2(7, field_size.y * 0.58), str(row.get("display_name", "UNKNOWN")).to_upper(), HORIZONTAL_ALIGNMENT_LEFT, field_size.x - 14, 11, Color("e7c373") if owned else Color(0.45, 0.45, 0.45))
		var border := quad if is_square() else frame
		if border != null:
			draw_texture_rect(border, field, false)
		else:
			draw_rect(field, Color("b8894c"), false)
		var x := field.end.x + 10.0
		var width := maxf(20, size.x - x - 4)
		# Keep the additional ammo/action readout legible over bright level geometry.
		draw_rect(Rect2(Vector2(field.end.x, 0), Vector2(maxf(0, size.x - field.end.x), 47)), Color(0.03, 0.02, 0.015, 0.88), true)
		if source_style and is_pair():
			draw_string(ThemeDB.fallback_font, Vector2(x, 15), "LOADED %d / %d" % [maxi(0, int(row.get("left_loaded", 0))), maxi(0, int(row.get("right_loaded", 0)))], HORIZONTAL_ALIGNMENT_LEFT, width, 10, Color("f5d99a"))
		elif source_style:
			draw_string(ThemeDB.fallback_font, Vector2(x, 15), "LOADED %d" % maxi(0, int(row.get("loaded", 0))), HORIZONTAL_ALIGNMENT_LEFT, width, 10, Color("f5d99a"))
		else:
			draw_string(ThemeDB.fallback_font, Vector2(x, 15), str(row.get("display_name", row.get("id", ""))).to_upper(), HORIZONTAL_ALIGNMENT_LEFT, width, 12, Color("f5d99a") if owned else Color(0.5, 0.5, 0.5))
		var ammo := "LOADED %d   RESERVE %d" % [maxi(0, int(row.get("loaded", 0))), maxi(0, int(row.get("reserve", 0)))]
		if source_style: ammo = "RESERVE %d" % maxi(0, int(row.get("reserve", 0)))
		if int(row.get("copies", 1)) > 1: ammo += "   x%d" % int(row.get("copies", 1))
		draw_string(ThemeDB.fallback_font, Vector2(x, 30), ammo, HORIZONTAL_ALIGNMENT_LEFT, width, 10, Color(0.9, 0.9, 0.9, 0.86))
		var action := str(row.get("presentation_action", row.get("action_state", "ready"))).replace("_", " ").to_upper()
		draw_string(ThemeDB.fallback_font, Vector2(x, 44), action, HORIZONTAL_ALIGNMENT_LEFT, width, 10, Color("ffbd47") if selected else Color(0.72, 0.68, 0.56))

var _snapshot: Dictionary = {}
var _expanded := false
var _source_layout := false
var _physical_selection_enabled := false
var _marked_weapon := ""
var _marked_key := ""
var _revealed_marker := ""
## `cg.lastusedweapon` (`cg_local.h:884`): moved on every change of the held selection (pick,
## buy, a drop that leaves another gun) and forgotten while dead (`CG_Respawn`, `cg_playerstate.c:214`).
var _previous_key := ""
var _held_key := ""
var _category := "pistols"
var _tabs: Array[Tab] = []
var _buttons: Array[Card] = []
var _button_ids: Array[String] = []
var _last_ids: Array[String] = []
var _scroll: ScrollContainer
var _button_host: VBoxContainer
var _top_texture: Texture2D
var _frame_texture: Texture2D
var _quad_frame_texture: Texture2D
var _icon_textures: Dictionary = {}

func _ready() -> void:
	_top_texture = _texture("wp_top")
	_frame_texture = _texture("wp_box")
	_quad_frame_texture = _texture("wp_box_quad")
	for id: String in ICONS: _icon_textures[id] = _texture("weapons/" + str(ICONS[id]))
	resized.connect(_layout)
	_rebuild()

func update_inventory(snapshot: Dictionary) -> void:
	_snapshot = snapshot.duplicate(true)
	if not bool(_snapshot.get("alive", false)) or (not _marked_key.is_empty() and not _is_selectable_key(_marked_key)) or (_marked_key.is_empty() and not _marked_weapon.is_empty() and not _is_owned(_marked_weapon)):
		_clear_marker()
	_note_held_selection()
	mouse_filter = Control.MOUSE_FILTER_STOP if _expanded and not _snapshot.is_empty() else Control.MOUSE_FILTER_IGNORE
	_rebuild()
	queue_redraw()
func set_expanded(value: bool) -> void:
	if value and not _expanded and not _snapshot.is_empty():
		if _source_layout:
			if _marked_key.is_empty() and _marked_weapon.is_empty(): _mark_equipped()
			if not _marked_weapon.is_empty(): _category = _category_of(_marked_weapon)
		else:
			# The range extension opens the equipped category and keeps later browsing stable.
			_category = _category_of(str(_snapshot.get("selected_weapon", "")))
	_expanded = value
	if not value: _clear_marker()
	mouse_filter = Control.MOUSE_FILTER_STOP if _expanded and not _snapshot.is_empty() else Control.MOUSE_FILTER_IGNORE
	_rebuild()
	queue_redraw()
func is_expanded() -> bool: return _expanded
func set_source_layout(value: bool) -> void:
	_source_layout = value
	_rebuild()
	queue_redraw()
func set_physical_selection_enabled(value: bool) -> void:
	if value == _physical_selection_enabled: return
	_physical_selection_enabled = value
	_clear_marker()
	# The keys change spelling with the mode, so the remembered one would name nothing.
	_previous_key = ""
	_held_key = _equipped_selection_key() if bool(_snapshot.get("alive", false)) else ""
	_rebuild()
	queue_redraw()
func is_physical_selection_enabled() -> bool: return _physical_selection_enabled
func set_marked_weapon(id: String) -> void:
	_clear_marker()
	if _is_owned(id):
		var preferred_instance := str(_snapshot.get("selected_instance_id", "")) if str(_snapshot.get("selected_weapon", "")) == id else ""
		var entry := _first_selection_for_weapon(id, preferred_instance)
		if not entry.is_empty(): _set_marker(entry)
	_rebuild()
	queue_redraw()
func get_marked_weapon() -> String: return _marked_weapon
func get_confirmation_intent() -> Dictionary:
	if not bool(_snapshot.get("alive", false)): return {}
	var entry := _selection_for_key(_marked_key)
	if entry.is_empty() and not _marked_weapon.is_empty() and not _physical_selection_enabled:
		entry = _first_selection_for_weapon(_marked_weapon)
	return _intent_of(entry)


## `CG_LastUsedWeapon_f` (`cg_weapons.c:3077-3131`), shaped as `get_confirmation_intent`. `{}`
## when there is none, it is no longer held (`cg_weapons.c:3109-3114`), or the player is dead. The
## caller sends the selection.
func last_used_intent() -> Dictionary:
	if not bool(_snapshot.get("alive", false)) or _previous_key.is_empty() or _previous_key == _held_key: return {}
	return _intent_of(_selection_for_key(_previous_key))


func previous_selection_key() -> String: return _previous_key


func _intent_of(entry: Dictionary) -> Dictionary:
	if entry.is_empty(): return {}
	var kind := str(entry.get("selection_kind", "weapon"))
	if kind == "instance":
		return {"kind":"instance", "weapon_id":str(entry.get("id", "")), "instance_id":str(entry.get("instance_id", ""))}
	if kind == "pistol_pair":
		return {"kind":"pistol_pair", "left_instance_id":str(entry.get("left_instance_id", "")), "right_instance_id":str(entry.get("right_instance_id", "")), "left_weapon_id":str(entry.get("left_weapon_id", "")), "right_weapon_id":str(entry.get("right_weapon_id", ""))}
	return {"kind":"weapon", "weapon_id":str(entry.get("id", ""))}
func get_selected_instance_id() -> String: return str(_snapshot.get("selected_instance_id", ""))
func get_compact_header_text() -> String: return _compact_header()
func mark_category(index_1_to_4: int) -> void:
	if index_1_to_4 < 1 or index_1_to_4 > CATEGORIES.size(): return
	var category: String = CATEGORIES[index_1_to_4 - 1]
	var owned: Array[Dictionary] = []
	for row: Dictionary in _selection_entries():
		if bool(row.get("owned", false)) and _category_of(str(row.get("id", ""))) == category: owned.append(row)
	if owned.is_empty(): return
	var current_key := _marked_key
	if current_key.is_empty(): current_key = _equipped_selection_key()
	var current_index := _selection_index(owned, current_key)
	# C starts after the currently selected/marked entry when the category is unchanged.
	_set_marker(owned[posmod(current_index + 1, owned.size())] if current_index >= 0 else owned[0])
	_category = category
	_rebuild()
	queue_redraw()
func cycle_marked(direction: int) -> void:
	if direction == 0: return
	var owned: Array[Dictionary] = []
	for row: Dictionary in _selection_entries():
		if bool(row.get("owned", false)): owned.append(row)
	if owned.is_empty(): return
	var index := _selection_index(owned, _marked_key)
	if index < 0: index = _selection_index(owned, _equipped_selection_key())
	if index < 0: index = 0 if direction > 0 else owned.size() - 1
	else: index = posmod(index + (1 if direction > 0 else -1), owned.size())
	_set_marker(owned[index])
	_category = _category_of(_marked_weapon)
	_rebuild()
	queue_redraw()
func set_category(value: String) -> void:
	if CATEGORIES.has(value):
		_category = value
		_rebuild()
		queue_redraw()

func get_presentation_snapshot() -> Dictionary:
	var entries: Array[Dictionary] = []
	for row: Dictionary in _weapons():
		var copy := row.duplicate(true)
		copy["selected"] = str(copy.get("id", "")) == str(_snapshot.get("selected_weapon", ""))
		copy["marked"] = str(copy.get("id", "")) == _marked_weapon
		copy["action_reason"] = _action_reason(copy)
		entries.append(copy)
	return {"visible":not _snapshot.is_empty(), "alive":bool(_snapshot.get("alive", false)), "expanded":_expanded, "source_layout":_source_layout, "physical_selection_enabled":_physical_selection_enabled, "category":_category, "categories":CATEGORIES.duplicate(), "category_counts":_counts(), "entries":entries, "selection_entries":_selection_entries(), "selected_weapon":str(_snapshot.get("selected_weapon", "")), "selected_instance_id":get_selected_instance_id(), "marked_weapon":_marked_weapon, "marked_selection_key":_marked_key, "confirmation_intent":get_confirmation_intent(), "compact_header":_compact_header(), "compact_rect":_compact_rect(), "expanded_rect":_expanded_rect(), "button_count":_buttons.size(), "frame_mode":"restricted_original" if _frame_texture != null and _top_texture != null else "source_style_fallback", "source_assets":_asset_snapshot()}

func _draw() -> void:
	if _snapshot.is_empty(): return
	if _source_layout:
		# CG_DrawWeaponSelect draws the selector only while it is open.
		if _expanded and is_instance_valid(_scroll):
			var list_height := 0.0
			for entry: Dictionary in _filtered():
				list_height += (135.0 if str(entry.get("id", "")) == "gatling" else FIELD.y) + 2.0
			var footer_y := minf(_scroll.size.y, maxf(0, list_height - 2.0)) + TOP_HEIGHT + 14
			for row: Dictionary in _filtered():
				if str(row.get("selection_key", "")) == _marked_key:
					var name_rect := Rect2(Vector2(_scroll.position.x, footer_y - 12), Vector2(_scroll.size.x, 17))
					draw_rect(name_rect, Color(0.03, 0.02, 0.015, 0.92))
					var block := str(_snapshot.get("switch_block_reason", ""))
					var caption := str(row.get("display_name", _marked_weapon)) if block.is_empty() else "Switch blocked: " + block.replace("_", " ")
					draw_string(ThemeDB.fallback_font, Vector2(_scroll.position.x + 3, footer_y), caption, HORIZONTAL_ALIGNMENT_LEFT, _scroll.size.x - 6, 10, Color("f5d99a"))
		return
	var rect := _compact_rect()
	draw_rect(rect, Color(0.03, 0.02, 0.015, 0.92), true)
	draw_rect(rect, Color("a77843"), false)
	var header := _compact_header()
	draw_string(ThemeDB.fallback_font, Vector2(6, 12), header, HORIZONTAL_ALIGNMENT_LEFT, maxf(80, rect.size.x - 112), 10, Color("f5d99a"))
	draw_string(ThemeDB.fallback_font, Vector2(rect.end.x - 105, 12), "I  INVENTORY", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.78, 0.68, 0.48, 0.9))
	var rows := _weapons()
	if rows.is_empty(): return
	var w := rect.size.x / float(rows.size())
	for i in rows.size():
		var cell := Rect2(Vector2(i * w, 17), Vector2(w, rect.size.y - 18))
		if str(rows[i].get("id", "")) == str(_snapshot.get("selected_weapon", "")): draw_rect(cell.grow(-1), Color(0.4, 0.4, 0.4, 0.75), true)
		draw_string(ThemeDB.fallback_font, cell.position + Vector2(3, 14), str(i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Color("e7c373") if bool(rows[i].get("owned", false)) else Color(0.4, 0.4, 0.4))

func _rebuild() -> void:
	if not is_inside_tree(): return
	if _snapshot.is_empty() or not _expanded:
		_clear()
		return
	_ensure_tabs()
	var ids: Array[String] = []
	for row: Dictionary in _filtered(): ids.append(str(row.get("selection_key", row.get("id", ""))))
	if ids != _last_ids or not is_instance_valid(_scroll):
		_clear_cards()
		_scroll = ScrollContainer.new(); _scroll.name = "InventoryScroll"; _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED; add_child(_scroll)
		_button_host = VBoxContainer.new(); _button_host.name = "SourceWeaponCards"; _button_host.add_theme_constant_override("separation", 2); _scroll.add_child(_button_host)
		for id in ids:
			var card := Card.new(); card.name = "WeaponCard_%s" % _safe_node_suffix(id); card.pressed.connect(_pressed.bind(id)); _button_host.add_child(card); _buttons.append(card); _button_ids.append(id)
		_last_ids = ids
	_layout()
	for row: Dictionary in _filtered():
		var i := _button_ids.find(str(row.get("selection_key", row.get("id", ""))))
		if i >= 0:
			var display_row := row.duplicate(true)
			display_row["presentation_action"] = _action_reason(row)
			var highlighted := str(row.get("selection_key", "")) == (_marked_key if _source_layout else _equipped_selection_key())
			_buttons[i].source_style = _source_layout
			var primary_icon_id := str(row.get("left_weapon_id", row.get("id", "")))
			var secondary_icon_id := str(row.get("right_weapon_id", ""))
			_buttons[i].setup(display_row, _frame_texture, _quad_frame_texture, _icon_textures.get(primary_icon_id) as Texture2D, highlighted, _icon_textures.get(secondary_icon_id) as Texture2D)
			_buttons[i].tooltip_text = "" if _source_layout else _action_reason(row)
	if _source_layout and _marked_key != _revealed_marker:
		var marked_index := _button_ids.find(_marked_key)
		if marked_index >= 0:
			_scroll.ensure_control_visible.call_deferred(_buttons[marked_index])
			_revealed_marker = _marked_key

func _ensure_tabs() -> void:
	if _tabs.is_empty():
		for category: String in CATEGORIES:
			var tab := Tab.new(); tab.name = "Category_%s" % category; tab.title = str(LABELS[category]); tab.texture = _top_texture; tab.pressed.connect(set_category.bind(category)); add_child(tab); _tabs.append(tab)
	for tab in _tabs: tab.active = tab.name == "Category_%s" % _category; tab.queue_redraw()
func _clear() -> void:
	_clear_cards()
	for tab in _tabs:
		remove_child(tab)
		tab.queue_free()
	_tabs.clear()
func _clear_cards() -> void:
	if is_instance_valid(_scroll):
		remove_child(_scroll)
		_scroll.queue_free()
	_scroll = null; _button_host = null; _buttons.clear(); _button_ids.clear(); _last_ids.clear()
	_revealed_marker = ""
func _layout() -> void:
	if _source_layout:
		for i in _tabs.size(): _tabs[i].position = Vector2(i * FIELD.x, 0); _tabs[i].size = Vector2(FIELD.x, TOP_HEIGHT)
		if is_instance_valid(_scroll):
			var column_x := float(CATEGORIES.find(_category)) * FIELD.x
			var column_width := maxf(FIELD.x, size.x - column_x)
			_scroll.position = Vector2(column_x, TOP_HEIGHT)
			_scroll.size = Vector2(column_width, maxf(0, size.y - TOP_HEIGHT - 80.0))
			_button_host.custom_minimum_size.x = column_width
			for card in _buttons: card.custom_minimum_size.x = column_width
		return
	var tab_width := size.x / 4.0
	for i in _tabs.size(): _tabs[i].position = Vector2(i * tab_width, 42); _tabs[i].size = Vector2(tab_width, TOP_HEIGHT)
	if is_instance_valid(_scroll):
		_scroll.position = Vector2(0, 42 + TOP_HEIGHT); _scroll.size = Vector2(size.x, maxf(0, size.y - _scroll.position.y - 110)); _button_host.custom_minimum_size.x = size.x
		for card in _buttons: card.custom_minimum_size.x = size.x
func _pressed(id: String) -> void:
	if not bool(_snapshot.get("alive", false)): return
	for row: Dictionary in _selection_entries():
		if str(row.get("selection_key", row.get("id", ""))) == id and bool(row.get("owned", false)):
			_set_marker(row)
			_rebuild()
			queue_redraw()
			var intent := get_confirmation_intent()
			if str(intent.get("kind", "")) == "instance": instance_selected.emit(str(intent.instance_id))
			elif str(intent.get("kind", "")) == "pistol_pair": pistol_pair_selected.emit(str(intent.left_instance_id), str(intent.right_instance_id))
			else: weapon_selected.emit(str(intent.get("weapon_id", row.get("id", ""))))
			return
func _weapons() -> Array:
	if not _source_layout:
		return (_snapshot.get("weapons", []) as Array).slice(0, MAX_WEAPONS)
	var by_id := {}
	for row: Dictionary in _snapshot.get("weapons", []) as Array: by_id[str(row.get("id", ""))] = row
	var result: Array[Dictionary] = []
	for id: String in SOURCE_ORDER:
		if by_id.has(id): result.append((by_id[id] as Dictionary).duplicate(true))
	return result.slice(0, MAX_WEAPONS)

## `copies` never invents objects: only explicit stable instance rows make exact-instance
## cards or distinct-object pistol pairs.
func _selection_entries() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not _physical_selection_enabled:
		for row: Dictionary in _weapons(): result.append(_legacy_selection_entry(row, false))
		return result
	var extra_pistol_instances: Array[Dictionary] = []
	var pistol_instances: Array[Dictionary] = []
	var seen_instances: Dictionary = {}
	for row: Dictionary in _weapons():
		var raw_instances: Variant = row.get("instances", [])
		var instances: Array = raw_instances as Array if raw_instances is Array else []
		var physical_rows: Array[Dictionary] = []
		if bool(row.get("owned", false)):
			for raw_instance: Variant in instances:
				if not (raw_instance is Dictionary): continue
				var instance_id := str((raw_instance as Dictionary).get("instance_id", ""))
				if instance_id.is_empty() or seen_instances.has(instance_id): continue
				seen_instances[instance_id] = true
				var physical := row.duplicate(true)
				physical.merge(raw_instance as Dictionary, true)
				physical["id"] = str(row.get("id", ""))
				physical["weapon_id"] = str(row.get("weapon_id", ""))
				physical["display_name"] = str(row.get("display_name", row.get("id", "")))
				physical["owned"] = true
				physical["copies"] = 1
				physical["selection_kind"] = "instance"
				physical["selection_key"] = "instance:" + instance_id
				physical_rows.append(physical)
				if _category_of(str(row.get("id", ""))) == "pistols": pistol_instances.append(physical)
		var base_display_name := str(row.get("display_name", row.get("id", "")))
		if physical_rows.size() > 1:
			for index: int in physical_rows.size():
				# Stable instance IDs are host-facing identity, not player-facing copy names.
				physical_rows[index]["display_name"] = "%s (%d)" % [base_display_name, index + 1]
		if physical_rows.is_empty():
			result.append(_legacy_selection_entry(row))
		else:
			result.append(physical_rows[0])
			for index: int in range(1, physical_rows.size()):
				if _category_of(str(row.get("id", ""))) == "pistols": extra_pistol_instances.append(physical_rows[index])
				else: result.append(physical_rows[index])
	var pistol_additions: Array[Dictionary] = extra_pistol_instances.duplicate()
	for left_index: int in pistol_instances.size():
		for right_index: int in range(left_index + 1, pistol_instances.size()):
			pistol_additions.append(_pistol_pair_entry(pistol_instances[left_index], pistol_instances[right_index]))
	# The source draws equal-pistol and akimbo rows after ordinary pistols, before guns.
	var insertion_index := 0
	for index: int in result.size():
		if _category_of(str(result[index].get("id", ""))) == "pistols": insertion_index = index + 1
	for addition: Dictionary in pistol_additions:
		result.insert(insertion_index, addition)
		insertion_index += 1
	return result


func _legacy_selection_entry(row: Dictionary, namespaced: bool = true) -> Dictionary:
	var result := row.duplicate(true)
	result["selection_kind"] = "weapon"
	result["selection_key"] = ("weapon:" if namespaced else "") + str(row.get("id", ""))
	return result


func _pistol_pair_entry(first: Dictionary, second: Dictionary) -> Dictionary:
	var first_id := str(first.get("instance_id", ""))
	var second_id := str(second.get("instance_id", ""))
	var left := first
	var right := second
	var dual: Dictionary = _snapshot.get("dual", {}) if _snapshot.get("dual", {}) is Dictionary else {}
	var equipped_left := str(dual.get("left", {}).get("instance_id", ""))
	var equipped_right := str(dual.get("right", {}).get("instance_id", ""))
	var is_equipped_pair := bool(_snapshot.get("dual_wield", false)) and _same_pair(first_id, second_id, equipped_left, equipped_right)
	if is_equipped_pair:
		if first_id != equipped_left:
			left = second
			right = first
	else:
		# The source keeps the selected pistol of a mixed pair in the right hand; with
		# neither selected, source order holds.
		var selected := str(_snapshot.get("selected_instance_id", ""))
		if selected == first_id:
			left = second
			right = first
	var key_ids: Array[String] = [first_id, second_id]
	key_ids.sort()
	return {
		"id":"akimbo", "weapon_id":"akimbo", "display_name":"Double Pistols",
		"owned":true, "copies":1, "selection_kind":"pistol_pair",
		"selection_key":"pair:%s|%s" % [key_ids[0], key_ids[1]],
		"left_instance_id":str(left.instance_id), "right_instance_id":str(right.instance_id),
		"left_weapon_id":str(left.id), "right_weapon_id":str(right.id),
		"left_loaded":int(left.get("loaded", 0)), "right_loaded":int(right.get("loaded", 0)),
		"loaded":int(left.get("loaded", 0)) + int(right.get("loaded", 0)),
		"reserve":maxi(int(left.get("reserve", 0)), int(right.get("reserve", 0))),
		"action_state":_equipped_pair_action(dual) if is_equipped_pair else "ready",
	}


func _equipped_pair_action(dual: Dictionary) -> String:
	var lowering_hand := str(dual.get("lowering_hand", ""))
	if not lowering_hand.is_empty():
		return "lowering_" + lowering_hand
	var reload_hand := str(dual.get("reload_hand", ""))
	if not reload_hand.is_empty():
		var reload_phase := str(dual.get("reload_phase", ""))
		return "reloading_%s%s" % [reload_hand, "_" + reload_phase if not reload_phase.is_empty() else ""]
	var raising_hand := str(dual.get("raising_hand", ""))
	if not raising_hand.is_empty():
		return "raising_" + raising_hand
	var block := str(dual.get("switch_block_reason", _snapshot.get("switch_block_reason", "")))
	return block if not block.is_empty() else "ready"


## `cg.lastusedweapon = cg.weaponSelect` at a pick (`cg_draw.c:4330`) and a buy (`:4115`).
func _note_held_selection() -> void:
	if not bool(_snapshot.get("alive", false)):
		_previous_key = ""
		_held_key = ""
		return
	var held := _equipped_selection_key()
	if held != _held_key and not _held_key.is_empty():
		_previous_key = _held_key
	_held_key = held


func _mark_equipped() -> void:
	var entry := _selection_for_key(_equipped_selection_key())
	if entry.is_empty(): entry = _first_selection_for_weapon(str(_snapshot.get("selected_weapon", "")), str(_snapshot.get("selected_instance_id", "")))
	if not entry.is_empty(): _set_marker(entry)


func _set_marker(entry: Dictionary) -> void:
	_marked_key = str(entry.get("selection_key", ""))
	_marked_weapon = "akimbo" if str(entry.get("selection_kind", "")) == "pistol_pair" else str(entry.get("id", ""))


func _clear_marker() -> void:
	_marked_key = ""
	_marked_weapon = ""
	_revealed_marker = ""


func _selection_for_key(key: String) -> Dictionary:
	if key.is_empty(): return {}
	for entry: Dictionary in _selection_entries():
		if str(entry.get("selection_key", "")) == key and bool(entry.get("owned", false)): return entry
	return {}


func _first_selection_for_weapon(id: String, preferred_instance: String = "") -> Dictionary:
	var fallback: Dictionary = {}
	for entry: Dictionary in _selection_entries():
		if str(entry.get("id", "")) != id or not bool(entry.get("owned", false)): continue
		if fallback.is_empty(): fallback = entry
		if not preferred_instance.is_empty() and str(entry.get("instance_id", "")) == preferred_instance: return entry
	return fallback


func _is_selectable_key(key: String) -> bool:
	return not _selection_for_key(key).is_empty()


func _selection_index(entries: Array[Dictionary], key: String) -> int:
	for index: int in entries.size():
		if str(entries[index].get("selection_key", "")) == key: return index
	return -1


func _equipped_selection_key() -> String:
	if _physical_selection_enabled:
		var dual: Variant = _snapshot.get("dual", {})
		if bool(_snapshot.get("dual_wield", false)) and dual is Dictionary:
			var left := str((dual as Dictionary).get("left", {}).get("instance_id", ""))
			var right := str((dual as Dictionary).get("right", {}).get("instance_id", ""))
			if not left.is_empty() and not right.is_empty() and left != right:
				var ids: Array[String] = [left, right]
				ids.sort()
				return "pair:%s|%s" % [ids[0], ids[1]]
		var selected_instance := str(_snapshot.get("selected_instance_id", ""))
		if not selected_instance.is_empty(): return "instance:" + selected_instance
	return ("weapon:" if _physical_selection_enabled else "") + str(_snapshot.get("selected_weapon", ""))


func _same_pair(first: String, second: String, left: String, right: String) -> bool:
	return (first == left and second == right) or (first == right and second == left)


func _safe_node_suffix(value: String) -> String:
	return value.replace(":", "_").replace("|", "_").replace("/", "_").replace("\\", "_")

func _filtered() -> Array:
	var result: Array = []
	for row: Dictionary in _selection_entries():
		if _category_of(str(row.get("id", ""))) == _category and (not _source_layout or bool(row.get("owned", false))): result.append(row)
	return result
func _category_of(id: String) -> String:
	return category_of(id)
static func category_of(id: String) -> String:
	if id == "akimbo": return "pistols"
	var entry := WeaponCatalogue.entry_for_short_id(id)
	return "other" if entry == null else str(CATEGORY_OF_FAMILY.get(entry.family, "other"))
static func _source_order() -> Array[String]:
	var entries: Array = WeaponCatalogue.entries().duplicate()
	entries.sort_custom(func(a: Variant, b: Variant) -> bool: return int(a.source_index) < int(b.source_index))
	var result: Array[String] = []
	for entry: Variant in entries: result.append(str(entry.short_id))
	return result
static func _icons_by_short_id() -> Dictionary:
	var result := {}
	for entry: Variant in WeaponCatalogue.entries():
		var stem := ItemIcons.stem(str(entry.id))
		if not stem.is_empty(): result[str(entry.short_id)] = stem
	return result
func _counts() -> Dictionary:
	var result := {"melee":0,"pistols":0,"guns":0,"other":0}
	for row: Dictionary in _weapons(): var c := _category_of(str(row.get("id", ""))); result[c] = int(result[c]) + 1
	return result
func _action_reason(row: Dictionary) -> String:
	if not bool(_snapshot.get("alive", false)): return "Dead"
	if not bool(row.get("owned", false)): return "Unowned"
	var state := str(row.get("action_state", "ready")); return state.replace("_", " ").capitalize() if state != "ready" else "Ready"
func _is_owned(id: String) -> bool:
	for row: Dictionary in _weapons():
		if str(row.get("id", "")) == id: return bool(row.get("owned", false))
	return false
func _selected_row() -> Dictionary:
	for row: Dictionary in _weapons():
		if str(row.get("id", "")) == str(_snapshot.get("selected_weapon", "")): return row
	return {}
func _compact_header() -> String:
	var dual: Variant = _snapshot.get("dual", {})
	if _physical_selection_enabled and bool(_snapshot.get("dual_wield", false)) and dual is Dictionary:
		var left: Variant = (dual as Dictionary).get("left", {})
		var right: Variant = (dual as Dictionary).get("right", {})
		if left is Dictionary and right is Dictionary:
			return "DUAL L %d / R %d RESERVE %d" % [
				maxi(0, int((left as Dictionary).get("loaded", 0))),
				maxi(0, int((right as Dictionary).get("loaded", 0))),
				maxi(0, int((dual as Dictionary).get("reserve", _snapshot.get("bullet_reserve", 0)))),
			]
	var selected := _selected_row()
	return "%s   %d/%d   %s" % [str(selected.get("display_name", "ARSENAL")).to_upper(), maxi(0, int(selected.get("loaded", 0))), maxi(0, int(selected.get("reserve", 0))), _action_reason(selected).to_upper()]
func _compact_rect() -> Rect2: return Rect2(Vector2.ZERO, Vector2(maxf(220, size.x), 42))
func _expanded_rect() -> Rect2:
	return Rect2(Vector2.ZERO, size) if _source_layout else Rect2(Vector2.ZERO, Vector2(maxf(220, size.x), maxf(42, size.y - 110)))
func _texture(relative: String) -> Texture2D:
	# Read as bytes, never through the importer's cache, which a private checkpoint may lack.
	# A carried file that does not decode ends the probe; it does not fall through.
	var path := ContentImage.first_existing(PackedStringArray([ROOT + relative + ".tga", ROOT + relative + ".png", ROOT + relative + ".jpg"]), true)
	return ContentImage.load_texture(path) if not path.is_empty() else null
func _asset_snapshot() -> Dictionary:
	var icons := {}
	for id: String in ICONS: icons[id] = {"path":ROOT + "weapons/" + str(ICONS[id]) + ".tga", "loaded":_icon_textures.get(id) != null}
	return {"top":{"path":ROOT + "wp_top.tga", "loaded":_top_texture != null}, "box":{"path":ROOT + "wp_box.tga", "loaded":_frame_texture != null}, "box_quad":{"path":ROOT + "wp_box_quad.tga", "loaded":_quad_frame_texture != null}, "icons":icons}
