# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_view.c:634-765 (CG_ZoomDown_f/CG_ZoomUp_f and CG_CalcFov),
# code/cgame/cg_draw.c:2690-2721 (the drawn scope), code/cgame/cg_weapons.c:1735-1775
# (the rifle's move to the eye). Copyright (C) 1999-2005 Id Software, Inc.;
# Copyright (C) 2000-2003 Iron Claw Interactive; Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## What looking through the Sharps scope does to the picture: the field of view, the mouse,
## the drawn scope's two rectangles and the rifle's slide to the eye.

## cg_view.c:706: a fixed 22.5 degrees in place of cg_zoomFov, snapped on and off with no
## interpolation (`cg.zoomTime = -1`).
const ZOOM_FOV_X_DEGREES: float = 22.5
## bg_public.h:57. Both the eye's move and the rifle's slide take this long.
const SCOPE_TIME_MS: int = 400
## cg_view.c:762 -- the mouse is slowed by the drawn field of view against this,
## which is the vertical field of a default 90-degree 4:3 screen.
const SENSITIVITY_REFERENCE_FOV_Y: float = 75.0
## cg_draw.c:2699-2706 -- the scope picture fills the 640x480 virtual screen and
## its crosshair sits in a square inset 118 across and 38 down.
const VIRTUAL_WIDTH: float = 640.0
const VIRTUAL_HEIGHT: float = 480.0
const CROSSHAIR_INSET_X: float = 118.0
const CROSSHAIR_INSET_Y: float = 38.0


## CG_CalcFov's own conversion: the horizontal field across the drawn width gives
## the vertical field, which is what a Godot camera is set in.
static func fov_y_degrees(viewport: Vector2, fov_x_degrees: float = ZOOM_FOV_X_DEGREES) -> float:
	if viewport.x <= 0.0 or viewport.y <= 0.0:
		return fov_x_degrees
	var half_x: float = deg_to_rad(clampf(fov_x_degrees, 1.0, 160.0)) * 0.5
	return rad_to_deg(atan2(viewport.y, viewport.x / tan(half_x))) * 2.0


## cg.zoomSensitivity. One while the eye is off the glass; through the glass the
## mouse turns the player by as much less as the picture is narrower.
static func sensitivity(fov_y_degrees: float) -> float:
	if not is_finite(fov_y_degrees) or fov_y_degrees <= 0.0:
		return 1.0
	return fov_y_degrees / SENSITIVITY_REFERENCE_FOV_Y


## The largest centred 4:3 rectangle that fits; the overlay fills the rest black.
## Deviation: the original stretches the picture over the whole screen (cg_draw.c:2695-2700),
## making its hole an ellipse off 4:3.
static func scope_rect(viewport: Vector2) -> Rect2:
	var size := viewport
	if viewport.x * VIRTUAL_HEIGHT > viewport.y * VIRTUAL_WIDTH:
		size.x = viewport.y * VIRTUAL_WIDTH / VIRTUAL_HEIGHT
	else:
		size.y = viewport.x * VIRTUAL_HEIGHT / VIRTUAL_WIDTH
	return Rect2((viewport - size) * 0.5, size)


## Deviation: the original scales each axis separately (`CG_AdjustFrom640`,
## cg_drawtools.c:35-47), stretching the crosshair off 4:3. This square is the source's
## 118-by-38 inset of `scope_rect`, so it stays in the scope's hole.
static func crosshair_rect(viewport: Vector2) -> Rect2:
	var inset := Vector2(
		viewport.x * CROSSHAIR_INSET_X / VIRTUAL_WIDTH,
		viewport.y * CROSSHAIR_INSET_Y / VIRTUAL_HEIGHT)
	var side: float = minf(viewport.x - inset.x * 2.0, viewport.y - inset.y * 2.0)
	return Rect2((viewport - Vector2(side, side)) * 0.5, Vector2(side, side))


## How far from `tag_eye` toward the eye the rifle is drawn, `elapsed_ms` into a change
## (cg_weapons.c:1741-1761). Outside a change it is 0, as in the original the moment the
## change ends.
static func slide_factor(transition: String, elapsed_ms: int) -> float:
	if transition != "raising" and transition != "lowering":
		return 0.0
	var fraction: float = clampf(float(elapsed_ms) / float(SCOPE_TIME_MS), 0.0, 1.0)
	if transition == "lowering":
		var left: float = 1.0 - fraction
		return left * left
	return sqrt(fraction)
