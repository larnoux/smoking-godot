# SPDX-License-Identifier: GPL-2.0-or-later
extends VBoxContainer
## Build controls once and hide rows in place. Compare before each update and count
## only actual changes in writes.

const MenuManifest = preload("res://scripts/domain/menu/menu_manifest.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const SettingsRegistry = preload("res://scripts/domain/settings/settings_registry.gd")
const SettingsStore = preload("res://scripts/gameplay/settings/settings_store.gd")
## Named apart from `MenuParts`: subclasses preload it under that name, and a subclass may not
## redeclare a parent's constant.
const Parts = preload("res://scripts/presentation/menu/menu_parts.gd")
const Writer = preload("res://scripts/presentation/ui/admin_write.gd")
const BODY_COLUMNS: int = 2

## The router turns it into navigation or hands it on; this node never acts on it.
signal action_requested(action: StringName)
## The id and not the index: the host owns the catalogue and reorders it.
signal list_selected(source: String, choice_id: String)

## `frame` hides the row, `control` is what the player operates.
class Built:
	extends RefCounted
	var row: MenuManifest.Row
	var frame: Control
	var control: Control = null
	var readout: Label = null
	var choices: Array[Dictionary] = []
	var picture: TextureRect = null
	## The blurb width the reserved height was computed for; -1 until it has been.
	var reserved_width: float = -1.0
	## False again when the caption changes.
	var readout_fitted: bool = false
	var readout_wanted: float = 0.0
	var detail: Label = null
	var notice: Label = null


var screen: MenuManifest.Screen = null
var _writer: Writer = Writer.new()
var writes: int:
	get:
		return _writer.writes
	set(value):
		_writer.writes = value
var _captions: Dictionary = {}

var _store: SettingsStore = null
var _skin: RefCounted = null
var _built: Array[Built] = []
var _title: Label = null
var _subtitle: Label = null
var _tab_strip: HBoxContainer = null
var _tabs: Dictionary = {}
var _current_tab: String = ""
## So a control's own `toggled` or `value_changed` during `refresh` is not read back as a
## player edit and loops.
var _applying: bool = false

var _fill: bool = false
## False on a window-filling screen, one the skin draws as art, and one a subclass lays out itself.
var _column: bool = false
var _head: VBoxContainer = null
var _body: ScrollContainer = null
var _body_box: VBoxContainer = null
var _unused_column: VBoxContainer = null
var _foot: HBoxContainer = null
## The separator declared before each group (null for none).
var _groups: Array[VBoxContainer] = []
var _group_breaks: Array[Control] = []
var _pending_break: Control = null
## Hidden: the separators that separate nothing, one heading a column or one at the end.
var _set_aside: Control = null


## Only before `build`. A skin that draws the screen as art keeps its canvas whatever this says.
func set_fills_window(fill: bool) -> void:
	if screen == null:
		_fill = fill


func fills_window() -> bool:
	return _fill and _canvas == null


func drawn_as_column() -> bool:
	return _column and _canvas == null


## True for a page that lays itself out (`match_setup.gd`).
func lays_out_page() -> bool:
	return false


func head_region() -> VBoxContainer:
	return _head


func body_region() -> ScrollContainer:
	return _body


func body_content() -> VBoxContainer:
	return _body_box


func empty_body_column() -> VBoxContainer:
	return _unused_column


func title_label() -> Label:
	return _title


func row_caption(row_id: String) -> Label:
	for built: Built in _built:
		if built.row.id == row_id:
			return _caption_of(built)
	return null


func foot_region() -> HBoxContainer:
	return _foot


## Called once; `refresh` does everything after.
func build(declared: MenuManifest.Screen, store: SettingsStore, skin: RefCounted) -> void:
	screen = declared
	_store = store
	_skin = skin
	name = "Screen_" + declared.id
	theme = skin.theme()
	add_theme_constant_override("separation", skin.row_separation())

	var composed: Dictionary = {}
	if skin.has_method("composition"):
		composed = skin.composition(declared.id)
	if not composed.is_empty():
		_compose(declared, composed)
		refresh()
		return

	_title = _text_label(declared.title, skin.title_font_size(), false)
	_title.name = "ScreenTitle"
	if not declared.subtitle.is_empty():
		_subtitle = _text_label(declared.subtitle, skin.subtitle_font_size(), false)
		_subtitle.name = "ScreenSubtitle"
		_subtitle.theme_type_variation = MenuLook.MUTED_LABEL
	if _fill:
		_build_regions()
	_place_head(_title, _subtitle)

	for row: MenuManifest.Row in declared.rows:
		var built := _build_row(row)
		if built == null:
			continue
		_place_row(built)
		_built.append(built)
	if _foot != null:
		_arrange_bar(_foot, declared.foot, _foot_extras())
	_style_primary()
	if _fill:
		_line_up_captions()
	# Before the split, which measures the rows: `refresh` reserves each readout's height.
	refresh()
	if _fill:
		_split_groups()


## Called once by `build`, before any row, so a subclass may build its whole layout here.
func _place_head(title: Label, subtitle: Label) -> void:
	if _head != null:
		_head.add_child(Parts.header(title, subtitle))
		return
	_column = true
	# The skin's width, so every small menu's panel is one size whatever its rows say.
	custom_minimum_size.x = maxf(custom_minimum_size.x, _skin.column_width())
	var header := Parts.header(title, subtitle, true)
	header.add_theme_constant_override("separation", _skin.row_separation())
	add_child(header)
	var gap := Control.new()
	gap.name = "HeadGap"
	gap.custom_minimum_size.y = float(_skin.row_separation())
	add_child(gap)


func _style_primary() -> void:
	var built := _built_row(screen.primary) if not screen.primary.is_empty() else null
	if built != null and built.control is Button and _canvas == null:
		MenuLook.set_primary(built.control as Button, true)


## Before the first refresh fits the readouts into what the captions leave.
func _line_up_captions() -> void:
	var captions: Array[Label] = []
	var widest := 0.0
	for built: Built in _built:
		var caption := _caption_of(built)
		if caption == null:
			continue
		captions.append(caption)
		widest = maxf(widest, _words_width(caption))
	for caption: Label in captions:
		caption.custom_minimum_size.x = ceilf(widest)
		caption.size_flags_horizontal = Control.SIZE_FILL


## Null for a checkbox, a button, a text row or a row drawn as unavailable.
func _caption_of(built: Built) -> Label:
	var row := built.frame as HBoxContainer
	if row == null or row.get_child_count() < 2 or not row.is_ancestor_of(built.control):
		return null
	return row.get_child(0) as Label


func _words_width(label: Label) -> float:
	var font := label.get_theme_font("font")
	if font == null:
		return 0.0
	return font.get_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, label.get_theme_font_size("font_size")).x


