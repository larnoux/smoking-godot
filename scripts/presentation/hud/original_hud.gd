# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed adaptation of Smokin' Guns v1.1 HUD drawing at revision
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GPL-2.0-or-later, WITHOUT ANY WARRANTY.
class_name OriginalHud
extends Control
## Read ui/hud.menu rectangles and restricted art at runtime. Use CG_DrawField and
## CG_DrawMoneyField (cg_draw.c), CG_DrawHoldables and CG_DrawAmmoWeapon1/2 (cg_newdraw.c)
## and CG_DrawWeaponSelect sprites (cg_weapons.c) for the observer HUD.

const DESIGN_SIZE := Vector2(640.0, 480.0)
const STATUSBAR_SIZE := Vector2(286.0, 62.0)
const AMMO_FRAME_SIZE := Vector2(100.0, 56.0)
const STATUSBAR_DESIGN_RECT := Rect2(177.0, 418.0, 286.0, 62.0)
const AMMO_RIGHT_DESIGN_RECT := Rect2(540.0, 424.0, 100.0, 56.0)
const AMMO_LEFT_DESIGN_RECT := Rect2(0.0, 424.0, 100.0, 56.0)
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const WeaponRegistry = preload("res://scripts/domain/weapons/weapon_registry.gd")
const EscapeIndicator = preload("res://scripts/presentation/hud/escape_indicator.gd")
const CenterPrintLayout = preload("res://scripts/presentation/hud/center_print_layout.gd")
const CENTER_PRINT_MS := CenterPrintLayout.CENTER_PRINT_MS
const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const RESTRICTED_HUD_ROOT := "res://assets/_restricted_upstream/sg_pak0/hud"

const LARGE_DIGIT_SIZE := Vector2(20.0, 30.0)
const MONEY_DIGIT_SIZE := Vector2(10.0, 14.0)
const MONEY_DIGIT_ADVANCE := 12.0
const LOADED_ROUND_HEIGHT := 13.0
const LOADED_ROUND_ADVANCE := 15.0
const CROSSHAIR_DESIGN_SIZE := Vector2(24.0, 24.0)

# Everything Duel-only below is off unless the status carries its values.

## `cg_newdraw.c:1716,1740-1800`: Duel replaces the equipment row with one star per
## `STAT_WINS`, at hard `x = 320 + 14` (the row's own x) but `y = 480 - 34`: eight pixels
## below the row's y of 438 (`ui/hud.menu:29,75`).
const STAR_DESIGN_OFFSET := Vector2(157.0, 28.0)
## `MEDAL_SIZE` (`cg_newdraw.c:1720`): both the drawn size and the advance.
const STAR_DESIGN_SIZE := 19.0

## `CG_DrawSpectator` (`cg_draw.c:3035-3064`): three `CG_DrawSmallString` lines, white, `y` the
## baseline. The FIRE2 line needs `spectator_previous`, which no host sets in Duel (its second
## line is about map parts); the JUMP line is drawn only while following (`PMF_FOLLOW`).
## SPECTATOR_FONT_SIZE approximates 0.3 of the 48 point UI font, whose metrics are not loaded.
const SPECTATOR_LINE_X := 5.0
const SPECTATOR_FONT_SIZE := 14.0
const SPECTATOR_NEXT_TEXT := "Press \"FIRE\" to change to the next player"
const SPECTATOR_NEXT_DESIGN_Y := 445.0
const SPECTATOR_PREVIOUS_TEXT := "Press \"FIRE2\" to change to the previous player"
const SPECTATOR_PREVIOUS_DESIGN_Y := 460.0
const SPECTATOR_JUMP_TEXT := "Press \"JUMP\" to get to the free spectator mode"
const SPECTATOR_JUMP_DESIGN_Y := 475.0
## `CG_DrawFollow`'s non-chasecam branch (`cg_draw.c:3316-3324`). The name is `CG_Text_Paint`
## scale 0.5 with a 1 px shadow; its size is approximate, like SPECTATOR_FONT_SIZE.
const FOLLOWING_TEXT := "Following"
const FOLLOWING_DESIGN_Y := 340.0
const FOLLOWING_CHAR_SIZE := 10.0
const FOLLOWING_NAME_DESIGN_Y := 375.0
const FOLLOWING_NAME_FONT_SIZE := 24.0
## The Duel winner's line (`cg_draw.c:3066-3074`): `SF_DU_WON` and not watching, shadowed,
## at SPECTATOR_FONT_SIZE. Steady while the status carries `duel_watch_prompt`; no bang.
const DUEL_WATCH_TEXT := "Press \"FIRE\" to watch the remaining duels"
const DUEL_WATCH_DESIGN_Y := 320.0
const DUEL_WATCH_COLOR := Color(1.0, 0.75, 0.15)

## The escape arrow when its art is missing. The caller has already applied the source's
## conditions (`cg_showescape`, `GT_BR`, `PW_GOLD`).
const ESCAPE_FALLBACK_COLOR := Color(0.95, 0.82, 0.35, 0.95)

