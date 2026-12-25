# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/touch/touch_finger.gd"
## Where a drag turns the view, from anywhere in here. The ring shows the room there is and then stands
## where the finger came down; a finger held past its side asks for more turning.

const TouchButton = preload("res://scripts/presentation/touch/touch_button.gd")
const RING := Color(TouchButton.LINE, 0.35)
const TIP := Color(TouchButton.LINE, 0.25)
const LABEL := "Look"
const LABEL_SHARE := 0.13

var _rest := Vector2.ZERO
var _start := Vector2.ZERO
var _radius: float = 0.0


func _init() -> void:
	pressed.connect(func() -> void:
		_start = _last
		queue_redraw())
	lifted.connect(queue_redraw)
	dragged.connect(func(_by: Vector2) -> void: queue_redraw())


func place(rest: Vector2, diameter: float) -> void:
	_rest = rest
	_radius = diameter * 0.5
	queue_redraw()


## How far the finger is past the side of the ring, in the viewport's units; negative to the left.
func past_ring() -> float:
	var across: float = _last.x - _start.x
	return 0.0 if _finger == NO_FINGER else signf(across) * maxf(absf(across) - _radius, 0.0)


func _draw() -> void:
	var held: bool = _finger != NO_FINGER
	var middle: Vector2 = _start if held else _rest
	draw_circle(middle, _radius, RING if past_ring() == 0.0 else TouchButton.LINE, false, TouchButton.LINE_WIDTH, true)
	if held:
		draw_circle(middle + (_last - _start).limit_length(_radius), _radius * 0.4, TIP)
		return
	var font: Font = ThemeDB.fallback_font
	var font_size := int(_radius * 2.0 * LABEL_SHARE)
	draw_string(font, middle + Vector2(-_radius, font.get_ascent(font_size) * 0.5), LABEL, HORIZONTAL_ALIGNMENT_CENTER, _radius * 2.0, font_size, RING)
