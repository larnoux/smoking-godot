# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived spectator input: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a,
#   code/game/g_active.c 532-650 (SpectatorThink: the usercmd a spectator sends is
#     the same usercmd a player sends -- same axes, same buttons, same angles),
#   code/game/g_active.c 672-675 (the BUTTON_ATTACK press edge cycles whom the spectator watches),
#   code/game/bg_pmove.c 463-484 (PM_CmdScale over forwardmove/rightmove/upmove).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## SpectatorThink still uses the viewer's own usercmd. Read their bindings and look
## settings even while controls on their body are disabled.
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const AimSettingsLoader = preload("res://scripts/adapters/aim/aim_settings_loader.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const LookControls = preload("res://scripts/adapters/input/look_controls.gd")

## `player_body.LOOK_SENSITIVITY`, until the settings figure arrives.
const DEFAULT_SENSITIVITY: float = 0.0025

## Radians, `Vector2(yaw, pitch)`, pitch up. Seeded from their last aim, as `SetTeam` keeps their
## view angles (`g_cmds.c:895`).
var aim: Vector2 = Vector2.ZERO

var _sensitivity: float = DEFAULT_SENSITIVITY
var _attack_held: bool = false
## For `mouse.smoothing`.
var _previous_motion: Vector2 = Vector2.ZERO


## Once, when the player stops playing.
func begin(from_aim: Vector2) -> void:
	aim = Vector2(from_aim.x, clampf(from_aim.y, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH))
	_attack_held = false
	_previous_motion = Vector2.ZERO
	set_sensitivity(AimSettingsLoader.shared().mouse_sensitivity_radians_per_pixel)


## Radians per pixel, without the scope's reduction: a spectator carries no gun.
func set_sensitivity(radians_per_pixel: float) -> void:
	if radians_per_pixel > 0.0:
		_sensitivity = radians_per_pixel


## True for mouse motion and `attack`, so a host stops them reaching the body. Attack is
## only latched: the source tests its edge, and the camera owns that latch.
func on_input(event: InputEvent) -> bool:
	var bindings := ControlBindings.shared() as ControlBindings
	if event is InputEventMouseMotion:
		if not pointer_captured():
			return false
		var raw: Vector2 = -(event as InputEventMouseMotion).relative
		var turn: Vector2 = LookControls.mouse_turn(raw, _previous_motion, LookControls.frame_msec(), bindings)
		_previous_motion = raw
		_turn(turn * _sensitivity)
		return true
	if (event is InputEventMouseButton or event is InputEventKey) and event.is_action(&"attack"):
		if event.is_echo():
			return true
		_attack_held = event.is_pressed()
		return true
	return false


## Once a rendered frame: `center_view` levels the view, the look keys turn it.
func advance_keys(delta: float) -> void:
	if not pointer_captured():
		return
	var bindings := ControlBindings.shared() as ControlBindings
	if LookControls.center_view_pressed():
		aim.y = 0.0
	_turn(LookControls.key_turn(delta, bindings))


## The keys are the spectator's only while captured. A headless suite overrides it.
func pointer_captured() -> bool:
	return MouseCapture.get_mode() == Input.MOUSE_MODE_CAPTURED


## `cmd.rightmove` and `cmd.forwardmove`: +X right, -Y forward, each in -1..1.
func move() -> Vector2:
	if not pointer_captured():
		return Vector2.ZERO
	ControlBindings.ensure_installed()
	return Vector2(LookControls.side_move(), LookControls.forward_move())


## `cmd.upmove`, +1 rising, straight to wish Z (`bg_pmove.c:783`). Held, never latched:
## `toggle.crouch` is a body's.
func up() -> float:
	if not pointer_captured():
		return 0.0
	ControlBindings.ensure_installed()
	return LookControls.axis(&"crouch", &"jump")


func attack_held() -> bool:
	return _attack_held


## Radians, + left and + up.
func _turn(turn: Vector2) -> void:
	aim.x = wrapf(aim.x + turn.x, -PI, PI)
	aim.y = clampf(aim.y + turn.y, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH)