## `models/misc/medal.md3`'s skin (`cg_main.c:1872`), drawn flat: this 2D canvas has no
## model path. The newest star's grow/shrink animation (`cg_newdraw.c:1743-1795`) is not
## reproduced; the status carries no per-star medal clock.
const MEDAL_SKIN_RELATIVE_PATH := "models/misc/medal.tga"

## Legacy ids from saved loadouts and source assets that the registry does not carry.
const EXTRA_SPELLINGS := {
	"rem58": "remington",
	"winch66": "winchester66",
	"remington12": "remington_gauge",
}

static var _weapon_aliases: Dictionary = {}

## The round `CG_DrawAmmoWeapon1` draws per clip weapon (`cg_newdraw.c:1830-1850`); its groups
## are exactly the registry's ammo families. No family (knife, thrown weapons) means no row.
const AMMO_GLYPHS := {
	"bullets": {"kind": "bullet", "width": 43.0},
	"cartridges": {"kind": "cart", "width": 54.0},
	"shells": {"kind": "shell", "width": 42.0},
	"sharps": {"kind": "sharps", "width": 69.0},
	"gatling": {"kind": "sharps", "width": 69.0},
}

## `hud_icon` -> its round.
static var AMMO_PRESENTATION: Dictionary = _ammo_presentation()

var _status: Dictionary = {}
var _textures: Dictionary = {}
var _asset_failures: PackedStringArray = []
var _assets_loaded: bool = false
@export var asset_root: String = RESTRICTED_HUD_ROOT


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _ready() -> void:
	_ensure_assets()
	resized.connect(queue_redraw)
	queue_redraw()


func update_status(status: Dictionary) -> void:
	# `target_health` and `target_alive` never fall back to the player's own health.
	_status = status.duplicate(true)
	_ensure_assets()
	queue_redraw()


func get_presentation_snapshot() -> Dictionary:
	var layout := _layout()
	var weapon_id := _weapon_id(_status)
	var ammo_style: Dictionary = AMMO_PRESENTATION.get(weapon_id, {})
	var equipment := _equipment_ids()
	var health_visible := _status.has("player_health")
	var ammo_visible := _status.has("ammo_loaded") or _status.has("ammo_reserve")
	var reserve_visible := _status.has("ammo_reserve")
	var loaded_visible := _status.has("ammo_loaded") and not ammo_style.is_empty()
	var loaded := maxi(0, int(_status.get("ammo_loaded", 0)))
	var reserve := int(_status.get("ammo_reserve", 0))
	var field := _ammo_field(weapon_id)
	return {
		"canvas_size": DESIGN_SIZE,
		"viewport_size": layout.viewport_size,
		"scale": layout.scale,
		"scaling_policy": "uniform min(viewport/640x480); bottom anchored; status centered; ammo pinned to physical left/right edges",
		"statusbar_rect": layout.statusbar_rect,
		"ammo_right_rect": layout.ammo_right_rect,
		"ammo_left_rect": layout.ammo_left_rect,
		"crosshair_rect": layout.crosshair_rect,
		"asset_mode": "restricted_original" if _has_core_art() else "labeled_fallback",
		"asset_failures": Array(_asset_failures),
		"health": {
			"visible": health_visible,
			"value": maxi(0, int(_status.get("player_health", 0))) if health_visible else null,
			"text": str(maxi(0, int(_status.get("player_health", 0)))) if health_visible else "",
		},
		"money": _field_snapshot("money"),
		"score1": _field_snapshot("score1"),
		"score2": _field_snapshot("score2"),
		"ammo": {
			"visible": ammo_visible,
			"weapon_id": weapon_id,
			"loaded_visible": loaded_visible,
			"loaded": loaded if _status.has("ammo_loaded") else null,
			"bullet_count": _visible_round_count(loaded, layout.ammo_right_rect, float(layout.scale)) if loaded_visible else 0,
			"bullet_kind": str(ammo_style.get("kind", "none")),
			"field_visible": bool(field.visible),
			"field_value": field.value,
			"field_text": str(field.text),
			"field_source": str(field.source),
			"reserve_visible": reserve_visible,
			"reserve": reserve if reserve_visible else null,
			"reserve_text": str(clampi(reserve, -9, 99)) if reserve_visible else "",
			"reloading": bool(_status.get("reloading", false)),
			"reload_progress": clampf(float(_status.get("reload_progress", 0.0)), 0.0, 1.0),
			"gatling_reserve_unit": "whole_clips" if weapon_id == "gatling" else "shared_ammo_units",
		},
		"equipment": equipment,
		"stars": _stars_snapshot(layout.statusbar_rect, float(layout.scale)),
		"center_print": _center_print_snapshot(layout.viewport_size, float(layout.scale)),
		"waiting": _waiting_snapshot(layout.viewport_size, float(layout.scale)),
		"escape": _escape_snapshot(layout.viewport_size, float(layout.scale)),
		"spectator": _spectator_snapshot(layout.viewport_size, float(layout.scale)),
		"duel_watch": _duel_watch_snapshot(layout.viewport_size, float(layout.scale)),
		"watching": _is_watching(),
		"status_bar_visible": not _is_watching(),
		"crosshair_visible": bool(_status.get("crosshair_visible", true)) and not _is_watching(),
		"crosshair_alpha": _crosshair_alpha(),
		"crosshair_friend": bool(_status.get("crosshair_friend", false)) and not _crosshair_faded(),
		"target_state_ignored": _status.has("target_health") or _status.has("target_alive"),
	}