## A subclass's extra foot buttons, placed before the primary action. Called once, at build.
func _foot_extras() -> Array[Control]:
	return []


## Every screen's bar comes through here, so the order is decided once.
func _arrange_bar(bar: HBoxContainer, ids: Array[String], extra: Array[Control] = []) -> void:
	var leave_id := screen.leave_row()
	var leave: Control = null
	var primary: Control = null
	var notes: Array[Control] = []
	var actions: Array[Control] = []
	for id: String in ids:
		var built := _built_row(id)
		if built == null or not bar.is_ancestor_of(built.frame):
			continue
		if id == leave_id:
			leave = built.frame
		elif id == screen.primary:
			primary = built.frame
		elif built.row.kind == "action":
			actions.append(built.frame)
		else:
			notes.append(built.frame)
	actions.append_array(extra)
	Parts.arrange_bar(bar, leave, notes, actions, primary)


func _built_row(row_id: String) -> Built:
	for built: Built in _built:
		if built.row.id == row_id:
			return built
	return null


## A subclass may parent the frame anywhere under itself; `build` records it in `_built` regardless.
func _place_row(built: Built) -> void:
	if _body_box == null:
		add_child(built.frame)
		if built.frame is Button:
			(built.frame as Button).alignment = HORIZONTAL_ALIGNMENT_LEFT
	elif screen.in_foot(built.row.id):
		_place_in_foot(built)
	else:
		_place_in_body(built)


func _build_regions() -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_head = VBoxContainer.new()
	_head.name = "Head"
	_head.add_theme_constant_override("separation", _skin.row_separation())
	add_child(_head)
	_body = ScrollContainer.new()
	_body.name = "Body"
	_body.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body.follow_focus = true
	_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_body)
	_body_box = VBoxContainer.new()
	_body_box.name = "BodyContent"
	_body_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_box.add_theme_constant_override("separation", _skin.row_separation())
	_body.add_child(_body_box)
	_foot = Parts.action_bar("ActionBar")
	# The band is this layout's, not the bar's: match setup builds the same bar and places it itself.
	add_child(Parts.footer_band(_foot))
	_set_aside = Control.new()
	_set_aside.name = "SetAside"
	_set_aside.visible = false
	add_child(_set_aside)


func _place_in_foot(built: Built) -> void:
	_foot.add_child(built.frame)
	var text := built.frame as Label
	if text != null:
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.custom_minimum_size = Vector2.ZERO
		text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		text.max_lines_visible = 2
		text.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	elif built.frame is Button:
		built.frame.size_flags_vertical = Control.SIZE_SHRINK_CENTER


## Groups go straight into the body, under the skin's theme, so `_split_groups` measures them in
## the font they will be drawn in.
func _place_in_body(built: Built) -> void:
	if built.row.kind == "separator":
		_set_aside.add_child(built.frame)
		_pending_break = built.frame
		return
	if _groups.is_empty() or _pending_break != null:
		var group := VBoxContainer.new()
		group.name = "Group_%d" % _groups.size()
		group.add_theme_constant_override("separation", _skin.row_separation())
		_body_box.add_child(group)
		_groups.append(group)
		_group_breaks.append(_pending_break)
		_pending_break = null
	_groups[_groups.size() - 1].add_child(built.frame)


func _split_groups() -> void:
	_pending_break = null
	if _body_box == null or _groups.is_empty():
		return
	var split := _split_point()
	var holder := HBoxContainer.new()
	holder.name = "Columns"
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	holder.add_theme_constant_override("separation", _skin.column_gap())
	var columns: Array[VBoxContainer] = []
	for index: int in BODY_COLUMNS:
		var column := VBoxContainer.new()
		column.name = "Column_%d" % index
		# Half the width even when the second is empty, so every screen's rows are one width.
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.add_theme_constant_override("separation", _skin.row_separation())
		holder.add_child(column)
		columns.append(column)
	for index: int in _groups.size():
		var column: VBoxContainer = columns[0 if index < split else 1]
		var gap: Control = _group_breaks[index]
		if gap != null and column.get_child_count() > 0:
			_set_aside.remove_child(gap)
			column.add_child(gap)
		_body_box.remove_child(_groups[index])
		column.add_child(_groups[index])
	_body_box.add_child(holder)
	if columns.size() == 2 and columns[1].get_child_count() == 0:
		_unused_column = columns[1]


