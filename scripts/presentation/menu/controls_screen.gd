# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/menu/menu_renderer.gd"
## An armed slot captures the next key, mouse button or wheel notch in _input.
## Route changes through ControlBindings.shared() to keep storage and InputMap aligned.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")
const MenuParts = preload("res://scripts/presentation/menu/menu_parts.gd")

const FIXED_PAGE: String = "fixed"
const FIXED_TAB: Dictionary = {"id": FIXED_PAGE, "label": "Fixed keys"}
const STATUS_ROW: String = "status"
const PROMPT: String = "Press a key…"
const ARMED_STATUS: String = "Press a key or mouse button for %s. Esc cancels, Backspace clears."
const IDLE_STATUS: String = "Choose a slot, then press the key or mouse button for it. Changes apply and save at once."
const CONFIRM_TEXT: String = "Confirm reset"
const TouchControls = preload("res://scripts/presentation/touch/touch_controls.gd")
const RESET_ALL_TEXT: String = "Reset all to defaults"
const CONFIRM_SECONDS: float = 4.0
## An option missing here is drawn without a hint.
const HINTS: Dictionary = {
	"keyboard.turn_speed": "How fast Turn left and Turn right turn you, in degrees a second (the original's cl_yawspeed, 140). Walk makes it half as fast again.",
	"keyboard.pitch_speed": "How fast Look up and Look down tilt the view, in degrees a second (the original's cl_pitchspeed, 140). Walk makes it half as fast again.",
	"mouse.sensitivity": "How far the view turns for a given movement of the mouse. 1.00x is the default.",
	"mouse.acceleration": "Turns further the faster you move the mouse (the original's cl_mouseAccel). Off by default; small values go a long way.",
	"mouse.invert_y": "Pushing the mouse forward looks down instead of up.",
	"mouse.smoothing": "Averages each mouse movement with the one before it (the original's m_filter): steadier, a little behind your hand.",
	"touch.controls": "Shows the sticks and buttons when you touch the screen in a match. A key or a mouse hides them until the next touch. When this is off, a touch shows only the Menu button.",
	"toggle.crouch": "Press Crouch once to crouch and again to stand, instead of holding it.",
	"toggle.walk": "Press Walk once to walk and again to run, instead of holding it.",
	"toggle.aim": "In free aim, press Sights / right pistol once to raise the sights and again to lower them. Legacy mode has no sights. With two pistols this control is the right pistol's trigger, in either mode, and is never latched.",
}
const FIXED_INTRO: String = "These keys do the same thing whatever you bind. Esc and the F-keys listed here are refused if you try to bind them; the buy menu's own keys work only while it is open."

## Base units (UiScale.space). No wider than a label and two slots, so a control's name stays
## beside its keys on a screen that fills the window.
const SCREEN_WIDTH: float = 1200.0
## Fixed, so a long key name is cut rather than widening its column.
const SLOT_WIDTH: float = 270.0
const RESET_WIDTH: float = 130.0
## Fit "Look up / down speed" and "400°/s".
const OPTION_CAPTION_WIDTH: float = 330.0
const READOUT_WIDTH: float = 110.0
## Every word colour but the focused one, which stays the theme's so focus shows.
const WORD_ITEMS: Array[String] = ["font_color", "font_hover_color", "font_pressed_color",
	"font_hover_pressed_color"]

var _w: Write = Write.new()
var _bindings: RefCounted = null
var _actions: Array[Dictionary] = []
var _labels: Dictionary = {}
var _defaults: Dictionary = {}
var _options: Array[Dictionary] = []
var _page_ids: Array[String] = []
var _page_tabs: Dictionary = {}
var _page_stack: Dictionary = {}
var _page: String = ""
## id -> [Button, Button]
var _slots: Dictionary = {}
var _row_labels: Dictionary = {}
var _resets: Dictionary = {}
var _option_controls: Dictionary = {}
var _readouts: Dictionary = {}
var _bar: HBoxContainer = null
var _unplaced: Control = null
var _reset_all: Button = null
var _confirm_timer: Timer = null
var _confirming: bool = false
## `{id, slot}`
var _capture: Dictionary = {}


static func shown_options(bindings: RefCounted) -> Array[Dictionary]:
	var options: Array[Dictionary] = bindings.call("options")
	return options.filter(func(option: Dictionary) -> bool: return TouchControls.offered or option["id"] != TouchControls.OPTION)


