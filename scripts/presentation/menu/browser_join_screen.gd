# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The Join screen inside a web page: the match its own site runs is listed and filled in, and
## an address is one a page can reach.

const MenuRenderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const SettingsStore = preload("res://scripts/gameplay/settings/settings_store.gd")
const JoinLink = preload("res://scripts/domain/network_match/join_link.gd")

const ADDRESS := "network.join_address"
const SERVERS := "servers"
const HINT := "Only servers whose address starts with wss:// can be reached from a browser."
const NO_MATCH := "This site runs no match. " + HINT

var _renderer: Callable
var _store: SettingsStore
## `{"map", "bots", "players", "address"}` of the site's match, {} for none.
var _site_match: Callable
var _secure: bool


func _init(renderer: Callable, store: SettingsStore, site_match: Callable, page_is_secure: bool) -> void:
	_renderer = renderer
	_store = store
	_site_match = site_match
	_secure = page_is_secure


func bind() -> void:
	var renderer := _renderer.call() as MenuRenderer
	# Choosing the one server again has to undo a typed address.
	(renderer.row_control(SERVERS) as OptionButton).allow_reselect = true
	renderer.list_selected.connect(func(source: String, id: String) -> void:
		if source == SERVERS:
			_store.set_value(ADDRESS, id))


func parse(typed: String) -> Dictionary:
	return JoinLink.parse(typed, _secure)


## The site's match goes into an empty address box, never over what a player typed.
func refresh(last_address: String) -> void:
	var renderer := _renderer.call() as MenuRenderer
	var site: Dictionary = _site_match.call()
	var choices: Array[Dictionary] = []
	if not site.is_empty():
		choices.append({"id": str(site["address"]), "label": "%s, %d bots" % [site["map"], int(site["bots"])]})
	if not last_address.is_empty() and last_address != str(site.get("address", "")):
		choices.append({"id": last_address, "label": "Last joined: " + last_address})
	if not choices.is_empty() and str(_store.value(ADDRESS)).strip_edges().is_empty():
		_store.set_value(ADDRESS, str(choices[0]["id"]))
	renderer.set_list(SERVERS, choices, str(_store.value(ADDRESS)))
	renderer.set_row_text("status", NO_MATCH if site.is_empty() else HINT)