## Groups in the left column. On a tie the earlier split, so the left column is the longer.
func _split_point() -> int:
	var count := _groups.size()
	var room: float = _skin.fill_width()
	if count < 2 or room < 2.0 * _skin.column_width() + float(_skin.column_gap()):
		return count
	var heights: Array[float] = []
	var total := 0.0
	for group: VBoxContainer in _groups:
		heights.append(_estimated_height(group))
		total += heights[heights.size() - 1]
	var best := 1
	var best_tallest := INF
	var left := 0.0
	for split: int in range(1, count):
		left += heights[split - 1]
		var tallest := maxf(left, total - left)
		if tallest < best_tallest - 0.5:
			best_tallest = tallest
			best = split
	return best


## A wrapping Label is measured at a column's width: before any layout it reports its height at
## no width at all.
func _estimated_height(group: VBoxContainer) -> float:
	var width: float = maxf(_skin.column_width(),
		(_skin.fill_width() - float(_skin.column_gap())) / float(BODY_COLUMNS))
	var height := 0.0
	var rows := 0
	for child: Node in group.get_children():
		var frame := child as Control
		if frame == null:
			continue
		var label := frame as Label
		var font: Font = null if label == null else label.get_theme_font("font")
		if label != null and label.autowrap_mode != TextServer.AUTOWRAP_OFF and font != null:
			height += font.get_multiline_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, width,
				label.get_theme_font_size("font_size")).y
		else:
			height += frame.get_combined_minimum_size().y
		rows += 1
	return height + float(_skin.row_separation()) * maxf(0.0, float(rows) - 1.0)


func refresh() -> void:
	if _store == null:
		return
	var current := _store.values()
	_fit_readouts()
	_applying = true
	for built: Built in _built:
		_writer.shown(built.frame, built.row.visible_for(current) and _has_something_to_say(built))
		_refresh_control(built, current)
	_applying = false


## On a column screen the `primary` comes first, so the quit confirmation opens on Stay. A
## window-filling screen keeps its first row: its primary is the bar's last button.
func first_focusable() -> Control:
	var primary := _built_row(screen.primary) if drawn_as_column() and not screen.primary.is_empty() else null
	if primary != null and primary.control != null and primary.frame.visible and not _is_disabled(primary.control):
		return primary.control
	for built: Built in _built:
		if built.control != null and built.frame.visible and not _is_disabled(built.control):
			return built.control
	return null


func connect_focus(on_focus: Callable) -> int:
	var connected := 0
	for built: Built in _built:
		if built.control == null:
			continue
		built.control.focus_entered.connect(on_focus)
		connected += 1
	return connected


## The original's `setup_menu` tab bar. False for fewer than two siblings, a skin drawn as art,
## or a second call.
func set_tabs(tabs: Array[Dictionary], current: String) -> bool:
	if _tab_strip != null or _canvas != null or _title == null:
		return false
	var wanted: Array[Dictionary] = []
	for tab: Dictionary in tabs:
		if not str(tab.get("id", "")).is_empty():
			wanted.append(tab)
	if wanted.size() < 2:
		return false
	_tab_strip = HBoxContainer.new()
	_tab_strip.name = "ScreenTabs"
	_tab_strip.alignment = BoxContainer.ALIGNMENT_CENTER
	_tab_strip.add_theme_constant_override("separation", _skin.control_separation())
	_current_tab = current
	for tab: Dictionary in wanted:
		var id := str(tab["id"])
		var button := Button.new()
		button.name = "Tab_" + id
		button.text = str(tab.get("label", id))
		button.add_theme_font_size_override("font_size", _skin.label_font_size())
		button.theme_type_variation = MenuLook.PAGE_TAB
		if id == current:
			button.toggle_mode = true
			button.set_pressed_no_signal(true)
			button.focus_mode = Control.FOCUS_NONE
			button.mouse_filter = Control.MOUSE_FILTER_IGNORE
		else:
			button.pressed.connect(_on_tab_pressed.bind(id))
		_tab_strip.add_child(button)
		_tabs[id] = button
	if _head != null:
		_tab_strip.alignment = BoxContainer.ALIGNMENT_BEGIN
		_head.add_child(_tab_strip)
		return true
	add_child(_tab_strip)
	move_child(_tab_strip, 1)
	return true


func tab_ids() -> Array[String]:
	var ids: Array[String] = []
	if _tab_strip == null:
		return ids
	for child: Node in _tab_strip.get_children():
		ids.append(String(child.name).trim_prefix("Tab_"))
	return ids


func current_tab() -> String:
	return _current_tab


func tab_strip() -> HBoxContainer:
	return _tab_strip


func _on_tab_pressed(screen_id: String) -> void:
	action_requested.emit(StringName(MenuManifest.OPEN_PREFIX + screen_id))


## For what only the host knows ("Graphics settings saved").
func set_row_text(row_id: String, text: String) -> bool:
	var frame := row_frame(row_id)
	if frame == null or not (frame is Label):
		return false
	_writer.text(frame, text)
	for built: Built in _built:
		if built.row.id == row_id:
			_writer.shown(built.frame, _has_something_to_say(built))
	return true


