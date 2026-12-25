# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The readouts beside the audio and gameplay sliders: a held value in, the words a player reads out.

const LeanSettings = preload("res://scripts/domain/movement/lean_settings.gd")
const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")


static func decibel(value: Variant) -> String:
	return "%d dB" % int(float(value))


static func recoil(held: Variant) -> String:
	var value := float(held)
	if value <= 0.0:
		return "Off"
	return "%.1fx%s" % [value, "  (original animation)" if is_equal_approx(value, 1.0) else ""]


static func recovery(held: Variant) -> String:
	var value := float(held)
	if is_equal_approx(value, 1.0):
		return "1.00x  (original animation)"
	return "%.2fx  (%s)" % [value, "slower" if value < 1.0 else "faster"]


## How far past a corner the eye reaches, and how much of the hit box's half-width is left.
## `units_for` turns degrees of bend into eye travel in source units.
static func lean(held: Variant, units_for: Callable) -> String:
	var degrees := float(held)
	if degrees <= 0.0:
		return "Off  ·  no lean"
	var units: float = units_for.call(degrees)
	return "%d°  ·  eye %.1f u (%d cm) past a corner  ·  %.1f u of box to spare" % [
		int(roundf(degrees)), units,
		int(roundf(units * MovementProfile.METRES_PER_LEGACY_UNIT * 100.0)),
		LeanSettings.MAX_DISTANCE_UNITS - units,
	]
