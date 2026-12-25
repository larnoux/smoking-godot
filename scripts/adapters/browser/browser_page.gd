# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The web page the game runs in. Only the scripts of this folder speak to it. Outside a
## browser nothing is called and every answer is empty. The page's half is `window.smoking`.

const API := "window.smoking"


static func is_here() -> bool:
	return OS.has_feature("web")


## The match the page's own site runs: {"map", "bots", "players", "address"}; {} for none.
static func site_match() -> Dictionary:
	var answer: Variant = _ask("site")
	return answer if answer is Dictionary else {}


static func player_name() -> String:
	var answer: Variant = _ask("name")
	return answer if answer is String else ""


## So the page's first screen shows the name last used in the game.
static func remember_name(name: String) -> void:
	_ask("rememberName", [name])


## Physical key code as the browser names it -> what the player's keyboard prints on it.
static func key_names() -> Dictionary:
	var answer: Variant = _ask("keyNames")
	return answer if answer is Dictionary else {}


## A secure page may only open secure connections.
static func is_secure() -> bool:
	return bool(_ask("secure"))


## False in a browser that shows only video so, as an iPhone's.
static func has_full_screen() -> bool:
	return bool(_ask("hasFullScreen"))


static func is_full_screen() -> bool:
	return bool(_ask("isFullScreen"))


## Also what the page does at its next Play.
static func set_full_screen(wanted: bool) -> void:
	_ask("setFullScreen", [wanted])


## False on a phone, whose browser has no pointer lock.
static func can_hold_mouse() -> bool:
	return _ask("canHoldMouse") != false


## One line over the game for a few seconds.
static func note(text: String) -> void:
	_ask("note", [text])


static func want_mouse(wanted: bool) -> void:
	_ask("wantMouse", [wanted])


## False outside a browser.
static func download(path: String) -> bool:
	if not is_here() or not FileAccess.file_exists(path):
		return false
	JavaScriptBridge.download_buffer(FileAccess.get_file_as_bytes(path), path.get_file())
	return true


## A page cannot close itself, so there quitting goes back to its first screen.
static func quit(tree: SceneTree) -> void:
	if is_here():
		_ask("leave")
	else:
		tree.quit()


static func _ask(member: String, arguments: Array = []) -> Variant:
	if not is_here():
		return null
	var given: Array = arguments.map(func(value: Variant) -> String: return JSON.stringify(value))
	var answer: Variant = JavaScriptBridge.eval("JSON.stringify(%s.%s(%s) ?? null)" % [API, member, ", ".join(given)], true)
	return JSON.parse_string(answer) if answer is String else null
