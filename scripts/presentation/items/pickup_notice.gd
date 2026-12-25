# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived HUD element: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/cgame/cg_draw.c
# CG_DrawPickupItem (the SMOKINGUNS branch) and cg_drawtools.c CG_FadeColor
# (FADE_TIME 200, cg_local.h:43).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive.
# Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends HBoxContainer
## What the player just picked up: icon and pickup name, three seconds, then a fade.
## Native UI adaptation: the original draws it above its weapon bar in a fixed 640x480
## layout; here the caller places it. Icon, name, timing, fade and the money amount are source.

const Catalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")

## CG_DrawPickupItem's `CG_FadeColor(cg.itemPickupTime, 3000)`.
const LIFETIME_MS: int = 3000
## cg_local.h FADE_TIME: the last fifth of a second is what fades.
const FADE_MS: int = 200
const ICON_LANE: String = "res://assets/_restricted_upstream/sg_pak0/"
## ICON_SIZE, at this HUD's scale rather than in the original's 640x480.
const ICON_HEIGHT: float = 32.0
const ICON_WIDTH: float = 96.0

var _remaining_ms: int = 0
var _picture: TextureRect
var _label: Label
var _icons: Dictionary = {}


func _init() -> void:
	name = "PickupNotice"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	alignment = BoxContainer.ALIGNMENT_BEGIN
	modulate.a = 0.0
	_picture = TextureRect.new()
	_picture.custom_minimum_size = Vector2(UiScale.space(ICON_WIDTH), UiScale.space(ICON_HEIGHT))
	_picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_picture)
	_label = Label.new()
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_label)


## Only money reads `count`: CG_DrawPickupItem prints "Money: 40$" for it, the name otherwise.
func show_pickup(item_class: String, count: int) -> void:
	var name_shown := Catalogue.display_name(item_class)
	if name_shown.is_empty():
		return
	if Catalogue.kind(item_class) == "money":
		name_shown = "Money: %d$" % count
	_label.text = name_shown
	_picture.texture = _icon_for(item_class)
	_remaining_ms = LIFETIME_MS
	modulate.a = 1.0


func advance_visual(elapsed_ms: int) -> void:
	if _remaining_ms <= 0:
		return
	_remaining_ms = maxi(0, _remaining_ms - maxi(0, elapsed_ms))
	modulate.a = 1.0 if _remaining_ms >= FADE_MS else float(_remaining_ms) / float(FADE_MS)


func clear_notice() -> void:
	_remaining_ms = 0
	modulate.a = 0.0


func is_showing() -> bool:
	return _remaining_ms > 0


func shown_text() -> String:
	return _label.text if _remaining_ms > 0 else ""


func _icon_for(item_class: String) -> Texture2D:
	var icon := Catalogue.icon(item_class)
	if icon.is_empty():
		return null
	if _icons.has(icon):
		return _icons[icon] as Texture2D
	# Not run through the importer's alpha-border fix. A missing icon is cached as null:
	# the name shows alone.
	var texture: Texture2D = ContentImage.load_texture(ICON_LANE + icon)
	_icons[icon] = texture
	return texture
