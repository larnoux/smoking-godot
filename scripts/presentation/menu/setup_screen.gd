# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The Single Player setup screen. Rendered from the manifest; here is what no manifest can state:
## the maps that exist now and what the rows add up to when Start is pressed.

const HostChoices = preload("res://scripts/presentation/menu/host_choices.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MenuRenderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const SetupRowValues = preload("res://scripts/domain/match/setup_row_values.gd")
const SpawnProvenance = preload("res://scripts/domain/maps/spawn_provenance.gd")
const MAP_SETTING := "match.map"

var _renderer: Callable
var _value: Callable
var _last_config: Callable
var _spawn_kind_error: Callable
var _keep: Callable


## `renderer()` is the screen's renderer or null; `last_config()` is the last match's config;
## `spawn_kind_error()` is why `--spawn-kinds=` was refused, or ""; `keep(id, value)` changes a setting.
func _init(renderer: Callable, value: Callable, last_config: Callable,
		spawn_kind_error: Callable, keep: Callable = Callable()) -> void:
	_renderer = renderer
	_value = value
	_last_config = last_config
	_spawn_kind_error = spawn_kind_error
	_keep = keep


func bind() -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	screen.list_selected.connect(_on_list)
	refresh(str(_value.call(MAP_SETTING)))


## Re-read on every visit: a map archive staged while the game runs should appear.
func refresh(kept_map: String = "") -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	var maps: Array[Dictionary] = HostChoices.maps(str(_value.call("match.gametype")),
		bool(_value.call(HostChoices.TEST_WORLDS_SETTING)))
	screen.set_list("maps", maps, HostChoices.kept_or(maps, kept_map, HostChoices.selected(maps, chosen_map())))
	say_note("")


func chosen_map() -> String:
	var screen: MenuRenderer = _renderer.call()
	var chosen: String = "" if screen == null else screen.list_choice("maps")
	if not chosen.is_empty():
		return chosen
	return str((_last_config.call() as Dictionary).get("fixture", MapCatalogueSource.shared().default_id()))


## Asked first by Start: with an empty picker, `chosen_map` would fall back to a map the
## picker no longer offers.
func has_no_map() -> bool:
	var screen: MenuRenderer = _renderer.call()
	return screen != null and screen.list_choice("maps").is_empty()


## Only a player's pick arrives here, so a map the list fell back to is never kept.
func _on_list(source: String, choice_id: String) -> void:
	if source == "maps":
		if _keep.is_valid():
			_keep.call(MAP_SETTING, choice_id)
		say_note("")


## Empty `text` says whatever is true at rest.
func say_note(text: String) -> void:
	var screen: MenuRenderer = _renderer.call()
	if screen == null:
		return
	screen.set_row_text("status", text if not text.is_empty() else _resting_note())


func _resting_note() -> String:
	# The mode first: a refusal stops Start outright, and would otherwise arrive as a token
	# seconds into loading a world.
	var mode: String = str(_value.call("match.gametype"))
	if has_no_map():
		return ModeChoice.no_map_words(mode)
	var map_id: String = chosen_map()
	var refused: String = ModeChoice.refusal(map_id, mode)
	if not refused.is_empty():
		return refused
	var about_the_mode: String = ModeChoice.status_notes(map_id, mode)
	if not about_the_mode.is_empty():
		return about_the_mode
	var spawn_kind_error: String = _spawn_kind_error.call()
	if not spawn_kind_error.is_empty():
		return "--spawn-kinds ignored: %s" % spawn_kind_error
	if SetupRowValues.spawn_filter_is_unusual(SpawnProvenance.load_test(), SpawnProvenance.allowed()):
		return ("Spawn pool: %s. Only a map left with no proven start at all refuses;"
			+ " bodies that share a point pass through each other, as the original does.") \
			% SpawnProvenance.describe()
	return ""
