# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The standalone viewer keeps its own archive settings.

const CONTENT_ROOT := "hd_menu/content_root"
const FROM_PAGE := "hd_menu/from_page"
const AVIF = preload("res://scripts/presentation/hd_menu/avif.gd")
const AVIF_ROOT := "user://hd_menu_avif"
const DEFAULT_ROOT := "user://hd_menu"
const LOCAL_ROOT := "res://assets/_restricted_derivatives"
const INSTALLED := {
	"home": "menu.zip",
	"title": "menu3d-title-heritage-baseline03/Pinch.png",
	"singleplayer": "menu3d-submenus-approved02/singleplayer-169.png",
	"multiplayer": "menu3d-submenus-approved02/multiplayer-169.png",
	"settings": "menu3d-submenus-approved02/settings-169.png",
	"connect": "menu3d-submenus-approved02/connect-169.png",
	"previous": "menu3d-nav-approved03/E2/previous.png",
	"next": "menu3d-nav-approved03/E2/next.png",
	"previous_hover": "menu3d-nav-hover01/previous.png",
	"next_hover": "menu3d-nav-hover01/next.png",
	"oswald": "fonts/oswald.ttf",
	"anton": "fonts/anton.ttf",
	"wood.jpg": "loading-hd03/wood.jpg",
	"paper.webp": "loading-hd03/paper.webp"
}
# Optional quality-95 WebP siblings of the approved 5K PNG plates.
const WEBP_DIGESTS := {
	"connect": "39662a5cde4914483d4372dc6f48258efba7919b2e6836060cc7c126693e8893",
	"multiplayer": "ea7a09eab2f98d8ffef10e47b6ac754824a5af6053f25102e46407e764636fb5",
	"settings": "efa8b609d9f55f46e516c8010677f83845804b0ada59cd4e74a2d4d8e5c764e0",
	"singleplayer": "f23b5eb7daf9829c47921e1da1516c6f0d95de416c885114c968461bb8d69635"
}
const EDITOR_OVERRIDES := {
	"home": "menu3d-home-relief01/menu.zip",
	"title": "menu3d-title-release01/title.png",
	"singleplayer": "menu3d-submenus-approved05/singleplayer-169.png",
	"multiplayer": "menu3d-submenus-approved06/multiplayer-169.png",
	"oswald": "menu-fonts01/fonts/oswald.ttf",
	"anton": "menu-fonts01/fonts/anton.ttf"
}


static func path_for(key: String) -> String:
	if not INSTALLED.has(key):
		return ""
	if OS.get_name() == "Linux" and not OS.has_feature("editor") and not ProjectSettings.has_setting(CONTENT_ROOT):
		var installed := OS.get_executable_path().get_base_dir().path_join("hd_menu")
		if DirAccess.dir_exists_absolute(installed):
			return installed.path_join(INSTALLED[key])
	if not ProjectSettings.has_setting(CONTENT_ROOT) and FileAccess.file_exists(AVIF_ROOT + "/menu.zip"):
		return AVIF_ROOT.path_join(INSTALLED[key])
	var root: String = ProjectSettings.get_setting(CONTENT_ROOT, DEFAULT_ROOT)
	if OS.has_feature("editor") and not ProjectSettings.has_setting(CONTENT_ROOT) \
			and not DirAccess.dir_exists_absolute(DEFAULT_ROOT):
		return LOCAL_ROOT.path_join(EDITOR_OVERRIDES.get(key, INSTALLED[key]))
	return root.path_join(INSTALLED[key])


static func from_page() -> bool:
	return ProjectSettings.get_setting(FROM_PAGE, false)


static func verified_path(key: String, digest: String) -> String:
	var path := path_for(key)
	if path.is_empty() or not FileAccess.file_exists(path) or not from_page() and FileAccess.get_sha256(path) != digest:
		return ""
	return path


## CPU only. The worker prepares images and the main thread uploads them.
## Never decode unverified bytes: a file matches its pin, or a web page brought and checked it.
static func backdrop(key: String, png_digest: String) -> Image:
	var path := path_for(key)
	if path.is_empty():
		return null
	var avif_path := path.get_basename() + ".avif"
	if FileAccess.file_exists(avif_path):
		var plate := AVIF.plate(key, avif_path)
		if plate != null:
			plate.generate_mipmaps()
		return plate
	var webp_path := path.get_basename() + ".webp"
	var webp := (WEBP_DIGESTS.has(key) or from_page()) and FileAccess.file_exists(webp_path)
	if webp:
		path = webp_path
	elif not FileAccess.file_exists(path):
		return null
	var data := FileAccess.get_file_as_bytes(path)
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	if data.is_empty() or hash.update(data) != OK:
		return null
	var expected: String = WEBP_DIGESTS.get(key, "") if webp else png_digest
	if not from_page() and hash.finish().hex_encode() != expected:
		return null
	var image := Image.new()
	var error := image.load_webp_from_buffer(data) if webp else image.load_png_from_buffer(data)
	if error != OK:
		return null
	image.generate_mipmaps()
	return image
