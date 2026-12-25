# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Maps a build does not carry but can fetch. Only a browser build has any: its page keeps one
## package per map and this mounts the one about to be played. Everywhere else nothing is
## offered, every map counts as here and `fetch` answers at once.

const BrowserMaps = preload("res://scripts/adapters/browser/browser_maps.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

const NOT_FETCHED := "The map could not be opened."
const REPLACED := "Another map was asked for."

## Tests put a stand-in with the methods of `BrowserMaps` here.
static var source: RefCounted = null

static var _asked := false
static var _offered := {}
static var _mounted := ""
static var _fetching := ""
static var _newest := ""
static var _answer: Variant = null
static var _progress := Vector2.ZERO


static func offers(map_id: String) -> bool:
	_ask()
	return _offered.has(map_id)


## False for an offered map that has to go through `fetch` before it can load.
static func is_here(map_id: String) -> bool:
	return not offers(map_id) or _mounted == map_id and _fetching.is_empty()


## Awaitable. "" once the map can load, else what to tell the player. A newer call replaces an older
## one, whose map is then not mounted: it would take the place of the one about to be played.
static func fetch(map_id: String) -> String:
	var tree := Engine.get_main_loop() as SceneTree
	_newest = map_id
	while not _fetching.is_empty():
		await tree.process_frame
	if is_here(map_id):
		return ""
	if _newest != map_id:
		return REPLACED
	_fetching = map_id
	_answer = null
	_progress = Vector2.ZERO
	source.call("begin", map_id, func(reason: String) -> void: _answer = reason,
		func(done: float, wanted: float) -> void: _progress = Vector2(done, wanted))
	while _answer == null:
		await tree.process_frame
	var reason := str(_answer)
	if reason.is_empty() and _newest != map_id:
		source.call("forget", map_id)
		reason = REPLACED
	elif reason.is_empty() and not bool(source.call("mount", map_id)):
		reason = NOT_FETCHED
	if reason.is_empty():
		if not _mounted.is_empty():
			source.call("forget", _mounted)
		_mounted = map_id
		print("MAP_SUPPLY mounted %s" % map_id)
	else:
		print("MAP_SUPPLY refused %s: %s" % [map_id, reason])
	_fetching = ""
	return reason


static func fetching() -> bool:
	return not _fetching.is_empty()


## Megabytes received and wanted for the map being fetched.
static func progress() -> Vector2:
	return _progress


## One line for a loading screen.
static func progress_text() -> String:
	return "Downloading the map: %.0f of %.0f MB" % [_progress.x, _progress.y] if _progress.y > 0.0 else "Getting the map"


## For a test that puts another `source` in place.
static func reset() -> void:
	_asked = false
	_offered = {}
	_mounted = ""
	_fetching = ""


static func _ask() -> void:
	if _asked:
		return
	_asked = true
	if source == null and BrowserPage.is_here():
		source = BrowserMaps.new()
	if source != null:
		for map_id: String in source.call("offered"):
			_offered[map_id] = true