func _draw() -> void:
	_ensure_assets()
	var layout := _layout()
	var scale_factor: float = layout.scale
	var statusbar_rect: Rect2 = layout.statusbar_rect
	var ammo_rect: Rect2 = layout.ammo_right_rect

	if _is_watching():
		_draw_center_print(layout.viewport_size, scale_factor)
		_draw_waiting(layout.viewport_size, scale_factor)
		_draw_spectator(layout.viewport_size, scale_factor)
		return

	_draw_texture_or_panel("main", statusbar_rect,Color(0.16, 0.11, 0.07, 0.86), "ORIGINAL HUD ART UNAVAILABLE")
	_draw_status_fields(statusbar_rect, scale_factor)

	if _status.has("ammo_loaded") or _status.has("ammo_reserve"):
		_draw_texture_or_panel("ammo_r", ammo_rect, Color(0.16, 0.11, 0.07, 0.86), "AMMO")
		var ammo_field := _ammo_field(_weapon_id(_status))
		if bool(ammo_field.visible):
			_draw_large_field(
				ammo_rect.position + Vector2(31.0, 16.0) * scale_factor,
				2,
				int(ammo_field.value),
				scale_factor
			)
		_draw_loaded_rounds(ammo_rect, scale_factor, _weapon_id(_status), int(_status.get("ammo_loaded", 0)), false)

	if _has_secondary_ammo():
		var left_rect: Rect2 = layout.ammo_left_rect
		_draw_texture_or_panel("ammo_l", left_rect, Color(0.16, 0.11, 0.07, 0.86), "AMMO 2")
		if _status.has("ammo_reserve_secondary"):
			_draw_large_field(
				left_rect.position + Vector2(28.0, 16.0) * scale_factor,
				2,
				int(_status.ammo_reserve_secondary),
				scale_factor
			)
		_draw_loaded_rounds(left_rect, scale_factor, _secondary_weapon_id(), int(_status.get("ammo_loaded_secondary", 0)), true)

	if bool(_status.get("crosshair_visible", true)):
		# v1.1 registers a..d and defaults cg_drawCrosshair to 2: crosshairc.
		var crosshair_rect: Rect2 = layout.crosshair_rect
		# Duel intro fade: white at the fade alpha (cg_draw.c:2749-2757).
		var crosshair_tint := Color(1.0, 1.0, 1.0, _crosshair_alpha())
		if _textures.has("crosshairc"):
			draw_texture_rect(_textures["crosshairc"] as Texture2D, crosshair_rect, false, crosshair_tint)
		else:
			_draw_fallback_crosshair(crosshair_rect, crosshair_tint.a)
		# The red friend overlay is the source's `else if` to the Duel fade, so the fade
		# window shows no warning at all: reproduced, not tidied.
		if bool(_status.get("crosshair_friend", false)) and not _crosshair_faded():
			if _textures.has("crosshair_friend"):
				draw_texture_rect(_textures["crosshair_friend"] as Texture2D, crosshair_rect, false, Color.RED)
			else:
				draw_arc(crosshair_rect.get_center(), crosshair_rect.size.x * 0.45, 0.0, TAU, 32, Color.RED, 1.5)

	_draw_center_print(layout.viewport_size, scale_factor)
	_draw_waiting(layout.viewport_size, scale_factor)
	_draw_duel_watch(layout.viewport_size, scale_factor)
	_draw_escape(layout.viewport_size, scale_factor)


func _draw_status_fields(statusbar_rect: Rect2, scale_factor: float) -> void:
	if _status.has("money"):
		var money_color := Color(1.0, 0.75, 0.0, 0.8) if bool(_status.get("can_buy", false)) else Color(1.0, 1.0, 1.0, 0.6)
		_draw_money_field(statusbar_rect.position + Vector2(88.0, 3.0) * scale_factor, 4, int(_status.money), scale_factor, money_color)
	if _status.has("score1"):
		_draw_money_field(statusbar_rect.position + Vector2(148.0, 3.0) * scale_factor, 2, int(_status.score1), scale_factor)
	if _status.has("score2"):
		_draw_money_field(statusbar_rect.position + Vector2(186.0, 3.0) * scale_factor, 2, int(_status.score2), scale_factor)
	if _status.has("player_health"):
		_draw_large_field(statusbar_rect.position + Vector2(80.0, 22.0) * scale_factor, 3, maxi(0, int(_status.player_health)), scale_factor)
	_draw_equipment(statusbar_rect.position + Vector2(157.0, 20.0) * scale_factor, scale_factor)
	_draw_stars(statusbar_rect, scale_factor)


