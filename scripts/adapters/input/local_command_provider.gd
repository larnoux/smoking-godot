# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/gameplay/contracts/participant_command_source.gd"
## Bind local input through bind_local_input. Sampling needs a body and seat gates,
## so the ordinary next_command path returns null.

const LocalHumanInput = preload("res://scripts/adapters/input/local_human_input.gd")
const PressLatch = preload("res://scripts/adapters/input/press_latch.gd")
const PlayerInputState = preload("res://scripts/adapters/input/player_input_state.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const DynamicAimInput = preload("res://scripts/adapters/aim/dynamic_aim_input.gd")

## Never null; a body that was handed none reads no device.
var input_state: PlayerInputState = PlayerInputState.new()
var dynamic_aim: RefCounted = DynamicAimInput.new()


## Every control it reads is an InputMap action.
func _init() -> void:
	ControlBindings.ensure_installed()
	PressLatch.forget_all()


## `buttons_open` false (an open picker, a body not on local input) reads no weapon button;
## `dual_wield` changes what the right button means.
func local_command(actor: CharacterBody3D, buttons_open: bool, dual_wield: bool) -> RefCounted:
	var command: RefCounted = LocalHumanInput.sample(actor, buttons_open, dual_wield)
	dynamic_aim.apply(actor, command, buttons_open, dual_wield, input_state)
	return command


## On every tick nothing is sampled behind shut buttons, so the click that confirms a picker or
## asks to come back is not also the first shot afterwards.
func hold_buttons() -> void:
	LocalHumanInput.hold_buttons()


## Nothing on the headless display driver, where no cursor exists.
func release_pointer() -> void:
	if DisplayServer.get_name() != "headless":
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