## `provider` is `func(value: Variant) -> String`. Safe before or after `build`.
func set_caption(setting_id: String, provider: Callable) -> void:
	_captions[setting_id] = provider
	for built: Built in _built:
		if built.readout != null and built.row.setting == setting_id:
			built.readout_fitted = false
			built.reserved_width = -1.0
	if not _built.is_empty():
		refresh()


## `choices` is `[{"id", "label", "enabled", "detail", "notice"}]`, only `id` and `label`
## required. An unplayable entry is listed disabled with its reason, never hidden.
func set_list(source: String, choices: Array[Dictionary], selected_id: String = "") -> bool:
	var built := _list_row(source)
	if built == null:
		return false
	var picker := built.control as OptionButton
	var wanted := selected_id if not selected_id.is_empty() else _chosen_id(built)
	if not _same_choices(built.choices, choices):
		built.choices.assign(choices.duplicate(true))
		picker.clear()
		for index: int in choices.size():
			var choice: Dictionary = choices[index]
			picker.add_item(str(choice.get("label", choice.get("id", ""))))
			picker.set_item_metadata(index, str(choice.get("id", "")))
			picker.set_item_disabled(index, not bool(choice.get("enabled", true)))
		writes += 1
	var index := _index_of(built, wanted)
	if index < 0 and picker.item_count > 0:
		index = 0
	_write_selected(picker, index)
	_writer.disabled(picker, picker.item_count == 0)
	# The first pass runs before any layout and can only estimate the blurb's width.
	if built.detail != null and not built.detail.resized.is_connected(_reserve_preview_height):
		built.detail.resized.connect(_reserve_preview_height.bind(built))
	_reserve_preview_height(built)
	_write_preview_text(built)
	return true


## For a valid setting this checkout cannot use, or a
## row locked while a server runs. Every widget kind: a row that looks editable and is not is
## worse than one that refuses. The row keeps its place; the reason goes in the status line.
func set_row_enabled(row_id: String, enabled: bool) -> bool:
	var control := row_control(row_id)
	if control == null:
		return false
	# Godot spells it per widget: a button is `disabled`, a line edit and a slider `editable`; no other `Range` has it.
	if control is BaseButton:
		_writer.disabled(control as BaseButton, not enabled)
		return true
	if control is LineEdit or control is Slider:
		_writer.property(control, "editable", enabled)
		return true
	return false


func list_choice(source: String) -> String:
	var built := _list_row(source)
	return "" if built == null else _chosen_id(built)


func list_ids(source: String) -> Array[String]:
	var ids: Array[String] = []
	var built := _list_row(source)
	if built == null:
		return ids
	for choice: Dictionary in built.choices:
		ids.append(str(choice.get("id", "")))
	return ids


func list_entry(source: String, choice_id: String) -> Dictionary:
	var built := _list_row(source)
	if built == null:
		return {}
	var index := _index_of(built, choice_id)
	return {} if index < 0 else built.choices[index].duplicate(true)


## As a player's click: emits `list_selected` once and refuses a greyed entry.
func pick(source: String, choice_id: String) -> bool:
	var built := _list_row(source)
	if built == null:
		return false
	var index := _index_of(built, choice_id)
	if index < 0 or not bool(built.choices[index].get("enabled", true)):
		return false
	_write_selected(built.control as OptionButton, index)
	_on_list_picked(built, index)
	return true


func set_list_preview(source: String, texture: Texture2D) -> bool:
	var built := _list_row(source)
	if built == null or built.picture == null:
		return false
	_writer.texture(built.picture, texture)
	return true


func row_ids() -> Array[String]:
	var found: Array[String] = []
	for built: Built in _built:
		found.append(built.row.id)
	return found


func row_widget(row_id: String) -> String:
	for built: Built in _built:
		if built.row.id == row_id:
			return built.row.widget if built.row.kind == "control" else ""
	return ""


func row_control(row_id: String) -> Control:
	for built: Built in _built:
		if built.row.id == row_id:
			return built.control
	return null


func row_frame(row_id: String) -> Control:
	for built: Built in _built:
		if built.row.id == row_id:
			return built.frame
	return null


func built_row_ids() -> Array[String]:
	var ids: Array[String] = []
	for built: Built in _built:
		ids.append(built.row.id)
	return ids


## Outlines a hover picture's edge, for generated art with a baked checkerboard.
const HOVER_SHADER_CODE := """
shader_type canvas_item;
uniform vec4 glow_color : source_color = vec4(1.0, 0.72, 0.28, 0.8);
void fragment() {
	vec2 p = TEXTURE_PIXEL_SIZE * 3.0;
	float center = texture(TEXTURE, UV).a;
	float nearby = 0.0;
	nearby = max(nearby, texture(TEXTURE, UV + vec2(p.x, 0.0)).a);
	nearby = max(nearby, texture(TEXTURE, UV - vec2(p.x, 0.0)).a);
	nearby = max(nearby, texture(TEXTURE, UV + vec2(0.0, p.y)).a);
	nearby = max(nearby, texture(TEXTURE, UV - vec2(0.0, p.y)).a);
	nearby = max(nearby, texture(TEXTURE, UV + p).a);
	nearby = max(nearby, texture(TEXTURE, UV - p).a);
	float edge = max(nearby - center, 0.0);
	COLOR = vec4(glow_color.rgb, edge * glow_color.a);
}
"""

