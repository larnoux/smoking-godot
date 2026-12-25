# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## Configure and start the dedicated server through the same parser as the command line.
## This window monitors connected players. Live administration belongs to the admin panel.

const Source = preload("res://scripts/adapters/menu/menu_data_source.gd")
const Store = preload("res://scripts/gameplay/settings/settings_store.gd")
const Router = preload("res://scripts/presentation/menu/menu_router.gd")
const CleanSkin = preload("res://scripts/presentation/menu/menu_clean_skin.gd")
const MenuRenderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const MatchSetup = preload("res://scripts/presentation/menu/match_setup.gd")
const HostChoices = preload("res://scripts/presentation/menu/host_choices.gd")
const ServerProcess = preload("res://scripts/adapters/network_match/server_process.gd")
const HostOptions = preload("res://scripts/domain/network_match/host_options.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")

const SCREEN := "server_console"
## It holds the connected players' line.
const RUNNING_PAGE := "network"

## Disabled while a server is up: none can change under a running match, and a control
## that silently does nothing is worse than one visibly unavailable.
const GAME_ROWS: Array[String] = ["port", "map", "gametype", "bots", "difficulty", "bot_explore", "bot_plans", "slots",
	"frag_limit", "score_limit", "duel_limit", "time_limit", "friendly_fire", "voting", "movement_rules", "movement_steps",
	"team_roles", "respawns", "tickets"]

## "" while stopped, else the listening line. For a test.
signal server_state_changed(listening: String)

var _store: Store = null
var _router: Router = null
var _server: Node = null
var _failure: String = ""
## `server_ready` is the only place a refusal to start is named.
var _start_error: String = ""


func _ready() -> void:
	name = "ServerConsole"
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = Color("140f0a")
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(backdrop)

	var loaded := Source.load_all()
	if not bool(loaded["ok"]):
		# A broken manifest says so on screen rather than crashing to black.
		_failure = "menu data did not load: " + ", ".join(loaded["errors"] as Array)
		push_error(_failure)
		return
	_store = Store.new()
	_store.configure((loaded["settings"] as Dictionary)["by_id"])

	var centre := CenterContainer.new()
	centre.name = "Centre"
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(centre)

	_router = Router.new()
	_router.name = "MenuRouter"
	# This screen is the root, so Esc asks to leave: there is no menu to go back to.
	var problem := _router.configure(
		(loaded["screens"] as Dictionary)["by_id"], _store, CleanSkin.new(), SCREEN,
		[] as Array[String], {SCREEN: MatchSetup})
	centre.add_child(_router)
	if not problem.is_empty():
		_failure = "router refused to configure: " + problem
		push_error(_failure)
		return
	var setup := _setup()
	if setup != null:
		setup.set_viewer_plays(false)
	_router.intent_requested.connect(_on_intent)
	_router.exit_requested.connect(_on_exit)
	_store.changed.connect(_on_setting_changed)
	_bind()


## Why the console could not be built, or "".
func failure() -> String:
	return _failure


func server() -> Node:
	return _server


func running() -> bool:
	return _server != null and bool(_server.get("initialized"))


func _bind() -> void:
	var screen := _screen()
	if screen == null:
		return
	screen.list_selected.connect(_on_list)
	_refresh_lists()
	# Stop starts disabled, so the pair of buttons says which state the server is in.
	_lock_rows(false)
	_say_stopped()


func _screen() -> MenuRenderer:
	return null if _router == null else _router.renderer_for(SCREEN)


## Null when the router built something else.
func _setup() -> MatchSetup:
	return _screen() as MatchSetup


func _refresh_lists() -> void:
	var screen := _screen()
	if screen == null:
		return
	_list_maps(screen)
	screen.set_list("addresses", HostChoices.addresses())
	_say_advertised()


func _refilter_maps() -> void:
	var screen := _screen()
	if screen == null:
		return
	_list_maps(screen)
	_say_stopped()


func _list_maps(screen: MenuRenderer) -> void:
	var maps: Array[Dictionary] = HostChoices.maps(str(_store.value("network.host_gametype")),
		bool(_store.value(HostChoices.TEST_WORLDS_SETTING)))
	screen.set_list("maps", maps, HostChoices.selected(maps, _chosen_map()))


