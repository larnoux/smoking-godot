# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The Create Server screen. Rendered from the manifest; here is what no manifest can state:
## this machine's addresses, the maps that exist now, and what the rows add up to.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MenuRenderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const HostChoices = preload("res://scripts/presentation/menu/host_choices.gd")
const HostOptions = preload("res://scripts/domain/network_match/host_options.gd")
const JoinTarget = preload("res://scripts/domain/network_match/join_target.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const MAP_SETTING := "network.host_map"

## Null until Host is used. It outlives the menu because the host's own client is an
## ordinary client of it.
var hosted: RefCounted = null
var _renderer: Callable
var _value: Callable
var _hand_over: Callable
var _clipboard_set: Callable
var _new_server_process: Callable
var _keep: Callable


## `renderer()` is the screen's renderer or null; `hand_over(target)` returns "" or why the
## join failed; `new_server_process()` answers `start(config) -> String` and `stop()`.
func _init(renderer: Callable, value: Callable, hand_over: Callable, clipboard_set: Callable,
		new_server_process: Callable, keep: Callable = Callable()) -> void:
	_renderer = renderer
	_value = value
	_hand_over = hand_over
	_clipboard_set = clipboard_set
	_new_server_process = new_server_process
	_keep = keep


## The match comes from this screen's own rows, not `match.*`: as in the original,
## `createserver.menu` carries its own map, mode, bot and limit fields.
func host() -> void:
	var map_id := _chosen_map()
	var mode := str(_value.call("network.host_gametype"))
	if _has_no_map():
		_say(ModeChoice.no_map_words(mode))
		return
	var refused := HostOptions.refusal(map_id, mode, int(_value.call("network.host_bot_count")),
		int(_value.call("network.host_slots")), _map_unavailable(map_id))
	if not refused.is_empty():
		_say(refused)
		return
	var port := int(_value.call("network.host_port"))
	if hosted == null:
		hosted = _new_server_process.call()
	# The effective mode: a `du_` or `br_` map decides it whatever the row says.
	_say("Starting %s on %s, port %d..." % [
		HostOptions.label_for(HostOptions.effective_gametype(map_id, mode)), map_id, port])
	var trouble: String = hosted.start(HostOptions.config(values(), map_id))
	if not trouble.is_empty():
		_say(trouble)
		return
	# Joined at once: ENet keeps trying while the child boots. Loopback whatever address is
	# advertised, since the server binds every interface; not remembered, so the Join box keeps
	# the friend's address.
	var target: Dictionary = JoinTarget.parse("127.0.0.1:%d" % port)
	var failed: String = _hand_over.call(target)
	if not failed.is_empty():
		hosted.stop()
		_say(failed)


## Connects the two rows the store cannot drive.
func bind() -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	screen.list_selected.connect(_on_list)
	refresh(str(_value.call(MAP_SETTING)))


## Re-read on every visit: maps and addresses can change while the game runs.
func refresh(kept_map: String = "") -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	_list_maps(screen, kept_map)
	screen.set_list("addresses", HostChoices.addresses())
	say_advertised()
	say_note()


## Why this build cannot host the chosen map, or "".
func _map_unavailable(map_id: String) -> String:
	if map_id.is_empty():
		return ""
	var item: MapCatalogue.Entry = MapCatalogueSource.shared().entry(map_id)
	if item == null:
		return "%s is not a map this build knows." % map_id
	if item.playable:
		return ""
	return "%s cannot be hosted: %s." % [item.label(), item.reason_text().to_lower()]


func refilter_maps() -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	_list_maps(screen)
	say_note()


func _list_maps(screen: MenuRenderer, kept_map: String = "") -> void:
	var maps: Array[Dictionary] = HostChoices.maps(str(_value.call("network.host_gametype")),
		bool(_value.call(HostChoices.TEST_WORLDS_SETTING)))
	screen.set_list("maps", maps, HostChoices.kept_or(maps, kept_map, HostChoices.selected(maps, _chosen_map())))


## Asked first by hosting and the note: with an empty picker, `_chosen_map` would fall
## back to a map the picker no longer offers.
func _has_no_map() -> bool:
	var screen: MenuRenderer = _renderer.call()
	return screen != null and screen.list_choice("maps").is_empty()


## The catalogue's default while the screen has yet to be built.
func _chosen_map() -> String:
	var screen: MenuRenderer = _renderer.call()
	var chosen: String = "" if screen == null else screen.list_choice("maps")
	if not chosen.is_empty():
		return chosen
	return MapCatalogueSource.shared().default_id()


## One place, so the screen's line and the process's arguments come from the same rows.
func values() -> Dictionary:
	var held: Dictionary = {}
	for id: String in HostOptions.SETTING_IDS:
		held[id] = _value.call(id)
	return held


func _on_list(source: String, choice_id: String) -> void:
	if source == "maps":
		if _keep.is_valid():
			_keep.call(MAP_SETTING, choice_id)
		say_note()
		return
	if source == "addresses":
		say_advertised()


## The row and the clipboard (`copy_address`) must show the same string.
func say_advertised() -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	var line := HostOptions.advertised(screen.list_choice("addresses"),
		int(_value.call("network.host_port")))
	screen.set_row_text("advertised", "" if line.is_empty() else "Others join at  %s" % line)


func copy_address() -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	var line := HostOptions.advertised(screen.list_choice("addresses"),
		int(_value.call("network.host_port")))
	if line.is_empty():
		_say("There is no address to copy: this machine has none.")
		return
	_clipboard_set.call(line)
	_say("Copied  %s" % line)


## Why this cannot be hosted, or Single Player's mode notes. The child process's refusals go to
## its own log, so the menu would otherwise show only a connection timeout.
func say_note() -> void:
	var map_id := _chosen_map()
	var mode := str(_value.call("network.host_gametype"))
	if _has_no_map():
		_say(ModeChoice.no_map_words(mode))
		return
	var refused := HostOptions.refusal(map_id, mode, int(_value.call("network.host_bot_count")),
		int(_value.call("network.host_slots")), _map_unavailable(map_id))
	if not refused.is_empty():
		_say(refused)
		return
	_say(ModeChoice.status_notes(map_id, mode))


func _say(words: String) -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen != null:
		screen.set_row_text("status", words)