func _draw_large_field(position: Vector2, width: int, raw_value: int, scale_factor: float) -> void:
	var value := _clamp_field(raw_value, width)
	var text := str(value)
	var x := position.x + (2.0 + LARGE_DIGIT_SIZE.x * float(width - text.length())) * scale_factor
	for character: String in text:
		var key := "minus" if character == "-" else character
		var rect := Rect2(Vector2(x, position.y), LARGE_DIGIT_SIZE * scale_factor)
		_draw_digit_or_text(key, character, rect, maxi(8, int(24.0 * scale_factor)))
		x += LARGE_DIGIT_SIZE.x * scale_factor


func _draw_money_field(position: Vector2, width: int, raw_value: int, scale_factor: float, color: Color = Color(1.0, 1.0, 1.0, 0.6)) -> void:
	var value := _clamp_field(raw_value, width)
	var text := str(value)
	var x := position.x + (2.0 + MONEY_DIGIT_SIZE.x * float(width - text.length())) * scale_factor
	for character: String in text:
		var key := "moneyminus" if character == "-" else "money" + character
		var rect := Rect2(Vector2(x, position.y), MONEY_DIGIT_SIZE * scale_factor)
		_draw_digit_or_text(key, character, rect, maxi(8, int(12.0 * scale_factor)), color)
		x += MONEY_DIGIT_ADVANCE * scale_factor


func _draw_digit_or_text(key: String, text: String, rect: Rect2, font_size: int, color: Color = Color.WHITE) -> void:
	if _textures.has(key):
		draw_texture_rect(_textures[key] as Texture2D, rect, false, color)
		return
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(0.0, rect.size.y * 0.84), text, HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, font_size, color)


func _draw_equipment(position: Vector2, scale_factor: float) -> void:
	var x := position.x
	for equipment_id: String in _equipment_ids():
		var rect := Rect2(Vector2(x, position.y), Vector2(32.0, 32.0) * scale_factor)
		draw_rect(rect, Color(0.0, 0.0, 0.0, 0.1))
		if _textures.has(equipment_id):
			draw_texture_rect(_textures[equipment_id] as Texture2D, rect, false)
		else:
			draw_string(ThemeDB.fallback_font, rect.position + Vector2(2.0, rect.size.y * 0.65), equipment_id.left(1).to_upper(), HORIZONTAL_ALIGNMENT_CENTER, rect.size.x - 4.0, maxi(8, int(15.0 * scale_factor)), Color.WHITE)
		x += 32.0 * scale_factor


func _draw_stars(statusbar_rect: Rect2, scale_factor: float) -> void:
	if not _is_duel():
		return
	for rect: Rect2 in _star_rects(statusbar_rect, scale_factor):
		if _textures.has("medal"):
			draw_texture_rect(_textures["medal"] as Texture2D, rect, false)
		else:
			_draw_fallback_star(rect)


func _star_rects(statusbar_rect: Rect2, scale_factor: float) -> Array[Rect2]:
	var rects: Array[Rect2] = []
	var count: int = maxi(0, int(_status.get("duel_stars", 0)))
	var size := Vector2(STAR_DESIGN_SIZE, STAR_DESIGN_SIZE) * scale_factor
	var origin: Vector2 = statusbar_rect.position + STAR_DESIGN_OFFSET * scale_factor
	for index: int in count:
		rects.append(Rect2(origin + Vector2(STAR_DESIGN_SIZE * float(index) * scale_factor, 0.0), size))
	return rects


## A placeholder that keeps the row countable, not a likeness of the medal.
func _draw_fallback_star(rect: Rect2) -> void:
	var centre := rect.get_center()
	var outer: float = rect.size.x * 0.5
	var points := PackedVector2Array()
	for step: int in 10:
		var radius: float = outer if step % 2 == 0 else outer * 0.42
		var angle: float = -PI * 0.5 + float(step) * PI / 5.0
		points.append(centre + Vector2(cos(angle), sin(angle)) * radius)
	draw_colored_polygon(points, Color(0.95, 0.82, 0.35, 0.95))


func _center_print_snapshot(viewport_size: Vector2, scale_factor: float) -> Dictionary:
	return CenterPrintLayout.center_print(str(_status.get("center_print", "")), int(_status.get("center_print_age_ms", 0)), viewport_size, scale_factor)


func _waiting_snapshot(viewport_size: Vector2, scale_factor: float) -> Dictionary:
	return CenterPrintLayout.waiting(str(_status.get("waiting_text", "")), viewport_size, scale_factor)


