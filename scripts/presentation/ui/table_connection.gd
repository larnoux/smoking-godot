# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Verified private Connect plate for the optional HD pre-match screen.

const Assets = preload("res://scripts/presentation/ui/table_menu_assets.gd")
const DIGEST := "51bbfd7d1bf4ee6966f2a12044a66f29517bd1dd81a8acdea813003c5197b653"


static func create() -> TextureRect:
	var image := Assets.backdrop("connect", DIGEST)
	if image == null:
		return null
	var backdrop := TextureRect.new()
	backdrop.name = "ConnectTable"
	backdrop.self_modulate = Color("d9d2c9")
	backdrop.texture = ImageTexture.create_from_image(image)
	backdrop.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	backdrop.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	backdrop.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return backdrop
