# SPDX-License-Identifier: GPL-2.0-or-later
extends VBoxContainer
## The options of a match and the restart button. The mode is not among them: it is chosen with
## the map.

signal command_requested(command: Dictionary)
signal picker_requested(picker: Button)

const Look = preload("res://scripts/presentation/ui/admin_panel_theme.gd")
const OptionRow = preload("res://scripts/presentation/admin/admin_option_row.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")

## More options than this are left out rather than built later.
const MAX_OPTIONS := 16

var _rows: Array[OptionRow] = []
var _restart := Button.new()


func build(writer: Write) -> void:
	name = "MatchPage"
	add_theme_constant_override("separation", UiScale.gap(10))
	var scroll := ScrollContainer.new()
	scroll.name = "MatchScroll"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	var list := VBoxContainer.new()
	list.name = "OptionList"
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", UiScale.gap(6))
	scroll.add_child(list)
	for index: int in MAX_OPTIONS:
		var row := OptionRow.new()
		row.build(index, writer)
		row.chosen.connect(func(id: String, value: Variant) -> void:
			command_requested.emit({"op": "set_option", "id": id, "value": value}))
		row.picker_requested.connect(picker_requested.emit)
		list.add_child(row)
		_rows.append(row)
	add_child(_build_footer())


func _build_footer() -> Control:
	var footer := HBoxContainer.new()
	footer.name = "MatchFooter"
	footer.add_theme_constant_override("separation", UiScale.gap(14))
	_restart.name = "RestartButton"
	_restart.text = "Restart match"
	_restart.pressed.connect(func() -> void: command_requested.emit({"op": "restart_match"}))
	footer.add_child(_restart)
	var hint := Label.new()
	hint.text = "Starts the round again and clears the score."
	hint.theme_type_variation = Look.DIM_LABEL
	hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	footer.add_child(hint)
	return footer


func show_options(options: Array[Dictionary]) -> void:
	for index: int in MAX_OPTIONS:
		if index < options.size():
			_rows[index].show_option(options[index])
		else:
			_rows[index].hide_row()


## Read from the controls themselves, for suites.
func read_back() -> Dictionary:
	var options: Array[Dictionary] = []
	for row: OptionRow in _rows:
		if row.visible:
			options.append(row.read_back())
	return {"options": options, "restart": Write.button_view(_restart)}