func build(declared: MenuManifest.Screen, store: SettingsStore, skin: RefCounted) -> void:
	_bindings = ControlBindings.shared()
	_actions = _bindings.call("actions")
	_options = shown_options(_bindings)
	for action: Dictionary in _actions:
		_labels[str(action["id"])] = str(action["label"])
		var defaults: Array[String] = []
		defaults.assign(action["defaults"] as Array)
		_defaults[str(action["id"])] = defaults
	set_fills_window(true)
	super.build(declared, store, skin)
	if _page_stack.is_empty():
		return
	if not _bindings.is_connected("changed", _on_bindings_changed):
		_bindings.connect("changed", _on_bindings_changed)
	_say(IDLE_STATUS)
	select_page(_page_ids[0])


func refresh() -> void:
	super.refresh()
	if _bindings == null or _page_stack.is_empty():
		return
	_write_bindings()
	_write_options()
	_absorb()


func pages() -> Array[String]:
	return _page_ids.duplicate()


## Cancels a capture or a pending reset first.
func select_page(id: String) -> void:
	if not _page_ids.has(id) or _page_stack.is_empty():
		return
	if not _capture.is_empty():
		cancel_capture()
	_cancel_confirm()
	_page = id
	MenuParts.show_page(_page_tabs, _page_stack, id, _w)
	_absorb()


func current_page() -> String:
	return _page


func page_node(id: String) -> Control:
	return (_page_stack.get("pages", {}) as Dictionary).get(id, null) as Control


func actions_on(id: String) -> Array[String]:
	var ids: Array[String] = []
	for action: Dictionary in _members(id):
		ids.append(str(action["id"]))
	return ids


func options_on(id: String) -> Array[String]:
	var ids: Array[String] = []
	for option: Dictionary in _options_of(id):
		ids.append(str(option["id"]))
	return ids


func page_tab(id: String) -> Button:
	return (_page_tabs.get("buttons", {}) as Dictionary).get(id, null) as Button


func binding_button(id: String, slot: int) -> Button:
	var pair: Array = _slots.get(id, [])
	return pair[slot] as Button if slot >= 0 and slot < pair.size() else null


func reset_button(id: String) -> Button:
	return _resets.get(id, null) as Button


func reset_all_button() -> Button:
	return _reset_all


## An HSlider or a CheckBox.
func option_control(id: String) -> Control:
	return _option_controls.get(id, null) as Control


func option_readout(id: String) -> Label:
	return _readouts.get(id, null) as Label


func status_text() -> String:
	var status := row_frame(STATUS_ROW) as Label
	return "" if status == null else status.text


## `{id, slot}` of the armed slot, or `{}`.
func capturing() -> Dictionary:
	return _capture.duplicate()


func bindings() -> RefCounted:
	return _bindings


func arm(id: String, slot: int) -> bool:
	var button := binding_button(id, slot)
	if button == null:
		return false
	_cancel_confirm()
	_capture = {"id": id, "slot": slot}
	_write_bindings()
	if button.is_inside_tree() and button.is_visible_in_tree() and not button.has_focus():
		button.grab_focus()
	_say(ARMED_STATUS % str(_labels[id]))
	_absorb()
	return true


## An empty `message` says the slot is unchanged.
func cancel_capture(message: String = "") -> void:
	if _capture.is_empty():
		return
	var id := str(_capture["id"])
	_capture = {}
	_write_bindings()
	_say(message if not message.is_empty() else "Cancelled: %s is unchanged." % str(_labels[id]))
	_absorb()


func first_focusable() -> Control:
	var page := page_node(_page)
	if page != null:
		var found := _first_focusable_in(page)
		if found != null:
			return found
	return super.first_focusable()


func _first_focusable_in(node: Node) -> Control:
	for child: Node in node.get_children():
		var control := child as Control
		if control == null or not control.visible:
			continue
		if control.focus_mode != Control.FOCUS_NONE and not _is_disabled(control):
			return control
		var inner := _first_focusable_in(control)
		if inner != null:
			return inner
	return null


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and is_inside_tree() and not is_visible_in_tree():
		if not _capture.is_empty():
			cancel_capture()
		_cancel_confirm()


