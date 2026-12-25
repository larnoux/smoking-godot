# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_draw.c:2183-2260 (CG_DrawEscapeIndicators, called at :4233),
# code/cgame/cg_ents.c:1493-1495 (ET_ESCAPE sets cg.escapePoint), code/game/g_trigger.c:139-157
# (SP_trigger_escape), code/cgame/cg_main.c:261,520,1885-1888, code/qcommon/q_math.c:432-469,652-670.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends RefCounted
## Point the carrier to the last authored escape volume even outside the PVS, unlike
## CG_DrawEscapeIndicators (cg_draw.c:2185-2259).

const Gametype = preload("res://scripts/domain/modes/gametype.gd")

const DESIGN_SIZE := Vector2(640.0, 480.0)
## `IND_SIZE` (`cg_draw.c:2184`): the long side of the arrow; the short side is half of it.
const IND_SIZE: float = 32.0

const EDGE_FORWARD: String = "forward"
const EDGE_LEFT: String = "left"
const EDGE_RIGHT: String = "right"
const EDGE_BACK: String = "back"

## `cgs.media.indicate_*` (`cg_main.c:1885-1888`). Drawn untinted: plain alpha blends drawn
## with `trap_R_SetColor(NULL)`.
const IMAGE_DIR: String = "gfx/misc"
const IMAGES: Dictionary = {
	EDGE_FORWARD: "indicator_fw",
	EDGE_LEFT: "indicator_lf",
	EDGE_RIGHT: "indicator_rt",
	EDGE_BACK: "indicator_bk",
}


## `AngleNormalize360` (`q_math.c:652-654`): quantised to 16 bits. `(int)` truncates toward
## zero and `& 65535` wraps a negative count, as GDScript's 64-bit `&` does.
static func normalize_360(angle: float) -> float:
	return (360.0 / 65536.0) * float(int(angle * (65536.0 / 360.0)) & 65535)


## `AngleNormalize180` (`q_math.c:664-670`): the range is (-180, 180], so 180 itself stays 180.
static func normalize_180(angle: float) -> float:
	var wrapped: float = normalize_360(angle)
	if wrapped > 180.0:
		wrapped -= 360.0
	return wrapped


## `vectoangles`' yaw (`q_math.c:432-469`), in [0, 360).
static func vector_yaw(dir: Vector3) -> float:
	if dir.y == 0.0 and dir.x == 0.0:
		return 0.0
	var yaw: float
	if dir.x != 0.0:
		yaw = rad_to_deg(atan2(dir.y, dir.x))
	elif dir.y > 0.0:
		yaw = 90.0
	else:
		yaw = 270.0
	if yaw < 0.0:
		yaw += 360.0
	return yaw


## Positive to the viewer's right (`cg_draw.c:2198-2209`). Source units, z up.
static func relative_angle(eye: Vector3, point: Vector3, view_yaw_degrees: float) -> float:
	var toward: float = normalize_180(vector_yaw(point - eye))
	return normalize_180(normalize_180(view_yaw_degrees) - toward)


## `MapEntityBody.to_godot` is `(x, y, z) -> (-x, z, y) / 32`, so Godot -Z faces source yaw -90.
static func source_yaw_of_godot_forward(forward: Vector3) -> float:
	return rad_to_deg(atan2(forward.z, -forward.x))


## The last volume wins: each `ET_ESCAPE` overwrites `cg.escapePoint` (`cg_ents.c:1494`).
static func pick_point(points: Array) -> Variant:
	if points.is_empty():
		return null
	return points[points.size() - 1]


## `cg_draw.c:2192-2195`.
static func shown(show_escape: bool, gametype: int, carries_bag: bool) -> bool:
	return show_escape and gametype == Gametype.GT_BR and carries_bag


## `{edge, image, rect}` on the 640x480 canvas (`cg_draw.c:2211-2245`). The source's bounds:
## forward [-45, 45], left [-135, -45), right (45, 135], else back. `rect` may hang half its
## width off the canvas at the ends of an edge.
static func layout(angle: float) -> Dictionary:
	var x: float
	var y: float
	var width: float
	var height: float
	var edge: String
	if angle >= -45.0 and angle <= 45.0:
		edge = EDGE_FORWARD
		y = 0.0
		x = (angle + 45.0) / 90.0 * DESIGN_SIZE.x - IND_SIZE / 2.0
		width = IND_SIZE
		height = IND_SIZE / 2.0
	elif angle >= -135.0 and angle < -45.0:
		edge = EDGE_LEFT
		x = 0.0
		y = (1.0 - (angle + 135.0) / 90.0) * DESIGN_SIZE.y - IND_SIZE / 2.0
		width = IND_SIZE / 2.0
		height = IND_SIZE
	elif angle > 45.0 and angle <= 135.0:
		edge = EDGE_RIGHT
		y = (angle - 45.0) / 90.0 * DESIGN_SIZE.y - IND_SIZE / 2.0
		width = IND_SIZE / 2.0
		height = IND_SIZE
		x = DESIGN_SIZE.x - width
	else:
		edge = EDGE_BACK
		if angle < 0.0:
			x = (1.0 - (angle + 180.0 + 45.0) / 90.0) * DESIGN_SIZE.x - IND_SIZE / 2.0
		else:
			x = (1.0 - (angle - 135.0) / 90.0) * DESIGN_SIZE.x - IND_SIZE / 2.0
		width = IND_SIZE
		height = IND_SIZE / 2.0
		y = DESIGN_SIZE.y - height
	return {"edge": edge, "image": str(IMAGES[edge]), "rect": Rect2(x, y, width, height)}


## `scale` is `min(w/640, h/480)`. Keeps proportions where the original stretches the canvas,
## but keeps the arrow pinned to the physical edge; at 640x480 it is the source's rect.
static func viewport_rect(placed: Dictionary, viewport_size: Vector2, scale: float) -> Rect2:
	var design: Rect2 = placed.rect
	var size: Vector2 = design.size * scale
	var centre: Vector2 = design.get_center()
	var position := Vector2(
		centre.x / DESIGN_SIZE.x * viewport_size.x - size.x * 0.5,
		centre.y / DESIGN_SIZE.y * viewport_size.y - size.y * 0.5)
	match str(placed.edge):
		EDGE_FORWARD:
			position.y = 0.0
		EDGE_LEFT:
			position.x = 0.0
		EDGE_RIGHT:
			position.x = viewport_size.x - size.x
		EDGE_BACK:
			position.y = viewport_size.y - size.y
	return Rect2(position, size)
