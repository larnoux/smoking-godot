# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## Follows one finger, the first to touch down here, wherever it goes until it lifts. Leaving the tree lifts it.

signal pressed
signal lifted
## In the viewport's units.
signal dragged(by: Vector2)

const NO_FINGER := -1

var _finger: int = NO_FINGER
var _last := Vector2.ZERO


func _gui_input(event: InputEvent) -> void:
	var touch := event as InputEventScreenTouch
	if touch != null and touch.pressed and _finger == NO_FINGER:
		_finger = touch.index
		_last = touch.position
		pressed.emit()
	elif touch != null and not touch.pressed and touch.index == _finger:
		_lift()
	var drag := event as InputEventScreenDrag
	if drag != null and drag.index == _finger:
		# A browser's `relative` belongs to another finger when several move at once.
		var by: Vector2 = drag.position - _last
		_last = drag.position
		dragged.emit(by)


func _exit_tree() -> void:
	_lift()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_lift()


func _lift() -> void:
	if _finger != NO_FINGER:
		_finger = NO_FINGER
		lifted.emit()