func _draw_waiting(viewport_size: Vector2, scale_factor: float) -> void:
	var snapshot: Dictionary = _waiting_snapshot(viewport_size, scale_factor)
	if not bool(snapshot.visible):
		return
	var rect: Rect2 = snapshot.rect
	var font_size: int = maxi(8, int(CenterPrintLayout.CENTER_PRINT_CHAR_WIDTH * CenterPrintLayout.WAITING_SCALE * scale_factor))
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(0.0, rect.size.y), str(snapshot.text), HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, font_size, CenterPrintLayout.CENTER_PRINT_COLOR)


## A watcher gets no crosshair or status bar (`cg_draw.c:2683`, `:4213-4233`). In the original a
## follow draws the followed player's bar (`g_active.c:1911-1925`); this HUD is not handed that
## player's state, so a follow hides the bar too.
func _is_watching() -> bool:
	return bool(_status.get("spectating", false))


func _spectator_snapshot(viewport_size: Vector2, scale_factor: float) -> Dictionary:
	var lines: Array[Dictionary] = []
	if _is_watching() and bool(_status.get("spectator_prompt", false)):
		var rows: Array[Array] = [[SPECTATOR_NEXT_TEXT, SPECTATOR_NEXT_DESIGN_Y]]
		if bool(_status.get("spectator_previous", false)):
			rows.append([SPECTATOR_PREVIOUS_TEXT, SPECTATOR_PREVIOUS_DESIGN_Y])
		if bool(_status.get("spectator_following", false)):
			rows.append([SPECTATOR_JUMP_TEXT, SPECTATOR_JUMP_DESIGN_Y])
		for row: Array in rows:
			lines.append({
				"text": str(row[0]),
				"design_y": float(row[1]),
				"baseline": Vector2(SPECTATOR_LINE_X, float(row[1])) * scale_factor,
			})
	var following: bool = _is_watching() and bool(_status.get("spectator_following", false))
	var name_text: String = str(_status.get("spectator_follow_name", "")) if following else ""
	var label_width: float = FOLLOWING_CHAR_SIZE * float(FOLLOWING_TEXT.length())
	var label_rect := Rect2(
		Vector2(viewport_size.x * 0.5 - label_width * 0.5 * scale_factor, FOLLOWING_DESIGN_Y * scale_factor),
		Vector2(label_width, FOLLOWING_CHAR_SIZE) * scale_factor
	)
	return {
		"visible": not lines.is_empty() or following,
		"lines": lines,
		"following": following,
		"following_label": FOLLOWING_TEXT if following else "",
		"following_label_rect": label_rect if following else Rect2(),
		"following_name": name_text,
		"following_name_baseline": Vector2(viewport_size.x * 0.5, FOLLOWING_NAME_DESIGN_Y * scale_factor),
	}


func _draw_spectator(viewport_size: Vector2, scale_factor: float) -> void:
	var snapshot: Dictionary = _spectator_snapshot(viewport_size, scale_factor)
	if not bool(snapshot.visible):
		return
	var font: Font = ThemeDB.fallback_font
	if bool(snapshot.following):
		var label_rect: Rect2 = snapshot.following_label_rect
		var label_size: int = maxi(8, int(FOLLOWING_CHAR_SIZE * scale_factor))
		draw_string(font, label_rect.position + Vector2(0.0, label_rect.size.y), str(snapshot.following_label), HORIZONTAL_ALIGNMENT_CENTER, label_rect.size.x, label_size, Color.WHITE)
		var name_text: String = str(snapshot.following_name)
		if not name_text.is_empty():
			var name_size: int = maxi(8, int(FOLLOWING_NAME_FONT_SIZE * scale_factor))
			var baseline: Vector2 = snapshot.following_name_baseline
			var half: float = font.get_string_size(name_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, name_size).x * 0.5
			var origin := Vector2(baseline.x - half, baseline.y)
			# `ITEM_TEXTSTYLE_SHADOWED`: a black copy one design pixel down and to the right.
			draw_string(font, origin + Vector2.ONE * scale_factor, name_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, name_size, Color.BLACK)
			draw_string(font, origin, name_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, name_size, Color.WHITE)
	var line_size: int = maxi(8, int(SPECTATOR_FONT_SIZE * scale_factor))
	for line: Dictionary in snapshot.lines:
		draw_string(font, line.baseline as Vector2, str(line.text), HORIZONTAL_ALIGNMENT_LEFT, -1.0, line_size, Color.WHITE)


## Exclusive with the spectator lines: `CG_DrawSpectator`'s `if` and `else if`.
func _duel_watch_snapshot(viewport_size: Vector2, scale_factor: float) -> Dictionary:
	var shown: bool = bool(_status.get("duel_watch_prompt", false)) and not _is_watching()
	return {
		"visible": shown,
		"text": DUEL_WATCH_TEXT if shown else "",
		"design_y": DUEL_WATCH_DESIGN_Y,
		"baseline": Vector2(viewport_size.x * 0.5, DUEL_WATCH_DESIGN_Y * scale_factor),
		"color": DUEL_WATCH_COLOR,
	}


