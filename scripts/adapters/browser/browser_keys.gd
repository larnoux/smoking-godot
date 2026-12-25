# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What the player's keyboard prints on a physical key. The engine cannot say on the web; the
## browser can, by its own names for the keys. Only keys that print a character differ by layout.

const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

const CODES: Dictionary = {
	KEY_QUOTELEFT: "Backquote", KEY_MINUS: "Minus", KEY_EQUAL: "Equal",
	KEY_BRACKETLEFT: "BracketLeft", KEY_BRACKETRIGHT: "BracketRight", KEY_BACKSLASH: "Backslash",
	KEY_SEMICOLON: "Semicolon", KEY_APOSTROPHE: "Quote",
	KEY_COMMA: "Comma", KEY_PERIOD: "Period", KEY_SLASH: "Slash", KEY_SECTION: "IntlBackslash",
}

static var _names: Dictionary = {}


## The browser's name for the key, "" for one that is labelled alike everywhere.
static func code_of(key: Key) -> String:
	if key >= KEY_A and key <= KEY_Z:
		return "Key" + char(key)
	if key >= KEY_0 and key <= KEY_9:
		return "Digit" + char(key)
	return str(CODES.get(key, ""))


## The engine's own name where the browser does not know the layout.
static func label(key: Key, names: Dictionary = _page_names()) -> String:
	var printed := str(names.get(code_of(key), ""))
	return printed.to_upper() if not printed.strip_edges().is_empty() else OS.get_keycode_string(key)


static func _page_names() -> Dictionary:
	if _names.is_empty():
		_names = BrowserPage.key_names()
	return _names