## Marks what it takes handled, so Esc never reaches the router's Back and Tab or the arrows
## never move focus.
func _input(event: InputEvent) -> void:
	if _capture.is_empty():
		return
	var key := event as InputEventKey
	if key != null:
		if not key.pressed:
			return
		get_viewport().set_input_as_handled()
		if key.echo:
			return
		_take_key(key)
		return
	var button := event as InputEventMouseButton
	if button == null or not button.pressed:
		return
	if button.button_index == MOUSE_BUTTON_LEFT and not _over_armed_slot(button):
		# Cancel, and let the click land where it was aimed.
		cancel_capture()
		return
	get_viewport().set_input_as_handled()
	_take(str(_bindings.call("binding_from_event", button)))


func _take_key(key: InputEventKey) -> void:
	var code: Key = key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
	if code == KEY_ESCAPE or key.keycode == KEY_ESCAPE:
		cancel_capture()
		return
	if code == KEY_BACKSPACE:
		_clear_armed()
		return
	_take(str(_bindings.call("binding_from_event", key)))


func _over_armed_slot(event: InputEventMouseButton) -> bool:
	var armed := binding_button(str(_capture["id"]), int(_capture["slot"]))
	if armed == null or not armed.is_inside_tree():
		return false
	var local := armed.make_input_local(event) as InputEventMouseButton
	return local != null and Rect2(Vector2.ZERO, armed.size).has_point(local.position)


func _take(binding: String) -> void:
	var id := str(_capture["id"])
	var slot := int(_capture["slot"])
	var label := str(_labels[id])
	if binding.is_empty():
		_say("That key cannot be bound. Press another for %s, or Esc to cancel." % label)
		_absorb()
		return
	var held := _capture
	_capture = {}
	var result: Dictionary = _bindings.call("set_binding", id, slot, binding)
	if not bool(result.get("ok", false)):
		_capture = held
		_write_bindings()
		_say("%s Press another key for %s, or Esc to cancel." % [str(result.get("reason", "")), label])
		_absorb()
		return
	var shown := str(_bindings.call("display_name", binding))
	var lost: Array[String] = []
	for displaced: Variant in result.get("displaced", []) as Array:
		var other := str((displaced as Dictionary).get("id", ""))
		if other != id and not lost.has(other):
			lost.append(other)
	var said := "%s is now %s" % [shown, label] + _losses(lost) + "."
	var reason := str(result.get("reason", ""))
	if not reason.is_empty():
		said += " " + reason
	_write_bindings()
	_say(said)
	_absorb()


func _clear_armed() -> void:
	var id := str(_capture["id"])
	var slot := int(_capture["slot"])
	_capture = {}
	_bindings.call("clear_binding", id, slot)
	_write_bindings()
	var left := _bound(id)
	_say(("%s has no key now." % str(_labels[id])) if left.is_empty()
		else "Cleared; %s keeps %s." % [str(_labels[id]), _names(left)])
	_absorb()


## "; Buy menu has no key" / "; Jump keeps Space".
func _losses(ids: Array[String]) -> String:
	var said := ""
	for other: String in ids:
		var left := _bound(other)
		if left.is_empty():
			said += "; %s has no key" % str(_labels[other])
		else:
			said += "; %s keeps %s" % [str(_labels[other]), _names(left)]
	return said


func _bound(id: String) -> Array[String]:
	var left: Array[String] = []
	for binding: String in _bindings.call("bindings_of", id) as Array[String]:
		if not binding.is_empty():
			left.append(binding)
	return left


func _names(bindings_list: Array[String]) -> String:
	var names: Array[String] = []
	for binding: String in bindings_list:
		names.append(str(_bindings.call("display_name", binding)))
	return " and ".join(names)


func _on_slot_pressed(id: String, slot: int) -> void:
	if _capture.get("id", "") == id and int(_capture.get("slot", -1)) == slot:
		return
	arm(id, slot)


func _on_reset_row(id: String) -> void:
	if not _capture.is_empty():
		cancel_capture()
	_cancel_confirm()
	var before: Dictionary = _snapshot()
	_bindings.call("reset_action", id)
	var lost: Array[String] = []
	for other: Variant in before:
		if str(other) == id:
			continue
		for binding: String in before[other] as Array[String]:
			if not binding.is_empty() and not (_bindings.call("bindings_of", str(other)) as Array[String]).has(binding):
				if not lost.has(str(other)):
					lost.append(str(other))
	var now := _bound(id)
	_write_bindings()
	_say("%s is back to %s" % [str(_labels[id]), _names(now) if not now.is_empty() else "no key"] + _losses(lost) + ".")
	_absorb()


