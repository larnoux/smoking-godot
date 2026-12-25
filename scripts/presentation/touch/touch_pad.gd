# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## The controls over a match on a touch screen: a stick under the left thumb, room to turn the view
## under the right one, the triggers above both, and the other buttons along the edges.

const TouchFinger = preload("res://scripts/presentation/touch/touch_finger.gd")
const TouchLook = preload("res://scripts/presentation/touch/touch_look.gd")
const TouchButton = preload("res://scripts/presentation/touch/touch_button.gd")
const ControlEvent = preload("res://scripts/presentation/touch/control_event.gd")

const BOTTOM := Vector2(1.0, 1.0)
const BOTTOM_LEFT := Vector2(0.0, 1.0)
const TOP := Vector2(1.0, 0.0)
const MENU_MIDDLE := Vector2(-0.065, 0.06)
const MENU_DIAMETER := 0.09
const FULL_MIDDLE := Vector2(-0.175, 0.06)
## Name, label, control, corner, middle from that corner and diameter in `unit`s, whether a drag that
## starts on it turns the view. Either hand can shoot, so that the other one aims or walks meanwhile.
const BUTTONS: Array[Array] = [
	["Fire", "Fire", &"attack", BOTTOM, Vector2(-0.33, -0.565), 0.17, true],
	["Alt", "Alt", &"attack_alt", BOTTOM, Vector2(-0.475, -0.56), 0.11, true],
	["Right", "Right", &"aim", BOTTOM, Vector2(-0.475, -0.56), 0.11, true],
	["Aim", "Aim", &"aim", BOTTOM, Vector2(-0.185, -0.50), 0.11, true],
	["LeftFire", "Fire", &"attack", BOTTOM_LEFT, Vector2(0.20, -0.575), 0.17, false],
	["LeftAlt", "Alt", &"attack_alt", BOTTOM_LEFT, Vector2(0.345, -0.57), 0.11, false],
	["LeftRight", "Right", &"aim", BOTTOM_LEFT, Vector2(0.345, -0.57), 0.11, false],
	["LeftAim", "Aim", &"aim", BOTTOM_LEFT, Vector2(0.06, -0.51), 0.11, false],
	["Reload", "Reload", &"reload", BOTTOM, Vector2(-0.065, -0.40), 0.09, false],
	["Weapon", "Weapon", &"weapon_next", BOTTOM, Vector2(-0.065, -0.52), 0.09, false],
	["Jump", "Jump", &"jump", BOTTOM, Vector2(-0.24, -0.085), 0.12, false],
	["Crouch", "Crouch", &"crouch", BOTTOM, Vector2(-0.365, -0.065), 0.09, false],
	["Use", "Use", &"use", BOTTOM, Vector2(-0.475, -0.065), 0.09, false],
	["Buy", "Buy", &"buy_menu", TOP, Vector2(-0.395, 0.06), 0.09, false],
	["Scores", "Scores", &"scoreboard", TOP, Vector2(-0.285, 0.06), 0.09, false],
	["Menu", "Menu", &"", TOP, MENU_MIDDLE, MENU_DIAMETER, false],
]
const LATCHES: Dictionary[StringName, String] = {&"crouch": "toggle.crouch"}

## Shares of the picture's width and height; the stick's own figures are in `unit`s, its rest from the bottom left.
const STICK_WIDTH := 0.4
const STICK_TOP := 0.3
const STICK_DIAMETER := 0.30
const STICK_REST := Vector2(0.27, -0.32)
const STICK_DEADZONE := 0.15
## From the bottom right corner.
const LOOK_REST := Vector2(-0.40, -0.31)
## Viewport units past every edge: a host that keeps its picture at 16:9 has black bars there, and thumbs rest on them.
const BARS := 1000.0
## The mouse motion that turns the view by half a turn, at `player_body.LOOK_SENSITIVITY`.
const HALF_TURN_PIXELS := PI / 0.0025
## A drag up to the first speed turns the view one for one; at the second and above, `FLICK_GAIN` times
## as far. In `unit`s a second.
const STEADY_SPEED := 0.5
const FLICK_SPEED := 2.5
const FLICK_GAIN := 4.0
## Seconds over which the speed is taken, so that one uneven frame does not jerk the view.
const SPEED_MEMORY := 0.03
## Past the ring the view goes on turning sideways while the finger stays there: half turns a second for
## each `unit` past it, and at most.
const PULL_TURN := 6.0
const PULL_MOST := 1.5

