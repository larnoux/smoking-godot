# SPDX-License-Identifier: GPL-2.0-or-later
extends VBoxContainer
## The owner decides which seats can change. Show a shared bot skill because the match
## configuration stores one skill for the entire bot count.

signal add_requested
## 0 is the first row shown.
signal remove_requested(seat: int)

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const Glyph = preload("res://scripts/presentation/ui/admin_glyph.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")

## The 21 places of a match. More seats than this are drawn as this many.
const MAX_ROWS: int = 21
const ROW_HEIGHT: float = 36.0
const KIND_YOU: String = "you"
const KIND_BOT: String = "bot"
const KIND_OPEN: String = "open"
const GLYPH_OF: Dictionary = {KIND_YOU: "person", KIND_BOT: "bot", KIND_OPEN: "open_seat"}


## Yours is marked by a warm fill and an accent strip, never an outline.
class SeatRow extends HBoxContainer:
	var yours: bool = false:
		set(value):
			if yours != value:
				yours = value
				queue_redraw()
	var kind: String = ""
	var mark: TextureRect
	var name_label: Label
	var skill_label: Label
	var remove_button: Button

	func _draw() -> void:
		MenuLook.draw_seat_row(self, yours)


var _w: Write = null
var _rows: Array[SeatRow] = []
var _add: Button = null
var _enabled: bool = true
## What the owner last said, for `set_enabled(true)` to restore.
var _can_add: bool = false
var _can_remove: bool = false


## Called once; `writer` is the owner's counter.
func build(writer: Write, list_name: String, add_text: String, add_name: String,
		remove_tip: String) -> void:
	_w = writer
	name = list_name
	add_theme_constant_override("separation", UiScale.gap(10))
	var grid := GridContainer.new()
	grid.name = "Seats"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", UiScale.gap(24))
	grid.add_theme_constant_override("v_separation", 0)
	add_child(grid)
	for index: int in MAX_ROWS:
		var row := _seat_row(index, remove_tip)
		grid.add_child(row)
		_rows.append(row)
	_add = Button.new()
	_add.name = add_name
	_add.text = add_text
	_add.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_add.pressed.connect(func() -> void: add_requested.emit())
	add_child(_add)


## Each row is `{kind: "you"|"bot"|"open", name, skill, removable}`; `skill` "" for none,
## `removable` defaults to every kind but "you". The same rows again write nothing.
func show_rows(rows: Array[Dictionary], can_add: bool, can_remove: bool) -> void:
	_can_add = can_add
	_can_remove = can_remove
	for index: int in _rows.size():
		var row: SeatRow = _rows[index]
		var shown := index < rows.size()
		_w.shown(row, shown)
		if shown:
			_write_row(row, rows[index])
	_write_buttons()


## Enabling brings back what the last `show_rows` said rather than enabling everything.
func set_enabled(enabled: bool) -> void:
	_enabled = enabled
	_write_buttons()


func is_enabled() -> bool:
	return _enabled


## `{"row", "kind", "name", "skill", "removable"}` per shown row, in seat order.
func read_back() -> Array[Dictionary]:
	var shown: Array[Dictionary] = []
	for row: SeatRow in _rows:
		if not row.visible:
			continue
		shown.append({
			"row": String(row.name), "kind": row.kind, "name": row.name_label.text,
			"skill": row.skill_label.text if row.skill_label.visible else "",
			"removable": row.remove_button.visible,
		})
	return shown


## The control a menu row hands out for this widget.
func add_button() -> Button:
	return _add


func buttons() -> Array[Button]:
	var found: Array[Button] = [_add]
	for row: SeatRow in _rows:
		if row.visible and row.remove_button.visible:
			found.append(row.remove_button)
	return found


func _write_row(row: SeatRow, seat: Dictionary) -> void:
	var kind := str(seat.get("kind", KIND_OPEN))
	if not GLYPH_OF.has(kind):
		kind = KIND_OPEN
	var tone := _tone_of(kind)
	_w.property(row, "kind", kind)
	_w.property(row, "yours", kind == KIND_YOU)
	_w.texture(row.mark, Glyph.texture(str(GLYPH_OF[kind])))
	_w.property(row.mark, "self_modulate", tone)
	_w.text(row.name_label, str(seat.get("name", "")))
	_w.colour(row.name_label, "font_color", tone)
	var skill := str(seat.get("skill", ""))
	_w.text(row.skill_label, skill)
	_w.shown(row.skill_label, not skill.is_empty())
	_w.shown(row.remove_button, bool(seat.get("removable", kind != KIND_YOU)))


static func _tone_of(kind: String) -> Color:
	match kind:
		KIND_YOU:
			return MenuLook.ACCENT
		KIND_BOT:
			return MenuLook.TEXT
	return MenuLook.muted()


func _write_buttons() -> void:
	_w.disabled(_add, not (_enabled and _can_add))
	for row: SeatRow in _rows:
		_w.disabled(row.remove_button, not (_enabled and _can_remove))


func _seat_row(index: int, remove_tip: String) -> SeatRow:
	var row := SeatRow.new()
	row.name = "SeatRow_%02d" % index
	row.visible = false
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.custom_minimum_size = Vector2(UiScale.space(360.0), UiScale.space(ROW_HEIGHT))
	row.add_theme_constant_override("separation", UiScale.gap(8))
	row.mark = TextureRect.new()
	row.mark.name = "Mark"
	row.mark.custom_minimum_size = Vector2(UiScale.space(28.0), UiScale.space(28.0))
	row.mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	row.mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	row.mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(row.mark)
	row.name_label = Label.new()
	row.name_label.name = "NameLabel"
	row.name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.name_label.clip_text = true
	row.name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.add_child(row.name_label)
	row.skill_label = Label.new()
	row.skill_label.name = "SkillLabel"
	row.skill_label.theme_type_variation = MenuLook.MUTED_LABEL
	row.skill_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.skill_label.visible = false
	row.add_child(row.skill_label)
	row.remove_button = Button.new()
	row.remove_button.name = "RemoveButton"
	row.remove_button.theme_type_variation = MenuLook.ICON_BUTTON
	row.remove_button.tooltip_text = remove_tip
	row.remove_button.custom_minimum_size = Vector2(UiScale.space(54.0), UiScale.space(ROW_HEIGHT) - UiScale.space(6.0))
	row.remove_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.remove_button.expand_icon = true
	row.remove_button.icon = Glyph.texture("cross")
	if row.remove_button.icon == null:
		row.remove_button.text = Glyph.fallback_text("cross")
	row.remove_button.visible = false
	row.remove_button.pressed.connect(func() -> void: remove_requested.emit(index))
	row.add_child(row.remove_button)
	return row
