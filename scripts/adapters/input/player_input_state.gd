extends RefCounted

## Reads bound actions live and carries only toggle latches between bodies. Capture and
## cancel always use the physical left mouse button and Escape.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const LookControls = preload("res://scripts/adapters/input/look_controls.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")

## PASSED: neither the capturing click nor Esc. STOPPED: a left press that captured nothing; the
## body does nothing more with it and does not mark it. TAKEN: the body marks the event handled.
const EVENT_PASSED: int = 0
const EVENT_STOPPED: int = 1
const EVENT_TAKEN: int = 2

## `controls.json`'s defaults, read only by a scripted subclass.
const MOVE_LEFT_KEY: Key = KEY_A
const MOVE_RIGHT_KEY: Key = KEY_D
const MOVE_FORWARD_KEY: Key = KEY_W
const MOVE_BACK_KEY: Key = KEY_S
const JUMP_KEY: Key = KEY_SPACE
const CROUCH_KEY: Key = KEY_C
const WALK_KEY: Key = KEY_SHIFT
const CAPTURE_BUTTON: MouseButton = MOUSE_BUTTON_LEFT
const RELEASE_KEY: Key = KEY_ESCAPE

## Taken once, as a body takes it, so asking a lean key costs no file check.
static var _lean_record: RefCounted = null

static var sights_stay := false

var _crouch_latch: Latch = Latch.new()
var _walk_latch: Latch = Latch.new()
var _aim_latch: Latch = Latch.new()
var _previous_turn: Vector2 = Vector2.ZERO
## Set and spent by `dynamic_aim_input.gd`.
var queue_turns := false
## In `turn_of`'s units.
var queued_turn := Vector2.ZERO


## A toggle: flips on each press edge it is shown, and follows the control while the option is
## off, so turning the option on never starts latched.
class Latch:
	extends RefCounted
	var latched: bool = false
	var was_down: bool = false

	func answer(down: bool, toggles: bool) -> bool:
		if not toggles:
			latched = false
			was_down = down
			return down
		if down and not was_down:
			latched = not latched
		was_down = down
		return latched


## What makes the device this body's to read.
func pointer_captured() -> bool:
	return MouseCapture.get_mode() == Input.MOUSE_MODE_CAPTURED


## y is negative forward; x takes the turn pair too while `strafe` is held.
func move() -> Vector2:
	_bindings()
	return Vector2(LookControls.side_move(), LookControls.forward_move())


func jump_held() -> bool:
	_bindings()
	return Input.is_action_pressed(&"jump")


func crouch_held() -> bool:
	var toggles := bool(_bindings().option("toggle.crouch"))
	return _crouch_latch.answer(Input.is_action_pressed(&"crouch"), toggles)


func walk_held() -> bool:
	var toggles := bool(_bindings().option("toggle.walk"))
	return _walk_latch.answer(Input.is_action_pressed(&"walk"), toggles)


## The two codes `config/lean.cfg` gives are answered by the lean actions, wherever the player
## bound them; any other code is the physical key.
func key_held(code: int) -> bool:
	_bindings()
	if _lean_record == null:
		_lean_record = LeanSettingsLoader.shared()
	if code != KEY_NONE:
		if code == int(_lean_record.get("lean_left_key")):
			return Input.is_action_pressed(&"lean_left")
		if code == int(_lean_record.get("lean_right_key")):
			return Input.is_action_pressed(&"lean_right")
	return Input.is_physical_key_pressed(code as Key)


## The `aim` action; the body's button and key are its defaults, unread, so a rebound sights
## control is the one that raises them.
func sight_held(_button: int, _key: int) -> bool:
	var toggles: bool = sights_stay or bool(_bindings().option("toggle.aim"))
	return _aim_latch.answer(Input.is_action_pressed(&"aim"), toggles)


## A left press is the capturing click whether or not it captures: only a body whose controls
## are on takes a free cursor. Esc frees the cursor for any body, controls or not.
func pointer_event(event: InputEvent, controls_enabled: bool) -> int:
	if event is InputEventMouseButton and event.button_index == CAPTURE_BUTTON and event.pressed:
		if controls_enabled and not pointer_captured():
			_capture_pointer()
			return EVENT_TAKEN
		return EVENT_STOPPED
	if event is InputEventKey and event.physical_keycode == RELEASE_KEY and event.pressed:
		_release_pointer()
		return EVENT_TAKEN
	return EVENT_PASSED


func is_turn(event: InputEvent) -> bool:
	return event is InputEventMouseMotion


## In the event's units, negated (right and down are negative); the body scales it by its own
## radians per pixel. While `queue_turns` is set the turn is queued and the body answered zero:
## dynamic aim spends the queue once a tick and turns the view itself.
func turn_of(event: InputEvent) -> Vector2:
	var raw: Vector2 = -(event as InputEventMouseMotion).relative
	var turn: Vector2 = LookControls.mouse_turn(raw, _previous_turn, frame_msec(), _bindings())
	_previous_turn = raw
	if queue_turns:
		queued_turn += turn
		return Vector2.ZERO
	return turn


func take_queued_turn() -> Vector2:
	var turn := queued_turn
	queued_turn = Vector2.ZERO
	return turn


## A scripted device answers its own.
func frame_msec() -> float:
	return LookControls.frame_msec()


## Radians, + left and + up.
func key_turn(delta: float) -> Vector2:
	return LookControls.key_turn(delta, _bindings())


func center_view_pressed() -> bool:
	_bindings()
	return LookControls.center_view_pressed()


func _capture_pointer() -> void:
	MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED)


func _release_pointer() -> void:
	MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)


## Every reader asks this first, so an action exists before it is asked.
func _bindings() -> ControlBindings:
	return ControlBindings.shared() as ControlBindings