var _look := TouchLook.new()
var _stick := VirtualJoystick.new()
var _buttons: Array[TouchButton] = []
var _dragged: float = 0.0
var _speed: float = 0.0


func _init() -> void:
	name = "TouchPad"
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_look.name = "Look"
	_look.set_anchors_preset(Control.PRESET_FULL_RECT)
	_look.offset_left = -BARS
	_look.offset_top = -BARS
	_look.offset_right = BARS
	_look.offset_bottom = BARS
	_turns_view(_look)
	add_child(_look)
	_stick.name = "Stick"
	_stick.joystick_mode = VirtualJoystick.JOYSTICK_DYNAMIC
	_stick.deadzone_ratio = STICK_DEADZONE
	_stick.action_left = &"move_left"
	_stick.action_right = &"move_right"
	_stick.action_up = &"move_forward"
	_stick.action_down = &"move_back"
	add_child(_stick)
	for row: Array in BUTTONS:
		var button := TouchButton.new()
		button.name = row[0]
		button.text = row[1]
		button.action = row[2]
		button.latch_option = LATCHES.get(button.action, "")
		if row[6]:
			_turns_view(button)
		_buttons.append(button)
		add_child(button)
	resized.connect(_lay_out)


## What the aim control does just now: "Aim", "Right", which takes the place of the alternate fire that two
## pistols do not have, or "".
func show_aim(label: String) -> void:
	for button: TouchButton in _buttons:
		if button.action == &"aim":
			button.visible = button.text == label
		elif button.action == &"attack_alt":
			button.visible = label != "Right"


## The height of the picture, or of the 16:9 part that fits an upright one.
static func unit(picture: Vector2) -> float:
	return minf(picture.y, picture.x * 9.0 / 16.0)


func _lay_out() -> void:
	var one: float = unit(size)
	for index: int in _buttons.size():
		var row: Array = BUTTONS[index]
		_buttons[index].place(row[3], row[4], row[5], one)
	_look.place(Vector2.ONE * BARS + size + LOOK_REST * one, STICK_DIAMETER * one)
	_stick.joystick_size = STICK_DIAMETER * one
	_stick.tip_size = _stick.joystick_size * 0.5
	_stick.position = Vector2(-BARS, STICK_TOP * size.y)
	_stick.size = Vector2(STICK_WIDTH * size.x, size.y) - _stick.position + Vector2(0.0, BARS)
	_stick.initial_offset_ratio = (Vector2(0.0, size.y) + STICK_REST * one - _stick.position) / _stick.size


func _turns_view(finger: TouchFinger) -> void:
	finger.pressed.connect(_start_steady)
	finger.dragged.connect(_turn)


func _start_steady() -> void:
	_dragged = 0.0
	_speed = 0.0


func _process(delta: float) -> void:
	if delta > 0.0:
		_speed = lerpf(_dragged / delta, _speed, exp(-delta / SPEED_MEMORY))
	_dragged = 0.0
	var past: float = _look.past_ring() / unit(size)
	if past != 0.0:
		_send_motion(Vector2(clampf(past * PULL_TURN, -PULL_MOST, PULL_MOST) * delta * HALF_TURN_PIXELS, 0.0))


static func gain(speed: float) -> float:
	return clampf(remap(speed, STEADY_SPEED, FLICK_SPEED, 1.0, FLICK_GAIN), 1.0, FLICK_GAIN)


## Straight to the viewport, in its own units: it needs no undoing of the window's scale, and the
## engine cannot merge it with the motion it makes up from the finger.
func _send_motion(pixels: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.device = InputEvent.DEVICE_ID_MOUSE
	motion.position = ControlEvent.OFF_SCREEN
	motion.global_position = ControlEvent.OFF_SCREEN
	motion.relative = pixels
	get_viewport().push_input(motion, true)


func _turn(by: Vector2) -> void:
	_send_motion(by * HALF_TURN_PIXELS / unit(size) * gain(_speed))
	_dragged += by.length() / unit(size)
