# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/touch/touch_finger.gd"
## A round button that holds one of the player's controls down while a finger is on it.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const ControlEvent = preload("res://scripts/presentation/touch/control_event.gd")
const FILL := Color(0.10, 0.08, 0.05, 0.28)
const HELD_FILL := Color(0.91, 0.80, 0.58, 0.45)
const LINE := Color(0.95, 0.89, 0.76, 0.65)
const LINE_WIDTH := 2.0
const LABEL_SHARE := 0.3
## The widest a label may be, in diameters.
const LABEL_WIDTH := 0.84
## A thumb needs more room than a small button shows: the radius that takes a touch, in `TouchPad.unit`s.
const LEAST_REACH := 0.058

## Under this name the browser tests find it, as they find an engine button.
var text: String = ""
## Empty for Escape, which is no control and cannot be bound.
var action: StringName = &""
## The option that makes the control itself a toggle; while it is off a tap holds until the next tap.
var latch_option: String = ""

## What was pressed is what is let go, whatever is bound meanwhile; and only once the last of the buttons
## with the same control is.
static var _sent: Dictionary[StringName, InputEvent] = {}
static var _holders: Dictionary[StringName, int] = {}
var _held: bool = false
var _reach: float = 0.0


func _init() -> void:
	pressed.connect(_on_pressed)
	lifted.connect(_on_lifted)


func _on_pressed() -> void:
	if is_held():
		_let_go()
		return
	_held = true
	_holders[action] = _holders.get(action, 0) + 1
	if _holders[action] == 1:
		_sent[action] = ControlEvent.escape() if action.is_empty() else ControlEvent.of(action)
		ControlEvent.send(_sent[action], true)
	queue_redraw()


func _on_lifted() -> void:
	if latch_option.is_empty() or bool(ControlBindings.shared().call("option", latch_option)):
		_let_go()


func is_held() -> bool:
	return _held


func _let_go() -> void:
	if is_held():
		_held = false
		_holders[action] -= 1
		if _holders[action] == 0:
			ControlEvent.send(_sent[action], false)
			_sent.erase(action)
		queue_redraw()


func _exit_tree() -> void:
	super()
	_let_go()


func _has_point(point: Vector2) -> bool:
	return point.distance_to(size * 0.5) <= _reach


func _draw() -> void:
	var radius: float = size.x * 0.5
	draw_circle(size * 0.5, radius, HELD_FILL if is_held() else FILL)
	draw_circle(size * 0.5, radius - LINE_WIDTH, LINE, false, LINE_WIDTH, true)
	var font: Font = ThemeDB.fallback_font
	var font_size := int(size.y * LABEL_SHARE)
	var width: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	font_size = int(font_size * minf(1.0, size.x * LABEL_WIDTH / maxf(width, 1.0)))
	var baseline: float = (size.y + font.get_ascent(font_size) - font.get_descent(font_size)) * 0.5
	draw_string(font, Vector2(0.0, baseline), text, HORIZONTAL_ALIGNMENT_CENTER, size.x, font_size, LINE)


## `middle` and `diameter` in `one`s, `middle` from the corner or edge `anchor` names.
func place(anchor: Vector2, middle: Vector2, diameter: float, one: float) -> void:
	anchor_left = anchor.x
	anchor_right = anchor.x
	anchor_top = anchor.y
	anchor_bottom = anchor.y
	var corner: Vector2 = (middle - Vector2.ONE * diameter * 0.5) * one
	offset_left = corner.x
	offset_top = corner.y
	offset_right = corner.x + diameter * one
	offset_bottom = corner.y + diameter * one
	_reach = maxf(diameter * 0.5, LEAST_REACH) * one