func _draw_duel_watch(viewport_size: Vector2, scale_factor: float) -> void:
	var snapshot: Dictionary = _duel_watch_snapshot(viewport_size, scale_factor)
	if not bool(snapshot.visible):
		return
	var font: Font = ThemeDB.fallback_font
	var size: int = maxi(8, int(SPECTATOR_FONT_SIZE * scale_factor))
	var text: String = str(snapshot.text)
	var baseline: Vector2 = snapshot.baseline
	var origin := Vector2(baseline.x - font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size).x * 0.5, baseline.y)
	draw_string(font, origin + Vector2.ONE * scale_factor, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size, Color.BLACK)
	draw_string(font, origin, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size, snapshot.color as Color)


## `escape_angle` is in degrees, positive to the right.
func _escape_snapshot(viewport_size: Vector2, scale_factor: float) -> Dictionary:
	if not _status.has("escape_angle"):
		return {"visible": false, "angle": 0.0, "edge": "", "image": "", "design_rect": Rect2(), "rect": Rect2(), "art_mode": "none"}
	var angle: float = float(_status.escape_angle)
	var placed: Dictionary = EscapeIndicator.layout(angle)
	return {
		"visible": true,
		"angle": angle,
		"edge": placed.edge,
		"image": placed.image,
		"design_rect": placed.rect,
		"rect": EscapeIndicator.viewport_rect(placed, viewport_size, scale_factor),
		"art_mode": "restricted_original" if _textures.has(str(placed.image)) else "labeled_fallback",
	}


func _draw_escape(viewport_size: Vector2, scale_factor: float) -> void:
	var snapshot: Dictionary = _escape_snapshot(viewport_size, scale_factor)
	if not bool(snapshot.visible):
		return
	var rect: Rect2 = snapshot.rect
	if _textures.has(str(snapshot.image)):
		draw_texture_rect(_textures[str(snapshot.image)] as Texture2D, rect, false)
		return
	var points := PackedVector2Array()
	match str(snapshot.edge):
		EscapeIndicator.EDGE_FORWARD:
			points = PackedVector2Array([Vector2(rect.get_center().x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])
		EscapeIndicator.EDGE_BACK:
			points = PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), Vector2(rect.get_center().x, rect.end.y)])
		EscapeIndicator.EDGE_LEFT:
			points = PackedVector2Array([Vector2(rect.position.x, rect.get_center().y), Vector2(rect.end.x, rect.position.y), rect.end])
		_:
			points = PackedVector2Array([rect.position, Vector2(rect.end.x, rect.get_center().y), Vector2(rect.position.x, rect.end.y)])
	draw_colored_polygon(points, ESCAPE_FALLBACK_COLOR)


func _draw_center_print(viewport_size: Vector2, scale_factor: float) -> void:
	var snapshot: Dictionary = _center_print_snapshot(viewport_size, scale_factor)
	if not bool(snapshot.visible):
		return
	var rect: Rect2 = snapshot.rect
	var colour := CenterPrintLayout.CENTER_PRINT_COLOR
	colour.a = float(snapshot.alpha)
	var font_size: int = maxi(8, int(CenterPrintLayout.CENTER_PRINT_CHAR_WIDTH * float(snapshot.scale) * scale_factor))
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(0.0, rect.size.y), str(snapshot.text), HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, font_size, colour)


## Whether the Duel intro's crosshair fade owns the reticle's colour this frame.
func _crosshair_faded() -> bool:
	return _status.has("crosshair_alpha")


func _crosshair_alpha() -> float:
	# Not clamped to 1: the source's blend ends at 0.667, its numerator and denominator
	# differing by DU_CROSSHAIR_START.
	return maxf(0.0, float(_status.get("crosshair_alpha", 1.0)))


func _stars_snapshot(statusbar_rect: Rect2, scale_factor: float) -> Dictionary:
	var rects: Array[Rect2] = _star_rects(statusbar_rect, scale_factor) if _is_duel() else ([] as Array[Rect2])
	return {
		"visible": not rects.is_empty(),
		"count": rects.size(),
		"rects": rects,
		"art_mode": "restricted_original" if _textures.has("medal") else "labeled_fallback",
	}


func _is_duel() -> bool:
	return str(_status.get("gametype", "")).to_lower() in ["duel", "gt_duel"]


func _draw_loaded_rounds(ammo_rect: Rect2, scale_factor: float, weapon_id: String, raw_count: int, left_side: bool) -> void:
	var style: Dictionary = AMMO_PRESENTATION.get(weapon_id, {})
	if style.is_empty():
		return
	var kind := str(style.kind)
	var width := float(style.width)
	var count := maxi(0, raw_count)
	for index: int in count:
		var y := ammo_rect.position.y - (15.0 + float(index) * LOADED_ROUND_ADVANCE) * scale_factor
		if y < 0.0:
			break
		var x := ammo_rect.position.x + 5.0 * scale_factor if left_side else ammo_rect.end.x - (width + 5.0) * scale_factor
		var rect := Rect2(Vector2(x, y), Vector2(width, LOADED_ROUND_HEIGHT) * scale_factor)
		var texture_key := "ammo_" + kind
		if _textures.has(texture_key):
			draw_texture_rect(_textures[texture_key] as Texture2D, rect, false, Color(1.0, 1.0, 1.0, 0.75))
		else:
			draw_rect(rect, Color(0.78, 0.62, 0.3, 0.82), true)


