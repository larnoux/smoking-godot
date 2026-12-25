# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Separate rows by tone. Container rows paint from the draw signal, while score tables
## keep their rows in metadata and paint them in one control. Preload this helper locally.

const MenuLook := preload("res://scripts/presentation/ui/menu_look.gd")
const UiScale := preload("res://scripts/presentation/ui/ui_scale.gd")

## Base units. Every figure is right-aligned in this width, so a column's figures end at one x.
const NUMBER_WIDTH := 84.0
## Inside the row's tone, in base units.
const CELL_PAD_X := 10.0
const CELL_PAD_Y := 3.0
const ROW_TONE_META := &"row_tone"
const TABLE_META := &"score_table"


## Cells are the name first, then the figures. `own` and `lead` are -1 for none; `text` is the
## table as flat words for a host or test to read back.
class ScoreRows:
	var header: PackedStringArray = PackedStringArray()
	var cells: Array[PackedStringArray] = []
	var own: int = -1
	var lead: int = -1
	var text: String = ""


## Paints from the row's `draw` signal, so the cells stay its direct children where they are
## found by name. Hooked once; a later call only changes the tone.
static func set_row_tone(row: Control, tone: StyleBox) -> void:
	if not row.has_meta(ROW_TONE_META):
		row.draw.connect(func() -> void:
			row.draw_style_box(row.get_meta(ROW_TONE_META) as StyleBox, Rect2(Vector2.ZERO, row.size)))
	elif row.get_meta(ROW_TONE_META) == tone:
		return
	row.set_meta(ROW_TONE_META, tone)
	row.queue_redraw()


## Null for a row never toned. `has_meta` first: `get_meta` with a null default reports an
## error for a missing key.
static func row_tone(row: Control) -> StyleBox:
	return row.get_meta(ROW_TONE_META) as StyleBox if row.has_meta(ROW_TONE_META) else null


## One node however many rows it shows, so a scoreboard shown on a death or a roster change
## never reads as a leak to a census of a client's nodes.
static func score_table(table_name: String) -> Control:
	var table := Control.new()
	table.name = table_name
	table.mouse_filter = Control.MOUSE_FILTER_IGNORE
	table.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	table.draw.connect(func() -> void: _draw_table(table))
	# Its row height is its font's, which it has only once it is under the look's theme.
	table.theme_changed.connect(func() -> void: _size_table(table))
	table.resized.connect(table.queue_redraw)
	return table


## `font_size` in base units. A long name is cut with an ellipsis, never grown. The rows are
## kept as plain words in `TABLE_META`, where the tree goldens read them.
static func fill_table(table: Control, rows: ScoreRows, font_size: int) -> void:
	var cells: Array[PackedStringArray] = []
	for row: PackedStringArray in rows.cells:
		cells.append(row)
	table.set_meta(TABLE_META, {"header": rows.header, "cells": cells, "own": rows.own, "lead": rows.lead, "font": font_size})
	_size_table(table)
	table.queue_redraw()


## The header included; 0 before the first `fill_table`.
static func table_row_count(table: Control) -> int:
	if not table.has_meta(TABLE_META):
		return 0
	return _body(table).size() + 1


## Row 0 is the header.
static func table_words(table: Control, index: int) -> PackedStringArray:
	if index == 0:
		return _table_data(table)["header"] as PackedStringArray
	return _body(table)[index - 1] as PackedStringArray


static func table_row_tone(table: Control, index: int) -> StyleBox:
	if index == 0:
		return MenuLook.plain_tone()
	var own: int = int(_table_data(table)["own"])
	return MenuLook.body_tone(index - 1, own)


## The label type whose font colour the row takes.
static func table_row_variation(table: Control, index: int) -> StringName:
	if index == 0:
		return MenuLook.MUTED_LABEL
	var lead: int = int(_table_data(table)["lead"])
	return MenuLook.ACCENT_LABEL if index - 1 == lead else &"Label"


static func table_row_height(table: Control) -> float:
	return _table_font(table).get_height(_table_font_size(table)) + 2.0 * UiScale.space(CELL_PAD_Y)


## In the table's coordinates: the name's cell takes the width the figures leave.
static func table_cells(table: Control, index: int) -> Array[Rect2]:
	var figures: int = table_words(table, index).size() - 1
	var height: float = table_row_height(table)
	var top: float = height * index
	var figure_width: float = UiScale.space(NUMBER_WIDTH)
	var cells: Array[Rect2] = [Rect2(0.0, top, maxf(0.0, table.size.x - figure_width * figures), height)]
	for figure: int in figures:
		cells.append(Rect2(table.size.x - figure_width * (figures - figure), top, figure_width, height))
	return cells


static func table_text_width(cell: Rect2) -> float:
	return maxf(0.0, cell.size.x - 2.0 * UiScale.space(CELL_PAD_X))


## For a check that a figure fits its column.
static func table_word_width(table: Control, index: int, column: int) -> float:
	return _table_font(table).get_string_size(table_words(table, index)[column], HORIZONTAL_ALIGNMENT_LEFT, -1.0, _table_font_size(table)).x


static func _table_data(table: Control) -> Dictionary:
	return table.get_meta(TABLE_META) as Dictionary


## Each a PackedStringArray.
static func _body(table: Control) -> Array:
	return _table_data(table)["cells"] as Array


static func _size_table(table: Control) -> void:
	var rows: int = table_row_count(table)
	var figures: int = table_words(table, 0).size() - 1 if rows > 0 else 0
	table.custom_minimum_size = Vector2(UiScale.space(NUMBER_WIDTH) * figures + 2.0 * UiScale.space(CELL_PAD_X),
		table_row_height(table) * rows)


static func _draw_table(table: Control) -> void:
	var font: Font = _table_font(table)
	var font_size: int = _table_font_size(table)
	var pad: float = UiScale.space(CELL_PAD_X)
	for index: int in table_row_count(table):
		var cells: Array[Rect2] = table_cells(table, index)
		table.draw_style_box(table_row_tone(table, index), Rect2(0.0, cells[0].position.y, table.size.x, cells[0].size.y))
		var colour: Color = table.get_theme_color(&"font_color", table_row_variation(table, index))
		var words: PackedStringArray = table_words(table, index)
		for column: int in words.size():
			var line := TextLine.new()
			line.add_string(words[column], font, font_size)
			line.width = table_text_width(cells[column])
			line.alignment = HORIZONTAL_ALIGNMENT_LEFT if column == 0 else HORIZONTAL_ALIGNMENT_RIGHT
			line.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			var at: Vector2 = cells[column].position + Vector2(pad, (cells[column].size.y - line.get_size().y) / 2.0)
			line.draw(table.get_canvas_item(), at, colour)


static func _table_font(table: Control) -> Font:
	return table.get_theme_font(&"font", &"Label")


## In pixels, scaled as the HUD's labels are.
static func _table_font_size(table: Control) -> int:
	var base: int = int(_table_data(table)["font"]) if table.has_meta(TABLE_META) else 18
	return UiScale.font(base)
