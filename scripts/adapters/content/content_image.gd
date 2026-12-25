# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Decode resolver bytes by signature before extension. In installed builds, report each
## required missing asset once. Development misses are silent.

const ContentAliases := preload("res://scripts/domain/content/content_aliases.gd")
const ContentResolver := preload("res://scripts/adapters/content/content_resolver.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")

## `ContentAliases.KIND_IMAGE`.
const KIND := "image"

## Past this a new asset is not reported, so a loop over endless bad names cannot grow memory.
const MAX_REPORTED := 256

static var _lock: Mutex = Mutex.new()
## The resolver the cache and the report list belong to.
static var _owner_id: int = 0
static var _owner_generation: String = ""
## `"<fix flag>\n<asset id>"` -> ImageTexture.
static var _textures: Dictionary = {}
static var _reported: Dictionary = {}


## Quiet: records nothing and prints nothing.
static func has_image(legacy_path: String) -> bool:
	return ContentServices.resolver().has_legacy_path(legacy_path, KIND)


## Quiet, in order. Use it for an extension probe rather than repeated `load_image` calls,
## which would fill the capped diagnostics. A carried file that does not decode ends a probe.
static func first_existing(candidates: PackedStringArray, required: bool = false) -> String:
	var resolver := ContentServices.resolver()
	for candidate: String in candidates:
		if resolver.has_legacy_path(candidate, KIND):
			return candidate
	if required and not candidates.is_empty() and resolver.mode() == ContentResolver.MODE_INSTALLED:
		_report(resolver, "none\n" + "\n".join(candidates),
			"CONTENT_IMAGE none of %s is in the installed content" % ", ".join(candidates))
	return ""


## A new Image, yours to change. `fix_alpha_border` does what the texture importer does for art
## imported with it; without it, transparent pixels differ and a filtered edge shows a fringe.
static func load_image(legacy_path: String, fix_alpha_border: bool = false, required: bool = true) -> Image:
	var resolver := ContentServices.resolver()
	var location := resolver.resolve_legacy_path(legacy_path, KIND)
	if location == null:
		if required and resolver.mode() == ContentResolver.MODE_INSTALLED:
			var reason := resolver.refusal_for(legacy_path)
			_report(resolver, "miss\n" + legacy_path, "CONTENT_IMAGE %s is not in the installed content (%s)" % [
				legacy_path, reason if not reason.is_empty() else "no reason kept"])
		return null
	var bytes := resolver.read_bytes(location)
	if bytes.is_empty():
		var reason := resolver.refusal_for(legacy_path)
		_report(resolver, "empty\n" + legacy_path, "CONTENT_IMAGE %s is carried but cannot be read (%s)" % [
			legacy_path, reason if not reason.is_empty() else "no reason kept"])
		return null
	var image := decode_bytes(bytes, legacy_path.get_extension())
	if image == null:
		_report(resolver, "decode\n" + legacy_path, "CONTENT_IMAGE %s is carried (%d bytes) but is not an image Godot decodes" % [
			legacy_path, bytes.size()])
		return null
	if fix_alpha_border:
		image.fix_alpha_edges()
	return image


## Cached and shared, so do not modify it; no mipmaps. Main thread only: it makes a rendering
## resource.
static func load_texture(legacy_path: String, fix_alpha_border: bool = false, required: bool = true) -> ImageTexture:
	var resolver := ContentServices.resolver()
	var key := _texture_key(legacy_path, fix_alpha_border)
	_lock.lock()
	_follow(resolver)
	var held: ImageTexture = _textures.get(key)
	_lock.unlock()
	if held != null:
		return held
	var image := load_image(legacy_path, fix_alpha_border, required)
	if image == null:
		return null
	var made := ImageTexture.create_from_image(image)
	_lock.lock()
	# A second caller may have stored one while this one decoded: the first stays.
	var winner: ImageTexture = _textures.get(key)
	if winner == null:
		_textures[key] = made
		winner = made
	_lock.unlock()
	return winner


## `extension` ("tga", ".jpg", "PNG", ...) only matters for bytes with no magic number, such as
## a TGA.
static func decode_bytes(bytes: PackedByteArray, extension: String = "") -> Image:
	var image := Image.new()
	var error := ERR_FILE_UNRECOGNIZED
	match _format_of(bytes, extension.trim_prefix(".").to_lower()):
		"png":
			error = image.load_png_from_buffer(bytes)
		"jpg":
			error = image.load_jpg_from_buffer(bytes)
		"bmp":
			error = image.load_bmp_from_buffer(bytes)
		"webp":
			error = image.load_webp_from_buffer(bytes)
		"tga":
			error = image.load_tga_from_buffer(bytes)
	if error != OK or image.is_empty():
		return null
	return image


static func clear_cache() -> void:
	_lock.lock()
	_textures.clear()
	_reported.clear()
	_owner_id = 0
	_owner_generation = ""
	_lock.unlock()


## Magic numbers first, so a `.jpg` that is really a PNG still decodes.
static func _format_of(bytes: PackedByteArray, extension: String) -> String:
	var size := bytes.size()
	if size >= 8 and bytes[0] == 0x89 and bytes[1] == 0x50 and bytes[2] == 0x4E and bytes[3] == 0x47 \
			and bytes[4] == 0x0D and bytes[5] == 0x0A and bytes[6] == 0x1A and bytes[7] == 0x0A:
		return "png"
	if size >= 3 and bytes[0] == 0xFF and bytes[1] == 0xD8 and bytes[2] == 0xFF:
		return "jpg"
	if size >= 2 and bytes[0] == 0x42 and bytes[1] == 0x4D:
		return "bmp"
	if size >= 12 and bytes[0] == 0x52 and bytes[1] == 0x49 and bytes[2] == 0x46 and bytes[3] == 0x46 \
			and bytes[8] == 0x57 and bytes[9] == 0x45 and bytes[10] == 0x42 and bytes[11] == 0x50:
		return "webp"
	match extension:
		"tga":
			return "tga"
		"jpg", "jpeg":
			return "jpg"
		"png":
			return "png"
		"bmp":
			return "bmp"
	return ""


## The lowercase asset id, so two spellings of one path share a texture.
static func _texture_key(legacy_path: String, fix_alpha_border: bool) -> String:
	var alias := ContentAliases.asset_id_for_legacy_path(legacy_path)
	var name := String(alias["value"]) if bool(alias["ok"]) else legacy_path
	return ("1\n" if fix_alpha_border else "0\n") + name


## Under `_lock`. Another resolver or generation drops everything before anything is answered.
static func _follow(resolver: ContentResolver) -> void:
	var id := resolver.get_instance_id()
	var generation := resolver.selected_generation()
	if id == _owner_id and generation == _owner_generation:
		return
	_textures.clear()
	_reported.clear()
	_owner_id = id
	_owner_generation = generation


## Once per key and resolver, so a consumer that asks every frame cannot flood the log.
static func _report(resolver: ContentResolver, key: String, message: String) -> void:
	_lock.lock()
	_follow(resolver)
	var fresh := not _reported.has(key) and _reported.size() < MAX_REPORTED
	if fresh:
		_reported[key] = true
	_lock.unlock()
	if fresh:
		push_error(message)