func _draw_texture_or_panel(key: String, rect: Rect2, color: Color, label: String) -> void:
	if _textures.has(key):
		draw_texture_rect(_textures[key] as Texture2D, rect, false)
		return
	draw_rect(rect, color, true)
	draw_rect(rect, Color(0.78, 0.62, 0.3, 0.9), false, maxf(1.0, _layout().scale))
	var label_y: float = -6.0 if key == "main" else 12.0 * float(_layout().scale)
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(6.0, label_y), label, HORIZONTAL_ALIGNMENT_CENTER, rect.size.x - 12.0, maxi(9, int(11.0 * _layout().scale)), Color(1.0, 0.82, 0.52))


func _draw_fallback_crosshair(rect: Rect2, alpha: float = 1.0) -> void:
	var center := rect.get_center()
	var arm := rect.size.x * 0.42
	var gap := rect.size.x * 0.12
	var color := Color(0.94, 0.88, 0.74, 0.9 * alpha)
	draw_line(center - Vector2(arm, 0.0), center - Vector2(gap, 0.0), color, 2.0)
	draw_line(center + Vector2(gap, 0.0), center + Vector2(arm, 0.0), color, 2.0)
	draw_line(center - Vector2(0.0, arm), center - Vector2(0.0, gap), color, 2.0)
	draw_line(center + Vector2(0.0, gap), center + Vector2(0.0, arm), color, 2.0)


func _layout() -> Dictionary:
	var viewport_size := size
	if viewport_size.x <= 0.0 or viewport_size.y <= 0.0:
		viewport_size = get_viewport_rect().size if is_inside_tree() else DESIGN_SIZE
	var scale_factor := maxf(0.01, minf(viewport_size.x / DESIGN_SIZE.x, viewport_size.y / DESIGN_SIZE.y))
	var statusbar_size := STATUSBAR_SIZE * scale_factor
	var ammo_size := AMMO_FRAME_SIZE * scale_factor
	var crosshair_size := CROSSHAIR_DESIGN_SIZE * scale_factor
	return {
		"viewport_size": viewport_size,
		"scale": scale_factor,
		"statusbar_rect": Rect2(Vector2((viewport_size.x - statusbar_size.x) * 0.5, viewport_size.y - statusbar_size.y), statusbar_size),
		"ammo_right_rect": Rect2(Vector2(viewport_size.x - ammo_size.x, viewport_size.y - ammo_size.y), ammo_size),
		"ammo_left_rect": Rect2(Vector2(0.0, viewport_size.y - ammo_size.y), ammo_size),
		"crosshair_rect": Rect2((viewport_size - crosshair_size) * 0.5, crosshair_size),
	}


func _field_snapshot(key: String) -> Dictionary:
	return {
		"visible": _status.has(key),
		"value": int(_status.get(key, 0)) if _status.has(key) else null,
		"text": str(_status.get(key, "")) if _status.has(key) else "",
	}


func _equipment_ids() -> Array[String]:
	var result: Array[String] = []
	if _is_duel():
		return result
	if _status.has("armor") and int(_status.armor) > 0:
		result.append("boiler")
	if bool(_status.get("belt", false)):
		result.append("belt")
	if bool(_status.get("gold", false)) and str(_status.get("gametype", "")).to_lower() in ["br", "gt_br", "bank_robbery"]:
		result.append("moneybag")
	var explicit: Variant = _status.get("equipment", [])
	if explicit is Array:
		for raw_id: Variant in explicit:
			var equipment_id := str(raw_id).to_lower()
			if equipment_id == "armor":
				equipment_id = "boiler"
			if equipment_id in ["boiler", "belt", "moneybag"] and equipment_id not in result:
				result.append(equipment_id)
	return result


func _weapon_id(status: Dictionary) -> String:
	var raw := str(status.get("weapon_id", status.get("weapon", ""))).to_lower()
	return str(_aliases().get(raw, raw.trim_prefix("wp_")))


## Weapon id (either spelling) or icon name -> icon name.
static func _aliases() -> Dictionary:
	if _weapon_aliases.is_empty():
		for entry: WeaponRegistry.Entry in WeaponCatalogue.entries():
			_weapon_aliases[entry.short_id] = entry.hud_icon
			_weapon_aliases[entry.id] = entry.hud_icon
			_weapon_aliases[entry.hud_icon] = entry.hud_icon
		_weapon_aliases.merge(EXTRA_SPELLINGS)
	return _weapon_aliases