## In design units. Scaled, never resized, so the rects stay the source's own.
var _canvas: Control = null
var _design: Vector2 = Vector2(640.0, 480.0)
var _hovers: Dictionary = {}
var _caption: Label = null
var _hovered: String = ""


func _compose(declared: MenuManifest.Screen, composed: Dictionary) -> void:
	_design = composed.get("design_size", _design)
	var holder := Control.new()
	holder.name = "Atlas_" + declared.id
	# No minimum: the design size would floor a full-bleed screen at 640x480.
	holder.custom_minimum_size = Vector2.ZERO
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	holder.mouse_filter = Control.MOUSE_FILTER_PASS
	holder.clip_contents = true
	add_child(holder)
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	_canvas = Control.new()
	_canvas.name = "Canvas"
	_canvas.size = _design
	_canvas.mouse_filter = Control.MOUSE_FILTER_PASS
	holder.add_child(_canvas)
	holder.resized.connect(_fit_canvas.bind(holder))
	_fit_canvas(holder)

	# Under the props: drawn on top, the original's painted glow washes the revolver out. Built
	# now and hidden, since a hover happens during input dispatch (rule 2).
	var rows: Dictionary = composed.get("rows", {})
	var contour: ShaderMaterial = null
	if str(composed.get("hover_style", "picture")) == "contour":
		contour = _contour_material()
	for row: MenuManifest.Row in declared.rows:
		if not rows.has(row.id):
			continue
		var art: Dictionary = rows[row.id]
		var hover: Texture2D = art.get("hover", null)
		if hover != null:
			var picture := _picture(hover, "Hover_" + row.id)
			picture.material = contour
			picture.visible = false
			_place(picture, Rect2(Vector2.ZERO, _design))
			_hovers[row.id] = picture

	for layer: Dictionary in composed.get("layers", []) as Array:
		_place(_picture(layer["texture"], str(layer["id"])), layer["rect"])

	var caption_rect: Rect2 = composed.get("caption", Rect2())
	if caption_rect.size != Vector2.ZERO:
		_caption = _text_label("", _skin.label_font_size(), false)
		_caption.name = "ActionCaption"
		_caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_place(_caption, caption_rect)

	for row: MenuManifest.Row in declared.rows:
		if not rows.has(row.id):
			continue
		var built := _hotspots(row, (rows[row.id] as Dictionary)["hotspots"])
		if built != null:
			_built.append(built)


## Several per row, as the original's `multiplayer` and `demos` each cover two rects.
func _hotspots(row: MenuManifest.Row, rects: Array) -> Built:
	if rects.is_empty():
		return null
	var built := Built.new()
	built.row = row
	var action := StringName(row.action)
	for index: int in rects.size():
		var button := Button.new()
		button.name = "Hotspot_%s_%d" % [row.id, index]
		button.flat = true
		button.focus_mode = Control.FOCUS_ALL
		for state: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			button.add_theme_stylebox_override(state, StyleBoxEmpty.new())
		button.mouse_entered.connect(_hover.bind(row.id))
		button.mouse_exited.connect(_unhover.bind(row.id))
		button.focus_entered.connect(_hover.bind(row.id))
		button.focus_exited.connect(_unhover.bind(row.id))
		if row.kind == "action":
			button.pressed.connect(func() -> void: action_requested.emit(action))
		_place(button, rects[index])
		if index == 0:
			built.frame = button
			built.control = button
	return built


## Visual properties only: this runs during input dispatch, and a changed node set makes the
## viewport re-evaluate mouse-over and swallow the click.
func _hover(row_id: String) -> void:
	_hovered = row_id
	for id: Variant in _hovers:
		_writer.shown(_hovers[id], str(id) == row_id)
	if _caption != null:
		_writer.text(_caption, _label_of(row_id))


func _unhover(row_id: String) -> void:
	if _hovered != row_id:
		return
	_hovered = ""
	for picture: Variant in _hovers.values():
		_writer.shown(picture as Control, false)
	if _caption != null:
		_writer.text(_caption, "")


func _label_of(row_id: String) -> String:
	for built: Built in _built:
		if built.row.id == row_id:
			return built.row.label
	return ""


func _picture(texture: Texture2D, node_name: String) -> TextureRect:
	var picture := TextureRect.new()
	picture.name = node_name
	picture.texture = texture
	picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode = TextureRect.STRETCH_SCALE
	picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return picture


func _place(node: Control, rect: Rect2) -> void:
	node.position = rect.position
	node.size = rect.size
	_canvas.add_child(node)


## Stretches on both axes, as a Quake UI stretches its 640x480 space. It must match the host's
## full-window backdrop, or the props and hotspots drift off the art behind them.
func _fit_canvas(holder: Control) -> void:
	if _canvas == null or holder.size.x <= 0.0 or holder.size.y <= 0.0:
		return
	_canvas.scale = Vector2(holder.size.x / _design.x, holder.size.y / _design.y)
	_canvas.position = Vector2.ZERO


func _contour_material() -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = HOVER_SHADER_CODE
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("glow_color", Color(1.0, 0.72, 0.28, 0.8))
	return material


