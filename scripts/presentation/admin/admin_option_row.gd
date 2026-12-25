# SPDX-License-Identifier: GPL-2.0-or-later
extends PanelContainer
## One match option: its name, the control its kind calls for and a mark when it waits for the
## next match. Built with all three controls, because a pooled row can hold any kind.

signal chosen(id: String, value: Variant)
signal picker_requested(picker: Button)

const Copy = preload("res://scripts/presentation/admin/admin_panel_copy.gd")
const Look = preload("res://scripts/presentation/ui/admin_panel_theme.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const Picker = preload("res://scripts/presentation/ui/admin_picker.gd")
const SeatPlan = preload("res://scripts/domain/admin/seat_plan.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")

const ROW_HEIGHT := 36.0

var pool_index: int = 0

var _w: Write
var _option: Dictionary = {}
## A slider also reports the value a new range clamps it to; that is not the player's.
var _drawing: bool = false
var _dragging: bool = false
var _label := Label.new()
var _picker := Picker.new()
var _slider := HSlider.new()
var _readout := Label.new()
var _toggle := CheckBox.new()
var _mark := Label.new()


func build(index: int, writer: Write) -> void:
	pool_index = index
	_w = writer
	name = "OptionRow_%02d" % index
	theme_type_variation = MenuLook.SECTION
	visible = false
	var box := HBoxContainer.new()
	box.name = "Box"
	box.add_theme_constant_override("separation", UiScale.gap(14))
	add_child(box)
	_label.name = "OptionLabel"
	_label.custom_minimum_size = Vector2(UiScale.space(420.0), UiScale.space(ROW_HEIGHT))
	_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.clip_text = true
	_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	box.add_child(_label)
	box.add_child(_build_value())
	_mark.name = "NextMark"
	_mark.theme_type_variation = Look.SMALL_LABEL
	_mark.custom_minimum_size.x = UiScale.space(120.0)
	_mark.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_mark.tooltip_text = "This changes when the match is restarted or applied, not at once."
	_mark.mouse_filter = Control.MOUSE_FILTER_PASS
	box.add_child(_mark)


func _build_value() -> Control:
	var value_box := HBoxContainer.new()
	value_box.name = "Value"
	value_box.custom_minimum_size.x = UiScale.space(470.0)
	value_box.add_theme_constant_override("separation", UiScale.gap(10))
	_picker.name = "OptionChoice"
	_picker.custom_minimum_size.y = UiScale.space(ROW_HEIGHT)
	_picker.pressed.connect(func() -> void: picker_requested.emit(_picker))
	_picker.chosen.connect(func(index: int) -> void: _choose(_picker.ids[index]))
	_slider.name = "OptionSlider"
	_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_slider.custom_minimum_size = Vector2(UiScale.space(240.0), UiScale.space(28.0))
	_slider.drag_started.connect(func() -> void: _dragging = true)
	_slider.drag_ended.connect(_on_drag_ended)
	_slider.value_changed.connect(_on_slider_moved)
	_readout.name = "OptionReadout"
	_readout.custom_minimum_size.x = UiScale.space(70.0)
	_readout.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_readout.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_toggle.name = "OptionToggle"
	_toggle.toggled.connect(func(on: bool) -> void: _choose(on))
	for control: Control in [_picker, _slider, _toggle]:
		control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for control: Control in [_picker, _slider, _readout, _toggle]:
		value_box.add_child(control)
	return value_box


func hide_row() -> void:
	_w.shown(self, false)


## `option` is an admin state's row.
func show_option(option: Dictionary) -> void:
	_option = option
	var kind: String = str(option.get("kind", ""))
	var value: Variant = option.get("value")
	_drawing = true
	_w.shown(self, true)
	_w.text(_label, str(option.get("label", option["id"])))
	_w.shown(_picker, kind == "choice")
	_w.shown(_slider, kind == "range")
	_w.shown(_readout, kind == "range")
	_w.shown(_toggle, kind == "toggle")
	# Blank rather than hidden, so a row without the mark keeps its controls in line.
	_w.text(_mark, Copy.next_mark(option))
	match kind:
		"choice":
			_w.items(_picker, option["choices"], Copy.signature(option["choices"]))
			_w.selected_id(_picker, str(value))
		"range":
			for bound: Array in [["min_value", "min"], ["max_value", "max"], ["step", "step"]]:
				_w.property(_slider, bound[0], float(option[bound[1]]))
			_w.slider(_slider, float(value))
			_w.text(_readout, SeatPlan.value_text(option, value))
		"toggle":
			_w.pressed(_toggle, bool(value))
			_w.text(_toggle, "On" if bool(value) else "Off")
	_drawing = false


func _on_slider_moved(value: float) -> void:
	if _drawing:
		return
	_w.text(_readout, SeatPlan.value_text(_option, value))
	if not _dragging:
		_choose(Copy.slider_value(_option, value))


func _on_drag_ended(is_changed: bool) -> void:
	_dragging = false
	if is_changed:
		_choose(Copy.slider_value(_option, _slider.value))


func _choose(value: Variant) -> void:
	chosen.emit(str(_option["id"]), value)


## Read from the controls themselves, for suites.
func read_back() -> Dictionary:
	var kind: String = "toggle"
	var value: Variant = _toggle.button_pressed
	if _picker.visible:
		kind = "choice"
		value = _picker.selected_id
	elif _slider.visible:
		kind = "range"
		value = _slider.value
	return {
		"index": pool_index, "row": String(name), "id": str(_option.get("id", "")), "kind": kind, "value": value,
		"label": _label.text, "readout": _readout.text, "next_match": not _mark.text.is_empty(),
	}
