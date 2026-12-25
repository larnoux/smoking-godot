# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed adaptation of Smokin' Guns v1.1 HUD drawing at revision
# 633725a6276cf2ab1be878d37fde0c953e79668a: code/cgame/cg_draw.c:2570,2631-2644,3413,3427-3435,
# code/cgame/cg_drawtools.c:354, code/cgame/cg_main.c:371.
# Original notices: Copyright (C) 1999-2005 Id Software, Inc.;
# Copyright (C) 2000-2003 Iron Claw Interactive;
# Copyright (C) 2005-2010 Smokin' Guns.
# Distributed under GPL-2.0-or-later, WITHOUT ANY WARRANTY.
extends RefCounted
## Where and how the gold centre print and the "Waiting for players" line are placed on a
## 640x480 design canvas scaled by `scale_factor` and centred on the viewport.

## `cg_centertime` is "2" under SMOKINGUNS (`cg_main.c:371`), where Quake's default is 3.
const CENTER_PRINT_MS := 2000
## `CG_FadeColor` (`cg_drawtools.c:354`): full alpha until `FADE_TIME` is left.
const CENTER_PRINT_FADE_MS := 200
## `cg_draw.c:2644`: centred in x, 160 down the canvas, width `strlen * 20 * scale`.
const CENTER_PRINT_DESIGN_Y := 160.0
const CENTER_PRINT_CHAR_WIDTH := 20.0
## `cg_draw.c:2631-2641`: 1.25 for 50 ms, then linearly to 0.75 over 150 ms, and stays.
const CENTER_PRINT_FIRST_MS := 50
const CENTER_PRINT_SCALE_MS := 150
const CENTER_PRINT_SCALE_BIG := 1.25
const CENTER_PRINT_SCALE_SMALL := 0.75
## `cg_draw.c:2570`'s `color2`; the fade only moves its alpha.
const CENTER_PRINT_COLOR := Color(0.85, 0.69, 0.04)
## `CG_DrawWarmup`'s "Waiting for players" (`cg_draw.c:3413,3427-3435`), same gold, never fades.
const WAITING_DESIGN_Y := 24.0
const WAITING_SCALE := 0.75


## `CG_DrawCenterString`'s SMOKINGUNS branch.
static func center_print(text: String, age: int, viewport_size: Vector2, scale_factor: float) -> Dictionary:
	# `if ( !cg.centerPrintTime ) return;` and `CG_FadeColor`'s own `t >= totalMsec`.
	var visible: bool = not text.is_empty() and age >= 0 and age < CENTER_PRINT_MS
	var print_scale: float = scale_at(age)
	var alpha: float = 1.0
	if CENTER_PRINT_MS - age < CENTER_PRINT_FADE_MS:
		alpha = float(CENTER_PRINT_MS - age) / float(CENTER_PRINT_FADE_MS)
	var width: float = float(text.length()) * CENTER_PRINT_CHAR_WIDTH * print_scale
	# Placed off the viewport's centre, as the crosshair is.
	var origin := Vector2(
		viewport_size.x * 0.5 - width * 0.5 * scale_factor,
		viewport_size.y * 0.5 - (240.0 - CENTER_PRINT_DESIGN_Y) * scale_factor
	)
	return {
		"visible": visible,
		"text": text if visible else "",
		"age_ms": age,
		"scale": print_scale,
		"alpha": alpha if visible else 0.0,
		"design_width": width,
		"rect": Rect2(origin, Vector2(width, CENTER_PRINT_CHAR_WIDTH * print_scale) * scale_factor),
	}


static func waiting(text: String, viewport_size: Vector2, scale_factor: float) -> Dictionary:
	var width: float = float(text.length()) * CENTER_PRINT_CHAR_WIDTH * WAITING_SCALE
	var origin := Vector2(viewport_size.x * 0.5 - width * 0.5 * scale_factor, WAITING_DESIGN_Y * scale_factor)
	return {
		"visible": not text.is_empty(),
		"text": text,
		"rect": Rect2(origin, Vector2(width, CENTER_PRINT_CHAR_WIDTH * WAITING_SCALE) * scale_factor),
	}


static func scale_at(age: int) -> float:
	if age < CENTER_PRINT_FIRST_MS:
		return CENTER_PRINT_SCALE_BIG
	if age < CENTER_PRINT_FIRST_MS + CENTER_PRINT_SCALE_MS:
		var factor: float = float(age - CENTER_PRINT_FIRST_MS) / float(CENTER_PRINT_SCALE_MS)
		return CENTER_PRINT_SCALE_BIG - factor * 0.5
	return CENTER_PRINT_SCALE_SMALL