func _build_row(row: MenuManifest.Row) -> Built:
	var built := Built.new()
	built.row = row
	match row.kind:
		"separator":
			built.frame = HSeparator.new()
		"text":
			var label := _text_label(row.label, _skin.help_font_size(), false)
			label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			label.custom_minimum_size.x = _skin.column_width()
			label.theme_type_variation = MenuLook.MUTED_LABEL
			built.frame = label
		"action":
			var button := Button.new()
			button.text = row.label
			if not row.action.is_empty():
				var action := StringName(row.action)
				button.pressed.connect(func() -> void: action_requested.emit(action))
			built.frame = button
			built.control = button
		"list":
			var picker := OptionButton.new()
			picker.disabled = true
			picker.item_selected.connect(
				func(index: int) -> void: _on_list_picked(built, index))
			built.control = picker
			var picked := _labelled(row.label, picker)
			if not row.preview:
				built.frame = picked
			else:
				var column := VBoxContainer.new()
				column.add_theme_constant_override("separation", _skin.control_separation())
				column.add_child(picked)
				column.add_child(_preview_panel(built))
				built.frame = column
		"control":
			if not _build_control(row, built):
				return null
		_:
			return null
	if not row.unavailable.is_empty():
		_draw_unavailable(built, row)
	built.frame.name = "Row_" + row.id
	if built.control != null and built.control != built.frame:
		built.control.name = "Control_" + row.id
	return built


func _build_control(row: MenuManifest.Row, built: Built) -> bool:
	var declared: SettingsRegistry.Entry = _store.entry(row.setting)
	if declared == null:
		push_warning("menu row `%s` is bound to a setting the store does not have: %s"
			% [row.id, row.setting])
		return false
	match row.widget:
		"checkbox":
			var box := CheckBox.new()
			box.text = row.label
			box.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
			box.toggled.connect(func(pressed: bool) -> void: _edited(row.setting, pressed))
			built.control = box
			built.frame = box
		"slider":
			var slider := HSlider.new()
			slider.min_value = declared.minimum
			slider.max_value = declared.maximum
			if declared.step > 0.0:
				slider.step = declared.step
			slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			slider.value_changed.connect(
				func(next: float) -> void: _edited_clamped(row.setting, next))
			built.readout = _text_label("", _skin.help_font_size(), false)
			built.control = slider
			built.frame = _labelled(row.label, slider, built.readout)
		"cycle":
			# The original's `multi`: a click advances the choice, no popup.
			var button := Button.new()
			button.pressed.connect(func() -> void: _cycle(row.setting))
			built.control = button
			built.frame = _labelled(row.label, button)
		"dropdown":
			var picker := OptionButton.new()
			for option: Dictionary in declared.options:
				picker.add_item(str(option["label"]))
			picker.item_selected.connect(func(index: int) -> void:
				_edited(row.setting, declared.options[index]["value"]))
			built.control = picker
			built.frame = _labelled(row.label, picker)
		"editfield":
			var field := LineEdit.new()
			field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			field.text_changed.connect(func(text: String) -> void: _edited(row.setting, text))
			built.control = field
			built.frame = _labelled(row.label, field)
		"keybind":
			var button := Button.new()
			var action := StringName("rebind:" + row.setting)
			button.pressed.connect(func() -> void: action_requested.emit(action))
			built.control = button
			built.frame = _labelled(row.label, button)
		_:
			push_warning("menu row `%s` asks for unknown widget `%s`" % [row.id, row.widget])
			return false
	return true


func _labelled(label_text: String, control: Control, trailing: Control = null) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", _skin.control_separation())
	var column: float = _skin.column_width()
	row.custom_minimum_size.x = column
	var label := _text_label(label_text, _skin.label_font_size(), false)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_stretch_ratio = 1.0
	if _skin != null and _skin.has_method("label_alignment"):
		label.horizontal_alignment = _skin.label_alignment()
	row.add_child(label)
	control.custom_minimum_size.x = maxf(control.custom_minimum_size.x,
		column * _skin.control_fraction())
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	if trailing != null:
		trailing.custom_minimum_size.x = column * _skin.readout_fraction()
		trailing.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		trailing.size_flags_horizontal = Control.SIZE_FILL
		row.add_child(trailing)
	return row


func _text_label(text: String, font_size: int, centered: bool) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	if centered:
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return label


## A refused value is dropped and the control written back, so the screen shows what is stored.
func _edited(id: String, candidate: Variant) -> void:
	if _applying:
		return
	if not _store.set_value(id, candidate).is_empty():
		refresh()


func _edited_clamped(id: String, candidate: float) -> void:
	if _applying:
		return
	_store.clamp_into(id, candidate)
	refresh()


func _cycle(id: String) -> void:
	if _applying:
		return
	var declared: SettingsRegistry.Entry = _store.entry(id)
	if declared == null:
		return
	var options := declared.option_values()
	if options.is_empty():
		return
	# Not `options.find`, which compares strictly: JSON enums are floats, so a held `int`
	# finds nothing and every press would jump to the first option.
	var at := declared.option_index(_store.value(id))
	_store.set_value(id, options[(at + 1) % options.size()])
	refresh()


func _refresh_control(built: Built, current: Dictionary) -> void:
	if built.control == null:
		return
	var row := built.row
	if row.kind != "control":
		return
	var declared: SettingsRegistry.Entry = _store.entry(row.setting)
	if declared == null:
		return
	var held: Variant = current.get(row.setting, declared.default_value)
	match row.widget:
		"checkbox":
			_write_pressed(built.control as CheckBox, bool(held))
		"slider":
			_write_slider(built.control as HSlider, float(held))
			if built.readout != null:
				_reserve_readout_height(built, declared)
				_writer.text(built.readout, _readout_for(declared, held))
		"cycle":
			_writer.text(built.control as Button, _option_label(declared, held))
		"dropdown":
			_write_selected(built.control as OptionButton, declared.option_values().find(held))
		"editfield":
			_write_line(built.control as LineEdit, str(held))
		"keybind":
			_writer.text(built.control as Button, "(none)" if str(held).is_empty() else str(held))


