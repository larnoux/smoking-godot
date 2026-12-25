# SPDX-License-Identifier: GPL-2.0-or-later
extends VBoxContainer
## Every seat of the match: a column per side, the spectators and what an empty side means. It
## asks for changes in commands and holds none. Which commands it may ask for is the caller's say.

signal command_requested(command: Dictionary)
signal picker_requested(picker: Button)

const Copy = preload("res://scripts/presentation/admin/admin_panel_copy.gd")
const Look = preload("res://scripts/presentation/ui/admin_panel_theme.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const SeatPlan = preload("res://scripts/domain/admin/seat_plan.gd")
const SeatRow = preload("res://scripts/presentation/admin/admin_seat_row.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")

const ALL_OPS: Array[String] = [
	"move", "add_bot", "remove_bot", "open_seat", "close_seat", "set_model", "set_skill",
]
## The roster cap: one row per slot in every column.
const MAX_SEATS := 21
const SIDES: Array[String] = ["red", "blue", "free"]
const SPECTATORS := "spec"
const COLUMN_NAMES: Dictionary = {"red": "RedColumn", "blue": "BlueColumn", "free": "FreeColumn"}
const COLUMN_LOOKS: Dictionary = {
	"red": MenuLook.TEAM_COLUMN_RED, "blue": MenuLook.TEAM_COLUMN_BLUE, "free": MenuLook.TEAM_COLUMN_FREE,
}

var _w: Write
var _ops: Array[String] = []
## Side or `SPECTATORS` -> its rows, indexed by slot.
var _rows: Dictionary = {}
var _columns: Dictionary = {}
var _heads: Dictionary = {}
var _add_buttons: Dictionary = {}
var _spec_title := Label.new()
var _spec_empty := Label.new()
var _warnings := Label.new()


## A command left out of `ops` has no control on the board.
func build(writer: Write, ops: Array[String] = ALL_OPS) -> void:
	_w = writer
	_ops = ops
	name = "PlayersPage"
	add_theme_constant_override("separation", UiScale.gap(8))
	var scroll := ScrollContainer.new()
	scroll.name = "PlayersScroll"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	var inner := VBoxContainer.new()
	inner.name = "PlayersInner"
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inner.add_theme_constant_override("separation", UiScale.gap(12))
	scroll.add_child(inner)
	var columns := HBoxContainer.new()
	columns.name = "Columns"
	columns.alignment = BoxContainer.ALIGNMENT_CENTER
	columns.add_theme_constant_override("separation", UiScale.gap(14))
	inner.add_child(columns)
	for side: String in SIDES:
		columns.add_child(_build_column(side))
	inner.add_child(_build_spectators())
	_warnings.name = "WarningsLabel"
	_warnings.theme_type_variation = Look.NOTICE_LABEL
	_warnings.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_warnings.custom_minimum_size.x = UiScale.space(600.0)
	_warnings.visible = false
	add_child(_warnings)


func _build_column(side: String) -> Control:
	var panel := PanelContainer.new()
	panel.name = COLUMN_NAMES[side]
	panel.theme_type_variation = COLUMN_LOOKS[side]
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if side == "free":
		# One column across the whole panel would put a name and its buttons a screen apart.
		panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		panel.custom_minimum_size.x = UiScale.space(1160.0)
	_columns[side] = panel
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", UiScale.gap(6))
	panel.add_child(box)
	box.add_child(_build_head(side))
	var rows_box := VBoxContainer.new()
	rows_box.name = "Rows"
	rows_box.add_theme_constant_override("separation", 0)
	box.add_child(rows_box)
	_build_rows(side, rows_box)
	var adds := HBoxContainer.new()
	adds.name = "Adds"
	adds.add_theme_constant_override("separation", UiScale.gap(8))
	box.add_child(adds)
	_add_buttons[side] = {
		"bot": _build_add(adds, side, "AddBot", "Add bot", "add_bot"),
		"seat": _build_add(adds, side, "AddSeat", "Add open seat", "open_seat"),
	}
	return panel


func _build_head(side: String) -> Control:
	var head := HBoxContainer.new()
	head.name = "Header"
	head.add_theme_constant_override("separation", UiScale.gap(10))
	var title := Label.new()
	title.name = "Title"
	title.theme_type_variation = Look.column_title(side)
	var counts := Label.new()
	counts.name = "Counts"
	counts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	counts.clip_text = true
	var score := Label.new()
	score.name = "Score"
	for label: Label in [counts, score]:
		label.theme_type_variation = Look.DIM_LABEL
		label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	for label: Label in [title, counts, score]:
		head.add_child(label)
	_heads[side] = {"title": title, "counts": counts, "score": score}
	return head


func _build_rows(column: String, parent: Control) -> void:
	var rows: Array[SeatRow] = []
	for slot: int in MAX_SEATS:
		var row := SeatRow.new()
		row.build(slot, column, _w, _ops)
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.command_requested.connect(command_requested.emit)
		row.picker_requested.connect(picker_requested.emit)
		parent.add_child(row)
		rows.append(row)
	_rows[column] = rows


func _build_add(parent: Control, side: String, suffix: String, text: String, op: String) -> Button:
	if not _ops.has(op):
		return null
	var button := Button.new()
	button.name = side.capitalize() + suffix
	button.text = text
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.pressed.connect(func() -> void: command_requested.emit({"op": op, "side": side}))
	parent.add_child(button)
	return button


func _build_spectators() -> Control:
	var strip := PanelContainer.new()
	strip.name = "SpectatorsStrip"
	strip.theme_type_variation = MenuLook.SECTION
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", UiScale.gap(6))
	strip.add_child(box)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", UiScale.gap(10))
	box.add_child(head)
	_spec_title.name = "SpectatorsTitle"
	_spec_title.text = Copy.spectators_title(0)
	_spec_title.theme_type_variation = Look.COLUMN_TITLE_FREE
	head.add_child(_spec_title)
	_spec_empty.name = "SpectatorsEmpty"
	_spec_empty.text = "Nobody is watching."
	_spec_empty.theme_type_variation = Look.DIM_LABEL
	head.add_child(_spec_empty)
	var grid := GridContainer.new()
	grid.name = "SpectatorRows"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", UiScale.gap(18))
	grid.add_theme_constant_override("v_separation", 0)
	box.add_child(grid)
	_build_rows(SPECTATORS, grid)
	return strip


## `notes` holds, by slot, a few words on what is about to happen to that seat. The remove button
## of a seat with one sends the same command again, for the caller to take the change back.
func show_state(state: Dictionary, notes: Dictionary = {}) -> void:
	var plan: Dictionary = SeatPlan.columns(state)
	var context: Dictionary = {
		"has_teams": bool(state.get("has_teams", false)),
		"models": state.get("models", []), "models_signature": Copy.signature(state.get("models", [])),
		"skills": state.get("skills", []), "skills_signature": Copy.signature(state.get("skills", [])),
		"red_name": SeatPlan.team_name(state, "red"), "blue_name": SeatPlan.team_name(state, "blue"),
	}
	var room: Dictionary = Copy.add_room(state)
	for side: String in SIDES:
		_w.shown(_columns[side], plan.has(side))
		var column: Dictionary = plan.get(side, {})
		_draw_rows(side, column.get("rows", []), context, notes)
		if not column.is_empty():
			_draw_head(side, column, room)
	var spectators: Array = plan.get("spectators", [])
	_draw_rows(SPECTATORS, spectators, context, notes)
	_w.shown(_spec_empty, spectators.is_empty())
	_w.text(_spec_title, Copy.spectators_title(spectators.size()))
	var warnings: Array[String] = SeatPlan.warnings(state)
	_w.text(_warnings, "\n".join(PackedStringArray(warnings)))
	_w.shown(_warnings, not warnings.is_empty())


func _draw_head(side: String, column: Dictionary, room: Dictionary) -> void:
	var team: String = str(column["name"])
	var head: Dictionary = _heads[side]
	_w.text(head["title"], team)
	_w.text(head["counts"], Copy.counts_text(column))
	_w.text(head["score"], Copy.score_text(int(column["score"])))
	var adds: Dictionary = _add_buttons[side]
	_draw_add(adds["bot"], bool(room["bot"]), Copy.add_bot_tooltip(team, room))
	_draw_add(adds["seat"], bool(room["seat"]), Copy.add_seat_tooltip(team, room))


func _draw_add(button: Button, has_room: bool, tip: String) -> void:
	if button != null:
		_w.disabled(button, not has_room)
		_w.tooltip(button, tip)


func _draw_rows(column: String, seats: Array, context: Dictionary, notes: Dictionary) -> void:
	var by_slot: Dictionary = {}
	for seat: Dictionary in seats:
		by_slot[int(seat.get("slot", -1))] = seat
	for row: SeatRow in _rows[column]:
		if by_slot.has(row.slot):
			row.show_seat(by_slot[row.slot], context, str(notes.get(row.slot, "")))
		else:
			row.hide_row()


## Read from the controls themselves, for suites.
func read_back() -> Dictionary:
	var columns: Dictionary = {}
	for side: String in SIDES:
		var head: Dictionary = _heads[side]
		var adds: Dictionary = _add_buttons[side]
		columns[side] = {
			"visible": (_columns[side] as Control).visible,
			"title": (head["title"] as Label).text, "counts": (head["counts"] as Label).text,
			"score": (head["score"] as Label).text, "rows": _rows_shown(side),
			"add_bot": Write.button_view(adds["bot"]), "add_seat": Write.button_view(adds["seat"]),
		}
	return {
		"columns": columns,
		"spectators": {"title": _spec_title.text, "empty": _spec_empty.visible, "rows": _rows_shown(SPECTATORS)},
		"warnings": Array(_warnings.text.split("\n")) if _warnings.visible else [],
	}


func _rows_shown(column: String) -> Array[Dictionary]:
	var shown: Array[Dictionary] = []
	for row: SeatRow in _rows[column]:
		if row.visible:
			shown.append(row.read_back())
	return shown
