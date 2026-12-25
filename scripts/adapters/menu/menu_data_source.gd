# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Reads the two menu data files and hands the text to the file-free domain validators.
## A missing file is reported and the caller falls back; it must never crash to a black screen.

const SettingsRegistry = preload("res://scripts/domain/settings/settings_registry.gd")
const MenuManifest = preload("res://scripts/domain/menu/menu_manifest.gd")
const KeyBindingCodec = preload("res://scripts/adapters/input/key_binding_codec.gd")
const MatchAdmin = preload("res://scripts/gameplay/admin/match_admin.gd")
const MenuOverlay = preload("res://scripts/domain/menu/menu_overlay.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

const CHECKOUT_ONLY_SETTINGS: Array[String] = []


## `{"ok", "settings", "screens", "errors"}`; `ok` only when both files loaded.
## `is_editor` false drops the `CHECKOUT_ONLY_SETTINGS` rows; `in_browser` applies `screens_browser.json`.
static func load_all(settings_path: String = SettingsRegistry.PATH,
		screens_path: String = MenuManifest.PATH,
		is_editor: bool = OS.has_feature("editor"),
		in_browser: bool = BrowserPage.is_here()) -> Dictionary:
	var errors: Array[String] = []
	var settings := load_settings(settings_path)
	_collect(errors, settings["errors"])
	var screens := load_screens(screens_path, settings["by_id"] as Dictionary)
	_collect(errors, screens["errors"])
	if not is_editor:
		hide_checkout_only(screens)
	if in_browser:
		_collect(errors, MenuOverlay.apply(screens["by_id"], _read(MenuOverlay.BROWSER_PATH)))
	return {
		"ok": bool(settings["ok"]) and bool(screens["ok"]),
		"settings": settings,
		"screens": screens,
		"errors": errors,
	}


static func load_settings(path: String = SettingsRegistry.PATH) -> Dictionary:
	var text := _read(path)
	if text.is_empty():
		var errors: Array[String] = ["settings registry is absent: " + path]
		return {"ok": false, "entries": [], "by_id": {}, "errors": errors}
	return SettingsRegistry.parse(text, path, KeyBindingCodec.is_known_key_name, option_sources())


## The named choice lists an `options_from` declaration refers to.
static func option_sources() -> Dictionary:
	var bodies: Array[Dictionary] = []
	for body: Dictionary in MatchAdmin.body_choices():
		bodies.append({"value": body["id"], "label": body["label"]})
	return {"bodies": bodies}


static func load_screens(path: String = MenuManifest.PATH,
		settings_by_id: Dictionary = {}) -> Dictionary:
	var text := _read(path)
	if text.is_empty():
		var errors: Array[String] = ["menu manifest is absent: " + path]
		return {"ok": false, "screens": [], "by_id": {}, "errors": errors}
	return MenuManifest.parse(text, settings_by_id, path)


## Drops the rows bound to `CHECKOUT_ONLY_SETTINGS`; returns how many went.
static func hide_checkout_only(screens: Dictionary) -> int:
	var dropped := 0
	for declared: Variant in screens.get("screens", []) as Array:
		var screen: MenuManifest.Screen = declared as MenuManifest.Screen
		if screen == null:
			continue
		var kept: Array[MenuManifest.Row] = []
		for row: MenuManifest.Row in screen.rows:
			if CHECKOUT_ONLY_SETTINGS.has(row.setting):
				dropped += 1
			else:
				kept.append(row)
		screen.rows = kept
	return dropped


static func _collect(into: Array[String], from: Variant) -> void:
	for message: Variant in from as Array:
		into.append(str(message))


## "" for a missing, unreadable or empty file alike: all three fall back.
static func _read(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	return FileAccess.get_file_as_string(path)