## The tallest thing it will ever say, so dragging the handle never moves the rows under it.
func _reserve_readout_height(built: Built, declared: SettingsRegistry.Entry) -> void:
	var slider := built.control as HSlider
	if built.readout == null or slider == null:
		return
	var width: float = built.readout.size.x
	if width <= 0.0:
		width = maxf(built.readout.custom_minimum_size.x, _skin.column_width() * _skin.readout_fraction())
	if is_equal_approx(built.reserved_width, width):
		return
	built.reserved_width = width
	if not built.readout.resized.is_connected(_reserve_readout_height):
		built.readout.resized.connect(_reserve_readout_height.bind(built, declared))
	var font := built.readout.get_theme_font("font")
	if font == null:
		return
	var font_size := built.readout.get_theme_font_size("font_size")
	# The font measures the glyphs; the Label adds `line_spacing` between lines on top.
	var leading: float = float(built.readout.get_theme_constant("line_spacing"))
	var line_height: float = maxf(1.0, font.get_height(font_size))
	var tallest: float = 0.0
	for at: float in _slider_stops(slider):
		var measured: float = font.get_multiline_string_size(
			_readout_for(declared, at), HORIZONTAL_ALIGNMENT_LEFT, width, font_size).y
		var lines: float = maxf(1.0, roundf(measured / line_height))
		tallest = maxf(tallest, measured + leading * (lines - 1.0))
	if not is_equal_approx(built.readout.custom_minimum_size.y, ceilf(tallest)):
		built.readout.custom_minimum_size.y = ceilf(tallest)
		writes += 1


## A group's readouts share the widest width, so its sliders line up.
func _fit_readouts() -> void:
	var measured := false
	for built: Built in _built:
		if built.readout != null and not built.readout_fitted:
			measured = _measure_readout(built) or measured
	if not measured:
		return
	var widest: Dictionary = {}
	for built: Built in _built:
		if built.readout_fitted:
			var group: Node = built.frame.get_parent()
			widest[group] = maxf(float(widest.get(group, 0.0)), built.readout_wanted)
	for built: Built in _built:
		if not built.readout_fitted:
			continue
		var shared: float = float(widest.get(built.frame.get_parent(), built.readout_wanted))
		var width: float = clampf(shared, built.readout_wanted, maxf(built.readout_wanted, _readout_room(built)))
		if not is_equal_approx(built.readout.custom_minimum_size.x, width):
			built.readout.custom_minimum_size.x = width
			built.reserved_width = -1.0
			writes += 1


