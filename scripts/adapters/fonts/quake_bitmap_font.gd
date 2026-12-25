# SPDX-License-Identifier: GPL-2.0-or-later
class_name QuakeBitmapFont
extends RefCounted
## Reads Quake 3 fontInfo_t as 256 little-endian 80-byte glyph records, glyphScale and
## a 64-byte name, plus a TGA atlas. Missing data selects the default font. Installed
## clients report missing tables, while servers deliberately have no client art.

const ContentAliases := preload("res://scripts/domain/content/content_aliases.gd")
const ContentImage := preload("res://scripts/adapters/content/content_image.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")

const GLYPH_COUNT := 256
const GLYPH_RECORD_SIZE := 80
const RECORD_NAME_OFFSET := 48
const RECORD_NAME_SIZE := 32
const DAT_SIZE := GLYPH_COUNT * GLYPH_RECORD_SIZE + 4 + 64
## Glyph metrics are atlas pixels at this nominal size: Quake's own scale is
## `round(UNIT_SIZE * scale)`.
const UNIT_SIZE := 128
const FONT_ROOT := "res://assets/_restricted_upstream/sg_pak0/fonts/"
const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0/"
## The resolver's reason for an asset the process's role does not serve.
const CAPABILITY_MISMATCH := "capability_mismatch"

static var _cache: Dictionary = {}

static func load_font(pixel_size: int) -> FontFile:
	var key := "fontImage_%d.dat" % pixel_size
	if _cache.has(key):
		return _cache[key] as FontFile
	var font := _build(FONT_ROOT + key)
	_cache[key] = font
	return font

## Quake's choice by `textscale`: `ui_smallFont` 0.25 and below 12px, `ui_bigFont` 0.4 and
## above 20px, else 16px. The scale is `textscale * glyphScale` in atlas pixels.
static func for_text_scale(text_scale: float) -> Dictionary:
	var pixel_size := 16
	if text_scale <= 0.25:
		pixel_size = 12
	elif text_scale >= 0.4:
		pixel_size = 20
	var font := load_font(pixel_size)
	if font == null:
		return {}
	return {"font": font, "scale": text_scale * font.get_meta("quake_glyph_scale", 1.0)}

## `viewport_scale` is pixels per source unit; 0 when the private font is unavailable.
static func font_size_for(text_scale: float, viewport_scale: float) -> int:
	var selection := for_text_scale(text_scale)
	if selection.is_empty():
		return 0
	return maxi(1, int(round(float(UNIT_SIZE) * float(selection["scale"]) * viewport_scale)))

static func _build(dat_path: String) -> FontFile:
	var data := _read_table(dat_path)
	if data.is_empty():
		return null
	if data.size() != DAT_SIZE:
		push_warning("Unexpected Quake font table size in %s" % dat_path)
		return null
	var atlas_name := _record_name(data, 0)
	if atlas_name.is_empty():
		return null
	var atlas := _atlas_image(atlas_name)
	if atlas == null:
		return null
	var glyph_scale := data.decode_float(GLYPH_COUNT * GLYPH_RECORD_SIZE)
	var width := float(atlas.get_width())
	var height := float(atlas.get_height())
	var font := FontFile.new()
	font.fixed_size = UNIT_SIZE
	font.fixed_size_scale_mode = TextServer.FIXED_SIZE_SCALE_ENABLED
	font.set_texture_image(0, Vector2i(UNIT_SIZE, 0), 0, atlas)
	var ascent := 0.0
	var descent := 0.0
	for code in GLYPH_COUNT:
		var offset := code * GLYPH_RECORD_SIZE
		var top := data.decode_s32(offset + 4)
		var x_skip := data.decode_s32(offset + 16)
		var image_width := data.decode_s32(offset + 20)
		var image_height := data.decode_s32(offset + 24)
		var s := data.decode_float(offset + 28)
		var t := data.decode_float(offset + 32)
		font.set_glyph_advance(0, UNIT_SIZE, code, Vector2(float(x_skip), 0.0))
		if image_width <= 0 or image_height <= 0:
			continue
		font.set_glyph_texture_idx(0, Vector2i(UNIT_SIZE, 0), code, 0)
		font.set_glyph_uv_rect(0, Vector2i(UNIT_SIZE, 0), code,
			Rect2(roundf(s * width), roundf(t * height), float(image_width), float(image_height)))
		font.set_glyph_size(0, Vector2i(UNIT_SIZE, 0), code, Vector2(float(image_width), float(image_height)))
		# Quake draws each glyph with its top edge `top` pixels above the baseline.
		font.set_glyph_offset(0, Vector2i(UNIT_SIZE, 0), code, Vector2(0.0, -float(top)))
		ascent = maxf(ascent, float(top))
		descent = maxf(descent, float(image_height - top))
	font.set_cache_ascent(0, UNIT_SIZE, ascent)
	font.set_cache_descent(0, UNIT_SIZE, descent)
	font.set_meta("quake_glyph_scale", glyph_scale)
	font.set_meta("quake_atlas", atlas_name)
	return font

static func _read_table(path: String) -> PackedByteArray:
	var resolver := ContentServices.resolver()
	var location := resolver.resolve_legacy_path(path, ContentAliases.KIND_FONT_TABLE)
	if location == null:
		_report_miss(path)
		return PackedByteArray()
	return resolver.read_bytes(location)


static func _report_miss(path: String) -> void:
	if ContentServices.mode() != ContentServices.MODE_INSTALLED:
		return
	var reason := ContentServices.resolver().refusal_for(path)
	if reason.begins_with(CAPABILITY_MISMATCH):
		return
	push_error("QUAKE_FONT %s is not in the installed content (%s)" % [
		path, reason if not reason.is_empty() else "no reason kept"])


static func _record_name(data: PackedByteArray, glyph_index: int) -> String:
	var offset := glyph_index * GLYPH_RECORD_SIZE + RECORD_NAME_OFFSET
	var raw := data.slice(offset, offset + RECORD_NAME_SIZE)
	var terminator := raw.find(0)
	if terminator >= 0:
		raw = raw.slice(0, terminator)
	return raw.get_string_from_ascii()

static func _atlas_image(atlas_name: String) -> Image:
	# A game-relative path such as `fonts/fontImage_0_16.tga`. `true` is `fix_alpha_border`,
	# as the atlases' import settings asked (lossless, no mipmaps, no premultiply).
	var image := ContentImage.load_image(PAK_ROOT + atlas_name, true)
	if image == null:
		return null
	image.convert(Image.FORMAT_RGBA8)
	return image