## A mode no staged map plays empties the picker; `_chosen_map` would then fall back to a
## map the picker does not offer, so Start and the note ask this first.
func _has_no_map() -> bool:
	var screen := _screen()
	return screen != null and screen.list_choice("maps").is_empty()


func _chosen_map() -> String:
	var screen := _screen()
	var chosen: String = "" if screen == null else screen.list_choice("maps")
	return chosen if not chosen.is_empty() else MapCatalogueSource.shared().default_id()


func _on_list(source: String, _choice_id: String) -> void:
	if source == "maps":
		_say_stopped()
		return
	if source == "addresses":
		_say_advertised()


func _on_setting_changed(id: String, _value: Variant) -> void:
	if id == "network.host_port":
		_say_advertised()
		return
	if id == "network.host_gametype":
		_refilter_maps()
		return
	if id in ["network.host_bot_count", "network.host_slots"]:
		_say_stopped()


func _on_intent(action: StringName) -> void:
	match String(action):
		"start_server":
			_start_server()
		"stop_server":
			_stop_server()
		"copy_address":
			_copy_address()
		"quit":
			_quit()


func _values() -> Dictionary:
	var values: Dictionary = {}
	for id: String in HostOptions.SETTING_IDS:
		values[id] = _store.value(id)
	return values


## `read_command_line` and `autostart` go off before the tree, as `_ready` acts on both:
## this window's command line is not a server's, and the operator opens the socket.
func _start_server() -> void:
	if running():
		_say("A server is already running. Stop it first.")
		return
	var map_id := _chosen_map()
	var mode := str(_store.value("network.host_gametype"))
	if _has_no_map():
		_say(ModeChoice.no_map_words(mode))
		return
	var refused := HostOptions.refusal(map_id, mode, int(_store.value("network.host_bot_count")),
		int(_store.value("network.host_slots")))
	if not refused.is_empty():
		_say(refused)
		return
	_say("Starting %s on %s..." % [
		HostOptions.label_for(HostOptions.effective_gametype(map_id, mode)), map_id])
	var scene: PackedScene = load(ServerProcess.SERVER_SCENE)
	_server = scene.instantiate()
	_server.set("read_command_line", false)
	_server.set("autostart", false)
	add_child(_server)
	# The launcher's `--flag=` words through its parser: setting `@export`s by name would be
	# a second mapping, and a misspelt property assigns nothing and reports nothing.
	_server.call("configure_from_args", ServerProcess.user_arguments(
		HostOptions.config(_values(), map_id)))
	_server.connect("client_welcomed", _on_client_welcomed)
	_server.connect("client_left", _on_client_left)
	# Seated on finishing loading, and again after a rebuilt match: "joining" until then.
	_server.connect("client_joined", _on_client_welcomed)
	_server.connect("reconfigured", _on_reconfigured)
	# Before `start`, which emits `server_ready` with the only account of a failure.
	_start_error = ""
	_server.connect("server_ready", _on_server_ready)
	await _server.call("start")
	if not bool(_server.get("initialized")):
		_say(HostOptions.explain_failure(_start_error, map_id))
		_drop_server()
		_lock_rows(false)
		return
	_lock_rows(true)
	_say_listening()
	_say_players()
	# Who has joined is what an operator watches now. Stopping leaves the page alone.
	var setup := _setup()
	if setup != null:
		setup.select_page(RUNNING_PAGE)


func _stop_server() -> void:
	if _server == null:
		_say("No server is running.")
		return
	_server.call("stop")
	_drop_server()
	_lock_rows(false)
	_say_stopped()
	_say_players()
	server_state_changed.emit("")


## Apart from `_stop_server`: a server that failed to start is dropped too.
func _drop_server() -> void:
	if _server == null:
		return
	_server.queue_free()
	_server = null


func _lock_rows(locked: bool) -> void:
	var screen := _screen()
	if screen == null:
		return
	for id: String in GAME_ROWS:
		screen.set_row_enabled(id, not locked)
	screen.set_row_enabled("start", not locked)
	screen.set_row_enabled("stop", locked)


## "" means it is up.
func _on_server_ready(error: String) -> void:
	_start_error = error