func _snapshot() -> Dictionary:
	var held: Dictionary = {}
	for action: Dictionary in _actions:
		held[str(action["id"])] = _bindings.call("bindings_of", str(action["id"]))
	return held


func _on_reset_all() -> void:
	if not _capture.is_empty():
		cancel_capture()
	if not _confirming:
		_confirming = true
		_w.text(_reset_all, CONFIRM_TEXT)
		_confirm_timer.start(CONFIRM_SECONDS)
		_say("Press %s to put every control and mouse option back to its default." % CONFIRM_TEXT)
		_absorb()
		return
	_cancel_confirm()
	_bindings.call("reset_all")
	refresh()
	_say("Every control and mouse option is back to its default.")
	_absorb()


func _cancel_confirm() -> void:
	if not _confirming:
		return
	_confirming = false
	if _confirm_timer != null:
		_confirm_timer.stop()
	_w.text(_reset_all, RESET_ALL_TEXT)
	if status_text().begins_with("Press %s" % CONFIRM_TEXT):
		_say(IDLE_STATUS)
	_absorb()


func confirming_reset() -> bool:
	return _confirming


func _on_bindings_changed() -> void:
	_write_bindings()
	_write_options()
	_absorb()


func _on_option_edited(id: String, value: Variant) -> void:
	if _applying:
		return
	_cancel_confirm()
	var problem := str(_bindings.call("set_option", id, value))
	if not problem.is_empty():
		_say(problem)
	_write_options()
	_absorb()


## Every row: a binding taken from another control empties a slot on that row, maybe on
## another page.
func _write_bindings() -> void:
	for action: Dictionary in _actions:
		_write_row(str(action["id"]))


func _write_row(id: String) -> void:
	var held: Array[String] = _bindings.call("bindings_of", id)
	var unbound := _bound(id).is_empty()
	var pair: Array = _slots[id]
	for slot: int in pair.size():
		var button := pair[slot] as Button
		var armed: bool = _capture.get("id", "") == id and int(_capture.get("slot", -1)) == slot
		var binding: String = held[slot] if slot < held.size() else ""
		_w.text(button, PROMPT if armed else str(_bindings.call("display_name", binding)))
		var colour := MenuLook.TEXT
		if armed:
			colour = MenuLook.ACCENT
		elif unbound:
			colour = MenuLook.WARNING
		elif binding.is_empty():
			colour = MenuLook.muted()
		_paint(button, colour)
		# Armed is told by fill and colour, never an outline.
		_w.property(button, "theme_type_variation", MenuLook.WAITING_BUTTON if armed else &"")
	_w.tone(_row_labels[id] as Label, MenuLook.WARNING_LABEL if unbound else MenuLook.PLAIN_LABEL)
	var defaults: Array[String] = _defaults[id]
	_w.disabled(_resets[id] as Button, _bound(id) == defaults)


func _write_options() -> void:
	_applying = true
	for option: Dictionary in _options:
		var id := str(option["id"])
		var value: Variant = _bindings.call("option", id)
		var control: Control = _option_controls.get(id, null)
		if control is HSlider:
			_w.slider(control as HSlider, float(value))
			_w.text(_readouts[id] as Label, str(_bindings.call("option_text", id)))
		elif control is CheckBox:
			_w.pressed(control as CheckBox, bool(value))
	_applying = false


func _paint(button: Button, colour: Color) -> void:
	for item: String in WORD_ITEMS:
		_w.colour(button, item, colour)


func _say(text: String) -> void:
	set_row_text(STATUS_ROW, text)


func _absorb() -> void:
	writes += _w.writes
	_w.writes = 0


