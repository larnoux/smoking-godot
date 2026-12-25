# SPDX-License-Identifier: GPL-2.0-or-later
extends CanvasLayer
## Touch play for any host: add it and give it `in_match`. A touch brings the controls, a real key or mouse
## takes them away. While the game holds the mouse the pad is shown; while a menu has the cursor, a Back
## button. With the option off the pad is a Menu button alone, the only way back to the settings by touch.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const TouchButton = preload("res://scripts/presentation/touch/touch_button.gd")
const TouchPad = preload("res://scripts/presentation/touch/touch_pad.gd")
const TouchTapButton = preload("res://scripts/presentation/touch/touch_tap_button.gd")
const ControlEvent = preload("res://scripts/presentation/touch/control_event.gd")
const PlayerInputState = preload("res://scripts/adapters/input/player_input_state.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")
const LAYER := 50
const OPTION := "touch.controls"
const FULL_SCREEN_LOOK_MS := 500

## Whether this device has a use for the option.
static var offered: bool = false

## Answers whether a match is on screen.
var in_match := func() -> bool: return false
## Answers what the aim control does just now, as its button says it; "" for nothing, and no button.
var aim_label := func() -> String: return "Aim"
## Whether there is a full screen to enter and leave; asked once.
var has_full_screen: Callable = BrowserPage.has_full_screen
var is_full_screen: Callable = BrowserPage.is_full_screen
var toggle_full_screen := func() -> void: BrowserPage.set_full_screen(not BrowserPage.is_full_screen())

var _touching: bool = false
var _clicking: bool = false
var _pad: Control = null
var _menu: Control = null
var _back: Control = null
var _full: Control = null
var _full_offered: bool = false
var _fills_screen: bool = false
var _looked_ms: int = -FULL_SCREEN_LOOK_MS


func _init() -> void:
	name = "TouchControls"
	layer = LAYER
	process_mode = Node.PROCESS_MODE_ALWAYS


func _enter_tree() -> void:
	get_window().window_input.connect(_on_window_input)
	ControlBindings.shared().connect(&"changed", _bind_real_mice)
	_bind_real_mice()
	offered = DisplayServer.is_touchscreen_available()
	_full_offered = bool(has_full_screen.call())
	if not BrowserPage.can_hold_mouse():
		MouseCapture.remember_only(true)


func _exit_tree() -> void:
	get_window().window_input.disconnect(_on_window_input)
	ControlBindings.shared().disconnect(&"changed", _bind_real_mice)
	_set_touching(false)
	MouseCapture.remember_only(false)
	offered = false


func is_touching() -> bool:
	return _touching


## The player's bindings answer every device, and so would take the click the engine makes up from the
## first finger for a shot.
func _bind_real_mice() -> void:
	for action: StringName in InputMap.get_actions():
		for bound: InputEvent in InputMap.action_get_events(action):
			if bound is InputEventMouseButton:
				bound.device = InputEvent.DEVICE_ID_MOUSE


## Before the viewport has the event, so what is changed here is what everyone sees.
func _on_window_input(event: InputEvent) -> void:
	var mouse := event as InputEventMouse
	var made_up: bool = mouse != null and mouse.device == InputEvent.DEVICE_ID_EMULATION
	if made_up or event is InputEventScreenTouch:
		offered = true
		_set_touching(true)
		MouseCapture.remember_only(true)
	elif event is InputEventMouseMotion and (event as InputEventMouseMotion).relative != Vector2.ZERO:
		_set_touching(false)
		if BrowserPage.can_hold_mouse():
			MouseCapture.remember_only(false)
	elif event is InputEventKey and event.is_pressed() and not event.has_meta(ControlEvent.FROM_TOUCH):
		# The mouse stays remembered: a phone with a keyboard could not hold it, nor play without.
		_set_touching(false)
	if not (made_up and event is InputEventMouseButton):
		return
	if MouseCapture.is_captured():
		# A control it pressed would keep the mouse, and every turn of the view with it.
		mouse.position = ControlEvent.OFF_SCREEN
	if _clicking and not event.is_pressed():
		_click(event, false)


## A tap no menu took has to respawn and confirm as a click does. Told sooner, it would press a menu's
## control twice, once as a click and once as a touch.
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.device == InputEvent.DEVICE_ID_EMULATION and event.is_pressed() and not MouseCapture.is_captured():
		get_viewport().set_input_as_handled()
		_click(event, true)


func _click(made_up: InputEvent, down: bool) -> void:
	_clicking = down
	var click := made_up.duplicate() as InputEventMouseButton
	click.device = InputEvent.DEVICE_ID_MOUSE
	get_viewport().push_input(click)


func _set_touching(on: bool) -> void:
	if on != _touching:
		_touching = on
		# As the `toggle.aim` option, unsaved: the thumb held on Aim is the one that shoots.
		PlayerInputState.sights_stay = on


func _process(_delta: float) -> void:
	var playing: bool = _touching and bool(in_match.call())
	var captured: bool = playing and MouseCapture.is_captured()
	var wanted := bool(ControlBindings.shared().call("option", OPTION))
	_pad = _keep(_pad, captured and wanted, TouchPad.new)
	_menu = _keep(_menu, captured and not wanted, _make_escape.bind("Menu"))
	_back = _keep(_back, playing and not captured, _make_escape.bind("Back"))
	_full = _keep(_full, _touching and _full_offered and (playing or not _is_filling()), _make_full)
	if _full != null and _pad != null and _full.get_index() < _pad.get_index():
		# The pad's room to look reaches over the whole picture.
		_full.move_to_front()
	if _pad != null:
		(_pad as TouchPad).show_aim(aim_label.call())


## Asking the page takes too long for every frame.
func _is_filling() -> bool:
	if Time.get_ticks_msec() - _looked_ms >= FULL_SCREEN_LOOK_MS:
		_looked_ms = Time.get_ticks_msec()
		_fills_screen = bool(is_full_screen.call())
	return _fills_screen


## Freed and not hidden, because leaving the tree lets go of whatever a finger holds.
func _keep(shown: Control, wanted: bool, make: Callable) -> Control:
	if wanted == (shown != null):
		return shown
	if wanted:
		var made: Control = make.call()
		add_child(made)
		return made
	remove_child(shown)
	shown.queue_free()
	return null


func _make_escape(label: String) -> Control:
	var button := TouchButton.new()
	button.name = label
	button.text = label
	return _on_top_row(button, TouchPad.MENU_MIDDLE)


## A phone that slept comes back without its full screen, and the page has no other way into it.
func _make_full() -> Control:
	var button := TouchTapButton.new()
	button.name = "Full"
	button.text = "Full"
	button.tapped.connect(toggle_full_screen)
	return _on_top_row(button, TouchPad.FULL_MIDDLE)


func _on_top_row(button: TouchButton, middle: Vector2) -> Control:
	button.place(TouchPad.TOP, middle, TouchPad.MENU_DIAMETER, TouchPad.unit(get_viewport().get_visible_rect().size))
	return button
