# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_weapons.c:1329-1395 CG_MachinegunSpinAngle (SMOKINGUNS branch).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The Gatling's barrel and crank angle over time, one per drawn gun, as the
## source's client computes it. Presentation only: nothing in the game reads it.
##
## Firing, the barrels turn at SPIN_SPEED degrees a millisecond from the first frame
## (no spin-up). Released, they coast for COAST_TIME by the source's formula, which
## peaks 325 ms in and settles about 30 degrees back: the barrels rock back as they
## stop. That is the source's arithmetic, kept as it is.

const SPIN_SPEED: float = 0.3
const COAST_TIME: int = 500

## pe.barrelAngle, degrees, where the current spin or coast started.
var barrel_angle: float = 0.0
## pe.barrelTime, on this object's clock. It starts a full coast in the past, as
## the source's zero does: a gun first drawn is at rest and silent.
var barrel_time_ms: int = -COAST_TIME
var spinning: bool = false
var clock_ms: int = 0
## Degrees.
var angle: float = 0.0
## Whether the source would add sfx_gatling_loop this frame: turning or coasting.
var audible: bool = false


## Returns degrees.
func advance(elapsed_ms: int, firing: bool) -> float:
	clock_ms += maxi(0, elapsed_ms)
	var delta: int = clock_ms - barrel_time_ms
	if spinning:
		angle = barrel_angle + float(delta) * SPIN_SPEED
		audible = true
	else:
		if delta > COAST_TIME:
			delta = COAST_TIME
		var speed: float = 0.5 * (SPIN_SPEED + float(COAST_TIME - delta) / float(COAST_TIME))
		audible = COAST_TIME - delta != 0
		angle = barrel_angle + float(delta) * speed
	if spinning == (not firing):
		barrel_time_ms = clock_ms
		barrel_angle = fposmod(angle, 360.0)
		spinning = firing
	return angle


func reset() -> void:
	barrel_angle = 0.0
	barrel_time_ms = -COAST_TIME
	spinning = false
	clock_ms = 0
	angle = 0.0
	audible = false