## Every page is made here, before any manifest row is placed.
func _place_head(title: Label, subtitle: Label) -> void:
	super._place_head(title, subtitle)
	var body := body_content()
	if body == null:
		return

	var tabs: Array[Dictionary] = []
	var declared: Array[Dictionary] = _bindings.call("groups")
	declared.append_array(_bindings.call("option_groups") as Array[Dictionary])
	for group: Dictionary in declared:
		var id := str(group["id"])
		if _members(id).is_empty() and _options_of(id).is_empty():
			continue
		tabs.append({"id": id, "label": str(group["label"])})
	var grouped: Array[Dictionary] = tabs.duplicate()
	tabs.append(FIXED_TAB)
	for tab: Dictionary in tabs:
		_page_ids.append(str(tab["id"]))
	_page_tabs = MenuParts.page_tabs(tabs, select_page, MenuLook.SUB_PAGE_TAB)
	var strip := _page_tabs["strip"] as HBoxContainer
	for button: Variant in (_page_tabs["buttons"] as Dictionary).values():
		(button as Button).add_theme_font_size_override("font_size", _skin.label_font_size())
	body.add_child(strip)
	# No floor: a short page and a long one end at the same place, the foot.
	_page_stack = MenuParts.page_stack(_page_ids, 0.0)
	var stack := _page_stack["stack"] as Control
	stack.custom_minimum_size.x = UiScale.space(SCREEN_WIDTH)
	stack.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(stack)
	for group: Dictionary in grouped:
		var id := str(group["id"])
		if not _members(id).is_empty():
			_build_action_page(id)
		_build_options(id)
	_build_fixed_page()

	_bar = foot_region()
	_reset_all = Button.new()
	_reset_all.name = "ResetAll"
	_reset_all.text = RESET_ALL_TEXT
	_reset_all.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_reset_all.add_theme_font_size_override("font_size", _skin.label_font_size())
	_reset_all.pressed.connect(_on_reset_all)
	_bar.add_child(_reset_all)
	_confirm_timer = Timer.new()
	_confirm_timer.name = "ConfirmTimer"
	_confirm_timer.one_shot = true
	_confirm_timer.timeout.connect(_cancel_confirm)
	add_child(_confirm_timer)
	_unplaced = Control.new()
	_unplaced.name = "Unplaced"
	_unplaced.visible = false
	add_child(_unplaced)


func _members(group: String) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for action: Dictionary in _actions:
		if str(action["group"]) == group:
			found.append(action)
	return found


func _options_of(group: String) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for option: Dictionary in _options:
		if str(option["group"]) == group:
			found.append(option)
	return found


func _build_action_page(group: String) -> void:
	var grid := GridContainer.new()
	grid.name = "Grid_" + group
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", UiScale.gap(14))
	grid.add_theme_constant_override("v_separation", UiScale.gap(8))
	page_node(group).add_child(grid)
	for heading: String in ["Control", "Primary", "Secondary", ""]:
		var caption := _small_label(heading)
		caption.theme_type_variation = MenuLook.MUTED_LABEL
		if heading != "Control":
			caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		grid.add_child(caption)
	for action: Dictionary in _members(group):
		var id := str(action["id"])
		var label := Label.new()
		label.name = "Label_" + id
		label.text = str(action["label"])
		label.add_theme_font_size_override("font_size", _skin.label_font_size())
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		grid.add_child(label)
		_row_labels[id] = label
		var pair: Array = []
		for slot: int in ControlBindings.SLOTS:
			var button := Button.new()
			button.name = "Bind_%s_%d" % [id, slot]
			button.custom_minimum_size = Vector2(UiScale.space(SLOT_WIDTH), 0.0)
			button.clip_text = true
			button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			button.focus_mode = Control.FOCUS_ALL
			button.add_theme_font_size_override("font_size", _skin.label_font_size())
			button.tooltip_text = "%s, %s key" % [str(action["label"]), "first" if slot == 0 else "second"]
			button.pressed.connect(_on_slot_pressed.bind(id, slot))
			grid.add_child(button)
			pair.append(button)
		_slots[id] = pair
		var reset := Button.new()
		reset.name = "Reset_" + id
		reset.text = "Reset"
		reset.custom_minimum_size = Vector2(UiScale.space(RESET_WIDTH), 0.0)
		reset.focus_mode = Control.FOCUS_ALL
		reset.theme_type_variation = MenuLook.ROW_BUTTON
		reset.add_theme_font_size_override("font_size", _skin.help_font_size())
		var defaults: Array[String] = _defaults[id]
		var names: Array[String] = []
		for binding: String in defaults:
			names.append(str(_bindings.call("display_name", binding)))
		reset.tooltip_text = "Put %s back to %s" % [str(action["label"]),
			" and ".join(names) if not names.is_empty() else "no key"]
		reset.pressed.connect(_on_reset_row.bind(id))
		grid.add_child(reset)
		_resets[id] = reset