func last_start_error() -> String:
	return _start_error


## The arguments are unused: the list is asked of the server, so it cannot drift from it.
func _on_client_welcomed(_peer_id: int, _participant_id: String) -> void:
	_say_players()


func _on_client_left(_peer_id: int, _participant_id: String) -> void:
	_say_players()


## The admin panel rebuilt the match: both lines are read off the server again.
func _on_reconfigured(_summary: Dictionary) -> void:
	if not running():
		return
	_say_listening()
	_say_players()


## Listed, not counted: did the person who said they would join actually do so? Both of a
## duplicate name pair carry their slot in `display_name`, so no player is listed twice.
func _say_players() -> void:
	var screen := _screen()
	if screen == null:
		return
	if not running():
		screen.set_row_text("players", "")
		return
	var seats := int(_store.value("network.host_slots"))
	var bots := int(_store.value("network.host_bot_count"))
	var rows: Array = _server.call("connected_players")
	if rows.is_empty():
		screen.set_row_text("players",
			"Nobody has joined yet. %d seat%s free, %d bot%s playing." % [
				seats, "" if seats == 1 else "s", bots, "" if bots == 1 else "s"])
		return
	# Seated from the handshake, bodiless until loaded: not a stalled server.
	var listed: Array[String] = []
	var loading := 0
	for row: Dictionary in rows:
		var shown := str(row.get("display_name", ""))
		if bool(row.get("seated", true)):
			listed.append(shown)
		else:
			listed.append("%s (joining)" % shown)
			loading += 1
	var tail := ""
	if loading > 0:
		tail = "  -- %d still loading" % loading
	screen.set_row_text("players", "%d of %d seat%s: %s%s" % [
		rows.size(), seats, "" if seats == 1 else "s", ", ".join(listed), tail])


## Read off the running server, not the rows: a `du_` map overrules the mode. It names
## what is running, as a bare "listening" is read as a promise about the whole path.
func _say_listening() -> void:
	var where := _advertised()
	var mode := HostOptions.label_for(Gametype.catalogue_id_for(
		int(_server.get("session").match_state.gametype())))
	var detail := "%s on %s, %d bot%s, %d seat%s" % [
		mode, str(_server.get("fixture")),
		int(_server.get("bot_count")), "" if int(_server.get("bot_count")) == 1 else "s",
		int(_server.get("max_clients")), "" if int(_server.get("max_clients")) == 1 else "s"]
	var line := "Listening on port %d -- %s" % [int(_server.get("port")), detail]
	if not where.is_empty():
		line = "Listening at  %s  -- %s" % [where, detail]
	_say(line)
	server_state_changed.emit(line)


## A refusal if there is one, else the same mode notes as Create a server.
func _say_stopped() -> void:
	if running():
		return
	var map_id := _chosen_map()
	var mode := str(_store.value("network.host_gametype"))
	if _has_no_map():
		_say(ModeChoice.no_map_words(mode))
		return
	var refused := HostOptions.refusal(map_id, mode, int(_store.value("network.host_bot_count")),
		int(_store.value("network.host_slots")))
	if not refused.is_empty():
		_say(refused)
		return
	_say(ModeChoice.status_notes(map_id, mode))


func _advertised() -> String:
	var screen := _screen()
	if screen == null:
		return ""
	return HostOptions.advertised(screen.list_choice("addresses"),
		int(_store.value("network.host_port")))


func _say_advertised() -> void:
	var screen := _screen()
	if screen == null:
		return
	var line := _advertised()
	screen.set_row_text("advertised", "" if line.is_empty() else "Others join at  %s" % line)


func _copy_address() -> void:
	var line := _advertised()
	if line.is_empty():
		_say("There is no address to copy: this machine has none.")
		return
	DisplayServer.clipboard_set(line)
	_say("Copied  %s" % line)


func _say(words: String) -> void:
	var screen := _screen()
	if screen != null:
		screen.set_row_text("status", words)


## A running server is stopped first, so its clients are told rather than left waiting.
func _on_exit() -> void:
	_quit()


func _quit() -> void:
	if _server != null:
		_server.call("stop")
	get_tree().quit()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and _server != null:
		_server.call("stop")