func _measure_readout(built: Built) -> bool:
	var slider := built.control as HSlider
	var declared: SettingsRegistry.Entry = _store.entry(built.row.setting)
	var font := built.readout.get_theme_font("font")
	if slider == null or declared == null or font == null:
		return false
	var font_size := built.readout.get_theme_font_size("font_size")
	var widest: float = 0.0
	for at: float in _slider_stops(slider):
		widest = maxf(widest, font.get_string_size(_readout_for(declared, at),
			HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)
	var least: float = _skin.column_width() * _skin.readout_fraction()
	# A pixel over the words, so a measurement that rounds the other way does not wrap the last.
	built.readout_wanted = clampf(ceilf(widest) + 1.0, least, maxf(least, _readout_room(built)))
	built.readout_fitted = true
	return true


func _readout_room(built: Built) -> float:
	var label := _caption_of(built)
	if label == null:
		return 0.0
	var caption := maxf(ceilf(_words_width(label)), label.custom_minimum_size.x)
	return _row_width() - caption - built.control.custom_minimum_size.x \
		- 2.0 * float(_skin.control_separation())


func _row_width() -> float:
	if not _fill:
		return _skin.column_width()
	return maxf(_skin.column_width(),
		(_skin.fill_width() - float(_skin.column_gap())) / float(BODY_COLUMNS))


func _slider_stops(slider: HSlider) -> Array[float]:
	var stops: Array[float] = []
	var step: float = slider.step if slider.step > 0.0 else (slider.max_value - slider.min_value) / 32.0
	if step <= 0.0:
		return stops
	var at: float = slider.min_value
	while at <= slider.max_value and stops.size() < 256:
		stops.append(at)
		at += step
	return stops


## A step under 1 keeps two decimals, so a 0.1 step never reads as the same number twice.
func _readout_for(declared: SettingsRegistry.Entry, held: Variant) -> String:
	if _captions.has(declared.id):
		return str((_captions[declared.id] as Callable).call(held))
	if declared.type == "int" or declared.step >= 1.0:
		return str(int(round(float(held))))
	return "%.2f" % float(held)


func _option_label(declared: SettingsRegistry.Entry, held: Variant) -> String:
	for option: Dictionary in declared.options:
		if option["value"] == held:
			return str(option["label"])
	return str(held)


## Never rewritten: `unavailable` is declared and cannot change while the screen is up.
func _draw_unavailable(built: Built, row: MenuManifest.Row) -> void:
	if built.control is BaseButton:
		(built.control as BaseButton).disabled = true
	elif built.control != null:
		built.control.set("disabled", true)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", _skin.control_separation())
	column.add_child(built.frame)
	var why := _text_label(row.unavailable, _skin.help_font_size(), false)
	why.name = "Unavailable"
	why.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	why.custom_minimum_size.x = _skin.column_width()
	why.theme_type_variation = MenuLook.MUTED_LABEL
	column.add_child(why)
	built.frame = column


func _preview_panel(built: Built) -> Control:
	var panel := HBoxContainer.new()
	panel.name = "Preview_" + built.row.id
	panel.add_theme_constant_override("separation", _skin.control_separation())
	built.picture = TextureRect.new()
	built.picture.name = "Picture"
	built.picture.custom_minimum_size = _skin.preview_size()
	built.picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	built.picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	panel.add_child(built.picture)
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	built.detail = _text_label("", _skin.help_font_size(), false)
	built.detail.name = "Detail"
	built.detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	built.detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(built.detail)
	built.notice = _text_label("", _skin.help_font_size(), false)
	built.notice.name = "Notice"
	built.notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	MenuLook.set_tone(built.notice, MenuLook.WARNING_LABEL)
	column.add_child(built.notice)
	panel.add_child(column)
	return panel


func _on_list_picked(built: Built, index: int) -> void:
	if index < 0 or index >= built.choices.size():
		return
	_write_preview_text(built)
	if not _applying:
		list_selected.emit(built.row.source, str(built.choices[index].get("id", "")))


## A floor at the tallest blurb, so choosing an entry never slides Start; no blurb is cut.
func _reserve_preview_height(built: Built) -> void:
	if built.detail == null or built.picture == null:
		return
	var font := built.detail.get_theme_font("font")
	if font == null:
		return
	var font_size := built.detail.get_theme_font_size("font_size")
	# Before a layout pass, an estimate that can be lines short; corrected on `resized`.
	var wrap: float = built.detail.size.x
	if wrap <= 0.0:
		wrap = maxf(64.0,
			_skin.column_width() - _skin.preview_size().x - float(font_size) * 2.0)
	if is_equal_approx(built.reserved_width, wrap):
		return
	built.reserved_width = wrap
	var column := built.detail.get_parent() as Control
	var separation: float = 0.0 if column == null else float(column.get_theme_constant("separation"))
	var tallest: float = _skin.preview_size().y
	for choice: Dictionary in built.choices:
		var height := 0.0
		var written := 0
		for key: String in ["detail", "notice"]:
			var text := str(choice.get(key, ""))
			if text.is_empty():
				continue
			height += font.get_multiline_string_size(
				text, HORIZONTAL_ALIGNMENT_LEFT, wrap, font_size).y
			written += 1
		tallest = maxf(tallest, height + separation * maxf(0.0, float(written) - 1.0))
	# Slack: a pixel of wrap-width disagreement is a whole extra line.
	if not built.choices.is_empty():
		tallest += float(font_size) * 3.0
	# The panel, not the row: a floored row would let the panel inside it keep growing.
	var panel := built.picture.get_parent() as Control
	if panel != null and not is_equal_approx(panel.custom_minimum_size.y, ceilf(tallest)):
		panel.custom_minimum_size.y = ceilf(tallest)
		writes += 1


func _write_preview_text(built: Built) -> void:
	if built.detail == null:
		return
	var index := (built.control as OptionButton).selected
	var choice: Dictionary = built.choices[index] if index >= 0 and index < built.choices.size() else {}
	_writer.text(built.detail, str(choice.get("detail", "")))
	_writer.text(built.notice, str(choice.get("notice", "")))
	_writer.shown(built.notice, not str(choice.get("notice", "")).is_empty())


func _list_row(source: String) -> Built:
	for built: Built in _built:
		if built.row.kind == "list" and built.row.source == source:
			return built
	return null


func _chosen_id(built: Built) -> String:
	var index := (built.control as OptionButton).selected
	if index < 0 or index >= built.choices.size():
		return ""
	return str(built.choices[index].get("id", ""))


func _index_of(built: Built, choice_id: String) -> int:
	for index: int in built.choices.size():
		if str(built.choices[index].get("id", "")) == choice_id:
			return index
	return -1


## Field by field, not `==`: a choice carries fields the picker never shows.
func _same_choices(held: Array[Dictionary], wanted: Array[Dictionary]) -> bool:
	if held.size() != wanted.size():
		return false
	for index: int in held.size():
		for field: String in ["id", "label", "enabled", "detail", "notice"]:
			if held[index].get(field, null) != wanted[index].get(field, null):
				return false
	return true


func _has_something_to_say(built: Built) -> bool:
	if not built.row.starts_empty:
		return true
	return not str(built.frame.get("text")).is_empty()


func _write_pressed(node: BaseButton, wanted: bool) -> void:
	if node.button_pressed != wanted:
		node.button_pressed = wanted
		writes += 1


func _write_slider(node: Slider, wanted: float) -> void:
	if not is_equal_approx(node.value, wanted):
		node.value = wanted
		writes += 1


func _write_selected(node: OptionButton, wanted: int) -> void:
	if wanted >= 0 and node.selected != wanted:
		node.select(wanted)
		writes += 1


## The player may be typing here, so the caret survives a refresh.
func _write_line(node: LineEdit, wanted: String) -> void:
	if node.text == wanted:
		return
	var caret := node.caret_column
	node.text = wanted
	node.caret_column = mini(caret, wanted.length())
	writes += 1


func _is_disabled(control: Control) -> bool:
	return control is BaseButton and (control as BaseButton).disabled
