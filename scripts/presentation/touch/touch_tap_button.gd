# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/touch/touch_button.gd"
## A button that sends no control and answers a finished tap: a browser grants full screen when a finger
## lifts, not when it lands.

signal tapped


func _gui_input(event: InputEvent) -> void:
	var held: bool = is_held()
	super(event)
	if held and not is_held():
		tapped.emit()


func _on_pressed() -> void:
	_held = true
	queue_redraw()


func _on_lifted() -> void:
	_held = false
	queue_redraw()