static func _ammo_presentation() -> Dictionary:
	var result := {}
	for entry: WeaponRegistry.Entry in WeaponCatalogue.entries():
		if AMMO_GLYPHS.has(entry.ammo_family):
			result[entry.hud_icon] = (AMMO_GLYPHS[entry.ammo_family] as Dictionary).duplicate()
	return result


func _secondary_weapon_id() -> String:
	return _weapon_id({"weapon": _status.get("weapon_secondary", _status.get("weapon_id_secondary", ""))})


func _has_secondary_ammo() -> bool:
	var has_weapon_id := _status.has("weapon_secondary") or _status.has("weapon_id_secondary")
	return has_weapon_id and (_status.has("ammo_loaded_secondary") or _status.has("ammo_reserve_secondary"))


func _ammo_field(weapon_id: String) -> Dictionary:
	# CG_FIELD_AMMO: the shared clip reserve for clip weapons, the weapon's own count otherwise.
	if AMMO_PRESENTATION.has(weapon_id):
		return {
			"visible": _status.has("ammo_reserve"),
			"value": int(_status.get("ammo_reserve", 0)),
			"text": str(clampi(int(_status.get("ammo_reserve", 0)), -9, 99)) if _status.has("ammo_reserve") else "",
			"source": "ammo_reserve",
		}
	return {
		"visible": _status.has("ammo_loaded"),
		"value": int(_status.get("ammo_loaded", 0)),
		"text": str(clampi(int(_status.get("ammo_loaded", 0)), -9, 99)) if _status.has("ammo_loaded") else "",
		"source": "ammo_loaded",
	}


func _visible_round_count(raw_count: int, ammo_rect: Rect2, scale_factor: float) -> int:
	if raw_count <= 0 or scale_factor <= 0.0:
		return 0
	var first_y := ammo_rect.position.y - 15.0 * scale_factor
	if first_y < 0.0:
		return 0
	var available := int(floor(first_y / (LOADED_ROUND_ADVANCE * scale_factor))) + 1
	return mini(raw_count, available)


func _clamp_field(value: int, width: int) -> int:
	match width:
		1:
			return clampi(value, 0, 9)
		2:
			return clampi(value, -9, 99)
		3:
			return clampi(value, -99, 999)
		4:
			return clampi(value, -999, 9999)
		_:
			return clampi(value, -9999, 99999)


func _has_core_art() -> bool:
	return _textures.has("main") and _textures.has("ammo_r") and _textures.has("0") and _textures.has("crosshairc")


func _ensure_assets() -> void:
	if _assets_loaded:
		return
	_assets_loaded = true
	var files := {
		"main": "main.tga",
		"ammo_r": "ammo_r.tga",
		"ammo_l": "ammo_l.tga",
		"ammo_bullet": "ammo_bullet.tga",
		"ammo_cart": "ammo_cart.tga",
		"ammo_sharps": "ammo_sharps.tga",
		"ammo_shell": "ammo_shell.tga",
		"crosshairc": "crosshairc.tga",
		"crosshair_friend": "crosshair_friend.tga",
		"minus": "minus.tga",
		"moneyminus": "moneyminus.tga",
		"boiler": "weapons/boiler.tga",
		"belt": "weapons/belt.tga",
		"moneybag": "weapons/moneybag.tga",
	}
	for digit: int in 10:
		files[str(digit)] = "%d.tga" % digit
		files["money%d" % digit] = "money%d.tga" % digit
	for key: String in files:
		var relative_path := str(files[key])
		var texture := _load_runtime_texture(asset_root.path_join(relative_path))
		if texture == null:
			_asset_failures.append(relative_path)
		else:
			_textures[key] = texture
	# The medal skin and the escape arrows live beside `hud/`, not in it, so their absence
	# is not a HUD asset failure.
	var medal := _load_runtime_texture(asset_root.get_base_dir().path_join(MEDAL_SKIN_RELATIVE_PATH), false)
	if medal != null:
		_textures["medal"] = medal
	for image: String in EscapeIndicator.IMAGES.values():
		var arrow := _load_runtime_texture(asset_root.get_base_dir().path_join(EscapeIndicator.IMAGE_DIR).path_join(image + ".tga"), false)
		if arrow != null:
			_textures[image] = arrow


## A path of the original's data goes through the content resolver (lane or installed store);
## any other path, such as a test fixture, is read directly. `required` false: not reported absent.
func _load_runtime_texture(resource_path: String, required: bool = true) -> Texture2D:
	if bool(ContentAliases.asset_id_for_legacy_path(resource_path)["ok"]):
		return ContentImage.load_texture(resource_path, false, required)
	# Image.load, not `load`: the import cache holds none of the ignored private art.
	var image := Image.new()
	if not FileAccess.file_exists(resource_path):
		return null
	if image.load(resource_path) != OK or image.is_empty():
		return null
	return ImageTexture.create_from_image(image)
