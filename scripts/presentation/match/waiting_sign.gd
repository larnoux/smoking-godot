# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## A revolver's cylinder with its rounds lit in turn: something is still being waited for.

const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const DIAMETER := 72.0
const CHAMBERS := 6
const TURN_MS := 1200.0


func _init() -> void:
	name = "WaitingSign"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2.ONE * UiScale.space(DIAMETER)


func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	var middle: Vector2 = size * 0.5
	var radius: float = custom_minimum_size.y * 0.5
	draw_circle(middle, radius * 0.96, MenuLook.RAISED, false, radius * 0.08, true)
	var lit: float = fmod(Time.get_ticks_msec() / TURN_MS, 1.0) * CHAMBERS
	for chamber: int in CHAMBERS:
		var behind: float = fposmod(lit - chamber, CHAMBERS) / CHAMBERS
		draw_circle(middle + Vector2.UP.rotated(TAU * chamber / CHAMBERS) * radius * 0.58, radius * 0.2,
			MenuLook.ACCENT.lerp(MenuLook.RAISED, behind), true, -1.0, true)
