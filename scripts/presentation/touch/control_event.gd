# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## A control's press as the device would send it: the HUD and the spectator's camera take some
## controls only from a key or a mouse button.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
## Where a sent click or motion meets no menu and no button.
const OFF_SCREEN := Vector2(-100000.0, -100000.0)
const FROM_TOUCH := &"from_touch"


## An unbound control has no such event, so its action itself is sent.
static func of(action: StringName) -> InputEvent:
	ControlBindings.ensure_installed()
	for bound: InputEvent in InputMap.action_get_events(action):
		if bound is InputEventKey or bound is InputEventMouseButton:
			return bound
	var event := InputEventAction.new()
	event.action = action
	return event


static func escape() -> InputEvent:
	var event := InputEventKey.new()
	event.keycode = KEY_ESCAPE
	event.physical_keycode = KEY_ESCAPE
	return event


## A copy each time: the engine keeps what it is given until it next reads its input.
static func send(event: InputEvent, down: bool) -> void:
	var sent: InputEvent = event.duplicate()
	sent.set("pressed", down)
	sent.set_meta(FROM_TOUCH, true)
	var click := sent as InputEventMouseButton
	if click != null:
		click.device = InputEvent.DEVICE_ID_MOUSE
		click.position = OFF_SCREEN
		click.global_position = OFF_SCREEN
	Input.parse_input_event(sent)
