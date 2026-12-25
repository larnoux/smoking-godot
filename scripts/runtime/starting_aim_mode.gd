# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The aiming mode a person's own body starts a match in: the saved `aim_mode` of
## `graphics_settings.cfg` (original, free aim or dynamic), read at boot by the local match app and
## the network client.

const GraphicsSettings = preload("res://scripts/adapters/graphics/graphics_settings.gd")


## The mode `settings` hold, validated (a partial or unknown value is the declared default).
static func of(settings: Dictionary) -> String:
	return str(GraphicsSettings.normalize_settings(settings)[GraphicsSettings.KEY_AIM_MODE])
