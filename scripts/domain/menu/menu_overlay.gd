# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Changes a parsed menu for one place the game runs in: rows hidden, words replaced. It adds
## nothing and moves nothing, so the menu stays the one `screens.json` declares.

const MenuManifest = preload("res://scripts/domain/menu/menu_manifest.gd")

const BROWSER_PATH := "res://scripts/domain/menu/data/screens_browser.json"
const SCREEN_WORDS: Array[String] = ["title", "subtitle"]
const ROW_WORDS: Array[String] = ["label", "help", "short_help", "compact_label", "unavailable"]


## `by_id` is `menu_manifest.gd`'s. Returns what it could not apply, each named; the rest is applied.
static func apply(by_id: Dictionary, text: String) -> Array[String]:
	var errors: Array[String] = []
	var json := JSON.new()
	if json.parse(text) != OK or not json.data is Dictionary or not (json.data as Dictionary).get("screens") is Dictionary:
		errors.append("menu overlay is not a list of screens")
		return errors
	var changes: Dictionary = json.data["screens"]
	for screen_id: String in changes:
		var screen: MenuManifest.Screen = by_id.get(screen_id)
		if screen == null:
			errors.append("menu overlay: no screen %s" % screen_id)
			continue
		var change: Dictionary = (changes[screen_id] as Dictionary).duplicate()
		var rows: Dictionary = change.get("rows", {})
		change.erase("rows")
		_say(screen, change, SCREEN_WORDS, screen_id, errors)
		for row_id: String in rows:
			var at := screen.row_ids().find(row_id)
			if at < 0:
				errors.append("menu overlay: no row %s.%s" % [screen_id, row_id])
			elif bool((rows[row_id] as Dictionary).get("hide", false)):
				screen.rows.remove_at(at)
				screen.foot.erase(row_id)
			else:
				_say(screen.rows[at], rows[row_id], ROW_WORDS, "%s.%s" % [screen_id, row_id], errors)
	return errors


static func _say(target: RefCounted, words: Dictionary, allowed: Array[String], where: String, errors: Array[String]) -> void:
	for word: String in words:
		if allowed.has(word) and words[word] is String:
			target.set(word, words[word])
		else:
			errors.append("menu overlay: %s cannot change %s" % [where, word])
