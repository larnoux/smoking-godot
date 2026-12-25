# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived look input: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a,
#   code/client/cl_input.c 276-278 (IN_CenterView: the pitch levelled, the yaw kept),
#   code/client/cl_input.c 302-318 (CL_AdjustAngles: the turn keys at cl_yawspeed and
#     cl_pitchspeed degrees a second, times cl_anglespeedkey while +speed is held, and no
#     yaw from them while +strafe is),
#   code/client/cl_input.c 349-354 (CL_KeyMove: +strafe makes the turn keys a strafe),
#   code/client/cl_input.c 440-484 (CL_MouseMove: m_filter, then the classic
#     cl_mouseAccel style 0 over cl_sensitivity),
#   code/client/cl_input.c 648-654 and code/qcommon/common.c 2971-2973 (a frame counted
#     as no more than 200 ms),
#   code/client/cl_main.c 3231-3233 (cl_yawspeed 140, cl_pitchspeed 140, cl_anglespeedkey 1.5).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Call key_turn from _process using render time (cls.frametime). Zoom scales only the mouse.
## Style-1 acceleration and mouse strafing under +strafe (m_side) are omitted.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")

## `cl_anglespeedkey` (`cl_main.c:3233`): the keys' speed-up while `walk` is held.
const ANGLE_SPEED_KEY: float = 1.5
## Seconds: the 200 ms frame clamp (`cl_input.c:652-654`, `common.c:2971-2973`), so a hitch
## does not swing the view round.
const MAX_FRAME_SECONDS: float = 0.2
## Milliseconds: `frame_msec` is whole there and never 0 while a command is built.
const MIN_FRAME_MSEC: float = 1.0
const TURN_SPEED: String = "keyboard.turn_speed"
const PITCH_SPEED: String = "keyboard.pitch_speed"


## A key's half reads as `CL_KeyState` does, 0 or 1; a stick's is its tilt.
static func axis(negative: StringName, positive: StringName) -> float:
	return Input.get_action_strength(positive) - Input.get_action_strength(negative)


static func strafe_held() -> bool:
	return Input.is_action_pressed(&"strafe")


## `cmd.rightmove`, +1 right: the turn pair joins while `strafe` is held (`CL_KeyMove`,
## `cl_input.c:349-354`), the sum held to -1..1 as `ClampChar` holds it to one key's worth.
static func side_move() -> float:
	var side: float = axis(&"move_left", &"move_right")
	if strafe_held():
		side = clampf(side + axis(&"turn_left", &"turn_right"), -1.0, 1.0)
	return side


## `cmd.forwardmove`: -1 forward, +1 back.
static func forward_move() -> float:
	return axis(&"move_forward", &"move_back")


## Radians, x yaw (+ left, as a mouse turn's), y pitch (+ up). `CL_AdjustAngles`: `speed *
## cl_yawspeed * KeyState`, `speed` scaled by `cl_anglespeedkey` while `walk` is held.
static func key_turn(delta: float, bindings: ControlBindings) -> Vector2:
	var seconds: float = clampf(delta, 0.0, MAX_FRAME_SECONDS)
	if Input.is_action_pressed(&"walk"):
		seconds *= ANGLE_SPEED_KEY
	var yaw: float = 0.0
	if not strafe_held():
		yaw = deg_to_rad(float(bindings.option(TURN_SPEED))) * seconds * axis(&"turn_right", &"turn_left")
	var pitch: float = deg_to_rad(float(bindings.option(PITCH_SPEED))) * seconds * axis(&"look_down", &"look_up")
	return Vector2(yaw, pitch)


## `centerview` is a command, run once on the press.
static func center_view_pressed() -> bool:
	return Input.is_action_just_pressed(&"center_view")


## Before any radians. `raw` is already negated (right and down negative); `previous` is the raw
## motion before it, for `mouse.smoothing` (`m_filter`); then classic style-0 acceleration.
static func mouse_turn(raw: Vector2, previous: Vector2, frame_msec: float, bindings: ControlBindings) -> Vector2:
	var turn: Vector2 = raw
	if bool(bindings.option("mouse.smoothing")):
		turn = (raw + previous) * 0.5
	var acceleration: float = float(bindings.option("mouse.acceleration"))
	if acceleration != 0.0:
		var rate: float = turn.length() / maxf(frame_msec, MIN_FRAME_MSEC)
		turn *= float(bindings.option("mouse.sensitivity")) + rate * acceleration
	else:
		turn *= float(bindings.option("mouse.sensitivity"))
	if bool(bindings.option("mouse.invert_y")):
		turn.y = -turn.y
	return turn


## Godot gathers a frame's mouse motion into one event, as the original sums it before
## `CL_MouseMove`, so the frame is the right interval for the acceleration's rate.
static func frame_msec() -> float:
	var tree := Engine.get_main_loop() as SceneTree
	var seconds: float = tree.root.get_process_delta_time() if tree != null and tree.root != null else 0.0
	return clampf(seconds * 1000.0, MIN_FRAME_MSEC, MAX_FRAME_SECONDS * 1000.0)


## One rendered frame of the look keys, turning through `apply_mouse_turn` as a mouse turn does
## (the free-aim box included), under the mouse turn's gates. A host calls it only when nothing
## of its own (a picker, a menu, the admin panel) holds the body still.
static func turn_body(body: CharacterBody3D, delta: float) -> bool:
	if body == null or not is_instance_valid(body) or not body.accepts_local_input() or body.is_death_view():
		return false
	var state: RefCounted = body.input_state()
	if bool(state.call("center_view_pressed")):
		body.apply_aim(body.get_aim().x, 0.0)
	var turn: Vector2 = state.call("key_turn", delta)
	if turn != Vector2.ZERO:
		body.apply_mouse_turn(turn)
	return true