func _build_options(group: String) -> void:
	var page := page_node(group)
	for option: Dictionary in _options_of(group):
		var id := str(option["id"])
		# A node name cannot hold a dot.
		var node_id := id.replace(".", "_")
		var block := VBoxContainer.new()
		block.name = "Block_" + node_id
		block.add_theme_constant_override("separation", UiScale.gap(2))
		page.add_child(block)
		if str(option["type"]) == "float":
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", _skin.control_separation())
			var caption := Label.new()
			caption.text = str(option["label"])
			caption.add_theme_font_size_override("font_size", _skin.label_font_size())
			caption.custom_minimum_size = Vector2(UiScale.space(OPTION_CAPTION_WIDTH), 0.0)
			caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			row.add_child(caption)
			var slider := HSlider.new()
			slider.name = "Option_" + node_id
			slider.min_value = float(option["minimum"])
			slider.max_value = float(option["maximum"])
			slider.step = float(option["step"])
			slider.focus_mode = Control.FOCUS_ALL
			slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			slider.value_changed.connect(func(next: float) -> void: _on_option_edited(id, next))
			row.add_child(slider)
			var readout := Label.new()
			readout.name = "Readout_" + node_id
			readout.add_theme_font_size_override("font_size", _skin.label_font_size())
			readout.custom_minimum_size = Vector2(UiScale.space(READOUT_WIDTH), 0.0)
			readout.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			readout.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			row.add_child(readout)
			block.add_child(row)
			_option_controls[id] = slider
			_readouts[id] = readout
		else:
			var box := CheckBox.new()
			box.name = "Option_" + node_id
			box.text = str(option["label"])
			box.focus_mode = Control.FOCUS_ALL
			# So its hover and focus wash hug the mark and words.
			box.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
			box.add_theme_font_size_override("font_size", _skin.label_font_size())
			box.toggled.connect(func(pressed: bool) -> void: _on_option_edited(id, pressed))
			block.add_child(box)
			_option_controls[id] = box
		if HINTS.has(id):
			var hint := _small_label(str(HINTS[id]))
			hint.name = "Hint_" + node_id
			hint.theme_type_variation = MenuLook.MUTED_LABEL
			hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			block.add_child(hint)


func _build_fixed_page() -> void:
	var page := page_node(FIXED_PAGE)
	var intro := _small_label(FIXED_INTRO)
	intro.name = "FixedIntro"
	intro.theme_type_variation = MenuLook.MUTED_LABEL
	intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	page.add_child(intro)
	var grid := GridContainer.new()
	grid.name = "FixedGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", UiScale.gap(24))
	grid.add_theme_constant_override("v_separation", UiScale.gap(6))
	page.add_child(grid)
	for row: Dictionary in _bindings.call("fixed_keys") as Array[Dictionary]:
		var keys := Label.new()
		keys.text = str(row["keys"])
		keys.add_theme_font_size_override("font_size", _skin.label_font_size())
		keys.theme_type_variation = MenuLook.ACCENT_LABEL
		keys.custom_minimum_size = Vector2(UiScale.space(300.0), 0.0)
		keys.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		grid.add_child(keys)
		var said := Label.new()
		said.text = str(row["label"])
		said.add_theme_font_size_override("font_size", _skin.label_font_size())
		said.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		said.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		grid.add_child(said)


func _small_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", _skin.help_font_size())
	return label


## No primary action here: a change applies at once.
func _foot_extras() -> Array[Control]:
	var extras: Array[Control] = []
	if _reset_all != null:
		extras.append(_reset_all)
	return extras


func _place_row(built: Built) -> void:
	if screen.in_foot(built.row.id):
		_place_in_bar(built)
		return
	_unplaced.add_child(built.frame)


## A refusal is said by its words, not a second colour.
func _place_in_bar(built: Built) -> void:
	_bar.add_child(built.frame)
	if built.row.id == STATUS_ROW:
		var status := built.frame as Label
		if status != null:
			status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			status.custom_minimum_size = Vector2.ZERO
			status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			status.max_lines_visible = 2
			status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	if built.frame is Button:
		built.frame.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		(built.frame as Button).add_theme_font_size_override("font_size", _skin.label_font_size())
