extends Control
## Knows no host: a host registers rows with the callables that do the work. It pauses nothing
## and owns only the mouse mode, which closing gives back through `MouseCapture`.

signal toggled(open: bool)

const Look = preload("res://scripts/presentation/ui/admin_panel_theme.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")

const TOGGLE_KEY: Key = KEY_F12

const KIND_TOGGLE := &"toggle"
const KIND_CYCLE := &"cycle"
const KIND_ACTION := &"action"
const REFRESH_SECONDS: float = 0.25
## How much the backdrop darkens the match behind the panel: a little, so a switch's effect shows.
const BACKDROP_OPACITY: float = 0.25

var _open: bool = false
var _mouse_before: Input.MouseMode = Input.MOUSE_MODE_VISIBLE
## id -> {"kind", "read", "write", "advance", "run", "unavailable", "row", "control", "note"}
var _rows: Dictionary = {}
var _order: Array[StringName] = []
var _box: PanelContainer
var _list: VBoxContainer
var _status: Label
var _refresh_left: float = 0.0
## True while `refresh` writes a check button, so its `toggled` signal is not a click.
var _drawing: bool = false


func _init() -> void:
	# Before the tree: anchors set later are not applied under a Window.
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build()


## Read from the key's own name, so the rule names no key but `TOGGLE_KEY`.
static func is_function_key(code: Key) -> bool:
	var spelled: String = OS.get_keycode_string(code)
	return spelled.length() >= 2 and spelled.begins_with("F") and spelled.substr(1).is_valid_int()


func add_toggle(id: StringName, label: String, read: Callable, write: Callable, unavailable: Callable = Callable()) -> void:
	var check := CheckButton.new()
	check.toggled.connect(func(on: bool) -> void:
		if _drawing:
			return
		write.call(on)
		_after_click())
	_add_row(id, label, KIND_TOGGLE, check, {"read": read, "write": write, "unavailable": unavailable})


func add_cycle(id: StringName, label: String, value_text: Callable, advance: Callable, unavailable: Callable = Callable()) -> void:
	var button := Button.new()
	button.pressed.connect(func() -> void:
		advance.call()
		_after_click())
	_add_row(id, label, KIND_CYCLE, button, {"read": value_text, "advance": advance, "unavailable": unavailable})


func add_action(id: StringName, label: String, button_text: String, run: Callable, unavailable: Callable = Callable()) -> void:
	var button := Button.new()
	button.text = button_text
	button.pressed.connect(func() -> void:
		var said: Variant = run.call()
		if said is String and not (said as String).is_empty():
			_say(said as String)
		_after_click())
	_add_row(id, label, KIND_ACTION, button, {"run": run, "unavailable": unavailable})


func has_row(id: StringName) -> bool:
	return _rows.has(id)


func row_ids() -> Array[StringName]:
	return _order.duplicate()


## What clicking the row's control does, through that control: a toggle flips, a cycle steps, an
## action runs. Nothing when the row is unavailable, as a click on its disabled control would.
func press(id: StringName) -> void:
	if not _rows.has(id):
		return
	refresh()
	var row: Dictionary = _rows[id]
	var control: BaseButton = row["control"]
	if control.disabled:
		return
	if row["kind"] == KIND_TOGGLE:
		(control as CheckButton).button_pressed = not (control as CheckButton).button_pressed
	else:
		control.pressed.emit()


## The row as drawn: {"kind", "label", "value", "enabled", "note"}. `value` is the check button's
## state for a toggle and the button's text for a cycle or an action. Read from the controls.
func row_view(id: StringName) -> Dictionary:
	if not _rows.has(id):
		return {}
	var row: Dictionary = _rows[id]
	var control: BaseButton = row["control"]
	var value: Variant = control.text
	if row["kind"] == KIND_TOGGLE:
		value = (control as CheckButton).button_pressed
	return {
		"kind": String(row["kind"]),
		"label": ((row["row"] as Control).find_child("Label", false, false) as Label).text,
		"value": value,
		"enabled": not control.disabled,
		"note": (row["note"] as Label).text,
	}


func is_open() -> bool:
	return _open


func set_open(open: bool) -> void:
	if open == _open:
		return
	_open = open
	visible = open
	if open:
		_mouse_before = MouseCapture.get_mode()
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
		_say("")
		refresh()
		_refresh_left = REFRESH_SECONDS
	else:
		if is_inside_tree():
			get_viewport().gui_release_focus()
		MouseCapture.set_mode(_mouse_before)
	set_process(open)
	toggled.emit(open)


