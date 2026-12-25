# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns v1.1 commit 633725a6276cf2ab1be878d37fde0c953e79668a,
#   code/client/cl_input.c 531-545 (CL_CmdButtons: `active || wasPressed`, spent by the command),
#   code/client/cl_input.c 77-111 (IN_KeyDown: a second key on a held button is no new press).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node
## `wasPressed` for the weapon controls: a press stays until one command takes it.

const ACTIONS: Dictionary[String, StringName] = {
	"left": &"attack", "right": &"aim", "middle": &"attack_alt",
	"reload": &"reload", "use": &"use", "holdable": &"holdable",
}
## Longer than any skip of the client's pacing (one tick); a host silent for more than this
## was paused or loading, and a click made then was not meant as a shot.
const MAX_GAP_TICKS: int = 6

static var _shared: Node = null
static var _attaching: bool = false

var _pressed: Dictionary[String, bool] = {}
## Presses since the last tick that came as events, and those of them nothing consumed.
var _delivered: Dictionary[String, bool] = {}
var _unconsumed: Dictionary[String, bool] = {}
var _open: bool = false
var _read_tick: int = 0
var _body_id: int = 0


static func shared() -> Node:
	if not is_instance_valid(_shared):
		_shared = load("res://scripts/adapters/input/press_latch.gd").new()
		_attaching = false
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and not _attaching:
		_attaching = true
		# First in the tree hears an unhandled event last, after everything that may consume it.
		# Deferred, because the root refuses children while it is setting up its own.
		tree.root.add_child.call_deferred(_shared, false, Node.INTERNAL_MODE_FRONT)
	return _shared


static func forget_all() -> void:
	if is_instance_valid(_shared):
		_shared.call(&"forget")


func _ready() -> void:
	name = "PressLatch"
	get_window().window_input.connect(_on_window_input)
	# Emitted before any node's tick, so the tick that follows a press already carries it.
	get_tree().physics_frame.connect(_collect)


func _notification(what: int) -> void:
	# Focus in as well: the click that brings the window back is not a shot.
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_FOCUS_IN,
			NOTIFICATION_WM_WINDOW_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_IN]:
		forget()


## A command is about to read the controls for `body_id`, 0 for no body.
func begin_read(open: bool, body_id: int) -> void:
	if body_id != _body_id or _is_stale():
		_pressed.clear()
	_open = open
	_body_id = body_id
	_read_tick = Engine.get_physics_frames()


func take(control: String) -> bool:
	return _pressed.erase(control)


func forget() -> void:
	_pressed.clear()
	_open = false


func _is_stale() -> bool:
	return Engine.get_physics_frames() - _read_tick > MAX_GAP_TICKS


func _on_window_input(event: InputEvent) -> void:
	_note(event, _delivered)


func _unhandled_input(event: InputEvent) -> void:
	_note(event, _unconsumed)


func _note(event: InputEvent, into: Dictionary[String, bool]) -> void:
	for control: String in ACTIONS:
		if event.is_action_pressed(ACTIONS[control]):
			into[control] = true


## `is_action_just_pressed` holds for exactly one tick, released since or not. A press with no
## event is `Input.action_press`, which nothing can consume.
func _collect() -> void:
	var listening: bool = _open and not _is_stale()
	for control: String in ACTIONS:
		if listening and Input.is_action_just_pressed(ACTIONS[control]) \
				and (_unconsumed.has(control) or not _delivered.has(control)):
			_pressed[control] = true
	_delivered.clear()
	_unconsumed.clear()
