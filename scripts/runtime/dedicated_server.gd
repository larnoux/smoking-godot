# SPDX-License-Identifier: GPL-2.0-or-later
## The dedicated server: it owns the only simulation, at 60 Hz, and believes nothing a client
## says about position, hits or time.
extends Node3D

signal server_ready(error: String)
signal client_welcomed(peer_id: int, participant_id: String)
signal client_joined(peer_id: int, participant_id: String)
signal client_left(peer_id: int, participant_id: String)
signal reconfigured(summary: Dictionary)

const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")
const HostCredential = preload("res://scripts/adapters/network_match/host_credential.gd")
const HostTether = preload("res://scripts/adapters/network_match/host_tether.gd")
const Provider = preload("res://scripts/adapters/network_match/remote_command_provider.gd")
const Roster = preload("res://scripts/domain/match/participant_roster.gd")
const ViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const RoundRules = preload("res://scripts/domain/modes/round_rules.gd")
const DuelRules = preload("res://scripts/domain/modes/duel_rules.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const ArenaFactory = preload("res://scripts/adapters/maps/map_arena_factory.gd")
const ModeStateFeed = preload("res://scripts/gameplay/network_match/mode_state_feed.gd")
const ServerMapSummary = preload("res://scripts/runtime/server_map_summary.gd")
const ServerInstruments = preload("res://scripts/gameplay/network_match/server_instruments.gd")
const LagCompensation = preload("res://scripts/gameplay/network_match/lag_compensation.gd")
const SpawnProvenance = preload("res://scripts/domain/maps/spawn_provenance.gd")
const JoinTarget = preload("res://scripts/domain/network_match/join_target.gd")
const ReconfigureReport = preload("res://scripts/domain/network_match/reconfigure_report.gd")
const ServerConsoleLines = preload("res://scripts/domain/network_match/server_console_lines.gd")
const PortMapper = preload("res://scripts/adapters/network_match/port_mapper.gd")
const PeerTable = preload("res://scripts/adapters/network_match/peer_table.gd")
const WebSocketLink = preload("res://scripts/adapters/network_match/web_socket_link.gd")
const ServerLinks = preload("res://scripts/adapters/network_match/server_links.gd")
const ReliablePacer = preload("res://scripts/adapters/network_match/reliable_pacer.gd")
const EventBatches = preload("res://scripts/adapters/network_match/event_batches.gd")
const EventOutbox = preload("res://scripts/adapters/network_match/event_outbox.gd")
const QuietSlots = preload("res://scripts/gameplay/network_match/quiet_slots.gd")
const SkipCorrection = preload("res://scripts/gameplay/network_match/skip_correction.gd")
const IntentDesk = preload("res://scripts/gameplay/network_match/intent_desk.gd")
const MatchAdmin = preload("res://scripts/gameplay/admin/match_admin.gd")
const AdminFeed = preload("res://scripts/gameplay/admin/admin_feed.gd")
const AdminPending = preload("res://scripts/domain/admin/admin_pending.gd")
const ReconfigureCheck = preload("res://scripts/domain/admin/reconfigure_check.gd")
const MatchConfigBuilder = preload("res://scripts/gameplay/match/match_config_builder.gd")
const MovementMatchRules = preload("res://scripts/adapters/movement/movement_match_rules.gd")
const MatchRuntimeBuilder = preload("res://scripts/runtime/match_runtime_builder.gd")
const MatchRuntime = preload("res://scripts/runtime/match_runtime.gd")
const VoteCodec = preload("res://scripts/adapters/network_match/vote_codec.gd")
const VoteServerLink = preload("res://scripts/runtime/vote_server_link.gd")

const TICK_RATE: int = 60
const TICK_DELTA: float = 1.0 / 60.0
## Anything that changes the wire contract or the rules a client predicts bumps this.
const BUILD_ID: String = "smoking-net-1"
## What waited out a stall arrives at once, and must not cost the request behind it its place.
const MAX_COMMAND_PACKETS_PER_TICK: int = Provider.MAX_QUEUE
const MAX_OTHER_PACKETS_PER_TICK: int = 16
const MAX_INTENTS_PER_TICK: int = 4
const REMATCH_DELAY_TICKS: int = 600
## A client loads the map and every character model before MSG_READY.
const READY_TIMEOUT_TICKS: int = 90 * TICK_RATE
## The longest a client may hold its seat while it downloads the map; its maps reports before MSG_WORLD_BUILT say so.
const FETCH_LIMIT_TICKS: int = 600 * TICK_RATE

@export var port: int = JoinTarget.DEFAULT_PORT
@export_range(1, 20) var max_clients: int = 8
@export_range(0, 20) var bot_count: int = 3
## Holds the bot slots past `bot_count`, asleep, for the admin's Add bot to wake.
var spare_bot_slots: bool = true
## A catalogue and wire map name, checked in `start` because an enum cannot list a private lane.
@export var fixture: String = "covered"
## Empty lets the map decide; `BG_MapPrefix` forces `du_` maps to Duel and `br_` to Bank Robbery.
@export var gametype: String = ""
@export var seed: int = 1858
## `fraglimit` 20 for (Team) Deathmatch, `scorelimit` 10 rounds won for Round Teamplay and Bank
## Robbery, `duellimit` 3 round wins for Duel (`g_main.c:243`, `:248`, `:249`). 0 is no limit.
@export_range(0, 999) var frag_limit: int = 20
@export_range(0, 999) var score_limit: int = RoundRules.DEFAULT_SCORE_LIMIT
@export_range(0, 999) var duel_limit: int = DuelRules.DEFAULT_DUEL_LIMIT
@export_range(0, 1800) var time_limit_seconds: int = 0
@export_enum("easy", "normal", "hard") var bot_difficulty: String = "easy"
@export_enum("explore", "classic") var bot_explore: String = "explore"
@export var bot_plans: bool = true

## `g_friendlyFire` (`g_main.c:267`) is on by default in Smokin' Guns, unlike Quake.
@export var friendly_fire: bool = true
@export var voting: bool = true

## `br_teamrole` (`g_main.c:254`), valued as `robbery_state.gd` `TEAMROLE_*`.
@export_range(0, 4) var br_teamrole: int = 0
## A port invention. No `GT_BR` round of the original respawns anybody.
@export_enum("none", "waves") var br_respawns: String = WaveRespawns.RESPAWNS_NONE
@export_range(WaveRespawns.MIN_TICKETS, WaveRespawns.MAX_TICKETS) var br_tickets: int = WaveRespawns.DEFAULT_TICKETS
@export_range(WaveRespawns.MIN_WAVE_SECONDS, WaveRespawns.MAX_WAVE_SECONDS) var br_wave_seconds: int = WaveRespawns.DEFAULT_WAVE_SECONDS
## "" resolves to `config/movement.cfg`; SMOKING_MOVEMENT_MODEL overrides. The welcome tells joiners.
@export var movement_model: String = MovementMatchRules.MODEL_UNSAID
## 8 ms is the original's command length; 16 is one velocity step a tick.
@export_enum("Vanilla (8 ms):8", "Per tick (16 ms):16") var velocity_step_msec: int = MovementMatchRules.VELOCITY_STEP_VANILLA_MSEC
## Degrees either side of the look. Not replicated: bot clients take `--bot-view-cone=`.
@export_range(10.0, 180.0, 0.25) var sight_cone_degrees: float = ViewCone.DEFAULT_DEGREES
## `--loadout=sandbox` is refused at start and on a rebuild, because the sandbox is single player only.
@export_enum("source_dm_economy") var loadout_profile: String = EconomyRules.NETWORK_PROFILE
## 2 is 30 Hz.
@export_range(1, 6) var snapshot_interval: int = 2
## 0 turns lag compensation off, like the original's `g_delagHitscan 0`.
@export_range(0, 1000) var max_rewind_ms: int = 350
@export var shot_debug: bool = false
@export var smooth_clients: bool = true
@export var bind_address: String = "*"
## Off by default, because nothing yet refuses a stranger who runs a matching build.
@export var upnp: bool = false
@export var read_command_line: bool = true
@export var autostart: bool = true
@export var diagnose: bool = false
var _diagnose_tick: int = 0
@export var report_path: String = ""
## Off leaves only the tick timer, which is how the cost of the rest is measured.
@export var instrument: bool = true
var ready_timeout_ticks: int = READY_TIMEOUT_TICKS
## Empty, as from a command line or the server window, is a server nobody in the match can admin.
var host_secret: PackedByteArray = PackedByteArray()

## A refused start or rebuild keeps what it built up to the refusal until the next teardown.
var runtime: MatchRuntime = null
var session: Node3D
## Unrotated at the origin, so a client's copy of a box fixture has the same world positions.
var _world_root: Node3D = null
var arena: RefCounted
var lag_compensation: RefCounted
var links: ServerLinks = _new_links()
## The ones on `port`; `links` holds every listener.
var api: SceneMultiplayer:
	get:
		return links.main.api
	set(value):
		links.main.api = value
var peer: MultiplayerPeer:
	get:
		return links.main.peer
	set(value):
		links.main.peer = value
## A WebSocket on `port` in place of ENet.
var websocket: bool = false
## A WebSocket beside whatever listens on `port`; 0 for none.
var websocket_port: int = 0
## This machine alone, because a web server in front of it ends the encryption.
var websocket_bind: String = "127.0.0.1"
## Never waited on. It works on a thread, and the tick only reads its state.
var port_mapper: RefCounted = null
var _port_mapping_reported: bool = false
var initialized: bool = false
var server_tick: int = 0
var match_generation: int = 1
var counters: Dictionary = {"packets": 0, "rejected_packets": 0, "flooded": 0, "snapshots_sent": 0, "snapshot_parts_sent": 0, "events_sent": 0, "joins": 0, "leaves": 0, "owner_states_sent": 0, "auth_rejected": 0, "commands_accepted": 0, "intents_accepted": 0, "intents_refused": 0, "intents_malformed": 0, "intents_rate_limited": 0, "welcomes": 0, "not_ready_packets": 0, "ready_timeouts": 0, "loading_giveups": 0, "admin_accepted": 0, "admin_refused": 0, "admin_malformed": 0, "admin_rate_limited": 0, "admin_not_host": 0, "host_proofs_refused": 0, "maps_reports": 0, "rewelcomes": 0, "reconfigures": 0, "reconfigures_refused": 0, "stale_loading_packets": 0, "reliable_deferred": 0, "take_overs": 0, "owner_changes_sent": 0, "snapshots_held_back": 0}

var _peers: PeerTable = PeerTable.new()
var _peer_slots: Dictionary:
	get:
		return _peers.slots
var _slot_peers: Dictionary:
	get:
		return _peers.slot_peers
## A label, never identity; read through `peer_name` / `peer_display_name`.
var _peer_names: Dictionary:
	get:
		return _peers.names
## By answered peer, "" if refused. Godot reports a mid-handshake hang-up as a failed authentication.
var _authenticating_names: Dictionary = {}
var _loading_peers: Dictionary:
	get:
		return _peers.loading
## A peer here, until its MSG_WORLD_BUILT, is sent only the reliable event stream.
var _building_peers: Dictionary:
	get:
		return _peers.building
var _stale_world_builts: Dictionary:
	get:
		return _peers.stale_world_builts
var _rewelcomed_loading: Dictionary:
	get:
		return _peers.rewelcomed_loading
var _predicting_peers: Dictionary:
	get:
		return _peers.predicting
var _providers: Dictionary:
	get:
		return _peers.providers
var _slot_index: Dictionary = {}
var _quiet_slots: QuietSlots = QuietSlots.new(TICK_RATE)
var _skip_correction: SkipCorrection = SkipCorrection.new(TICK_RATE)
var _guessed_places: Dictionary = {}
## Decided once per slot, so every client shows the same player there for the whole match.
var _character_ids: Dictionary = {}
var _last_owner_state: Dictionary:
	get:
		return _peers.last_owner_state
var _event_outbox: EventOutbox = _new_event_outbox()
var _votes: VoteServerLink = VoteServerLink.new(self)
## Sent after the events.
var _pending_owner_changes: Dictionary:
	get:
		return _peers.pending_owner_changes
var _reliable_outbox: Dictionary:
	get:
		return _peers.reliable_outbox
var _reliable_spent: Dictionary:
	get:
		return _peers.reliable_spent
var _reliable_pacer: ReliablePacer = ReliablePacer.new(_peers.reliable_outbox, _peers.reliable_spent)
var _command_packets_this_tick: Dictionary = {}
var _other_packets_this_tick: Dictionary = {}
var _intents_this_tick: Dictionary = {}
var _rematch_at_tick: int = -1
## A port option: the original always reloads the map at intermission (`g_main.c` `ExitLevel`).
var auto_rematch: bool = true
var _participant_ids: PackedStringArray = PackedStringArray()

var _instruments: ServerInstruments = ServerInstruments.new()
var _peer_stats: Dictionary:
	get:
		return _peers.stats
var _departed_peers: Array[Dictionary] = []
var _report_written: bool = false


func _ready() -> void:
	if read_command_line:
		configure_from_args(OS.get_cmdline_user_args())
		host_secret = HostCredential.take_from_environment()
	if _host_is_gone():
		_quit_without_host()
		return
	if autostart:
		start()


## A map or mode is taken as written and refused in `start`.
func configure_from_args(arguments: PackedStringArray) -> void:
	var named: Dictionary = MatchConfigBuilder.server_arguments(arguments)
	for option: String in named:
		set(option, named[option])
	for argument: String in arguments:
		if argument.begins_with("--port="):
			port = clampi(argument.trim_prefix("--port=").to_int(), 1, 65535)
		elif argument.begins_with("--host-tether="):
			_watch_host(argument.trim_prefix("--host-tether=").to_int())
		elif argument.begins_with("--max-rewind-ms="):
			max_rewind_ms = clampi(argument.trim_prefix("--max-rewind-ms=").to_int(), 0, 1000)
		elif argument == "--shot-debug":
			shot_debug = true
		elif argument.begins_with("--snapshot-interval="):
			snapshot_interval = clampi(argument.trim_prefix("--snapshot-interval=").to_int(), 1, 6)
		elif argument.begins_with("--bind="):
			bind_address = argument.trim_prefix("--bind=")
		elif argument == "--websocket":
			websocket = true
		elif argument.begins_with("--websocket-port="):
			websocket_port = clampi(argument.trim_prefix("--websocket-port=").to_int(), 1, 65535)
		elif argument.begins_with("--websocket-bind="):
			websocket_bind = argument.trim_prefix("--websocket-bind=")
		elif argument == "--upnp":
			upnp = true
		elif argument == "--diagnose":
			diagnose = true
		elif argument.begins_with("--report="):
			report_path = argument.trim_prefix("--report=")
		elif argument == "--no-instrument":
			instrument = false
	_apply_spawn_filter(arguments)


const HOST_CHECK_SECONDS: float = 1.0
var _host_tether: HostTether = null


func _watch_host(tether_port: int) -> void:
	_host_tether = HostTether.new()
	_host_tether.attach(tether_port)
	var timer := Timer.new()
	timer.process_mode = Node.PROCESS_MODE_ALWAYS
	timer.wait_time = HOST_CHECK_SECONDS
	timer.autostart = true
	timer.timeout.connect(func() -> void:
		if _host_is_gone():
			timer.stop()
			_quit_without_host())
	add_child(timer)


func _host_is_gone() -> bool:
	return _host_tether != null and not _host_tether.holds()


func _quit_without_host() -> void:
	print("[server] the game that started this server is gone; stopping")
	get_tree().quit()


## As in local play, a rejected `--spawn-kinds=` is not widened, and no flag at all gets `PLAY_DEFAULT`.
func _apply_spawn_filter(arguments: PackedStringArray) -> void:
	var rejected := SpawnProvenance.apply_command_line(arguments)
	if not rejected.is_empty():
		printerr("[server] SPAWN_FILTER_REJECTED %s" % rejected)
	# The roster the match starts with, not `_roster_size()`. A map that seats the start must not
	# read as short because an admin might wake more bots (`choose_team_spawn` ghosts a woken bot).
	SpawnProvenance.require_seats(max_clients + bot_count)
	print("[server] SPAWN_FILTER %s, for %d seat(s)"
		% [SpawnProvenance.apply_play_default(), SpawnProvenance.required_seats()])


## Those past `bot_count` start asleep; an oversized request is refused in `_launch_for`.
func _bot_slots_total() -> int:
	if not spare_bot_slots:
		return bot_count
	return maxi(bot_count, mini(Roster.MAX_BOTS, Roster.MAX_PARTICIPANTS - max_clients))


## A client sizes its box fixture by the welcome's `participant_ids`; a mismatch means walls the server lacks.
func _roster_size() -> int:
	return max_clients + _bot_slots_total()


func start() -> void:
	if initialized:
		return
	var error: String = await _build_match({}, false)
	if _host_is_gone():
		_quit_without_host()
		return
	if error.is_empty():
		error = _open_network()
	if error.is_empty():
		initialized = true
		_votes.open(voting)
		# Print the effective mode, because `BG_MapPrefix` may have overridden `--gametype=`.
		var running_mode: String = Gametype.spawn_key_for(int(session.match_state.gametype()))
		print("[server] listening on %s:%d fixture=%s gametype=%s bots=%d slots=%d loadout=%s build=%s%s" % [bind_address, port, fixture, running_mode, bot_count, max_clients, loadout_profile, BUILD_ID, _map_summary()])
		if websocket_port > 0:
			print("[server] listening for WebSockets on %s:%d" % [websocket_bind, websocket_port])
		if upnp:
			port_mapper = PortMapper.new()
			port_mapper.begin(port)
	else:
		push_error(ServerConsoleLines.failed_to_start(error))
	server_ready.emit(error)
	if not error.is_empty():
		_exit_unstarted(error)


## Lets a launcher script tell a server that never opened its port from one that came up.
const EXIT_START_FAILED: int = 1


## The server window clears both flags and shows the failure on screen instead.
func _exit_unstarted(error: String) -> void:
	if not (read_command_line and autostart):
		return
	printerr(ServerConsoleLines.exiting_unstarted(EXIT_START_FAILED, error))
	get_tree().quit(EXIT_START_FAILED)


func _fixture_is_map() -> bool:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(fixture)
	return entry != null and entry.is_map()


## A subclass overrides this to stand a server on a world the catalogue cannot give it.
func _build_world() -> String:
	var world: Dictionary = MatchRuntimeBuilder.standard_world(_match_request({}))
	if world["world_root"] != null:
		_world_root = world["world_root"]
	if world["arena"] != null:
		arena = world["arena"]
	return str(world["error"])


func _world_step() -> Dictionary:
	var error: String = _build_world()
	return {"error": error, "world_root": _world_root, "arena": arena}


func _match_request(plan: Dictionary) -> MatchRuntimeBuilder.Request:
	var request: MatchRuntimeBuilder.Request = MatchRuntimeBuilder.Request.new()
	request.profile = MatchRuntime.PROFILE_SERVER
	request.parent = self
	request.world_id = fixture
	request.world_parent_name = "World"
	request.roster_size = _roster_size()
	request.require_playable = true
	request.world_step = _world_step
	request.config_source = _launch_for
	request.seat_plan = plan
	request.visibility_warning = "[server] the map offers no visibility data, the bots' exploration rules nothing out: %s"
	request.hooks = ServerHooks.new(self)
	return request


## Keeps what came back even when refused, because the builder frees only a rebuild that a stop abandoned.
func _build_match(plan: Dictionary, rebuilding: bool) -> String:
	var request: MatchRuntimeBuilder.Request = _match_request(plan)
	if rebuilding:
		request.still_wanted = func() -> bool: return initialized
	var built: MatchRuntime = await MatchRuntimeBuilder.build(request)
	runtime = built
	if built.is_disposed():
		arena = null
		_world_root = null
	_adopt(built)
	return built.error


func _adopt(built: MatchRuntime) -> void:
	if is_instance_valid(built.session):
		session = built.session
	if built.arena != null:
		arena = built.arena


## Each hook calls the server's own method, so a subclass still overrides a method of the server.
class ServerHooks extends MatchRuntimeBuilder.Hooks:
	var _server: Node

	func _init(server: Node) -> void:
		_server = server

	func session_created(built: MatchRuntime) -> void:
		_server.call(&"_on_session_created", built)

	func services_ready(built: MatchRuntime) -> String:
		return str(_server.call(&"_on_services_ready", built))


func _map_summary() -> String:
	var is_map: bool = arena != null and _fixture_is_map()
	var entities: int = runtime.interactions.replicated_entity_ids().size() if is_map and runtime != null and is_instance_valid(runtime.interactions) else 0
	return ServerMapSummary.summary(arena, is_map, fixture, entities)


## So a start refused later leaves both members set.
func _on_session_created(built: MatchRuntime) -> void:
	session = built.session
	arena = built.arena


## Refuses a `dm_` map with no team spawn pair for Round Teamplay, where the original divides by zero.
## A refusal leaves the session in the tree and uninitialized.
func _launch_for(built_arena: RefCounted) -> Dictionary:
	return MatchConfigBuilder.from_server_values({
		"bot_count": bot_count, "human_slots": max_clients, "vacant_slots": true, "seed": seed, "bot_slots_total": _bot_slots_total(),
		"bot_difficulty": bot_difficulty, "bot_explore": bot_explore, "bot_plans": bot_plans, "frag_limit": frag_limit, "score_limit": score_limit, "duel_limit": duel_limit, "time_limit_seconds": time_limit_seconds,
		"loadout_profile": loadout_profile, "sight_cone_degrees": sight_cone_degrees,
		"fixture": fixture, "gametype": gametype, "friendly_fire": friendly_fire, "br_teamrole": br_teamrole,
		"br_respawns": br_respawns, "br_tickets": br_tickets, "br_wave_seconds": br_wave_seconds,
		"movement_model": movement_model, "velocity_step_msec": velocity_step_msec,
	}, Callable(built_arena, &"validate"))


## Runs after the session is seated with this node as its clock and a map's interactions attached.
func _on_services_ready(_built: MatchRuntime) -> String:
	_participant_ids = PackedStringArray(session.match_state.participant_ids)
	for index: int in _participant_ids.size():
		_slot_index[_participant_ids[index]] = index
		_assign_character(_participant_ids[index])
	lag_compensation = LagCompensation.new(session)
	lag_compensation.max_rewind_ticks = roundi(float(max_rewind_ms) * float(TICK_RATE) / 1000.0)
	lag_compensation.debug = shot_debug
	if shot_debug:
		print(ServerConsoleLines.SHOT_DEBUG_ON)
	session.shot_rewind = lag_compensation
	session.before_first_bot_turn = _send_events
	session.combat_event.connect(_on_combat_event)
	session.participant_respawned.connect(_on_participant_respawned)
	session.match_finished.connect(_on_match_finished)
	return ""


func _open_network() -> String:
	var listener: MultiplayerPeer = null
	if websocket:
		listener = WebSocketLink.listen(port, "*" if bind_address.is_empty() else bind_address)
		if listener == null:
			return "listen_failed:%s" % error_string(ERR_CANT_CREATE)
	else:
		var enet := ENetMultiplayerPeer.new()
		var result: Error = ServerLinks.listen_enet(enet, port, bind_address, max_clients)
		if result != OK:
			return "listen_failed:%s" % error_string(result)
		listener = enet
	var listeners: Array[MultiplayerPeer] = [listener]
	if websocket_port > 0:
		var beside: MultiplayerPeer = WebSocketLink.listen(websocket_port, websocket_bind)
		if beside == null:
			listener.close()
			return "websocket_listen_failed:%s:%d is taken, or is not an address of this machine" % [websocket_bind, websocket_port]
		listeners.append(beside)
	links.open(get_tree(), get_path(), listeners, max_clients)
	return ""


func _new_links() -> ServerLinks:
	var made := ServerLinks.new()
	made.auth_received.connect(_on_auth)
	made.auth_failed.connect(_on_auth_failed)
	made.peer_connected.connect(_on_peer_connected)
	made.peer_disconnected.connect(_on_peer_disconnected)
	made.packet_received.connect(_on_peer_packet)
	return made


func stop() -> void:
	# Released above the guard, because a router mapping outlives the process.
	if port_mapper != null:
		port_mapper.release()
		port_mapper = null
	if not initialized:
		return
	for peer_id: int in _peer_slots.keys():
		_send_to(peer_id, Protocol.encode_disconnect("server_shutdown"), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	links.poll()
	links.close()
	initialized = false


func _on_auth(peer_id: int, data: PackedByteArray) -> void:
	# Godot calls this for every auth packet until the peer is admitted or closed.
	if _authenticating_names.has(peer_id):
		return
	var auth: Dictionary = Protocol.decode_auth(data)
	var reason := ""
	if auth.is_empty():
		reason = "malformed_auth"
	elif int(auth.protocol) != Protocol.PROTOCOL_VERSION:
		reason = "protocol_mismatch"
	elif str(auth.build) != BUILD_ID:
		reason = "build_mismatch"
	elif str(auth.fixture) != fixture and not str(auth.fixture).is_empty():
		reason = "fixture_mismatch"
	elif session.seat_for_join().has("reason"):
		# Nothing is reserved here: `_on_peer_connected` asks again for the seat really taken.
		reason = "server_full"
	_authenticating_names[peer_id] = str(auth.name) if reason.is_empty() else ""
	var reply: PackedByteArray = Protocol.encode_auth_reply(reason.is_empty(), reason)
	if reason.is_empty():
		links.accept_auth(peer_id, reply)
	else:
		counters.auth_rejected += 1
		links.refuse_auth(peer_id, reply, func() -> void: _authenticating_names.erase(peer_id))


func _on_auth_failed(peer_id: int) -> void:
	counters.auth_rejected += 1
	_authenticating_names.erase(peer_id)


## Held while the joiner's world loads, so nothing offers, closes or pays it back meanwhile.
func _seat_a_joiner() -> Dictionary:
	return session.reserve_join_seat()


func _welcome_fields(slot: String) -> Dictionary:
	return {
		"slot": int(_slot_index[slot]), "participant_ids": _participant_ids, "human_ids": PackedStringArray(session.human_ids),
		"fixture": fixture, "tick_rate": TICK_RATE, "snapshot_interval": snapshot_interval, "match_generation": match_generation,
		"weapon_ids": Protocol.SOURCE_WEAPON_IDS, "character_ids": Protocol.build_character_ids(),
		# The limit the mode installed, which can differ from the `frag_limit` option.
		"frag_limit": int(session.match_state.frag_limit), "time_limit_ms": int(session.match_state.time_limit_ms),
		"server_tick": server_tick, "bot_count": session.awake_bot_count(),
		"gametype": int(session.match_state.gametype()),
		# From the map's intermission entities: part N's name is at index N-1.
		"duel_part_names": _duel_part_names(),
	}.merged(_movement_fields())


func _movement_fields() -> Dictionary:
	return session.movement_rules.welcome_fields()


func _on_peer_connected(peer_id: int) -> void:
	# Taken before the early return, so a peer turned away leaves no entry behind.
	var chosen_name: String = str(_authenticating_names.get(peer_id, ""))
	_authenticating_names.erase(peer_id)
	var seated: Dictionary = _seat_a_joiner()
	if seated.has("reason"):
		print(ServerConsoleLines.peer_refused(peer_id, str(seated["reason"])))
		_send_to(peer_id, Protocol.encode_disconnect("server_full"), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		links.disconnect_peer(peer_id)
		return
	var slot: String = str(seated["slot"])
	links.tune(peer_id)
	var provider := Provider.new()
	_peers.admit(peer_id, slot, chosen_name, provider)
	# Empty shows as "UnnamedPlayer" and duplicates are kept, as in the original (`g_client.c:1199`).
	session.set_display_name(slot, chosen_name)
	_peer_stats[peer_id] = {"peer_id": peer_id, "slot": slot, "welcomed_tick": server_tick, "world_built_tick": -1, "joined_tick": -1, "bytes_in": 0, "bytes_out": 0, "max_queue_depth": 0}
	_assign_character(slot)
	_peers.mark_loading(peer_id, server_tick)
	counters.welcomes += 1
	_send_to(peer_id, Protocol.encode_welcome(_welcome_fields(slot)), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	_send_to(peer_id, Protocol.encode_names(session.display_names()), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	if not host_secret.is_empty():
		_peers.host_nonces[peer_id] = HostCredential.nonce()
		_send_to(peer_id, Protocol.encode_host_challenge(_peers.host_nonces[peer_id]), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	print(ServerConsoleLines.peer_welcomed(peer_id, slot, chosen_name))
	client_welcomed.emit(peer_id, slot)


func _on_world_built(peer_id: int) -> void:
	if not _building_peers.has(peer_id):
		return
	_building_peers.erase(peer_id)
	var stats: Variant = _peer_stats.get(peer_id)
	if stats != null:
		(stats as Dictionary).world_built_tick = server_tick
	_send_map_state(peer_id)
	_send_body_state(peer_id)
	_send_item_state(peer_id)
	_send_gatling_state(peer_id)
	# Duel and round state are broadcast on change only, so a joiner is sent them here.
	var duel: Dictionary = ModeStateFeed.duel_state(session, _participant_ids.size())
	if not duel.is_empty():
		_send_to(peer_id, Protocol.encode_duel_state(duel), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	var round_state: Dictionary = _round_state()
	if not round_state.is_empty():
		_send_to(peer_id, Protocol.encode_round_state(round_state), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


## Commands are expected from here on, so loading time is never time frozen in the world.
func _seat_peer(peer_id: int) -> void:
	if not _loading_peers.has(peer_id) or not _peer_slots.has(peer_id):
		return
	# For a client that skipped MSG_WORLD_BUILT.
	_on_world_built(peer_id)
	_peers.mark_seated(peer_id)
	var slot: String = _peer_slots[peer_id]
	var provider: RefCounted = _providers[slot]
	# Nothing sent while loading is a command for this life.
	provider.clear_pending()
	lag_compensation.track_shooter(slot, provider)
	session.activate_seat(slot, provider)
	counters.joins += 1
	var stats: Variant = _peer_stats.get(peer_id)
	if stats != null:
		(stats as Dictionary).joined_tick = server_tick
	print(ServerConsoleLines.peer_joined(peer_id, slot, server_tick - int((stats as Dictionary).welcomed_tick) if stats != null else -1))
	_admin_feed.due = true
	_votes.joined(peer_id)
	client_joined.emit(peer_id, slot)


func is_peer_seated(peer_id: int) -> bool:
	return _peer_slots.has(peer_id) and not _loading_peers.has(peer_id)


func _release_loading_peer(peer_id: int, reason: String) -> void:
	if not _loading_peers.has(peer_id):
		return
	counters.loading_giveups += 1
	print(ServerConsoleLines.peer_gave_up(peer_id, reason))
	_drop_loading_peer(peer_id)


func _expire_loading_peers() -> void:
	for peer_id: int in _loading_peers.keys():
		if server_tick - int(_loading_peers[peer_id]) < ready_timeout_ticks:
			continue
		counters.ready_timeouts += 1
		print(ServerConsoleLines.peer_never_ready(peer_id))
		_send_to(peer_id, Protocol.encode_disconnect("not_ready_in_time"), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		_drop_loading_peer(peer_id)


func _drop_loading_peer(peer_id: int) -> void:
	_peers.end_loading(peer_id)
	# Disconnect later, because an immediate disconnect drops the queued reason with it.
	links.disconnect_later(peer_id)
	# The transport's own disconnect arrives later and finds nothing left to do.
	_on_peer_disconnected(peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	if not _peers.holds(peer_id):
		_peers.release(peer_id)
		return
	var slot: String = _peer_slots[peer_id]
	# Before the release, so the retired record keeps the peer's name.
	_retire_peer_stats(peer_id, slot)
	_peers.release(peer_id)
	session.set_display_name(slot, "", true)
	_missing_cache.clear()
	lag_compensation.forget_shooter(slot)
	# Also gives back a seat reserved for a peer that dropped while loading.
	session.release_seat(slot)
	_admin_feed.due = true
	_votes.left(peer_id)
	counters.leaves += 1
	print(ServerConsoleLines.peer_left(peer_id, slot))
	client_left.emit(peer_id, slot)


func _on_peer_packet(peer_id: int, packet: PackedByteArray) -> void:
	counters.packets += 1
	if instrument:
		_instruments.bytes_in += packet.size()
		var stats: Variant = _peer_stats.get(peer_id)
		if stats != null:
			(stats as Dictionary).bytes_in += packet.size()
	var message: int = Protocol.message_id(packet)
	if _is_flooding(peer_id, message):
		counters.flooded += 1
		return
	if not _peer_slots.has(peer_id):
		return
	var slot: String = _peer_slots[peer_id]
	if message == Protocol.MSG_HOST_PROOF:
		_handle_host_proof(peer_id, packet)
		return
	if _loading_peers.has(peer_id):
		if message == Protocol.MSG_WORLD_BUILT and int(_stale_world_builts.get(peer_id, 0)) > 0:
			# The answer to a welcome a reconfigure replaced.
			_stale_world_builts[peer_id] = int(_stale_world_builts[peer_id]) - 1
			if int(_stale_world_builts[peer_id]) <= 0:
				_stale_world_builts.erase(peer_id)
			counters.stale_loading_packets += 1
		elif message == Protocol.MSG_WORLD_BUILT:
			# Read before the first snapshot, so its first aim suffix has the asked-for shape.
			if bool(Protocol.decode_world_built(packet).get("predicts_aim", false)):
				_predicting_peers[peer_id] = true
			_on_world_built(peer_id)
		elif message == Protocol.MSG_MAPS_REPORT:
			_on_maps_report(peer_id, packet)
			_peers.still_fetching(peer_id, server_tick, FETCH_LIMIT_TICKS)
		elif message == Protocol.MSG_READY and _rewelcomed_loading.has(peer_id) and _building_peers.has(peer_id):
			counters.stale_loading_packets += 1
		elif message == Protocol.MSG_READY:
			_seat_peer(peer_id)
		elif message == Protocol.MSG_DISCONNECT:
			_release_loading_peer(peer_id, str(Protocol.decode_disconnect(packet).get("reason", "client_left_while_loading")))
		else:
			counters.not_ready_packets += 1
		return
	match message:
		Protocol.MSG_READY, Protocol.MSG_WORLD_BUILT:
			pass
		Protocol.MSG_COMMANDS:
			var decoded: Dictionary = Protocol.decode_commands(packet)
			if not bool(decoded.ok):
				counters.rejected_packets += 1
				return
			var provider: RefCounted = _providers[slot]
			counters.commands_accepted += provider.push_batch(int(decoded.newest_seq), decoded.commands, int(decoded.render_tick))
			lag_compensation.note_commands(slot, int(decoded.newest_seq), (decoded.commands as Array).size(), float(decoded.render_time))
			# A bot the player drives shoots with these commands, rewound to what they saw.
			var body: String = _body_of(slot)
			if body != slot:
				lag_compensation.note_commands(body, int(decoded.newest_seq), (decoded.commands as Array).size(), float(decoded.render_time))
			# Read right after a push, because the snapshot's depth is read after the tick and misses the peak.
			if instrument and _peer_stats.has(peer_id):
				var peer_record: Dictionary = _peer_stats[peer_id]
				peer_record.max_queue_depth = maxi(int(peer_record.max_queue_depth), int(provider.pending_count()))
		Protocol.MSG_RESPAWN_REQUEST:
			session.request_respawn(slot)
		Protocol.MSG_INTENT:
			_handle_intent(peer_id, slot, packet)
		Protocol.MSG_ADMIN:
			_handle_admin(peer_id, packet)
		Protocol.MSG_MAPS_REPORT:
			_on_maps_report(peer_id, packet)
		_ when VoteCodec.FROM_CLIENT.has(message):
			_votes.receive(peer_id, packet)
		_:
			counters.rejected_packets += 1


func _is_flooding(peer_id: int, message: int) -> bool:
	var is_command: bool = message == Protocol.MSG_COMMANDS
	var counts: Dictionary = _command_packets_this_tick if is_command else _other_packets_this_tick
	var seen: int = int(counts.get(peer_id, 0)) + 1
	counts[peer_id] = seen
	return seen > (MAX_COMMAND_PACKETS_PER_TICK if is_command else MAX_OTHER_PACKETS_PER_TICK)


## An accepted intent sends its owner state at once, so no answer arrives ahead of its wallet.
func _handle_intent(peer_id: int, slot: String, packet: PackedByteArray) -> void:
	var intent: Dictionary = Protocol.decode_intent(packet)
	if intent.is_empty():
		counters.rejected_packets += 1
		counters.intents_malformed += 1
		return
	var seen: int = int(_intents_this_tick.get(peer_id, 0)) + 1
	_intents_this_tick[peer_id] = seen
	var result: Dictionary = {}
	if seen > MAX_INTENTS_PER_TICK:
		counters.intents_rate_limited += 1
		result = {"accepted": false, "reason": "rate_limited"}
	else:
		result = IntentDesk.apply(session, slot, _body_of(slot), _participant_ids, intent)
	var accepted: bool = bool(result.get("accepted", false))
	counters["intents_accepted" if accepted else "intents_refused"] += 1
	var answer: Dictionary = {
		"kind": Protocol.EVENT_INTENT_RESULT, "request": int(intent.request), "intent": str(intent.kind),
		"accepted": accepted, "reason": str(result.get("reason", "")),
	}
	if str(intent.kind) == Protocol.INTENT_PURCHASE:
		answer["item_id"] = str(intent.item)
		answer["transaction"] = Protocol.wire_safe(result)
	if str(intent.kind) == Protocol.INTENT_TEAM:
		# Every refusal carries the same three keys; -1 is `TeamState.TEAM_NONE`.
		answer["from"] = int(result.get("from", -1))
		answer["to"] = int(result.get("to", -1))
		answer["bot_moved"] = str(result.get("bot_moved", ""))
	# An accepted takeover sends none here. The new body's state follows its queued owner change.
	if accepted and not _pending_owner_changes.has(peer_id):
		_send_owner_state(peer_id, _replica_of(_body_slot(peer_id), true))
	_event_outbox.queue_for(peer_id, answer)


## Each accepted command rebroadcasts the whole admin state to everybody.
const MAX_ADMIN_PER_SECOND: int = 10

var _admin_feed: AdminFeed = _new_admin_feed()
var _admin_stamps: Dictionary:
	get:
		return _peers.admin_stamps


func _handle_host_proof(peer_id: int, packet: PackedByteArray) -> void:
	var nonce: PackedByteArray = _peers.host_nonces.get(peer_id, PackedByteArray())
	_peers.host_nonces.erase(peer_id)
	if not HostCredential.accepts(host_secret, nonce, Protocol.decode_host_proof(packet)):
		counters.host_proofs_refused += 1
		return
	_peers.hosts[peer_id] = true
	_send_to(peer_id, Protocol.encode_host_granted(), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	print(ServerConsoleLines.host_proven(peer_id, peer_display_name(peer_id)))


## The only gate: the client hides the panel, but any client can send this.
func _handle_admin(peer_id: int, packet: PackedByteArray) -> void:
	var asked: Dictionary = Protocol.decode_admin(packet)
	if asked.is_empty():
		counters.rejected_packets += 1
		counters.admin_malformed += 1
		return
	var request: int = int(asked["request"])
	var window: Array = _admin_stamps.get(peer_id, [])
	while not window.is_empty() and server_tick - int(window[0]) >= TICK_RATE:
		window.pop_front()
	if window.size() >= MAX_ADMIN_PER_SECOND:
		counters.admin_rate_limited += 1
		_send_to(peer_id, Protocol.encode_admin_result(request, false, "too_fast"), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		return
	window.append(server_tick)
	_admin_stamps[peer_id] = window
	if not _peers.hosts.has(peer_id):
		counters.admin_not_host += 1
		_send_to(peer_id, Protocol.encode_admin_result(request, false, "not_host"), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		return
	var command: Dictionary = asked["command"]
	var result: Dictionary = MatchAdmin.apply(session, command, peer_display_name(peer_id), self)
	var accepted: bool = bool(result.get("accepted", false))
	var reason: String = str(result.get("reason", "")).left(Protocol.MAX_ADMIN_TOKEN)
	counters["admin_accepted" if accepted else "admin_refused"] += 1
	_send_to(peer_id, Protocol.encode_admin_result(request, accepted, reason), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	if accepted:
		_admin_feed.revision += 1
		if str(command["op"]) == "apply":
			_apply_by = peer_display_name(peer_id)
			# Nothing else would land an "After this match" asked once the results are up.
			_arm_match_end_landing()
		_countdown_second = _countdown_second_now()
		print(ServerConsoleLines.admin_asked(peer_display_name(peer_id), str(command["op"])))
		_admin_feed.due = true


func _new_admin_feed() -> AdminFeed:
	return AdminFeed.new(
			func(revision: int) -> Dictionary: return MatchAdmin.state(session, -1, revision, self),
			_send_admin_config)


## A state too large for the wire is not sent. No honest roster produces one.
func _send_admin_config(state: Dictionary) -> void:
	var bytes: PackedByteArray = Protocol.encode_server_config(state)
	if not bytes.is_empty():
		_broadcast(bytes, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


func _send_map_state(peer_id: int) -> void:
	if runtime == null or not is_instance_valid(runtime.interactions):
		return
	var events: Array = []
	for record: Dictionary in runtime.interactions.entity_records():
		events.append(session.map_entity_event(record))
	for chunk: PackedByteArray in EventBatches.catch_up(events, _slot_index, true, true):
		_send_to(peer_id, chunk, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


## Oldest first, so the joiner's queue evicts the same body next.
func _send_body_state(peer_id: int) -> void:
	if not is_instance_valid(session):
		return
	for chunk: PackedByteArray in EventBatches.catch_up(session.body_events(), _slot_index, true, false):
		_send_to(peer_id, chunk, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


## Not sent with the welcome, because a client loading its map does not read its socket.
func _send_item_state(peer_id: int) -> void:
	if not is_instance_valid(session):
		return
	for chunk: PackedByteArray in EventBatches.catch_up(session.item_events(), _slot_index, true, true):
		_send_to(peer_id, chunk, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


func _send_gatling_state(peer_id: int) -> void:
	if not is_instance_valid(session):
		return
	for chunk: PackedByteArray in EventBatches.catch_up(session.gatling_events(), _slot_index, false, false):
		_send_to(peer_id, chunk, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


var _mode_feed: ModeStateFeed = ModeStateFeed.new()


func _physics_process(_delta: float) -> void:
	# During a reconfigure, packets wait in the sockets until the next polled tick.
	if not initialized or _reconfiguring:
		return
	var tick_started_usec: int = Time.get_ticks_usec()
	_command_packets_this_tick.clear()
	_other_packets_this_tick.clear()
	_intents_this_tick.clear()
	# Begin before the poll, so what waited since last tick goes ahead of anything its handlers send.
	_begin_reliable_tick()
	links.poll()
	for provider: RefCounted in _providers.values():
		provider.begin_step(tick_started_usec)
	runtime.step(TICK_DELTA)
	server_tick += 1
	_guessed_places = _guess_late_players()
	lag_compensation.record(server_tick, _guessed_places, server_tick % snapshot_interval == 0)
	if _rematch_at_tick >= 0 and server_tick >= _rematch_at_tick:
		_rematch_at_tick = -1
		if _admin_pending.match_finished():
			# What was staged "after this match" replaces the plain rematch.
			_land_cause = "match end"
		elif auto_rematch and not _votes.match_ending():
			_begin_rematch()
	if not _loading_peers.is_empty():
		_expire_loading_peers()
	if server_tick % snapshot_interval == 0 and not _peer_slots.is_empty():
		_send_snapshots()
	_send_events()
	if not _pending_owner_changes.is_empty():
		_flush_owner_changes()
	_broadcast_duel_state_if_changed()
	_broadcast_round_state_if_changed()
	_broadcast_names_if_changed()
	_admin_feed.watch(server_tick, not _peer_slots.is_empty())
	_admin_feed.broadcast_if_due()
	# The diagnosis print below is not timed as part of the tick.
	_instruments.note_tick(tick_started_usec, Time.get_ticks_usec())
	if port_mapper != null and not _port_mapping_reported and port_mapper.state() != PortMapper.State.DISCOVERING:
		_port_mapping_reported = true
		print(ServerConsoleLines.port_mapping(port_mapper.state_name(), port_mapper.summary()))
	if diagnose and server_tick - _diagnose_tick >= 300:
		_diagnose_tick = server_tick
		var rows: Array[String] = []
		for id: String in _participant_ids:
			if session.vacant.has(id):
				continue
			var provider: RefCounted = _providers.get(id)
			var queue: Array = [provider.pending_count(), provider.counters.consumed, provider.counters.frozen, provider.counters.neutral] if provider != null else []
			rows.append(ServerConsoleLines.diagnose_row(id, session.match_state.alive[id], int(session.life_generations.get(id, 0)), (session.actors[id] as Node3D).global_position, int(session.match_state.scores.get(id, 0)), queue))
		print(ServerConsoleLines.diagnose_block(server_tick, _peer_slots.size(), rows))
	_votes.tick()
	_tick_admin_pending()


func _send_events() -> void:
	if _event_outbox.pending_count() > 0:
		counters.events_sent += _event_outbox.flush()


func _guess_late_players() -> Dictionary:
	if not smooth_clients:
		return {}
	var sources: Dictionary = {}
	for slot: String in _slot_peers:
		sources[_body_of(slot)] = _providers[slot]
	return _skip_correction.places(session, sources)


## Public replicas are built once; only a peer's own record gets the costly owner fields.
func _send_snapshots() -> void:
	var replicas: Array = []
	var in_full: bool = _quiet_slots.next_snapshot_in_full()
	for id: String in _participant_ids:
		if _quiet_slots.is_quiet(id, session.dormant.has(id), server_tick, in_full):
			# Keeps its place so a peer's slot index still finds its own record.
			replicas.append(null)
		else:
			replicas.append(_replica_of(id, false))
	var match_view: RefCounted = session.match_replica()
	# The match generation is this node's, not the session's.
	match_view.generation = match_generation
	for peer_id: int in _peer_slots:
		if _building_peers.has(peer_id):
			continue
		if links.is_backed_up(peer_id):
			# A client takes this for a lost snapshot; the next one that goes is whole.
			counters.snapshots_held_back += 1
			continue
		var slot: String = _peer_slots[peer_id]
		# The session aliased the player's provider onto a driven bot, so the acks are theirs either way.
		var body: String = _body_of(slot)
		var index: int = int(_slot_index[body])
		var provider: RefCounted = _providers[slot]
		var report: Dictionary = provider.report()
		var public_record: RefCounted = replicas[index]
		var owned_record: RefCounted = _replica_of(body, true)
		replicas[index] = owned_record
		var snapshot := {
			"server_tick": server_tick, "match_generation": match_view.generation, "elapsed_ms": int(match_view.elapsed_ms),
			"phase": Protocol.phase_code(str(match_view.phase)), "overtime": bool(match_view.overtime),
			# The one piece of mode state a client predicts against, so it rides every snapshot.
			"round_freeze": bool(match_view.round_frozen),
			"last_processed_seq": maxi(0, int(provider.last_consumed_seq)),
			"actors": replicas.filter(_is_record), "owner_slot": index,
			"queue_depth": int(report.queue_depth), "frozen": int(report.frozen),
			"queue_target": int(report.queue_target),
			"owner_aim_full": not _predicting_peers.has(peer_id),
		}
		# Cut here rather than by ENet, whose unreliable fragments are all lost together.
		var encoded: Array[PackedByteArray] = Protocol.encode_snapshot_parts(snapshot)
		if instrument:
			_instruments.note_snapshot(encoded)
		for part: PackedByteArray in encoded:
			_send_to(peer_id, part, MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED, Protocol.CH_SNAPSHOT)
		counters.snapshots_sent += 1
		counters.snapshot_parts_sent += encoded.size()
		# A pending owner change sends the new body's state behind it instead.
		if not _pending_owner_changes.has(peer_id):
			_send_owner_state(peer_id, owned_record)
		# The array is shared by every peer's copy.
		replicas[index] = public_record


func _is_record(record: Variant) -> bool:
	return record != null


## The buy flag is asked of the session, because a `match_replica` per peer would allocate for one bool.
func _send_owner_state(peer_id: int, replica: RefCounted) -> void:
	var slot: String = _body_slot(peer_id)
	var payload: PackedByteArray = Protocol.encode_owner_state(replica, session.economy_snapshot(slot), _respawn_ready_ms(slot), _spectating_state(slot), session.in_buy_zone_for(slot))
	if _last_owner_state.get(peer_id, PackedByteArray()) == payload:
		return
	_last_owner_state[peer_id] = payload
	_send_to(peer_id, payload, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	counters.owner_states_sent += 1


## `sess.spectatorState`, except that FOLLOW never travels. Whom the spectator watches is their own camera's business.
func _spectating_state(slot: String) -> int:
	if slot.is_empty() or session.spectators == null:
		return 0
	var index: int = session.roster_index(slot)
	return int(session.spectators.state_of(index)) if index >= 0 else 0


## A match-clock time, not a countdown, so it does not resend the owner state every tick.
func _respawn_ready_ms(id: String) -> int:
	var wait: int = int(session.match_state.time_until_respawn_ms(id))
	return int(session.match_state.elapsed_ms) + wait if wait > 0 else 0


func _replica_of(id: String, include_owner: bool = true) -> RefCounted:
	var replica: RefCounted = session.replica_of(id, include_owner)
	# Asked every time, because the admin can change it live.
	replica.character_id = str(session.admin_model_of(id)) if _character_ids.has(id) else ""
	# The owner reconciles against his own record, so that one is never a guess.
	if not include_owner:
		replica.position = _guessed_places.get(id, replica.position)
	return replica


## Once per slot, so a player who replaces another keeps the slot's face.
func _assign_character(id: String) -> void:
	if _character_ids.has(id):
		return
	_character_ids[id] = str(session.admin_model_of(id))


func _begin_rematch() -> void:
	# A reconfigure in flight owns the session.
	if _reconfiguring:
		return
	_rematch_at_tick = -1
	match_generation += 1
	for provider: RefCounted in _providers.values():
		provider.clear_pending()
	session.restart_match()
	lag_compensation.clear()
	_guessed_places.clear()
	_broadcast(Protocol.encode_match_playing(match_generation), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


func _slot_of(id: String) -> int:
	return int(_slot_index.get(id, -1))


func _body_of(home: String) -> String:
	if home.is_empty() or not is_instance_valid(session):
		return home
	var bot_id: String = str(session.driven_bot_of(home))
	return bot_id if not bot_id.is_empty() else home


func _body_slot(peer_id: int) -> String:
	return _body_of(str(_peer_slots.get(peer_id, "")))


## The player's queued commands are dropped either way, since none belong to the new body.
func _on_take_over_event(event: Dictionary) -> void:
	var home: String = str(event.get("actor_id", ""))
	var bot_id: String = str(event.get("target_id", ""))
	var began: bool = str(event.get("kind", "")) == "take_over"
	var provider: RefCounted = _providers.get(home)
	if lag_compensation != null and not bot_id.is_empty() and not _slot_peers.has(bot_id):
		if began and provider != null:
			lag_compensation.track_shooter(bot_id, provider)
		elif not began:
			lag_compensation.forget_shooter(bot_id)
	if began:
		counters.take_overs += 1
	var peer_id: int = int(_slot_peers.get(home, -1))
	if peer_id < 0 or not _peer_slots.has(peer_id):
		return
	if provider != null:
		provider.clear_pending()
	_pending_owner_changes[peer_id] = Protocol.OWNER_CHANGE_TAKE_OVER if began else str(event.get("reason", ""))


## The owner is read now, not when the event fired, so a takeover begun and ended in one tick
## leaves the owner at home and they are told so once.
func _flush_owner_changes() -> void:
	for peer_id: int in _pending_owner_changes.keys():
		var reason: String = str(_pending_owner_changes[peer_id])
		_pending_owner_changes.erase(peer_id)
		if not _peer_slots.has(peer_id):
			continue
		var home: String = str(_peer_slots[peer_id])
		var body: String = _body_of(home)
		if body != home:
			reason = Protocol.OWNER_CHANGE_TAKE_OVER
		elif reason.is_empty() or reason == Protocol.OWNER_CHANGE_TAKE_OVER:
			reason = Protocol.OWNER_CHANGE_ENDED
		_send_to(peer_id, Protocol.encode_owner_changed({
			"owner": _slot_of(body), "home": _slot_of(home), "reason": reason, "match_generation": match_generation,
		}), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		counters.owner_changes_sent += 1
		_last_owner_state.erase(peer_id)
		if not _building_peers.has(peer_id):
			_send_owner_state(peer_id, _replica_of(body, true))


## Knows nothing of an event's shape, so a new session kind needs no change here.
func _on_combat_event(event: Dictionary) -> void:
	var kind := str(event.get("kind", ""))
	if kind == "take_over" or kind == "take_over_end":
		# Handled above the early return, because a hand-back after the last peer left must still untrack the bot.
		_on_take_over_event(event)
	if kind == "death":
		# Drop a dead player's queued intent; it does not carry into their next life.
		var victim := str(event.get("victim_id", ""))
		if _providers.has(victim):
			(_providers[victim] as RefCounted).clear_pending()
	if _peer_slots.is_empty():
		return
	var policy := Protocol.policy_for(kind)
	if policy == Protocol.POLICY_SERVER_ONLY:
		return
	var owner_peer: int = -1
	if policy == Protocol.POLICY_OWNER_ONLY:
		owner_peer = int(_slot_peers.get(str(event.get("actor_id", "")), -1))
		if owner_peer < 0:
			return
	var wire: Dictionary = Protocol.to_wire_event(event, _slot_index)
	if kind == "restart":
		# A client drops snapshots of the last match by generation, which is this node's.
		wire["match_generation"] = match_generation
	if owner_peer >= 0:
		_event_outbox.queue_for(owner_peer, wire)
		return
	if wire.has("health") and wire.has("victim_id"):
		_event_outbox.queue_with_private_health(event, wire)
		return
	_event_outbox.queue(wire)


func _new_event_outbox() -> EventOutbox:
	return EventOutbox.new(
			func(peer_id: int, bytes: PackedByteArray) -> void: _send_to(peer_id, bytes, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE),
			func(bytes: PackedByteArray) -> void: _broadcast(bytes, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE),
			func() -> Dictionary: return _peer_slots,
			func(participant_id: String) -> int: return int(_slot_peers.get(participant_id, -1)))


func _on_participant_respawned(id: String) -> void:
	if _providers.has(id):
		(_providers[id] as RefCounted).clear_pending()
	if _peer_slots.is_empty():
		return
	_event_outbox.queue({"kind": "respawn", "actor_id": _slot_of(id)})


func _on_match_finished(_snapshot: Dictionary) -> void:
	var match_view: RefCounted = session.match_replica()
	match_view.generation = match_generation
	_broadcast(Protocol.encode_match_finished(match_view.to_dictionary(), REMATCH_DELAY_TICKS), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	# A change staged "after this match" lands then even with the automatic rematch off.
	if auto_rematch or _admin_pending.match_finished():
		_rematch_at_tick = server_tick + REMATCH_DELAY_TICKS


## For "After this match" asked after `_on_match_finished` has passed.
func _arm_match_end_landing() -> void:
	if session == null or _reconfiguring or _rematch_at_tick >= 0 or session.match_state.phase != "finished":
		return
	if _admin_pending.apply_when() == "match_end" and not _admin_pending.entries().is_empty():
		_rematch_at_tick = server_tick + REMATCH_DELAY_TICKS


func admin_auto_rematch() -> bool:
	return auto_rematch


## Acts on the results screen too, so the setting is never one the screen ignores.
func admin_set_auto_rematch(on: bool) -> void:
	auto_rematch = on
	if session == null or session.match_state.phase != "finished":
		return
	if on and _rematch_at_tick < 0:
		_rematch_at_tick = server_tick + REMATCH_DELAY_TICKS
	elif not on and _admin_pending.apply_when() != "match_end":
		_rematch_at_tick = -1


func admin_restart_match() -> Dictionary:
	if _reconfiguring:
		return {"accepted": false, "reason": "reconfiguring"}
	_begin_rematch()
	return {"accepted": true, "reason": ""}


var _admin_pending: AdminPending = AdminPending.new()
## From the checked change until the last peer has been sent its rewelcome.
var _reconfiguring: bool = false
var _land_cause: String = ""
## The millisecond fraction a 16.67 ms tick leaves over, so five seconds are not 294 ticks.
var _countdown_carry: float = 0.0
var _countdown_second: int = 0
var _apply_by: String = ""
## Absent before the peer's maps report.
var _peer_maps: Dictionary:
	get:
		return _peers.maps
## Cleared when a report, a join or a leave could change it.
var _missing_cache: Dictionary = {}
var last_reconfigure: Dictionary = {}


func admin_pending() -> AdminPending:
	return _admin_pending


## The loadout is not rebuildable, because a server plays the economy alone.
func admin_reconfigurable() -> Dictionary:
	return {"gametype": true, "loadout": false, "map": true}


## Cached, because `MatchAdmin.state` asks once per catalogue row. Nobody lacks the map being played.
func admin_missing_for(map_id: String) -> PackedStringArray:
	if _missing_cache.has(map_id):
		return _missing_cache[map_id] as PackedStringArray
	var names: PackedStringArray = PackedStringArray()
	if map_id != fixture and is_instance_valid(session):
		for slot: String in _participant_ids:
			if not _slot_peers.has(slot):
				continue
			var reported: Variant = _peer_maps.get(int(_slot_peers[slot]))
			if reported != null and not (reported as PackedStringArray).has(map_id):
				names.append(str(session.display_name(slot)))
	_missing_cache[map_id] = names
	return names


## A zero-length countdown, which this server's panel does not ask for. It lands at tick end.
func admin_apply_due() -> Dictionary:
	_land_cause = "apply"
	return {"accepted": true, "reason": ""}


## Not pushed to the panels here: the admin feed's watch sees a changed `missing_for`, and a push
## now would show the reporter's seat as only held, ahead of their READY.
func _on_maps_report(peer_id: int, packet: PackedByteArray) -> void:
	var report: Dictionary = Protocol.decode_maps_report(packet)
	if report.is_empty():
		counters.rejected_packets += 1
		return
	var ids: PackedStringArray = report["ids"]
	if _peer_maps.has(peer_id) and (_peer_maps[peer_id] as PackedStringArray) == ids:
		return
	_peer_maps[peer_id] = ids
	_missing_cache.clear()
	counters.maps_reports += 1


## Runs last in the tick, because a landing stalls the process.
func _tick_admin_pending() -> void:
	if _admin_pending.countdown_ms() > 0:
		_countdown_carry += TICK_DELTA * 1000.0
		var elapsed_ms: int = int(_countdown_carry)
		_countdown_carry -= float(elapsed_ms)
		if _admin_pending.advance(elapsed_ms):
			_land_cause = "countdown"
	else:
		_countdown_carry = 0.0
	var second: int = _countdown_second_now()
	if second != _countdown_second:
		_countdown_second = second
		_admin_feed.bump()
	if not _land_cause.is_empty():
		var reason: String = _land_cause
		_land_cause = ""
		_land_pending(reason)


func _countdown_second_now() -> int:
	return ceili(float(_admin_pending.countdown_ms()) / 1000.0)


## Checks again, because somebody lacking the map may have joined since the change was staged.
func _land_pending(reason: String) -> void:
	if _reconfiguring:
		return
	var change: Dictionary = _admin_pending.peek_change()
	var refused: String = _reconfigure_error(change)
	if not refused.is_empty():
		_admin_pending.cancel()
		_countdown_second = _countdown_second_now()
		_admin_feed.bump()
		counters.reconfigures_refused += 1
		var missing: String = ", ".join(admin_missing_for(str(change["map"]))) if refused == "map_missing" else ""
		print(ReconfigureReport.staged_refused_line(reason, _apply_by, refused, missing))
		return
	_admin_pending.take_change()
	# Not awaited. The rebuild runs on a frame at a time.
	_reconfigure(change, _apply_by, reason)


func _reconfigure_error(change: Dictionary) -> String:
	if _reconfiguring:
		return "reconfigure_in_progress"
	if not initialized or not is_instance_valid(session):
		return "not_running"
	var live: Dictionary = {"map": fixture, "gametype": gametype, "loadout": loadout_profile}
	var refused: String = ReconfigureCheck.error(change, live, ReconfigureCheck.server(), MapCatalogueSource.shared(),
		func(entry: MapCatalogue.Entry) -> bool: return ArenaFactory.for_map(entry) != null)
	if not refused.is_empty():
		return refused
	if not admin_missing_for(ReconfigureCheck.target_map(change, fixture)).is_empty():
		return "map_missing"
	return ""


## A second call while this one awaits is refused `reconfigure_in_progress`.
func _reconfigure(change: Dictionary, by: String = "", reason: String = "") -> String:
	var refused: String = _reconfigure_error(change)
	if not refused.is_empty():
		counters.reconfigures_refused += 1
		print(ReconfigureReport.refused_line(by, refused))
		return refused
	_reconfiguring = true
	var started_usec: int = Time.get_ticks_usec()
	var before: Dictionary = {"fixture": fixture, "gametype": gametype, "loadout_profile": loadout_profile}
	var after: Dictionary = ReconfigureReport.settings_after(change, fixture, gametype, loadout_profile)
	var old_mode: String = Gametype.catalogue_id_for(int(session.match_state.gametype()))
	var plan: Dictionary = session.export_seat_plan()
	var timing: Dictionary = {"world_us": 0, "frames_us": 0, "session_us": 0}
	_teardown_session()
	_teardown_world()
	var failure: String = await _rebuild(after, plan, timing)
	var rolled_back: bool = false
	if not failure.is_empty() and is_inside_tree() and initialized:
		print(ServerConsoleLines.reconfigure_failed(failure))
		_teardown_session()
		_teardown_world()
		var again: String = await _rebuild(before, plan, timing)
		if again.is_empty():
			rolled_back = true
		else:
			push_error(ServerConsoleLines.rebuild_failed_again(again))
			failure = "%s; and again: %s" % [failure, again]
	if not is_inside_tree() or not initialized or not is_instance_valid(session):
		_reconfiguring = false
		counters.reconfigures_refused += 1
		return "server_stopped" if failure.is_empty() else failure
	if not failure.is_empty() and not rolled_back:
		_reconfiguring = false
		stop()
		return failure
	var peers: int = _reseat_after_rebuild()
	_reconfiguring = false
	var total_us: int = Time.get_ticks_usec() - started_usec
	_instruments.stalled_usec += total_us
	counters.reconfigures += 1
	last_reconfigure = ReconfigureReport.record(by, reason, rolled_back, failure, peers,
		ReconfigureReport.side(str(before["fixture"]), old_mode, str(before["loadout_profile"])),
		ReconfigureReport.side(fixture, Gametype.catalogue_id_for(int(session.match_state.gametype())), loadout_profile), total_us, timing)
	print(ReconfigureReport.line(last_reconfigure, _map_summary()))
	reconfigured.emit(last_reconfigure)
	return failure


## `settings` become the server's live values; `timing` gains the microseconds each part took.
func _rebuild(settings: Dictionary, plan: Dictionary, timing: Dictionary) -> String:
	fixture = str(settings["fixture"])
	gametype = str(settings["gametype"])
	loadout_profile = str(settings["loadout_profile"])
	var step_usec: int = Time.get_ticks_usec()
	# Static bodies enter and leave the physics space only on a physics tick: two frames.
	var error: String = await _build_match(plan, true)
	var world_us: int = int(runtime.timing["world_us"])
	var frames_us: int = int(runtime.timing["settle_us"])
	timing["world_us"] = int(timing["world_us"]) + world_us
	timing["frames_us"] = int(timing["frames_us"]) + frames_us
	if runtime.steps.has(String(MatchRuntimeBuilder.STEP_NAVIGATION)):
		timing["session_us"] = int(timing["session_us"]) + maxi(Time.get_ticks_usec() - step_usec - world_us - frames_us, 0)
	if error == MatchRuntimeBuilder.ERROR_ABANDONED:
		return "server_stopped"
	return error


## Frees the world too. A provider stays, because it belongs to the peer's connection.
func _teardown_session() -> void:
	if runtime != null:
		runtime.dispose()
	session = null
	lag_compensation = null
	_slot_index.clear()
	_character_ids.clear()
	_participant_ids = PackedStringArray()
	_mode_feed.forget()
	_quiet_slots.clear()
	# A takeover is not carried into the next match, which a client starts in their home seat.
	_peers.forget_match()
	_admin_feed.forget()
	_event_outbox.clear()
	_rematch_at_tick = -1


func _teardown_world() -> void:
	runtime = null
	arena = null
	_world_root = null


func _reseat_after_rebuild() -> int:
	# A link that ended meanwhile is seen at the next poll, which opens the seat held here.
	for peer_id: int in _peer_slots.keys():
		var slot: String = str(_peer_slots[peer_id])
		session.hold_seat(slot)
		session.set_display_name(slot, str(_peer_names.get(peer_id, "")))
	match_generation += 1
	_mode_feed.remember("names", session.display_names())
	_mode_feed.remember("round", _round_state())
	_mode_feed.remember("duel", ModeStateFeed.duel_state(session, _participant_ids.size()))
	for peer_id: int in _peer_slots.keys():
		var slot: String = str(_peer_slots[peer_id])
		var provider: RefCounted = _providers.get(slot)
		if provider != null:
			provider.clear_pending()
		_peers.rewelcome(peer_id, server_tick)
		_send_to(peer_id, Protocol.encode_rewelcome(_welcome_fields(slot)), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		_send_to(peer_id, Protocol.encode_names(session.display_names()), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
		counters.rewelcomes += 1
	_admin_feed.bump()
	_countdown_second = _countdown_second_now()
	return _peer_slots.size()


func _duel_part_names() -> PackedStringArray:
	return ModeStateFeed.duel_part_names(session)


func _round_state() -> Dictionary:
	return ModeStateFeed.round_state(session)


func _broadcast_round_state_if_changed() -> void:
	var state: Dictionary = _round_state()
	if state.is_empty() or not _mode_feed.changed("round", state):
		return
	_broadcast(Protocol.encode_round_state(state), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


func _broadcast_names_if_changed() -> void:
	var names: PackedStringArray = session.display_names()
	if not _mode_feed.changed("names", names):
		return
	_broadcast(Protocol.encode_names(names), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


func _broadcast_duel_state_if_changed() -> void:
	if session.duel_schedule == null:
		return
	var state: Dictionary = ModeStateFeed.duel_state(session, _participant_ids.size())
	if not _mode_feed.changed("duel", state):
		return
	_broadcast(Protocol.encode_duel_state(state), MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)


func _send_to(peer_id: int, bytes: PackedByteArray, mode: MultiplayerPeer.TransferMode, channel: int) -> void:
	if not links.has_peer(peer_id):
		return
	if mode != MultiplayerPeer.TRANSFER_MODE_RELIABLE:
		_hand_to_link(peer_id, bytes, mode, channel)
		return
	var released: Array = _reliable_pacer.admit(peer_id, bytes, mode, channel, Protocol.message_id(bytes) == Protocol.MSG_DISCONNECT)
	if released.is_empty():
		counters.reliable_deferred += 1
	for entry: Array in released:
		_hand_to_link(peer_id, entry[0], entry[1], entry[2])


func _begin_reliable_tick() -> void:
	var released: Dictionary = _reliable_pacer.begin_tick()
	for peer_id: int in released:
		for entry: Array in released[peer_id]:
			if links.has_peer(peer_id):
				_hand_to_link(peer_id, entry[0], entry[1], entry[2])


func _hand_to_link(peer_id: int, bytes: PackedByteArray, mode: MultiplayerPeer.TransferMode, channel: int) -> void:
	links.send(peer_id, bytes, mode, channel)
	if instrument:
		_instruments.bytes_out += bytes.size()
		var stats: Variant = _peer_stats.get(peer_id)
		if stats != null:
			(stats as Dictionary).bytes_out += bytes.size()


func _broadcast(bytes: PackedByteArray, mode: MultiplayerPeer.TransferMode, channel: int) -> void:
	for peer_id: int in _peer_slots:
		_send_to(peer_id, bytes, mode, channel)


func connected_peer_count() -> int:
	return _peer_slots.size()


func slot_for_peer(peer_id: int) -> String:
	return str(_peer_slots.get(peer_id, ""))


## "" when there is no usable name. Use `peer_display_name` for anything a person reads.
func peer_name(peer_id: int) -> String:
	return str(_peer_names.get(peer_id, ""))


func peer_display_name(peer_id: int) -> String:
	if not _peer_slots.has(peer_id):
		return ""
	var slot: String = str(_peer_slots[peer_id])
	var chosen: String = str(_peer_names.get(peer_id, ""))
	if chosen.is_empty():
		return slot
	for other: int in _peer_names:
		if other != peer_id and str(_peer_names[other]) == chosen:
			return "%s (%s)" % [chosen, slot]
	return chosen


## In slot order; `seated` is false while the peer loads its world.
func connected_players() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for slot: String in _participant_ids:
		if not _slot_peers.has(slot):
			continue
		var peer_id: int = int(_slot_peers[slot])
		rows.append({
			"peer_id": peer_id, "slot": slot, "name": peer_name(peer_id),
			"display_name": peer_display_name(peer_id), "seated": is_peer_seated(peer_id),
		})
	return rows


func provider_for_slot(slot: String) -> RefCounted:
	return _providers.get(slot)


func get_diagnostics() -> Dictionary:
	return {"server_tick": server_tick, "match_generation": match_generation, "peers": _peer_slots.size(), "counters": counters.duplicate(true), "session": session.counters.duplicate(true) if is_instance_valid(session) else {}}


func _peer_record(peer_id: int, slot: String) -> Dictionary:
	return ServerInstruments.peer_record(_peer_stats.get(peer_id, {"peer_id": peer_id, "slot": slot}), peer_name(peer_id), _providers.get(slot))


func _retire_peer_stats(peer_id: int, slot: String) -> void:
	var record: Dictionary = _peer_record(peer_id, slot)
	record["left_tick"] = server_tick
	_departed_peers.append(record)
	_peer_stats.erase(peer_id)


func build_report() -> Dictionary:
	var figures: Dictionary = _instruments.sections(int(counters.snapshot_parts_sent), Protocol.MAX_SNAPSHOT_BYTES)
	var peers: Array[Dictionary] = []
	for record: Dictionary in _departed_peers:
		peers.append(record)
	for peer_id: int in _peer_slots:
		peers.append(_peer_record(peer_id, str(_peer_slots[peer_id])))
	return {
		"role": "server", "build": BUILD_ID, "fixture": fixture, "gametype": Gametype.catalogue_id_for(int(session.match_state.gametype())) if is_instance_valid(session) else gametype, "port": port,
		"max_clients": max_clients, "bots": session.awake_bot_count() if is_instance_valid(session) else bot_count, "snapshot_interval": snapshot_interval,
		"instrumented": instrument,
		"ticks": figures["ticks"], "bytes": figures["bytes"], "snapshots": figures["snapshots"],
		"peers": peers,
		"counters": counters.duplicate(true),
		"lag_compensation": lag_compensation.summary() if lag_compensation != null else {},
		"skip_correction": _skip_correction.counters.duplicate(),
	}


func write_report(path: String) -> String:
	var absolute: String = ProjectSettings.globalize_path(path) if path.begins_with("res://") or path.begins_with("user://") else path
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	var file: FileAccess = FileAccess.open(absolute, FileAccess.WRITE)
	if file == null:
		return "cannot_write:%s" % error_string(FileAccess.get_open_error())
	file.store_string(JSON.stringify(build_report(), "  "))
	file.close()
	return ""


## The report goes first, so the disconnect messages `stop()` sends are not in it.
func _exit_tree() -> void:
	if not report_path.is_empty() and not _report_written:
		_report_written = true
		var trouble: String = write_report(report_path)
		print(ServerConsoleLines.report_written(report_path, trouble))
	stop()