func toggle() -> bool:
	set_open(not _open)
	return _open


func status_text() -> String:
	return _status.text


func refresh() -> void:
	_drawing = true
	for id: StringName in _order:
		var row: Dictionary = _rows[id]
		var control: BaseButton = row["control"]
		var unavailable: Callable = row["unavailable"]
		var reason: String = str(unavailable.call()) if unavailable.is_valid() else ""
		control.disabled = not reason.is_empty()
		(row["note"] as Label).text = reason
		if not reason.is_empty():
			continue
		match row["kind"]:
			KIND_TOGGLE:
				var read: Callable = row["read"]
				(control as CheckButton).set_pressed_no_signal(bool(read.call()))
			KIND_CYCLE:
				var value_text: Callable = row["read"]
				control.text = str(value_text.call())
	_drawing = false


## Runs before `_unhandled_input`, where the player controller would eat Esc. While the panel is
## shut, every other function key is taken and does nothing.
func _shortcut_input(event: InputEvent) -> void:
	var key: InputEventKey = event as InputEventKey
	if key == null:
		return
	var code: Key = key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
	if code == TOGGLE_KEY:
		if key.pressed and not key.echo:
			toggle()
		get_viewport().set_input_as_handled()
		return
	if _open:
		if code == KEY_ESCAPE and key.pressed and not key.echo:
			set_open(false)
		get_viewport().set_input_as_handled()
		return
	if is_function_key(code):
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not _open:
		set_process(false)
		return
	_refresh_left -= delta
	if _refresh_left <= 0.0:
		_refresh_left = REFRESH_SECONDS
		refresh()


func _build() -> void:
	name = "DebugPanel"
	theme = Look.build()
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	set_process(false)
	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = MenuLook.scrim(BACKDROP_OPACITY)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)
	# Top right, clear of the performance overlay in the top left, so a switch's effect shows.
	_box = PanelContainer.new()
	_box.name = "DebugPanelBox"
	_box.theme_type_variation = MenuLook.OVERLAY_PANEL
	_box.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_box.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_box.offset_left = -UiScale.space(760.0)
	_box.offset_right = -UiScale.space(24.0)
	_box.offset_top = UiScale.space(24.0)
	add_child(_box)
	var body := VBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", UiScale.gap(8))
	_box.add_child(body)
	var header := HBoxContainer.new()
	header.name = "Header"
	body.add_child(header)
	var title := Label.new()
	title.name = "Title"
	title.text = "Debug (%s)" % OS.get_keycode_string(TOGGLE_KEY)
	title.theme_type_variation = Look.TITLE_LABEL
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	var close := Button.new()
	close.name = "CloseButton"
	close.text = "Close"
	close.pressed.connect(set_open.bind(false))
	header.add_child(close)
	_list = VBoxContainer.new()
	_list.name = "Rows"
	_list.add_theme_constant_override("separation", UiScale.gap(4))
	body.add_child(_list)
	_status = Label.new()
	_status.name = "StatusLine"
	_status.theme_type_variation = Look.NOTICE_LABEL
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(_status)


func _add_row(id: StringName, label: String, kind: StringName, control: BaseButton, callables: Dictionary) -> void:
	if _rows.has(id):
		push_error("debug panel row %s is registered twice" % id)
		return
	var row := HBoxContainer.new()
	row.name = "Row_%s" % id
	row.add_theme_constant_override("separation", UiScale.gap(12))
	var caption := Label.new()
	caption.name = "Label"
	caption.text = label
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	caption.clip_text = true
	caption.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.add_child(caption)
	var note := Label.new()
	note.name = "Note"
	note.theme_type_variation = Look.SMALL_LABEL
	note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(note)
	control.name = "Control"
	control.focus_mode = Control.FOCUS_ALL
	control.custom_minimum_size = Vector2(UiScale.space(250.0), 0.0)
	control.clip_text = true
	row.add_child(control)
	_list.add_child(row)
	var entry: Dictionary = {"kind": kind, "read": Callable(), "write": Callable(), "advance": Callable(),
		"run": Callable(), "unavailable": Callable(), "row": row, "control": control, "note": note}
	entry.merge(callables, true)
	_rows[id] = entry
	_order.append(id)
	if _open:
		refresh()


func _after_click() -> void:
	refresh()


func _say(text: String) -> void:
	_status.text = text
