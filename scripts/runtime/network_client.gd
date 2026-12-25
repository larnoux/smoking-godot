# SPDX-License-Identifier: GPL-2.0-or-later
## The game client of a network match: a match source drawn by `MatchPresenter` and
## `MatchHud` like the local session. It predicts the owner and interpolates the rest.
extends Node3D

## "" once MSG_READY is sent, or the reason it never will be.
signal client_ready(error: String)
## Only for a seated, playing client; a connection reports its end at most once.
signal disconnected(reason: String)
signal left_for_menu()
signal combat_event(event: Dictionary)
signal participant_respawned(actor_id: String)
## Carries a MatchReplica, typed loosely because a preloaded const cannot type a signal argument.
signal match_finished(replica: RefCounted)
## Answers a pending `purchase`, with the `request` and `item_id` it answers.
signal purchase_resolved(transaction: Dictionary)
## The HUD reopens the picker, as the local session's synchronous refusal leaves it open.
signal selection_refused(selection: Dictionary)
signal admin_result(request: int, accepted: bool, reason: String)
signal admin_state_changed()
## 0.0 means the server answers again.
signal server_silent(silent_ms: float)

const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")
const Interpolator = preload("res://scripts/presentation/network_match/snapshot_interpolator.gd")
const MatchWorld = preload("res://scripts/gameplay/match/match_world.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const CommandClock = preload("res://scripts/domain/participants/command_clock.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const LocalCommandProvider = preload("res://scripts/adapters/input/local_command_provider.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const Controller = preload("res://scripts/adapters/movement/aiming_player_body.gd")
const MovementMatchRules = preload("res://scripts/adapters/movement/movement_match_rules.gd")
const Presenter = preload("res://scripts/presentation/match/match_presenter.gd")
const Hud = preload("res://scripts/presentation/match/match_hud.gd")
const HudText = preload("res://scripts/presentation/match/match_hud_text.gd")
const MatchEscMenu = preload("res://scripts/presentation/match/match_esc_menu.gd")
const MatchPanelLook = preload("res://scripts/presentation/ui/match_panel_look.gd")
const WaitingSign = preload("res://scripts/presentation/match/waiting_sign.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const TableConnection = preload("res://scripts/presentation/ui/table_connection.gd")
const TableMenuTheme = preload("res://scripts/presentation/ui/table_menu_theme.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const DeathViewCamera = preload("res://scripts/presentation/death/death_view_camera.gd")
const SpectatorViewCamera = preload("res://scripts/presentation/spectating/spectator_view_camera.gd")
const SpectatorLocalInput = preload("res://scripts/presentation/spectating/spectator_local_input.gd")
const SpectatorDirector = preload("res://scripts/presentation/spectating/spectator_director.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const BotClientBrain = preload("res://scripts/gameplay/network_match/bot_client_brain.gd")
const BotViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const CanyonInteractions = preload("res://scripts/adapters/maps/canyon_match_interactions.gd")
const ItemStore = preload("res://scripts/presentation/network_match/client_item_store.gd")
const GatlingStore = preload("res://scripts/presentation/network_match/client_gatling_store.gd")
const GatlingMount = preload("res://scripts/domain/weapons/gatling_mount_rules.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MapSupply = preload("res://scripts/adapters/maps/map_supply.gd")
const MapDressing = preload("res://scripts/presentation/maps/map_dressing.gd")
const HostCredential = preload("res://scripts/adapters/network_match/host_credential.gd")
const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const MatchAdmin = preload("res://scripts/gameplay/admin/match_admin.gd")
const GraphicsSettings = preload("res://scripts/adapters/graphics/graphics_settings.gd")
const DiagnosticWorldView = preload("res://scripts/presentation/environments/diagnostic_world_view.gd")
const ShotDebugView = preload("res://scripts/presentation/debug/shot_debug_view.gd")
const PredictionDebugView = preload("res://scripts/presentation/debug/prediction_debug_view.gd")
const PredictedWeapon = preload("res://scripts/gameplay/network_match/predicted_weapon.gd")
const OwnerMotionPrediction = preload("res://scripts/adapters/network_match/owner_motion_prediction.gd")
const ClientMatchState = preload("res://scripts/gameplay/network_match/client_match_state.gd")
const ClientConnection = preload("res://scripts/adapters/network_match/client_connection.gd")
const HostedServers = preload("res://scripts/adapters/network_match/hosted_servers.gd")
const CommandUplink = preload("res://scripts/adapters/network_match/command_uplink.gd")
const ClientLinkReport = preload("res://scripts/adapters/network_match/client_link_report.gd")
const RemoteDrawClock = preload("res://scripts/gameplay/network_match/remote_draw_clock.gd")
const ClientIntents = preload("res://scripts/gameplay/network_match/client_intents.gd")
const ServerSilenceWatch = preload("res://scripts/gameplay/network_match/server_silence_watch.gd")
const ClientAdminConfig = preload("res://scripts/gameplay/network_match/client_admin_config.gd")
const ClientVote = preload("res://scripts/gameplay/vote/client_vote.gd")
const ClientStatusText = preload("res://scripts/gameplay/network_match/client_status_text.gd")
const ClientDiagnosis = preload("res://scripts/domain/network_match/client_diagnosis.gd")
const AimPredictor = preload("res://scripts/gameplay/aim/client_aim_predictor.gd")
const ArsenalCombat = preload("res://scripts/gameplay/loadouts/arsenal_combat.gd")
const ArsenalCatalogue = preload("res://scripts/adapters/loadouts/arsenal_catalogue.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const VoteOverlay = preload("res://scripts/presentation/vote/vote_overlay.gd")
const MenuReturn = preload("res://scripts/presentation/network_match/menu_return.gd")
const PlayerViewRig = preload("res://scripts/presentation/player/player_view_rig.gd")
const StartingAimMode = preload("res://scripts/runtime/starting_aim_mode.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const LookControls = preload("res://scripts/adapters/input/look_controls.gd")
const MatchConfigBuilder = preload("res://scripts/gameplay/match/match_config_builder.gd")
const DebugPanel = preload("res://scripts/presentation/debug/debug_panel.gd")
const DebugPanelRows = preload("res://scripts/presentation/debug/debug_panel_rows.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

const BUILD_ID: String = "smoking-net-1"
const HUD_REFRESH_INTERVAL_MS: float = 100.0
## Not an acceptance. The transaction itself follows on `purchase_resolved`.
const PURCHASE_PENDING: String = "pending"
const LEFT_REASON: String = "left_the_match"
const ENTERING_NOTICE: String = "Entering the match"
## Stop waiting for a body that never comes (a finished match, no free start), so the notice does not stay up for good.
const FIRST_BODY_TICKS: int = 10 * 60
## As `participant_lifecycle.try_spawn` sets them; a dead or vacant actor has layer and mask 0.
const ACTOR_LAYER: int = 2
const ACTOR_MASK: int = 7
## The Gatling runtime's `GATLING_LAYER`, inside ACTOR_MASK.
const GATLING_LAYER: int = 4
## Items are CONTENTS_TRIGGER in the original, so a falling item clips only the world.
const WORLD_LAYER: int = 1
## At most 200 ms of lead. Past 12 ticks a box lands where a turning player is not.
const PROXY_BODY_MAX_LEAD_TICKS: float = 12.0
var proxy_body_max_lead_ticks: float = PROXY_BODY_MAX_LEAD_TICKS

@export var address: String = "127.0.0.1"
@export var port: int = 27960
@export var player_name: String = "player"
@export var predict: bool = true
## Gun cosmetics on the click instead of the server's `weapon` event; off is the baseline.
@export var predict_weapon: bool = true
## Off holds the server's 30 Hz snapshot suffix as the owner's V2 gun pose.
@export var predict_aim: bool = true
## The original draws the drop and raise inside the predicted move (`bg_pmove.c:1990`, `:2077`).
@export var predict_weapon_switch: bool = true
## An improvement on the original, which never predicts the press (cg_predict.c:801-816).
@export var predict_door_press: bool = true
@export var adaptive_view_delay: bool:
	get:
		return _draw_clock.adaptive
	set(value):
		_draw_clock.adaptive = value
## The margin is generous because a guess taken back just before the server's word lands swings the door twice.
const DOOR_GUESS_MARGIN_MS: float = 250.0
const DOOR_GUESS_MIN_TICKS: int = 30
@export var read_command_line: bool = true
## When empty, leaving ends on the connection screen.
@export var home_scene: String = ""
@export var autoconnect: bool = true
## Samples no devices; a test feeds it commands directly.
@export var scripted: bool = false
## Prints the first corrections and every guessed door press.
@export var log_corrections: bool:
	get:
		return motion.log_corrections
	set(value):
		motion.log_corrections = value
## Prints every proxy's state every few seconds, for what a headless test cannot see.
@export var diagnose: bool = false
var _diagnose_accumulator_ms: float = 0.0
## Walks a slow circle and fires now and then instead of reading devices.
@export var drive: bool = false
var _drive_ticks: int = 0
## Aims at that slot's player and saves a screenshot with each diagnosis. -1 is off.
@export var watch_slot: int = -1
## Commands come from the server's own bot AI; no presenter, HUD or audio.
@export var bot: bool = false
@export var fullscreen: bool = false
@export var bot_difficulty: String = "normal"
## 0 seeds the policy from the participant id, so identical command lines differ.
@export var bot_seed: int = 0
## The server does not replicate the match's setting, so a bot client keeps the default unless told.
@export var bot_view_cone_degrees: float = BotViewCone.DEFAULT_DEGREES
## Otherwise each character model stalls play the first time its player is seen.
@export var preload_views: bool = true
## Keeps a welcomed client loading and never ready. Off in every real run.
@export var hold_ready: bool = false
## Overrides the saved graphics key by key; empty reads the file. Only suites set it.
var presenter_graphics: Dictionary = {}
## The mode saved when the client started, because the settings cannot be opened online. Empty for a bot.
var own_aim_mode: String = ""
@export var shot_debug: bool = false
var shot_debug_view: Node3D = null
## Drives `shot_debug_view` itself, so the lines are not drawn twice.
@export var prediction_debug: bool = false
var prediction_debug_view: Node3D = null
var bot_brain: RefCounted = null
## Null on box fixtures.
var map_arena: RefCounted = null
## Applies the doors and breakables the server publishes; decides nothing.
var map_interactions: Node = null
var _gatling_bodies: Dictionary = {}
var map_load_ms: int = 0
var map_memory_mb: float = 0.0

## Override the preset one by one; negative means not given. The handshake is never conditioned.
@export var net_preset: String = ""
@export var net_latency_ms: float = -1.0
@export var net_jitter_ms: float = -1.0
@export var net_loss_percent: float = -1.0
@export var net_seed: int = 1
@export var report_path: String = ""
## The server refuses a mismatch at authentication, before either side loads. Empty accepts any.
@export var expected_map: String = ""
## Set by `join_handoff.gd` for a server this game started. Not exported, so no scene can hold it.
var host_secret: PackedByteArray = PackedByteArray()

var welcomed: bool = false
## Until MSG_READY the slot is reserved on the server but not seated, so it has no body and sends no commands.
var ready_sent: bool = false
var _awaiting_first_body: bool = true
var _first_body_ticks: int = 0
## Ticks since the welcome with no snapshot yet naming whose face a slot wears.
var _unnamed_view_ticks: int = 0
## The one place what the server said is written; the receive path only decodes.
var match_state: ClientMatchState = ClientMatchState.new(ItemStore.new(), GatlingStore.new())
# Old names for `match_state` fields; a setter exists only where a suite writes one.
var slot: int:
	get:
		return match_state.slot
	set(value):
		match_state.slot = value
		match_state.home_slot = value
var roster: PackedStringArray:
	get:
		return match_state.roster
	set(value):
		match_state.roster = value
var gametype: int:
	get:
		return match_state.gametype
	set(value):
		match_state.gametype = value
var own_replica: ParticipantReplica:
	get:
		return match_state.own_replica
var own_alive: bool:
	get:
		return match_state.own_alive
	set(value):
		match_state.own_alive = value
var own_ammo: int:
	get:
		return match_state.own_ammo
var own_reserve: int:
	get:
		return match_state.own_reserve
var own_reloading: bool:
	get:
		return match_state.own_reloading
	set(value):
		match_state.own_reloading = value
var vacant: Dictionary:
	get:
		return match_state.vacant
var own: CharacterBody3D
var predicted_weapon: RefCounted = PredictedWeapon.new()
## Built only for a client with a screen; null or unconfigured draws the server's pose.
var aim_predictor: RefCounted = null
## Tells which of the owner's guns binds a bore, because the server's inventory carries no traits.
var weapon_traits: WeaponTraits = WeaponTraits.from_recipes(ArsenalCatalogue.recipes()) as WeaponTraits
## `{"seq", "kind", "hand", "at_ms"}`, oldest first. `seq` plays the original's event slot (`cg_playerstate.c:265-296`).
var _predicted_weapon_events: Array[Dictionary] = []
## An older entry is a lost answer. It is dropped so it cannot swallow an unrelated event.
const PREDICTED_EVENT_LIFETIME_MS: float = 3000.0
## A pistol fires on the trigger's edge (`bg_pmove.c:2787-2799`), so its command is
## the click itself. Four seconds of commands at 60 Hz.
const TRIGGER_CLOCK_RING: int = 256
var _command_at_ms := PackedFloat64Array()
var _command_at_seq := PackedInt64Array()
## Milliseconds from the command to the gun's cosmetic, drawn here or waited for.
var trigger_latency: Dictionary = {
	"predicted_count": 0, "predicted_sum_ms": 0.0, "predicted_max_ms": 0.0,
	"server_count": 0, "server_sum_ms": 0.0, "server_max_ms": 0.0,
}
## Milliseconds from the switch keypress to the first frame the gun moves.
var switch_latency: Dictionary = {"count": 0, "sum_ms": 0.0, "max_ms": 0.0, "requests": 0}
var _switch_pressed_at_ms: float = -1.0
var _draw_clock: RemoteDrawClock = RemoteDrawClock.new()
var render_tick: float:
	get:
		return _draw_clock.tick
	set(value):
		_draw_clock.tick = value
## `render_tick` plus the frame's fraction past the last physics tick, so models move every frame.
var _render_time: float = -1.0
var counters: Dictionary = {"snapshots": 0, "snapshot_parts": 0, "server_silences": 0, "stale_snapshots": 0, "events": 0, "commands_sent": 0, "send_errors": 0, "corrections": 0, "max_correction": 0.0, "replayed": 0, "paced_skips": 0, "refused_records": 0, "owner_states": 0, "correction_sum": 0.0, "corrections_near_player": 0, "intents_sent": 0, "intent_results": 0, "intents_refused": 0, "selections_refused": 0, "water_events_dropped": 0, "water_events_predicted": 0, "strides_predicted": 0, "landings_predicted": 0, "landings_dropped": 0, "weapon_events_predicted": 0, "weapon_events_suppressed": 0, "weapon_events_unpredicted": 0, "weapon_corrections": 0, "frozen_ticks": 0, "aim_bindings_behind": 0, "owner_changes": 0, "owner_changes_refused": 0}
var prediction_error_m: float:
	get:
		return motion.prediction_error_m
@export var server_silence_warning_ms: float = 1000.0
@export var server_silence_lost_ms: float = 4000.0
var server_silent_ms: float = 0.0
var _silence_watch: ServerSilenceWatch = ServerSilenceWatch.new()
var _silence_state: int:
	get:
		return _silence_watch.state()
## Bytes reach `_dispatch_packet` in wire order; their meaning and order of effect is decided here.
var connection: ClientConnection = ClientConnection.new(counters)
var last_reason: String = ""
## Raised only by `_end_link` and lowered only where a connection opens.
var _link_ended: bool = false

## Counts each press exactly once here, as the server's own `_use_down` does there.
var _use_down: bool = false
## Bot id -> its driver, only so `can_take_over` offers no bot somebody else plays.
var _driven: Dictionary = {}
## The next own record that starts a life is the bot's body, taken with its own aim.
var _take_body_aim: bool = false
## Keeps the Activate that asked for the bot from also being its first Activate on the server.
var _use_held_over_switch: bool = false
var _primary_held_over_freeze: bool = false
var _alternate_held_over_freeze: bool = false
var motion: OwnerMotionPrediction = OwnerMotionPrediction.new(counters, _own_gun, _near_other_player)
var _scripted_command: RefCounted = null
## Never null, because the admin panel asks it whether or not the client is scripted.
var local_input: LocalCommandProvider = LocalCommandProvider.new()
var _proxy_bodies: Dictionary = {}
var _lean_profile := MovementSettingsLoader.profile()
## Null for a bot client and before the welcome.
var presenter: MatchPresenter = null
var hud: MatchHud = null
## The original has only the `team` console command, so this is the local host's own control.
const SPECTATE_ACTION: StringName = &"spectate"
## Read as the action, never as a key, and only while watching. While driving, it is the bot's Activate.
const TAKE_OVER_ACTION: StringName = &"use"

var death_view: DeathViewCamera = DeathViewCamera.new()
var _spectator: SpectatorDirector = SpectatorDirector.new(ClientSpectatorPort.new(self))
var spectator_view: SpectatorViewCamera:
	get:
		return _spectator.view
var spectator_input: SpectatorLocalInput:
	get:
		return _spectator.input
	set(value):
		_spectator.input = value
var spectators: SpectatorState = SpectatorState.new()
var _eye_profile := MovementSettingsLoader.profile()
var _hud_layer: CanvasLayer = null
var notice: String = ""
var _hud_accumulator_ms: float = HUD_REFRESH_INTERVAL_MS
## The presenter counts in whole milliseconds; the remainder waits here.
var _frame_elapsed_ms: float = 0.0
var _fed_asset_warning: String = ""
var intents: ClientIntents = ClientIntents.new(counters, Protocol.MAX_INTENT_TOKEN)
var last_intent_result: Dictionary:
	get:
		return intents.last_result
var _admin: ClientAdminConfig = ClientAdminConfig.new()
var _admin_config: Dictionary:
	get:
		return _admin.config
	set(value):
		_admin.config = value
var _inventory_open: bool = false
## Set by an HD menu handoff before this client enters the tree.
var hd_connection: bool = false
var _connection_layer: CanvasLayer = null
var _connection_title: Label = null
var _connection_label: Label = null
var _connection_text: String = ""
var _match_menu: CanvasLayer = null
var _match_menu_open: bool = false
## Null for a bot or scripted client.
var debug_panel: DebugPanel = null
var _debug_layer: CanvasLayer = null
var _votes: ClientVote = ClientVote.new(_send.bind(true, Protocol.CH_RELIABLE), _votable_state, admin_allowed)
var _vote_overlay: VoteOverlay = null

var _command_uplink: CommandUplink = CommandUplink.new()
var _link_report: ClientLinkReport = ClientLinkReport.new(counters, _command_uplink)
## -1 for none: the silence watch's clock and the start of the next snapshot's gap.
var _last_snapshot_ms: float = -1.0
var _report_written: bool = false

var _seq: int:
	get:
		return _command_uplink.seq
var _recent_sent: Array[RefCounted]:
	get:
		return _command_uplink.recent_sent
var _sent_at_ms: PackedFloat64Array:
	get:
		return _command_uplink.sent_at_ms
	set(value):
		_command_uplink.sent_at_ms = value
var _sent_seq: PackedInt64Array:
	get:
		return _command_uplink.sent_seq
	set(value):
		_command_uplink.sent_seq = value
var _rtt_acked_seq: int:
	get:
		return _command_uplink.rtt_acked_seq
var _rtt_recent_ms: float:
	get:
		return _command_uplink.rtt_recent_ms
var _input_rtt: RefCounted:
	get:
		return _command_uplink.input_rtt
var _skip_ticks: int:
	get:
		return _command_uplink.skip_ticks
	set(value):
		_command_uplink.skip_ticks = value
var _pacing_hold_ticks: int:
	get:
		return _command_uplink.pacing_hold_ticks
	set(value):
		_command_uplink.pacing_hold_ticks = value
var queue_target: int:
	get:
		return _command_uplink.queue_target
	set(value):
		_command_uplink.queue_target = value
var _max_queue_target: int:
	get:
		return _command_uplink.max_queue_target
	set(value):
		_command_uplink.max_queue_target = value
var _depth_seen: PackedInt32Array:
	get:
		return _link_report.depth_seen
	set(value):
		_link_report.depth_seen = value
var _snapshot_gaps: RefCounted:
	get:
		return _link_report.snapshot_gaps
var _frame_ms: RefCounted:
	get:
		return _link_report.frame_ms
var _snapshots_expected: int:
	get:
		return _link_report.snapshots_expected
	set(value):
		_link_report.snapshots_expected = value
var _snapshots_counted: int:
	get:
		return _link_report.snapshots_counted
	set(value):
		_link_report.snapshots_counted = value
var _interp_samples: int:
	get:
		return _link_report.interp_samples
	set(value):
		_link_report.interp_samples = value
var _interp_starved: int:
	get:
		return _link_report.interp_starved
	set(value):
		_link_report.interp_starved = value
var _interp_extrapolated: int:
	get:
		return _link_report.interp_extrapolated
	set(value):
		_link_report.interp_extrapolated = value
var _frames: int:
	get:
		return _link_report.frames
	set(value):
		_link_report.frames = value
var _frame_recent_ms: float:
	get:
		return _link_report.frame_recent_ms
var _first_frame_usec: int:
	get:
		return _link_report.first_frame_usec
	set(value):
		_link_report.first_frame_usec = value
var _welcomed_usec: int:
	get:
		return _link_report.welcomed_usec
	set(value):
		_link_report.welcomed_usec = value
var _ready_usec: int:
	get:
		return _link_report.ready_usec
	set(value):
		_link_report.ready_usec = value
var _loss_gaps: Array[Dictionary]:
	get:
		return _link_report.loss_gaps
var _longest_recent_frame_ms: float:
	get:
		return _link_report.longest_recent_frame_ms
	set(value):
		_link_report.longest_recent_frame_ms = value
var _join_missed_snapshots: int:
	get:
		return _link_report.join_missed_snapshots
	set(value):
		_link_report.join_missed_snapshots = value
## A fixture is built straight under its parent and has no handle of its own.
var _world_nodes: Array[Node] = []
var _world: MatchWorld = null
var _rebuilding: bool = false
## When a newer rewelcome lands while an older one waits for its frame, only the newer one builds.
var _rebuild_token: int = 0
var _waiting_welcome: Dictionary = {}
var _waiting_since_ms: float = 0.0
var still_fetching_ms: float = 20000.0
var rewelcomes: int = 0
var maps_reports_sent: int = 0
## State messages are kept, because the server sends each only on a change, reliably behind
## the rewelcome. An owner change heard mid-rebuild belongs to the old match.
const REBUILD_DROPS: Array[int] = [Protocol.MSG_SNAPSHOT, Protocol.MSG_EVENTS, Protocol.MSG_OWNER_CHANGED]


func _init() -> void:
	ControlBindings.ensure_installed()
	connection.packet_arrived.connect(_dispatch_packet)
	connection.authentication_refused.connect(_on_auth_refused)
	connection.authentication_failed.connect(_on_auth_failed)
	connection.connection_made.connect(_on_connected)
	connection.connection_failed.connect(_on_connection_failed)
	connection.server_disconnected.connect(_on_server_disconnected)


func _ready() -> void:
	if read_command_line:
		configure_from_args(OS.get_cmdline_user_args())
	if not bot and not scripted:
		var graphics: Dictionary = GraphicsSettings.load_settings()
		if fullscreen:
			graphics[GraphicsSettings.KEY_FULLSCREEN] = true
		GraphicsSettings.apply_now(graphics)
	if not bot:
		own_aim_mode = StartingAimMode.of(presenter_graphics) if not presenter_graphics.is_empty() \
			else StartingAimMode.of(GraphicsSettings.load_settings())
	if bot:
		scripted = true
		_build_bot_brain()
	if not scripted:
		_build_debug_panel()
		_vote_overlay = VoteOverlay.new()
		add_child(_vote_overlay)
		_vote_overlay.setup(_votes, _holding_still, func() -> MatchHud: return hud)
		_vote_overlay.panel_toggled.connect(_on_side_panel_toggled)
	if autoconnect:
		var error := connect_to_server()
		if not error.is_empty():
			client_ready.emit(error)


## A brain serves one map and one match and has no reset, so a rewelcome builds a new one.
func _build_bot_brain() -> void:
	bot_brain = BotClientBrain.new()
	var trouble: String = bot_brain.configure(self, bot_difficulty, bot_seed, bot_view_cone_degrees)
	if not trouble.is_empty():
		push_error("[bot client] " + trouble)
	for complaint: String in bot_brain.configuration_errors:
		print("[bot client] " + complaint)


func configure_from_args(arguments: PackedStringArray) -> void:
	var named: Dictionary = MatchConfigBuilder.client_arguments(arguments)
	for option: String in named:
		set(option, named[option])


func connect_to_server() -> String:
	if connection.connected or connection.api != null:
		return "already_connecting"
	var link_error: String = configure_link()
	if not link_error.is_empty():
		return link_error
	connection.keep_trying = _own_server_is_running
	var open_error: String = connection.open(get_tree(), get_path(), address, port, _auth_request, _past_handshake)
	if not open_error.is_empty():
		return open_error
	_link_ended = false
	_admin.granted = false
	_set_notice("Connecting to %s:%d" % [address, port])
	return ""


## Emits no signal and logs nothing, because a `disconnected` line would read as a fault.
func disconnect_from_server() -> void:
	connection.close()
	_end_link("", END_LEFT)


const END_LEFT: int = 0
const END_UNREACHED: int = 1
const END_REFUSED: int = 2
const END_LOST: int = 3

## Only the first call acts. Nothing received is cleared, because the report reads it after the end.
func _end_link(own_line: String, how: int) -> void:
	if _link_ended:
		return
	_link_ended = true
	var was_seated: bool = welcomed and ready_sent
	welcomed = false
	ready_sent = false
	if how == END_LEFT:
		return
	if last_reason.is_empty():
		last_reason = "server_disconnected"
	_set_notice(own_line if not own_line.is_empty() else "Disconnected: " + last_reason)
	if how != END_UNREACHED:
		print("[client] disconnected: " + last_reason)
	if how == END_LOST and was_seated:
		disconnected.emit(last_reason)
	else:
		client_ready.emit(last_reason)


func _auth_request() -> PackedByteArray:
	return Protocol.encode_auth({"build": BUILD_ID, "fixture": expected_map, "name": player_name})


func _own_server_is_running() -> bool:
	return not HostedServers.secret_for(address, port).is_empty()


func _past_handshake() -> bool:
	return welcomed


## A refusal is final, so the link ends now rather than when the socket closes or the handshake times out.
func _on_auth_refused(reason: String) -> void:
	last_reason = reason
	connection.close()
	_end_link("Rejected: " + last_reason, END_REFUSED)


func _on_auth_failed() -> void:
	if _link_ended or not last_reason.is_empty():
		return
	last_reason = connection.auth_reason if not connection.auth_reason.is_empty() else "authentication_failed"
	_end_link("Rejected: " + last_reason, END_REFUSED)


func _on_connected() -> void:
	_set_notice("Connected, waiting for the match")


func _on_connection_failed() -> void:
	if _link_ended or not last_reason.is_empty():
		return
	last_reason = "connection_failed"
	print("[client] could not reach %s:%d" % [address, port])
	_end_link("Could not reach %s:%d" % [address, port], END_UNREACHED)


## A conditioned downlink may still hold MSG_DISCONNECT; its reason lands after the end.
func _on_server_disconnected() -> void:
	_end_link("", END_LOST)


func _dispatch_packet(packet: PackedByteArray) -> void:
	var message: int = Protocol.message_id(packet)
	if _rebuilding and REBUILD_DROPS.has(message):
		return
	match message:
		Protocol.MSG_WELCOME:
			_receive_welcome(Protocol.decode_welcome(packet))
		Protocol.MSG_REWELCOME:
			_apply_rewelcome(Protocol.decode_rewelcome(packet))
		Protocol.MSG_SNAPSHOT:
			_apply_snapshot(Protocol.decode_snapshot(packet, match_state.weapon_table, match_state.character_table))
		Protocol.MSG_EVENTS:
			for event: Dictionary in Protocol.decode_events(packet):
				_apply_event(event)
		Protocol.MSG_OWNER_STATE:
			_apply_owner_state(Protocol.decode_owner_state(packet))
		Protocol.MSG_OWNER_CHANGED:
			_apply_owner_changed(Protocol.decode_owner_changed(packet))
		Protocol.MSG_MATCH_PHASE:
			_apply_match_phase(Protocol.decode_match_phase(packet))
		Protocol.MSG_ROUND_STATE:
			match_state.adopt_round_state(Protocol.decode_round_state(packet))
		Protocol.MSG_NAMES:
			match_state.adopt_names(Protocol.decode_names(packet, match_state.roster.size()))
		Protocol.MSG_DUEL_STATE:
			match_state.adopt_duel_state(Protocol.decode_duel_state(packet))
		Protocol.MSG_HOST_CHALLENGE:
			_answer_host_challenge(Protocol.decode_host_challenge(packet))
		Protocol.MSG_HOST_GRANTED:
			if Protocol.decode_host_granted(packet):
				_admin.granted = true
				admin_state_changed.emit()
		Protocol.MSG_ADMIN_RESULT:
			_apply_admin_result(Protocol.decode_admin_result(packet))
		Protocol.MSG_SERVER_CONFIG:
			_apply_server_config(Protocol.decode_server_config(packet))
		Protocol.MSG_VOTE_STATE, Protocol.MSG_VOTE_RESULT:
			_votes.receive(packet)
		Protocol.MSG_DISCONNECT:
			last_reason = str(Protocol.decode_disconnect(packet).get("reason", "server_disconnect"))


func _receive_welcome(welcome: Dictionary) -> void:
	if not welcome.is_empty() and not welcomed:
		_answer_waiting_welcome()
		if not MapSupply.is_here(_map_of(welcome)):
			match_state.adopt_roster(welcome.participant_ids)
			welcome = await _once_fetched(welcome)
	_apply_welcome(welcome)
	if welcomed and _link_report.welcomed_usec < 0:
		_link_report.welcomed_usec = Time.get_ticks_usec()


## Empty when a newer welcome replaced this one, the link ended, or the map could not be had (then said to both ends).
func _once_fetched(welcome: Dictionary) -> Dictionary:
	_waiting_welcome = welcome
	_waiting_since_ms = _now_ms()
	var trouble: String = await MapSupply.fetch(_map_of(welcome))
	if not is_same(_waiting_welcome, welcome):
		return {}
	_waiting_welcome = {}
	if _link_ended:
		return {}
	if not trouble.is_empty():
		_refuse_match(trouble)
		return {}
	return welcome


## The server counts one MSG_WORLD_BUILT for each welcome it sent, the replaced ones too.
func _answer_waiting_welcome() -> void:
	if _waiting_welcome.is_empty():
		return
	_waiting_welcome = {}
	_send(Protocol.encode_world_built(false), true, Protocol.CH_RELIABLE)


func _keep_seat_while_fetching() -> void:
	if _link_ended:
		return
	var text: String = MapSupply.progress_text()
	if notice != text:
		_set_notice(text)
	if _now_ms() - _waiting_since_ms > still_fetching_ms:
		_waiting_since_ms = _now_ms()
		_send_maps_report()


func _map_of(welcome: Dictionary) -> String:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(str(welcome.fixture))
	return entry.id if entry != null else str(welcome.fixture)


func _apply_welcome(welcome: Dictionary, rewelcome: bool = false) -> void:
	if welcome.is_empty() or (welcomed and not rewelcome):
		return
	match_state.adopt_welcome(welcome)
	# Refuse before the expensive build; otherwise the slot stays held until the server's ready timeout.
	var refusal: String = _map_refusal()
	if not refusal.is_empty():
		_refuse_match(refusal)
		return
	var build_started_us: int = Time.get_ticks_usec()
	var children_before: Array[Node] = get_children()
	var error: String = _build_world()
	_world_nodes.clear()
	for child: Node in get_children():
		if not children_before.has(child):
			_world_nodes.append(child)
	if not error.is_empty():
		_refuse_match(error)
		return
	_build_actors()
	_attach_map_interactions()
	var actors_us: int = Time.get_ticks_usec() - build_started_us
	welcomed = true
	# Later connection-loss overlays belong to the match, not the menu.
	if hd_connection:
		_hide_connection_screen()
	hd_connection = false
	# This follows `welcomed` because the presenter and HUD read this client as a source when configured.
	_build_presentation()
	print("[client] welcomed to %s:%d as %s (slot %d of %d, fixture %s); world and actors in %d ms, presentation in %d ms" % [address, port, match_state.roster[match_state.slot], match_state.slot, match_state.roster.size(), match_state.fixture, actors_us / 1000, (Time.get_ticks_usec() - build_started_us) / 1000 - actors_us / 1000])
	_set_notice("Loading the match")
	# After the build, which did not service the socket: the stream this starts would overflow it.
	_send(Protocol.encode_world_built(aim_predictor != null), true, Protocol.CH_RELIABLE)
	_send_maps_report()


## Rebuilds the world even on the same map: the presenter binds it at `configure` and refuses a second call.
func _apply_rewelcome(message: Dictionary) -> void:
	if not message.is_empty() and not welcomed and not _waiting_welcome.is_empty():
		_receive_welcome(message)
		return
	if message.is_empty() or not welcomed:
		return
	_answer_waiting_welcome()
	rewelcomes += 1
	_rebuild_token += 1
	var token: int = _rebuild_token
	_rebuilding = true
	# The server stalls while it builds; that is not a silent server.
	_reset_silence()
	_teardown_world(message.participant_ids)
	# Names arrive right behind a rewelcome, before the build, and are read against the roster's size.
	match_state.adopt_roster(message.participant_ids)
	_set_notice("Loading the match")
	await get_tree().process_frame
	if token != _rebuild_token:
		return
	if not MapSupply.is_here(_map_of(message)):
		message = await _once_fetched(message)
		if token != _rebuild_token:
			return
	if not welcomed or message.is_empty():
		_rebuilding = false
		return
	_link_report.welcomed_usec = Time.get_ticks_usec()
	_apply_welcome(message, true)
	_rebuilding = false


## Each node leaves the tree at once, so none collides on a name with its replacement.
## `_seq` is kept, because the server drops a repeat from a provider it kept.
func _teardown_world(next_roster: PackedStringArray = PackedStringArray()) -> void:
	# End the cameras and the menus first, because they hand things back to nodes that are about to go.
	if spectator_view.active:
		_end_spectator_view()
	death_view.end()
	_discard(_match_menu)
	_match_menu = null
	_match_menu_open = false
	_inventory_open = false
	if is_instance_valid(hud):
		hud.release()
	_discard(_hud_layer)
	_hud_layer = null
	hud = null
	if presenter != null:
		_disconnect_object(presenter)
		# Its world nodes hang under this client, not under the presenter.
		var held: Variant = presenter.get("_world_nodes")
		if held is Array:
			for node: Variant in held as Array:
				_discard(node)
		_discard(presenter)
		presenter = null
	for view: Variant in [shot_debug_view, prediction_debug_view]:
		_disconnect_object(view as Object)
		_discard(view)
	shot_debug_view = null
	prediction_debug_view = null
	if combat_event.is_connected(_apply_map_event):
		combat_event.disconnect(_apply_map_event)
	if combat_event.is_connected(_on_presented_event):
		combat_event.disconnect(_on_presented_event)
	_discard(map_interactions)
	map_interactions = null
	match_state.items.clear()
	_clear_gatlings()
	for body: Variant in _proxy_bodies.values():
		_discard(body)
	_proxy_bodies.clear()
	match_state.forget_remotes()
	_discard(own)
	own = null
	motion.unbind()
	if _world != null:
		_world.dispose(true)
		_world = null
	map_arena = null
	_world_nodes.clear()
	predicted_weapon.forget()
	_predicted_weapon_events.clear()
	if aim_predictor != null:
		aim_predictor.clear()
	match_state.forget_match(next_roster)
	_draw_clock.reset()
	_render_time = -1.0
	motion.reset()
	_command_uplink.reset_for_body()
	_use_down = false
	_driven.clear()
	_take_body_aim = false
	_use_held_over_switch = false
	_command_uplink.queue_target = CommandUplink.TARGET_QUEUE_DEPTH
	intents.forget()
	_switch_pressed_at_ms = -1.0
	_admin.forget()
	_votes.forget()
	ready_sent = false
	_awaiting_first_body = true
	_first_body_ticks = 0
	_unnamed_view_ticks = 0
	_link_report.snapshots_expected = 0
	_link_report.snapshots_counted = 0
	_hud_accumulator_ms = HUD_REFRESH_INTERVAL_MS
	_frame_elapsed_ms = 0.0
	_fed_asset_warning = ""
	if bot:
		_disconnect_object(bot_brain)
		_build_bot_brain()


func _reset_silence() -> void:
	var was_silent: bool = _silence_state != 0
	if was_silent:
		print("[client] the server answered with a new match after %.1f s of quiet" % (maxf(0.0, _now_ms() - _last_snapshot_ms) / 1000.0))
	_last_snapshot_ms = -1.0
	_silence_watch.reset()
	server_silent_ms = 0.0
	if was_silent:
		server_silent.emit(0.0)


func _discard(target: Variant) -> void:
	if not is_instance_valid(target):
		return
	var node: Node = target as Node
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	node.queue_free()


## A target queued for freeing must not be handed an event in the frame it takes to go.
func _disconnect_object(target: Object) -> void:
	if not is_instance_valid(target):
		return
	for signal_info: Dictionary in (get_script() as Script).get_script_signal_list():
		var signal_name: StringName = StringName(str(signal_info["name"]))
		for connection: Dictionary in get_signal_connection_list(signal_name):
			var callable: Callable = connection["callable"] as Callable
			if callable.get_object() == target:
				disconnect(signal_name, callable)


func _send_maps_report() -> void:
	maps_reports_sent += 1
	_send(Protocol.encode_maps_report(MapCatalogueSource.shared().playable_ids()), true, Protocol.CH_RELIABLE)


## Before MSG_READY: loaded in play, the server freezes and then idles a busy client.
func _prepare_to_play() -> void:
	if match_state.latest_server_tick < 0:
		# If the client blocks before it acknowledges the reliable catch-up, ENet's resends
		# overflow the socket's buffer and the snapshots after are lost.
		return
	var prepared: bool = true
	if bot and bot_brain != null:
		prepared = bool(bot_brain.prepare())
	elif preload_views and not scripted and presenter != null and presenter.configured and presenter.pending_view_count() > 0:
		if render_tick < 0.0:
			prepared = false
		elif presenter.load_next_view() < 0:
			# No snapshot names these slots' models yet.
			_unnamed_view_ticks += 1
			prepared = _unnamed_view_ticks > 30
		else:
			prepared = presenter.pending_view_count() == 0
			if not prepared:
				_set_notice("Loading players (%d left)" % presenter.pending_view_count())
	# Wait for one snapshot after the load, so a gap the load left is not counted against the link.
	if prepared and not hold_ready and _link_report.snapshots_counted >= 1:
		_send_ready()


func _send_ready() -> void:
	if ready_sent:
		return
	ready_sent = true
	_link_report.note_ready()
	_send(Protocol.encode_ready(), true, Protocol.CH_RELIABLE)
	print("[client] ready after %d ms loading" % ((_link_report.ready_usec - _link_report.welcomed_usec) / 1000 if _link_report.welcomed_usec >= 0 else -1))
	if bot:
		_awaiting_first_body = false
	_set_notice(ENTERING_NOTICE if _awaiting_first_body else "")
	client_ready.emit("")


func _map_refusal() -> String:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(match_state.fixture)
	if entry == null:
		return "map_not_staged:" + match_state.fixture
	if not entry.playable:
		return "%s:%s" % [entry.reason, entry.id]
	return ""


## Says why, so the server frees the slot at once instead of at its ready timeout.
func _refuse_match(reason: String) -> void:
	last_reason = reason
	print("[client] refusing the match: %s" % reason)
	connection.leave_saying(Protocol.encode_disconnect(reason))
	_end_link("Cannot join: " + reason, END_REFUSED)


## Builds synchronously and never awaits.
func _build_world() -> String:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(match_state.fixture)
	if entry == null:
		return "map_not_staged:" + match_state.fixture
	var asked: MatchWorld.Request = MatchWorld.Request.new()
	asked.parent = self
	asked.world_id = match_state.fixture
	asked.roster_size = match_state.roster.size()
	asked.drawn = not bot
	asked.collisions_only = bot
	if not bot:
		asked.map_load_extension = MapDressing.new()
	var memory_before: int = OS.get_static_memory_usage()
	var world: MatchWorld = MatchWorld.build(asked) as MatchWorld
	# Kept whether the build succeeded or was refused, because `_teardown_world` lets go of the world through it.
	_world = world
	if not world.is_map:
		if not bot and world.error.is_empty():
			DiagnosticWorldView.dress(world.world_root, match_state.fixture)
		return world.error
	map_arena = world.arena
	if map_arena == null:
		return world.error
	map_load_ms = world.load_us / 1000
	map_memory_mb = float(OS.get_static_memory_usage() - memory_before) / 1048576.0
	print("[client] %s loaded in %d ms, %.1f MB static memory, collision_only=%s%s" % [entry.id, map_load_ms, map_memory_mb, str(map_arena.get("collision_only")), "" if world.error.is_empty() else " error=" + world.error])
	return world.error


func _attach_map_interactions() -> void:
	if map_arena == null or not is_instance_valid(map_arena.reader) or not is_instance_valid(own):
		return
	map_interactions = CanyonInteractions.new()
	map_interactions.name = "CanyonInteractions"
	map_interactions.replicated = true
	# A bot presses Activate through the player's command path, so it guesses too.
	map_interactions.predict_press = predict_door_press
	add_child(map_interactions)
	map_interactions.configure_world(map_arena.reader, own)
	combat_event.connect(_apply_map_event)
	if not bot:
		own.get_camera().far = 1500.0


## A door is run on by half the round trip, from its state as sent to where the server's is now.
func _apply_map_event(event: Dictionary) -> void:
	if not is_instance_valid(map_interactions):
		return
	var kind: String = str(event.get("kind", ""))
	if kind == "map_entity":
		map_interactions.apply_entity_record(event, rtt_ms() / 2)
	elif kind == "restart":
		map_interactions.reset()


func _build_actors() -> void:
	own = Controller.new()
	own.name = "LocalActor"
	# Use the server's settings rather than this machine's defaults, so each command is cut into the server's sub-steps.
	MovementMatchRules.apply_said(own, match_state.movement_model, match_state.velocity_step_msec)
	add_child(own)
	if not bot:
		PlayerViewRig.attach_to(own)
		own.set_input_state(local_input.input_state)
		# After the rig that draws dynamic aim is on the body.
		if not own_aim_mode.is_empty():
			own.set_aim_mode_name(own_aim_mode)
	own.set_external_driver(true)
	motion.bind(own, match_state.tick_rate)
	own.collision_layer = ACTOR_LAYER
	own.collision_mask = ACTOR_MASK
	own.set_controls_enabled(not scripted)
	own.visible = false
	own.set_looked_through(true)
	# Only the camera is drawn between ticks; the body, and so every shot and trace, stays on the tick.
	own.set_view_smoothing_enabled(not bot)
	# The world origin can be inside the geometry.
	var known_starts: Array = (map_arena.get("spawn_points") as Array) if map_arena != null else []
	if not known_starts.is_empty():
		own.reset_player(known_starts[0] as Vector3)
	_sync_gatling_bodies()
	_sync_gatling_view_limit()
	for index: int in match_state.roster.size():
		if index == match_state.slot:
			continue
		match_state.add_remote(index, Interpolator.new())
		_proxy_bodies[index] = _build_proxy_body(match_state.roster[index])


func _map_light_grid() -> RefCounted:
	if map_arena == null or not is_instance_valid(map_arena.get("model_lighting") as Node):
		return null
	var grid: Variant = (map_arena.get("model_lighting") as Node).get("grid")
	return grid as RefCounted if grid is RefCounted else null


func _build_presentation() -> void:
	if bot or presenter != null:
		return
	presenter = Presenter.new()
	presenter.name = "MatchPresenter"
	add_child(presenter)
	var resolver: RefCounted = null
	if map_arena != null and is_instance_valid(map_arena.reader):
		resolver = map_arena.reader.get("resolver") as RefCounted
	var options: Dictionary = {
		"world_parent": self,
		"owner_actor": own,
		"owner_aim_projection": true,
		"owner_cue_prediction": predict,
		"breakables": map_arena != null,
		"map_resolver": resolver,
		"light_grid": _map_light_grid(),
		"map_arena": map_arena,
	}
	if not presenter_graphics.is_empty():
		options["graphics"] = presenter_graphics.duplicate()
	var error: String = presenter.configure(self, options)
	if not error.is_empty():
		push_error("[client] presenter refused: " + error)
	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "ClientHUD"
	add_child(_hud_layer)
	hud = Hud.new()
	_hud_layer.add_child(hud)
	var lacking: Array[String] = hud.configure(self, {"mode": Hud.MODE_NETWORK, "manage_mouse": not scripted, "input_blocked": _side_panel_open})
	if not lacking.is_empty():
		push_error("[client] HUD refused: " + ", ".join(lacking))
	# `CG_DrawEscapeIndicators`.
	hud.set_escape_arena(map_arena)
	# Connected after the HUD, so it runs after the HUD has handled the same restart.
	combat_event.connect(_on_presented_event)
	hud.main_menu_requested.connect(leave_match)
	hud.admin_panel_toggled.connect(_on_admin_panel_toggled)
	hud.set_playing(true)
	_update_hud()
	_build_aim_prediction()
	_build_shot_debug()
	_build_prediction_debug()
	# The panel goes last so its keys reach it first, because `_shortcut_input` runs in reverse tree order.
	if _debug_layer != null:
		move_child(_debug_layer, -1)


## Built once. The two ends count aim ticks differently, so a client predicts every frame or nothing.
func _build_aim_prediction() -> void:
	# Without movement prediction there is no local command sample for sight motion.
	if not predict or not predict_aim or aim_predictor != null:
		return
	var predictor: RefCounted = AimPredictor.new()
	var error: String = predictor.configure()
	if not error.is_empty():
		# Not fatal, because the baked definitions live beside the private weapon lanes.
		push_warning("[client] V2 pose prediction off: " + error)
		return
	aim_predictor = predictor
	# The impulse is keyed on the discharge's sequence, so one shot never kicks twice.
	combat_event.connect(_note_aim_discharge)


## `forced` means the prediction view is asking. `shot_debug` stays a record of the command line.
func _build_shot_debug(forced: bool = false) -> void:
	if not (shot_debug or forced) or shot_debug_view != null or match_state.slot < 0 or match_state.slot >= match_state.roster.size():
		return
	shot_debug_view = ShotDebugView.new()
	shot_debug_view.name = "ShotDebugView"
	add_child(shot_debug_view)
	shot_debug_view.call("configure", match_state.roster[match_state.slot])
	combat_event.connect(Callable(shot_debug_view, "note_server_event"))
	print("[client] shot debug on for %s: server line, client line, rewind ghosts (the debug panel toggles them)" % match_state.roster[match_state.slot])


func _build_prediction_debug() -> void:
	if not prediction_debug or prediction_debug_view != null:
		return
	_build_shot_debug(true)
	prediction_debug_view = PredictionDebugView.new()
	prediction_debug_view.name = "PredictionDebugView"
	add_child(prediction_debug_view)
	prediction_debug_view.call("configure", self, shot_debug_view)
	print("[client] prediction debug on: body ghost, shot lines, door boxes and the readout (the debug panel cycles all/body/shots/off)")


func _on_presented_event(event: Dictionary) -> void:
	if str(event.get("kind", "")) == "restart" and is_instance_valid(hud) and not hud.is_playing():
		hud.set_playing(true)


## Starts out of collision, as the server's actor does until it spawns.
func _build_proxy_body(id: String) -> AnimatableBody3D:
	var body := AnimatableBody3D.new()
	body.name = "ProxyBody_" + id
	# The body pushes nothing and carries nobody, because the server's actors are not platforms for each other.
	body.sync_to_physics = false
	body.collision_layer = 0
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	shape.name = "Box"
	var box := BoxShape3D.new()
	box.size = _lean_profile.standing_box_size()
	shape.shape = box
	shape.position.y = _lean_profile.standing_height * 0.5
	body.add_child(shape)
	add_child(body)
	return body


## Where the server will have the player when this client's command runs, not where they are
## drawn as in Quake 3's `CG_Trace`. The stance is `player_body._apply_stance`'s.
func _place_proxy_body(index: int) -> void:
	var body: AnimatableBody3D = _proxy_bodies.get(index) as AnimatableBody3D
	if body == null:
		return
	var replica: ParticipantReplica = match_state.standing_record(index)
	var solid: bool = replica != null and replica.alive and replica.spawned and not replica.vacant
	var layer: int = ACTOR_LAYER if solid else 0
	if body.collision_layer != layer:
		body.collision_layer = layer
	if not solid:
		return
	var height: float = _lean_profile.crouching_height if replica.crouched else _lean_profile.standing_height
	var center: float = height * 0.5
	if replica.crouched and replica.velocity.y > 0.0 and not replica.swimming:
		center = _lean_profile.standing_height - _lean_profile.crouching_height * 0.5
	# Each write below reaches the physics server, so only a change is written.
	var shape: CollisionShape3D = body.get_child(0) as CollisionShape3D
	var box: BoxShape3D = shape.shape as BoxShape3D
	if box.size.y != height:
		box.size = Vector3(_lean_profile.body_width, height, _lean_profile.body_width)
	if shape.position.y != center:
		shape.position.y = center
	var lead_ticks: float = clampf(_rtt_recent_ms / 1000.0 * float(match_state.tick_rate), 0.0, proxy_body_max_lead_ticks) if _rtt_recent_ms > 0.0 else 0.0
	var at: Vector3 = replica.position + replica.velocity * (lead_ticks / float(match_state.tick_rate))
	if body.global_position != at:
		body.global_position = at


## Called only on a correction, never per tick.
func _near_other_player(point: Vector3) -> bool:
	var reach: float = _lean_profile.body_width * 1.5
	for body: AnimatableBody3D in _proxy_bodies.values():
		if body.collision_layer != 0 and Vector2(body.global_position.x - point.x, body.global_position.z - point.z).length() < reach and absf(body.global_position.y - point.y) < _lean_profile.standing_height:
			return true
	return false


func proxy_body(index: int) -> AnimatableBody3D:
	return _proxy_bodies.get(index) as AnimatableBody3D


func _physics_process(delta: float) -> void:
	connection.poll()
	if not welcomed or not connection.connected:
		return
	_hud_accumulator_ms += delta * 1000.0
	check_server_silence()
	# The HUD takes the pointer back on its own and does not know this menu exists,
	# so the cursor is asserted every tick.
	if _match_menu != null and not scripted and DisplayServer.get_name() != "headless":
		if MouseCapture.get_mode() != Input.MOUSE_MODE_VISIBLE:
			MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
	_command_uplink.count_down_hold()
	_draw_clock.settle()
	_draw_clock.advance()
	# Set this before the tick's movement, which clips against func_rotating and its kin.
	if map_interactions != null and render_tick >= 0.0:
		map_interactions.set_replica_level_time(match_state.level_time_at(render_tick))
	if not ready_sent:
		pass
	elif _command_uplink.take_skip():
		counters.paced_skips += 1
	else:
		_produce_command()
	connection.flush_uplink()
	_render_time = _draw_clock.time_at(0.0)
	if presenter == null:
		_note_drawn_delay()
	_update_proxies()
	match_state.items.step(roundi(1000.0 / float(maxi(1, match_state.tick_rate))), _item_trace)
	match_state.gatlings.step(roundi(1000.0 / float(maxi(1, match_state.tick_rate))))
	if not ready_sent:
		# After the proxies, so a model is named from this tick's sample.
		_prepare_to_play()
	elif _awaiting_first_body:
		_first_body_ticks += 1
		if _first_body_ticks >= FIRST_BODY_TICKS or match_state.latest_phase == "finished":
			print("[client] no body after %d ticks (phase %s); showing the world from %s" % [_first_body_ticks, match_state.latest_phase, str(own.global_position) if is_instance_valid(own) else "nowhere"])
			_end_first_body_wait()
	if is_instance_valid(hud) and is_instance_valid(own):
		hud.set_aim_mode(str(own.call("hud_aim_mode")))
	if _hud_accumulator_ms >= HUD_REFRESH_INTERVAL_MS and is_instance_valid(hud):
		_update_hud()
	if diagnose:
		_diagnose_accumulator_ms += delta * 1000.0
		if _diagnose_accumulator_ms >= 5000.0:
			_diagnose_accumulator_ms = 0.0
			_print_diagnosis()


func _print_diagnosis() -> void:
	if bot:
		var replica: ParticipantReplica = match_state.own_replica
		print("[bot client] %s tick=%d alive=%s hp=%d score=%d at=%s %s" % [
			player_name, match_state.latest_server_tick, str(match_state.own_alive), match_state.own_health,
			int(replica.score) if replica != null else -1,
			str(own.global_position if is_instance_valid(own) else Vector3.INF),
			str(bot_brain.diagnostics() if bot_brain != null else {}),
		])
		return
	var rows: Array[String] = []
	for index: int in match_state.interpolators:
		var id: String = match_state.roster[index]
		var view: Node3D = presenter.view_of(id) if presenter != null else null
		var seen: String = ClientDiagnosis.seen_text(proxy_replica(index))
		var drawn_at: Vector3 = (view.get_parent() as Node3D).global_position if view != null and view.get_parent() is Node3D else Vector3.INF
		rows.append(ClientDiagnosis.proxy_row(id, view.get("ready_original") if view != null else false, view.visible if view != null else false, seen, drawn_at))
	var camera: Camera3D = own.get_camera() if is_instance_valid(own) else null
	var in_view := ""
	var watched: ParticipantReplica = proxy_replica(watch_slot)
	if watched != null and camera != null:
		var target: Vector3 = watched.position + Vector3.UP * 0.9
		in_view = ClientDiagnosis.watching_text(match_state.roster[watch_slot], camera.is_position_in_frustum(target), camera.global_position.distance_to(target))
	if DisplayServer.get_name() != "headless":
		var image: Image = get_viewport().get_texture().get_image()
		if image != null:
			var absolute := ProjectSettings.globalize_path("res://work/network_match/%s-%d.png" % [player_name, match_state.latest_server_tick])
			image.save_png(absolute)
			in_view += " screenshot=" + absolute
	print(ClientDiagnosis.diagnosis_text(match_state.latest_server_tick, match_state.own_alive, own.global_position if is_instance_valid(own) else Vector3.INF, in_view, rows))


## Sent with the two commands before it, so a lost packet rarely costs a tick.
func _produce_command() -> void:
	# Sample even while dead, because a bot brain asks to come back from here.
	var command: RefCounted = _sample_command()
	if _use_held_over_switch:
		if bool(command.use_held):
			command.use_held = false
		else:
			_use_held_over_switch = false
	# The server runs the clamped view, so that is sent. Every tick, because
	# `reset_player` restores the default limit.
	_sync_gatling_view_limit()
	if _owner_mounted():
		command.aim_pitch = GatlingMount.clamp_pitch(command.aim_pitch)
	# The server skips a dead participant's turn, so a command sent while dead would
	# fill the provider's queue unconsumed.
	if not match_state.own_alive:
		return
	command.sequence = _seq
	var entry: Dictionary = motion.open_entry(_seq, command)
	if predict and match_state.own_alive:
		# Activate resolves between aim and step, as on the server.
		own.apply_aim(command.aim_yaw, command.aim_pitch)
		_predict_door_press(command)
		_apply_locally(command)
		motion.stamp(entry)
	# PM_Weapon (bg_pmove.c:2871) runs outside `motion`, whose replay must not fire twice.
	_advance_predicted_weapon(command, entry)
	if aim_predictor != null and aim_predictor.configured:
		aim_predictor.note_command(_seq)
	if shot_debug_view != null:
		# Cast it before the proxies move on, so it matches what this screen showed.
		shot_debug_view.call("note_command", own, command)
	motion.remember(entry)
	# The server rewinds its shots to the frame this command was aimed on.
	var seen_at: float = _render_time
	var sent: Error = _send(_command_uplink.pack(command, seen_at, _now_ms()), false, Protocol.CH_COMMANDS)
	if sent == OK:
		counters.commands_sent += 1
	else:
		counters.send_errors += 1
	_command_uplink.advance()


func set_scripted_command(command: RefCounted) -> void:
	_scripted_command = command.duplicate_command() if command != null else null


func _sample_command() -> RefCounted:
	if bot and bot_brain != null:
		return bot_brain.next_command(maxi(1, int(round(1000.0 / float(maxi(1, match_state.tick_rate))))))
	if scripted:
		if _scripted_command != null:
			if _holding_still():
				return _held_still(Vector2(_scripted_command.aim_yaw, _scripted_command.aim_pitch))
			return _scripted_command.duplicate_command()
		return Command.new()
	if watch_slot >= 0 and proxy_replica(watch_slot) != null and is_instance_valid(own):
		var watching := Command.new()
		var target: Vector3 = proxy_replica(watch_slot).position + Vector3.UP * 0.9
		var eye: Vector3 = own.global_position + Vector3.UP * float(own.call("get_eye_height"))
		var offset: Vector3 = target - eye
		watching.aim_yaw = atan2(-offset.x, -offset.z)
		watching.aim_pitch = clampf(atan2(offset.y, Vector2(offset.x, offset.z).length()), -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH)
		return watching
	if drive:
		_drive_ticks += 1
		var driven := Command.new()
		driven.aim_yaw = float(_drive_ticks) / float(match_state.tick_rate) * 0.6
		driven.move = Vector2(0.0, -1.0) if (_drive_ticks / 90) % 3 != 2 else Vector2.ZERO
		driven.primary_held = (_drive_ticks % 120) < 4
		return driven
	if _holding_still():
		# Read the buttons for the release latch; otherwise the click that confirms the picker becomes a shot.
		local_input.hold_buttons()
		return _held_still(own.get_aim())
	return local_input.local_command(own, own.accepts_local_input(), match_state.own_replica != null and match_state.own_replica.dual_wield)


func _held_still(aim: Vector2) -> RefCounted:
	var still := Command.new()
	still.aim_yaw = aim.x
	still.aim_pitch = aim.y
	return still


## Runs outside `motion`, whose replay must not press a door twice. The edge is the
## server's, so one press is one use although every command is sent three times.
func _predict_door_press(command: RefCounted) -> void:
	var held: bool = bool(command.use_held)
	var edge: bool = held and not _use_down
	_use_down = held
	if not edge or not predict_door_press or not is_instance_valid(map_interactions) or not is_instance_valid(own):
		return
	var ticks: int = _door_guess_ticks()
	var started: String = str(map_interactions.call("predict_activate", own, ticks))
	if log_corrections:
		if started.is_empty():
			print("[client] Activate not guessed at: %s" % str(map_interactions.get("last_refusal")))
		else:
			print("[client] door %s started on the press; the server has %d ticks to agree" % [started, ticks])


func _door_guess_ticks() -> int:
	var tick_ms: float = 1000.0 / float(maxi(1, match_state.tick_rate))
	return maxi(DOOR_GUESS_MIN_TICKS, int(ceil(_server_answer_allowance_ms() / tick_ms)))


## Counts the measured round trip as well as ENet's, because a conditioned link delays
## packets before ENet sees them and `rtt_ms()` reports only the bare hop.
func _server_answer_allowance_ms() -> float:
	var tick_ms: float = 1000.0 / float(maxi(1, match_state.tick_rate))
	var round_trip: float = maxf(maxf(_rtt_recent_ms, 0.0), float(maxi(0, rtt_ms())))
	return round_trip + float(_max_queue_target + match_state.snapshot_interval) * tick_ms + DOOR_GUESS_MARGIN_MS


## Only suites pass `replaying`: a real correction replays inside `motion.reconcile`.
func _apply_locally(command: RefCounted, replaying: bool = false) -> void:
	if replaying:
		motion.replay(command, match_state.own_reloading, map_interactions)
		return
	_present_own_step(command, motion.predict(command, match_state.own_reloading, map_interactions))


func _present_own_step(command: RefCounted, cues: OwnerMotionPrediction.Cues) -> void:
	if presenter == null or not presenter.configured:
		return
	if not cues.water_events.is_empty():
		presenter.present_owner_water(cues.water_events, own.global_position)
	if cues.strode:
		presenter.present_owner_stride(
			int(own.call("get_water_level")),
			not bool(command.crouch_held) and not bool(command.walk_held),
			own.global_position
		)
	for tier: String in cues.landings:
		presenter.present_owner_land(tier, own.global_position)


## The original predicts fire, rate, ammunition and reload (`bg_pmove.c:2871`,
## `:2941-2952`, `:2896-2912`, `:2247`, `:2387`); the bullet waits for the server
## (`cg_unlagged.c:41-48`). Nothing here touches the shot.
func _advance_predicted_weapon(command: RefCounted, entry: Dictionary) -> void:
	# Record the time even for a refused trigger, because it is still when the player expected the shot.
	var ring: int = _seq % TRIGGER_CLOCK_RING
	_command_at_ms[ring] = _now_ms()
	_command_at_seq[ring] = _seq
	predicted_weapon.enabled = predict_weapon
	entry["weapon_command"] = _weapon_command(command)
	var events: Array[Dictionary] = predicted_weapon.step(CommandClock.ms_for(_seq, match_state.tick_rate), entry.weapon_command)
	if not predicted_weapon.predicts():
		return
	entry.loaded = predicted_weapon.loaded()
	entry.reserve = predicted_weapon.reserve()
	entry.reloading = predicted_weapon.reloading()
	entry["right_loaded"] = predicted_weapon.right_loaded()
	_publish_predicted_weapon()
	if predicted_weapon.holds_pair() and not events.is_empty():
		# A hand may fire on the command that brings it up; bound as rising, its kick is refused.
		_advance_aim_prediction(0)
	for event: Dictionary in events:
		counters.weapon_events_predicted += 1
		_predicted_weapon_events.append({"seq": _seq, "kind": str(event.get("kind", "")), "hand": str(event.get("hand", "")), "at_ms": _now_ms()})
		_note_trigger_latency(str(event.get("kind", "")), _seq, true)
		combat_event.emit({
			"kind": "weapon", "actor_id": view_owner_id(), "event": event,
			"position": own.global_position if is_instance_valid(own) else Vector3.ZERO,
			"command_sequence": _seq, "predicted": true,
		})
	_expire_predicted_weapon_events()


## `cg_predict.c:1287-1298`, `:1307-1309`; the sent command keeps its buttons. The server fires a trigger
## held through the freeze before this client hears it ended, so that pull is the server's to draw.
## Two pistols have a trigger each; one gun's two share its clock.
func _weapon_command(command: RefCounted) -> RefCounted:
	var frozen: bool = match_state.latest_round_freeze
	var primary: bool = command.primary_held
	var alternate: bool = command.alternate_held
	if predicted_weapon.holds_pair():
		_primary_held_over_freeze = primary and (frozen or _primary_held_over_freeze)
		_alternate_held_over_freeze = alternate and (frozen or _alternate_held_over_freeze)
	else:
		_primary_held_over_freeze = (primary or alternate) and (frozen or _primary_held_over_freeze or _alternate_held_over_freeze)
		_alternate_held_over_freeze = _primary_held_over_freeze
	var stripped: bool = _own_attack_stripped()
	if not frozen and not _primary_held_over_freeze and not _alternate_held_over_freeze and not stripped:
		return command
	var seen: RefCounted = command.duplicate_command()
	if frozen or _primary_held_over_freeze or stripped:
		seen.primary_held = false
	if frozen or _alternate_held_over_freeze:
		seen.alternate_held = false
	if frozen:
		seen.reload_held = false
		seen.holdable_held = false
	return seen


func _own_attack_stripped() -> bool:
	if match_state.duel_state.is_empty():
		return false
	var slot: int = match_state.slot
	var medals: PackedByteArray = match_state.duel_state.medals
	return slot >= 0 and slot < medals.size() and int(medals[slot]) != 0


func _publish_predicted_weapon() -> void:
	if not predicted_weapon.predicts():
		return
	match_state.publish_owner_load(predicted_weapon.loaded(), predicted_weapon.reserve(), predicted_weapon.reloading(), predicted_weapon.reload_progress(), predicted_weapon.reload_phase())
	if predicted_weapon.holds_pair() and match_state.own_replica != null:
		match_state.own_replica.dual = predicted_weapon.pair_snapshot()
		match_state.own_replica.inventory["dual"] = match_state.own_replica.dual


func _expire_predicted_weapon_events() -> void:
	var now: float = _now_ms()
	while not _predicted_weapon_events.is_empty() and now - float(_predicted_weapon_events[0].at_ms) > PREDICTED_EVENT_LIFETIME_MS:
		_predicted_weapon_events.pop_front()


## The same command, kind and hand is the same event (`cg_playerstate.c:265-296`). A kind
## not predicted for that command is drawn, which is how a refusal shows.
func _suppresses_weapon_event(event: Dictionary) -> bool:
	if str(event.get("actor_id", "")) != view_owner_id() or view_owner_id().is_empty():
		return false
	var sequence: Variant = event.get("command_sequence")
	if not sequence is int:
		return false
	var carried: Dictionary = event.get("event", {}) if event.get("event", {}) is Dictionary else {}
	var kind: String = str(carried.get("kind", ""))
	for index: int in _predicted_weapon_events.size():
		var pending: Dictionary = _predicted_weapon_events[index]
		if int(pending.seq) == int(sequence) and str(pending.kind) == kind and str(pending.hand) == str(carried.get("hand", "")):
			_predicted_weapon_events.remove_at(index)
			counters.weapon_events_suppressed += 1
			return true
	return false


## Only events that answer the trigger count, because a reload starts on its own key.
func _note_trigger_latency(kind: String, sequence: int, predicted: bool) -> void:
	if kind not in ["shot", "melee", "dry_fire"] or sequence < 0:
		return
	var ring: int = sequence % TRIGGER_CLOCK_RING
	if _command_at_seq[ring] != sequence:
		return
	var elapsed: float = maxf(0.0, _now_ms() - _command_at_ms[ring])
	var prefix: String = "predicted" if predicted else "server"
	trigger_latency[prefix + "_count"] = int(trigger_latency[prefix + "_count"]) + 1
	trigger_latency[prefix + "_sum_ms"] = float(trigger_latency[prefix + "_sum_ms"]) + elapsed
	trigger_latency[prefix + "_max_ms"] = maxf(float(trigger_latency[prefix + "_max_ms"]), elapsed)


func _advance_aim_prediction(elapsed: int) -> void:
	if aim_predictor == null or not aim_predictor.configured:
		return
	if not predict or not match_state.own_alive or match_state.own_replica == null or not is_instance_valid(own):
		aim_predictor.clear()
		return
	aim_predictor.begin_life(view_owner_id(), match_state.own_life)
	var inventory: Dictionary = match_state.own_replica.inventory
	var dual: bool = bool(inventory.get("dual_wield", false))
	var intent := _frame_aim_intent(dual)
	if intent.mode != 0 and not dual and not inventory.get("scope_fitted", false) and own.has_method(&"iron_sight_motion"):
		intent["sight_motion"] = own.call(&"iron_sight_motion")
	aim_predictor.advance(ArsenalCombat.bindings_for_snapshot(inventory, weapon_traits), intent, elapsed)
	_publish_predicted_aim()


## Replaces the server's suffix outright, never mixed: the ends number aim ticks
## differently and the view refuses an older pose, so one stale server tick
## between two predicted ones would blank the gun.
func _publish_predicted_aim() -> void:
	if match_state.own_replica == null or aim_predictor == null or not aim_predictor.configured:
		return
	if str(aim_predictor.actor_id) != view_owner_id() or int(aim_predictor.life) != match_state.own_life:
		return
	match_state.own_replica.aim_poses = aim_predictor.poses()


## A client with no mouse ahead of its commands uses its last command.
func _frame_aim_intent(dual_wield: bool) -> Dictionary:
	var still: Dictionary = {"mode": 0, "lead": Vector2.ZERO, "ads_held": false}
	# A command that only aims leaves V2 off on the server.
	if _holding_still() or match_state.paused or not is_instance_valid(own):
		return AimPredictor.intent_for(still, dual_wield, false)
	# Stepped once per command, so the drawn gun is the pose the server simulates.
	var dynamic: Dictionary = local_input.dynamic_aim.last_intent
	if not dynamic.is_empty() and bool(own.call("is_boxed_aim_enabled")):
		return AimPredictor.intent_for(dynamic, dual_wield, own.accepts_local_input())
	if bool(own.call("is_boxed_aim_enabled")):
		return AimPredictor.intent_for(own.authoritative_aim_intent(), dual_wield, own.accepts_local_input())
	var last: RefCounted = _recent_sent.back() if not _recent_sent.is_empty() else null
	if last == null:
		return AimPredictor.intent_for(still, dual_wield, false)
	return AimPredictor.intent_for({"mode": int(last.aim_mode), "lead": last.gun_lead, "ads_held": bool(last.ads_held), "stock": last.stock}, dual_wield, true)


## Only the kick is taken; where the bullet went is the server's.
func _note_aim_discharge(event: Dictionary) -> void:
	if aim_predictor == null or not aim_predictor.configured:
		return
	if str(event.get("kind", "")) != "weapon" or str(event.get("actor_id", "")) != view_owner_id():
		return
	var carried: Dictionary = event.get("event", {}) if event.get("event", {}) is Dictionary else {}
	if str(carried.get("kind", "")) != "shot":
		return
	aim_predictor.note_discharge(
		str(carried.get("hand", "single")), str(carried.get("instance_id", "")),
		int(carried.get("shot_id", -1)), bool(carried.get("alternate", false)))


## Nothing is snapped: the blend error is paid off over 100 ms, as the original
## decays a mispredicted view (`cg_errordecay`).
func _reconcile_aim(replica: ParticipantReplica, acknowledged_seq: int) -> void:
	if aim_predictor == null or not aim_predictor.configured or replica.aim_states.is_empty():
		return
	for record: Dictionary in aim_predictor.reconcile(acknowledged_seq, replica.aim_states):
		if bool(record.revision_mismatch):
			push_warning("[client] V2 aim calibration differs from the server on %s (%s)" % [str(record.hand), str(record.definition_id)])
		elif bool(record.get("binding_behind", false)):
			# Expected for about a round trip after a weapon change, so it is counted rather than warned about.
			counters.aim_bindings_behind += 1
		if float(record.settle_deg) > 1.0:
			# A whole degree of rest offset is more than a late reload explains.
			push_warning("[client] V2 pose settle %.3f deg on %s" % [float(record.settle_deg), str(record.hand)])


## The server wins and later commands rerun from its numbers; a wrong flash lasts 20 ms (`cg_local.h:57`).
func _reconcile_predicted_weapon(replica: ParticipantReplica, acknowledged_seq: int) -> void:
	predicted_weapon.enabled = predict_weapon
	if not predict_weapon or replica.inventory.is_empty():
		return
	if predicted_weapon.needs_seed(replica.inventory):
		predicted_weapon.adopt(replica.inventory, replica.ammo, replica.reserve, replica.reloading)
		_predicted_weapon_events.clear()
		_publish_predicted_weapon()
		return
	if not predicted_weapon.predicts():
		return
	var history: Array[Dictionary] = motion.history
	var acknowledged: int = motion.index_of(acknowledged_seq)
	if acknowledged < 0 or int(history[acknowledged].loaded) < 0:
		_publish_predicted_weapon()
		return
	var entry: Dictionary = history[acknowledged]
	if predicted_weapon.holds_pair():
		if predicted_weapon.correct_pair(history.slice(acknowledged), replica.inventory, replica.ammo, replica.reserve, replica.reloading, int(ceil(_server_answer_allowance_ms()))):
			counters.weapon_corrections += 1
		_publish_predicted_weapon()
		return
	if int(entry.loaded) == replica.ammo and int(entry.reserve) == replica.reserve and bool(entry.reloading) == replica.reloading:
		_publish_predicted_weapon()
		return
	counters.weapon_corrections += 1
	predicted_weapon.adopt(replica.inventory, replica.ammo, replica.reserve, replica.reloading)
	# Replay silently, because their flashes and sounds were played once already.
	for index: int in range(acknowledged + 1, history.size()):
		var later: Dictionary = history[index]
		predicted_weapon.step(CommandClock.ms_for(int(later.seq), match_state.tick_rate), later.weapon_command, true)
		later.loaded = predicted_weapon.loaded()
		later.reserve = predicted_weapon.reserve()
		later.reloading = predicted_weapon.reloading()
	_publish_predicted_weapon()


func trigger_latency_average_ms(predicted: bool) -> float:
	var prefix: String = "predicted" if predicted else "server"
	var count: int = int(trigger_latency[prefix + "_count"])
	return float(trigger_latency[prefix + "_sum_ms"]) / float(count) if count > 0 else -1.0


func _apply_snapshot(snapshot: Dictionary) -> void:
	if snapshot.is_empty() or not welcomed:
		return
	var generation: int = int(snapshot.get("match_generation", 0))
	if match_state.is_stale_generation(generation):
		counters.stale_snapshots += 1
		return
	_adopt_match_generation(generation)
	var server_tick: int = int(snapshot.server_tick)
	# A further part of the newest tick brings its players and no header.
	var admitted: int = match_state.admit_snapshot(server_tick, int(snapshot.get("part", 0)))
	if admitted == ClientMatchState.SNAPSHOT_STALE:
		counters.stale_snapshots += 1
		return
	counters.snapshot_parts += 1
	if admitted == ClientMatchState.SNAPSHOT_PART:
		_apply_snapshot_actors(snapshot, server_tick)
		return
	match_state.adopt_header(int(snapshot.elapsed_ms), Protocol.phase_name(int(snapshot.phase)), bool(snapshot.get("overtime", false)), bool(snapshot.get("round_freeze", false)))
	var now_ms: float = _now_ms()
	_link_report.note_snapshot(server_tick, match_state.latest_server_tick, match_state.snapshot_interval, now_ms, _last_snapshot_ms, not ready_sent)
	_last_snapshot_ms = now_ms
	_command_uplink.note_ack(int(snapshot.last_processed_seq), now_ms)
	match_state.adopt_tick(server_tick)
	counters.snapshots += 1
	if match_state.own_alive:
		_link_report.note_queue_depth(int(snapshot.queue_depth))
		counters.frozen_ticks += int(snapshot.get("frozen", 0))
	_command_uplink.adopt_pacing(snapshot, match_state.own_alive, match_state.snapshot_interval, match_state.tick_rate)
	_draw_clock.note_snapshot(server_tick, match_state.snapshot_interval, match_state.tick_rate)
	_apply_snapshot_actors(snapshot, server_tick)


## A slot the packet does not name keeps its last record, as when a snapshot is lost.
func _apply_snapshot_actors(snapshot: Dictionary, server_tick: int) -> void:
	counters.refused_records += int(snapshot.get("refused", 0))
	for replica: ParticipantReplica in snapshot.actors:
		var index: int = int(replica.slot)
		replica.id = match_state.id_of(index)
		if index == match_state.slot:
			_reconcile_own(replica, int(snapshot.last_processed_seq))
		else:
			match_state.store_remote(index, server_tick, replica)


func _note_loss_gap(server_tick: int, missing: int, gap_ms: float) -> void:
	_link_report.note_loss_gap(server_tick, missing, gap_ms, not ready_sent)


## The owner's inventory and wallet arrive rarely, so the last are written onto every record.
func _reconcile_own(replica: ParticipantReplica, acknowledged_seq: int) -> void:
	Protocol.apply_owner_state(replica, match_state.owner_state)
	# A full server pose already contains the motion; the wire drops the cosmetic bob flag.
	for pose: Dictionary in replica.aim_poses:
		if pose.hand == "single" and pose.ads_blend > 0.0 and not replica.inventory.get("scope_fitted", false):
			pose["sway_applied"] = true
	match_state.adopt_own_record(replica)
	if replica.alive:
		_reconcile_predicted_weapon(replica, acknowledged_seq)
		# Reconcile before the predicted pose replaces it, because the suffix is the only
		# statement of the blend the server holds.
		_reconcile_aim(replica, acknowledged_seq)
		_publish_predicted_aim()
	_sync_owner_presentation()
	if not replica.alive:
		if match_state.own_alive:
			match_state.end_life()
			predicted_weapon.forget()
			_predicted_weapon_events.clear()
			_set_picker(false)
			# The server drops commands of an ended life, so the next ack is not their round trip.
			_command_uplink.reset_for_body()
			own.visible = false
			_begin_death_view(replica)
		return
	var life: int = replica.life
	if match_state.is_new_life(life):
		death_view.end()
		# A body taken over keeps the bot's aim, or the player's first command would turn the bot.
		var aim: Vector2 = own.get_aim()
		if _take_body_aim:
			aim = Vector2(replica.yaw, replica.pitch)
			_take_body_aim = false
		own.reset_player(replica.position)
		own.apply_aim(aim.x, aim.y)
		own.velocity = replica.velocity
		# `reset_player` restored the default view limit.
		_sync_gatling_view_limit()
		match_state.begin_life(life)
		own.visible = true
		motion.reset()
		_end_first_body_wait()
		return
	if not predict:
		own.global_position = replica.position
		own.velocity = replica.velocity
		return
	motion.reconcile(replica, acknowledged_seq, match_state.own_reloading, map_interactions)


func _sync_owner_presentation() -> void:
	if presenter != null and presenter.configured:
		presenter.sync_owner_weapon()


## The samples feed the collision box, a bot brain and the instruments. The presenter draws from `replica_of`.
func _update_proxies() -> void:
	if _render_time < 0.0:
		return
	for index: int in match_state.interpolators:
		# A resting vacant slot's seldom records would read as a starved link.
		if match_state.rests_vacant(index):
			continue
		var interpolator: RefCounted = match_state.interpolators[index]
		var replica: ParticipantReplica = interpolator.sample(_render_time)
		_place_proxy_body(index)
		if replica == null:
			continue
		_link_report.interp_samples += 1
		if _render_time > float(interpolator.latest_tick()):
			_link_report.interp_starved += 1
			if bool(interpolator.last_extrapolated) and _render_time - float(interpolator.latest_tick()) <= Interpolator.MAX_EXTRAPOLATION_TICKS:
				_link_report.interp_extrapolated += 1
		match_state.keep_sample(index, replica)


func proxy_replica(index: int) -> ParticipantReplica:
	return match_state.proxy_replica(index)


## A kind this build has no case for still reaches every listener unchanged.
func _apply_event(event: Dictionary) -> void:
	counters.events += 1
	Protocol.from_wire_event(event, match_state.roster)
	var kind := str(event.get("kind", ""))
	if kind == "weapon" and str(event.get("actor_id", "")) == view_owner_id():
		predicted_weapon.note_server_event(event.get("event", {}) if event.get("event", {}) is Dictionary else {})
		if _suppresses_weapon_event(event):
			# Drawing it again would be the double flash `CG_CheckPlayerstateEvents` exists to prevent.
			return
		if predicted_weapon.predicts():
			counters.weapon_events_unpredicted += 1
		var carried: Dictionary = event.get("event", {}) if event.get("event", {}) is Dictionary else {}
		_note_trigger_latency(str(carried.get("kind", "")), int(event.get("command_sequence", -1)), false)
	if kind == "respawn":
		participant_respawned.emit(str(event.get("actor_id", "")))
		return
	if kind == "world_item":
		# Apply this before the listeners run, because the presenter draws from `item_list()`.
		match_state.items.apply(event)
	if kind == "gatling":
		_apply_gatling_event(event)
	if kind == "restart":
		_adopt_match_generation(int(event.get("match_generation", match_state.match_generation)))
		# `ClearItems`: the server sends no tombstones; the map's own items respawn.
		match_state.items.clear()
		# The round restart frees every standing gun (`g_main.c:2130`) and names none.
		_clear_gatlings()
		match_state.restart()
		# Forget only the commands. The stride and the last error go with the life.
		motion.forget_commands()
		predicted_weapon.forget()
		_predicted_weapon_events.clear()
		death_view.end()
		_set_picker(false)
		if is_instance_valid(own) and not scripted:
			own.set_controls_enabled(not _holding_still())
		_driven.clear()
		if shot_debug_view != null:
			shot_debug_view.call("clear_records")
	elif kind == "take_over":
		_driven[str(event.get("target_id", ""))] = str(event.get("actor_id", ""))
	elif kind == "take_over_end":
		_driven.erase(str(event.get("target_id", "")))
	elif kind == "pause":
		match_state.set_paused(bool(event.get("paused", false)))
		if match_state.paused:
			_set_picker(false)
	elif kind == Protocol.EVENT_INTENT_RESULT:
		# The session emits nothing like it, so listeners never see it.
		_apply_intent_result(event)
		return
	combat_event.emit(event)


func _apply_intent_result(event: Dictionary) -> void:
	var intent: String = str(event.get("intent", ""))
	var ask: int = ClientIntents.ASK_TEAM if intent == Protocol.INTENT_TEAM else (ClientIntents.ASK_PURCHASE if intent == Protocol.INTENT_PURCHASE else ClientIntents.ASK_OTHER)
	match intents.resolve(event, ask, Time.get_ticks_msec()):
		ClientIntents.OUTCOME_SELECTION_REFUSED:
			predicted_weapon.cancel_switch()
			if presenter != null and presenter.configured:
				presenter.cancel_owner_weapon_switch()
			selection_refused.emit(intents.outcome_record)
		ClientIntents.OUTCOME_TEAM_REFUSED:
			if is_instance_valid(hud):
				hud.say_team_switch_refusal(str(event.get("reason", "")), intents.outcome_ask)
		ClientIntents.OUTCOME_PURCHASE:
			purchase_resolved.emit(intents.outcome_record)
	if intent == Protocol.INTENT_TAKE_OVER and not bool(event.get("accepted", false)) and is_instance_valid(hud):
		hud.say_take_over_refusal(str(event.get("reason", "")))


func _apply_owner_state(fields: Dictionary) -> void:
	if fields.is_empty() or int(fields.get("slot", -1)) != match_state.slot:
		return
	var had_economy: bool = not (match_state.owner_state.get("economy", {}) as Dictionary).is_empty()
	match_state.adopt_owner_state(fields)
	counters.owner_states += 1
	# The HUD asked once, when configured, before the first owner state arrived.
	if had_economy != not (fields.economy as Dictionary).is_empty() and is_instance_valid(hud):
		hud.refresh_economy_presence()
	if match_state.own_replica != null:
		Protocol.apply_owner_state(match_state.own_replica, match_state.owner_state)
		# A selection arrives a snapshot before the record naming it; seeding now
		# predicts the first trigger press after a switch.
		if predict_weapon and match_state.own_alive and predicted_weapon.needs_seed(match_state.own_replica.inventory):
			predicted_weapon.enabled = true
			predicted_weapon.adopt(match_state.own_replica.inventory, match_state.own_replica.ammo, match_state.own_replica.reserve, match_state.own_replica.reloading)
			_predicted_weapon_events.clear()
			_publish_predicted_weapon()
		elif predicted_weapon.holds_pair():
			_publish_predicted_weapon()
		_sync_owner_presentation()


func _apply_match_phase(fields: Dictionary) -> void:
	if fields.is_empty():
		return
	if str(fields.get("phase", "")) != "finished":
		_adopt_match_generation(int(fields.get("match_generation", match_state.match_generation)))
		return
	var carried: Variant = fields.get("match", {})
	var replica: MatchReplica = MatchReplica.from_dictionary(carried as Dictionary if carried is Dictionary else {}) as MatchReplica
	if int(replica.generation) > 0:
		_adopt_match_generation(int(replica.generation))
	# Store it before emitting, because listeners read `match_replica()` rather than the payload.
	replica.phase = "finished"
	match_state.finish(replica)
	match_finished.emit(replica.duplicate_replica())


## The new match's aim ticks restart on the same life and instance strings, and
## this can arrive a snapshot before the restart event.
func _adopt_match_generation(generation: int) -> void:
	if not match_state.adopt_generation(generation):
		return
	if is_instance_valid(own):
		own.set_authoritative_aim_enabled(false)
	if aim_predictor != null:
		aim_predictor.clear()
	if presenter != null and presenter.configured:
		presenter.reset_aim_generation()


func owner_id() -> String:
	return match_state.owner_id()


## Never returns "You", because the original has no such name.
func display_name(id: String) -> String:
	return match_state.display_name(id)


func participant_ids() -> Array[String]:
	return match_state.participant_ids()


## An unknown id has slot -1; a known one with nothing received is a blank record.
func replica_of(id: String, include_owner: bool = true) -> ParticipantReplica:
	var index: int = match_state.slot_of(id)
	var replica: ParticipantReplica = null
	if index >= 0 and index == match_state.slot:
		if match_state.own_replica != null:
			replica = match_state.own_replica.duplicate_replica() as ParticipantReplica
			if predict and match_state.own_alive and is_instance_valid(own):
				replica.position = own.global_position
				replica.velocity = own.velocity
	elif match_state.interpolators.has(index) and _render_time >= 0.0:
		replica = (match_state.interpolators[index] as RefCounted).sample(_render_time) as ParticipantReplica
	if replica == null:
		replica = ParticipantReplica.new()
		if index >= 0:
			replica.slot = index
			replica.id = id
		return replica
	if not include_owner:
		replica.clear_owner_fields()
	return replica


## Only the owner's respawn countdown is known here, from their owner state's clock.
func match_replica() -> MatchReplica:
	if match_state.finished_match != null:
		return match_state.finished_match.duplicate_replica() as MatchReplica
	var result: MatchReplica = MatchReplica.new()
	match_state.fill_match_replica(result, spectators)
	return result


## Carries no prices, because the buy menu reads the catalogue it shares with the server.
func economy_snapshot(id: String) -> Dictionary:
	if id.is_empty() or id != view_owner_id():
		return {}
	var held: Variant = match_state.owner_state.get("economy", {})
	return (held as Dictionary).duplicate(true) if held is Dictionary else {}


func is_inventory_open(id: String) -> bool:
	return _inventory_open and not id.is_empty() and id == view_owner_id()


func set_inventory_open(id: String, open: bool) -> void:
	if id.is_empty() or id != view_owner_id():
		return
	_set_picker(open and welcomed and connection.connected and match_state.own_alive and match_state.latest_phase == "playing" and not match_state.paused and match_state.finished_match == null)


func _set_picker(open: bool) -> void:
	if _inventory_open == open:
		return
	_inventory_open = open
	if not open and not scripted:
		# Closing runs inside the confirming click, which no tick has sampled, so the next tick would fire it.
		local_input.hold_buttons()
	if is_instance_valid(own) and not scripted:
		own.set_controls_enabled(not open)


## In Duel: the attack press, `SetTeam(ent, "s")` from death + 3001 ms (`g_active.c:1809-1821`)
## or a medalled winner's (`:1836-1845`), sent as leave-session as a winner is alive.
func request_respawn(id: String) -> bool:
	if match_state.gametype == Gametype.GT_DUEL:
		return request_leave_session(id)
	if id != owner_id() or id.is_empty() or not welcomed or not connection.connected or not ready_sent or match_state.own_alive or match_state.is_driving():
		return false
	_send(Protocol.encode_respawn_request(), true, Protocol.CH_RELIABLE)
	return true


func request_suicide(id: String) -> bool:
	if match_state.is_driving():
		return false
	return _may_send_intent(id) and _send_intent(Protocol.INTENT_SUICIDE, {}) > 0


## In source units and the shape `world_item_service._trace` gives the server, so
## both ends integrate the same arc; the server's `rested` settles the rest.
func _item_trace(from_source: Vector3, to_source: Vector3) -> Dictionary:
	var from: Vector3 = SourceSpace.godot_point(from_source)
	var to: Vector3 = SourceSpace.godot_point(to_source)
	if from.is_equal_approx(to):
		return {"fraction": 1.0}
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to, WORLD_LAYER)
	var hit: Dictionary = space.intersect_ray(query)
	if hit.is_empty():
		return {"fraction": 1.0}
	var hit_position: Vector3 = hit.position
	var length := from.distance_to(to)
	var fraction := 0.0 if is_zero_approx(length) else clampf(from.distance_to(hit_position) / length, 0.0, 1.0)
	return {
		"fraction": fraction,
		"position": SourceSpace.point(hit_position),
		"normal": SourceSpace.vector(hit.normal as Vector3).normalized(),
	}


func item_list() -> Array[Dictionary]:
	return match_state.items.list()


## The session's row keys less `builder_id`, `view_yaw` and the rounds. The owner's
## gun follows their predicted aim, so it does not lag their view.
func gatling_list() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var me: String = view_owner_id()
	for gun: Dictionary in match_state.gatlings.list():
		var row: Dictionary = gun.duplicate()
		row["firing"] = false
		row["reloading"] = false
		row["reload_progress"] = 0.0
		var gunner: String = str(gun.gunner_id)
		if not gunner.is_empty():
			if gunner == me:
				if is_instance_valid(own):
					var aim: Vector2 = own.get_aim()
					row["yaw"] = aim.x
					row["pitch"] = GatlingMount.clamp_pitch(aim.y)
				row["firing"] = match_state.own_replica != null and bool(match_state.own_replica.gatling_firing) and str(gun.phase) == GatlingStore.PHASE_READY
				row["reloading"] = match_state.own_reloading
				row["reload_progress"] = match_state.own_reload_progress
			else:
				var replica: ParticipantReplica = replica_of(gunner, false)
				if replica.spawned:
					row["yaw"] = replica.yaw
					row["pitch"] = GatlingMount.clamp_pitch(replica.pitch)
					row["firing"] = bool(replica.gatling_firing) and str(gun.phase) == GatlingStore.PHASE_READY
					row["reloading"] = replica.reloading
					row["reload_progress"] = replica.reload_progress
		rows.append(row)
	return rows


func _apply_gatling_event(event: Dictionary) -> void:
	match_state.gatlings.apply(event)
	_sync_gatling_bodies()
	_sync_gatling_view_limit()


## The bot the owner drives, else `owner_id()`. Only `MSG_OWNER_CHANGED` moves it, never a snapshot.
func view_owner_id() -> String:
	return match_state.body_id()


## A pre-check for the HUD's prompt only; the server judges every term.
func can_take_over(id: String, target_id: String) -> bool:
	if id.is_empty() or id != owner_id() or not welcomed or not connection.connected or not ready_sent or match_state.is_driving():
		return false
	if match_state.gametype != Gametype.GT_RTP and match_state.gametype != Gametype.GT_BR:
		return false
	var view: MatchReplica = match_replica()
	if view.phase != "playing" or view.paused or match_state.finished_match != null:
		return false
	if int(view.verdict_event) != MatchReplica.VERDICT_NONE or int(view.round_index) < 1 or bool(view.round_waiting):
		return false
	if match_state.own_alive or (match_state.own_replica != null and match_state.own_replica.alive):
		return false
	var home: int = match_state.home_slot
	var target: int = match_state.slot_of(target_id)
	if target < 0 or target == home or match_state.human_ids.has(target_id) or match_state.vacant.has(target_id) or _driven.has(target_id):
		return false
	var team: int = int(view.teams.get(home, TeamState.TEAM_FREE))
	var side: int = team if TeamState.is_side(team) else TeamState.side_of_spectator(team)
	var target_team: int = int(view.teams.get(target, TeamState.TEAM_FREE))
	if side == TeamState.TEAM_NONE or not TeamState.is_side(target_team) or target_team != side:
		return false
	var standing: ParticipantReplica = replica_of(target_id, false)
	return standing.alive and standing.spawned and not standing.vacant


## An acceptance arrives as the `take_over` event and then `MSG_OWNER_CHANGED`.
func request_take_over(id: String, target_id: String) -> Dictionary:
	if not _may_send_intent(id):
		return {"accepted": false, "reason": "not_connected"}
	if match_state.is_driving():
		return {"accepted": false, "reason": "already_driving"}
	var target: int = match_state.slot_of(target_id)
	if target < 0:
		return {"accepted": false, "reason": "not_a_bot"}
	var request: int = _send_intent(Protocol.INTENT_TAKE_OVER, {"target": target})
	return {"accepted": false, "pending": true, "reason": PURCHASE_PENDING, "request": request}


## Asks through the HUD when there is one, so the HUD can word a refusal.
func _ask_to_take_over() -> bool:
	if match_state.home_slot < 0 or match_state.is_driving():
		return false
	var target: String = _followed_id(match_state.home_slot)
	if target.is_empty():
		return false
	if is_instance_valid(hud):
		hud.request_take_over(target)
	else:
		request_take_over(owner_id(), target)
	return true


func _apply_owner_changed(fields: Dictionary) -> void:
	if fields.is_empty() or not welcomed:
		counters.owner_changes_refused += 1
		return
	if match_state.is_stale_generation(int(fields.match_generation)) or int(fields.home) != match_state.home_slot \
			or int(fields.owner) >= match_state.roster.size():
		counters.owner_changes_refused += 1
		return
	counters.owner_changes += 1
	_switch_body(int(fields.owner))


## The new body loses its proxy box, or the predicted one would stand inside it.
## Nothing predicted crosses over.
func _switch_body(next_slot: int) -> void:
	if next_slot == match_state.slot or next_slot < 0:
		return
	var to_bot: bool = next_slot != match_state.home_slot
	death_view.end()
	if spectator_view.active:
		_end_spectator_view()
	_set_picker(false)
	var previous: int = match_state.switch_body(next_slot, Interpolator.new())
	_discard(_proxy_bodies.get(next_slot))
	_proxy_bodies.erase(next_slot)
	if previous >= 0 and previous < match_state.roster.size() and not _proxy_bodies.has(previous):
		_proxy_bodies[previous] = _build_proxy_body(match_state.roster[previous])
		_place_proxy_body(previous)
	motion.reset()
	_command_uplink.reset_for_body()
	predicted_weapon.forget()
	_predicted_weapon_events.clear()
	_switch_pressed_at_ms = -1.0
	if aim_predictor != null:
		aim_predictor.clear()
	if is_instance_valid(own):
		own.visible = false
		own.set_authoritative_aim_enabled(false)
	_take_body_aim = to_bot
	_use_held_over_switch = true
	# A Gatling's gunner is looked up by the body's id.
	_sync_gatling_bodies()
	_sync_gatling_view_limit()
	var body: String = view_owner_id()
	if presenter != null and presenter.configured:
		presenter.set_view_owner(body, own)
	if is_instance_valid(hud):
		hud.set_view_owner(body)
	print("[client] %s now drives %s (slot %d, was %d)" % [owner_id(), body, next_slot, previous])


## As on the server, a gun has a column from the completed build until it goes, and packing
## keeps it. Proxies never meet a gun's layer, so only the owner needs the exception.
func _sync_gatling_bodies() -> void:
	var seen: Dictionary = {}
	var me: String = view_owner_id()
	for gun: Dictionary in match_state.gatlings.list():
		var gun_id: String = str(gun.id)
		if str(gun.phase) == GatlingStore.PHASE_BUILDING:
			continue
		seen[gun_id] = true
		var body: StaticBody3D = _gatling_bodies.get(gun_id) as StaticBody3D
		if not is_instance_valid(body):
			body = _make_gatling_body(gun_id)
			_gatling_bodies[gun_id] = body
		body.global_position = gun.origin as Vector3
		if is_instance_valid(own):
			if str(gun.gunner_id) == me and not me.is_empty():
				own.add_collision_exception_with(body)
			else:
				own.remove_collision_exception_with(body)
	for gun_id: String in _gatling_bodies.keys():
		if not seen.has(gun_id):
			_free_gatling_body(gun_id)


## The gatling_mins/maxs column, as `gatling_runtime._make_gatling_body` makes it.
func _make_gatling_body(gun_id: String) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = "GatlingColumn_" + gun_id
	body.collision_layer = GATLING_LAYER
	body.collision_mask = 0
	body.set_meta("gatling_id", gun_id)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2.0 * GatlingMount.COLUMN_HALF_WIDTH, GatlingMount.HEIGHT, 2.0 * GatlingMount.COLUMN_HALF_WIDTH)
	shape.shape = box
	shape.position = Vector3.UP * GatlingMount.HEIGHT * 0.5
	body.add_child(shape)
	add_child(body)
	return body


func _free_gatling_body(gun_id: String) -> void:
	var body: StaticBody3D = _gatling_bodies.get(gun_id) as StaticBody3D
	_gatling_bodies.erase(gun_id)
	if not is_instance_valid(body):
		return
	# Drop the owner's pass-through first, or the owner keeps an exception with a freed body.
	if is_instance_valid(own) and own.get_collision_exceptions().has(body):
		own.remove_collision_exception_with(body)
	if body.get_parent() != null:
		body.get_parent().remove_child(body)
	body.queue_free()


func _clear_gatlings() -> void:
	match_state.gatlings.clear()
	for gun_id: String in _gatling_bodies.keys():
		_free_gatling_body(gun_id)
	_sync_gatling_view_limit()


## Asked by `motion` before every step, so a gunner is held at their anchor.
func _own_gun() -> Dictionary:
	return match_state.gatlings.gun_of(view_owner_id())


func _owner_mounted() -> bool:
	var me: String = view_owner_id()
	return not me.is_empty() and not match_state.gatlings.gun_of(me).is_empty()


## GATLING_UP/DOWN on a gun, the default otherwise (`gatling_runtime._sync_view_limit`).
func _sync_gatling_view_limit() -> void:
	if not is_instance_valid(own):
		return
	var limit: float = GatlingMount.PITCH_LIMIT if _owner_mounted() else Controller.DEFAULT_PITCH_LIMIT
	if not is_equal_approx(float(own.get_pitch_limit()), limit):
		own.set_pitch_limit(limit)


## Not predicted: the gun lands as a `world_item` event. A refusal is silent in the original.
func request_drop(id: String) -> Dictionary:
	if not _may_send_intent(id, [], true):
		return {"accepted": false, "reason": "not_connected", "item_id": 0}
	var request: int = _send_intent(Protocol.INTENT_DROP, {})
	return {"accepted": false, "pending": true, "reason": PURCHASE_PENDING, "request": request, "item_id": 0}


## `team s`, alive or dead. The original refuses it in no gametype.
func request_spectate(id: String) -> bool:
	return _may_send_intent(id) and _send_intent(Protocol.INTENT_SPECTATE, {}) > 0


## Not predicted: the side change arrives as the round state.
func request_team_switch(id: String, team: String) -> Dictionary:
	if not _may_send_intent(id, [team]):
		return {"accepted": false, "reason": "not_connected"}
	var request: int = _send_intent(Protocol.INTENT_TEAM, {"team": team})
	intents.await_team(request, team)
	return {"accepted": false, "pending": true, "reason": PURCHASE_PENDING, "request": request}


## By this client's own clock; 0 when no accepted switch is counting.
func team_switch_wait_ms(id: String) -> int:
	if id != owner_id():
		return 0
	return intents.team_wait_ms(Time.get_ticks_msec())


## `team free`: the server calls `ClientBegin` and the ordinary spawn takes them (`g_cmds.c:914`).
func request_join_play(id: String) -> bool:
	return _may_send_intent(id) and _send_intent(Protocol.INTENT_JOIN_PLAY, {}) > 0


## Unlike `team s`, the next Duel wave picks them up again. Refused outside Duel.
func request_leave_session(id: String) -> bool:
	return _may_send_intent(id) and _send_intent(Protocol.INTENT_LEAVE_SESSION, {}) > 0


func _answer_host_challenge(nonce: PackedByteArray) -> void:
	var proof: PackedByteArray = HostCredential.proof(host_secret, nonce)
	if not proof.is_empty():
		_send(Protocol.encode_host_proof(proof), true, Protocol.CH_RELIABLE)


func admin_allowed() -> bool:
	return _admin.granted


func admin_rematch_held() -> bool:
	return _admin.rematch_held()


func admin_state() -> Dictionary:
	if not _admin.granted or _admin.config.is_empty():
		return {}
	return _admin.state(match_state.home_slot, MapCatalogueSource.shared())


func _votable_state() -> Dictionary:
	return _admin.state(match_state.home_slot, MapCatalogueSource.shared()) if welcomed and match_state.finished_match == null else {}


## Checked first with the server's own rules, so a certain refusal costs no packet.
func request_admin(command: Dictionary) -> Dictionary:
	if not welcomed or not connection.connected or not ready_sent:
		return {"accepted": false, "reason": "not_connected"}
	if not _admin.granted:
		return {"accepted": false, "reason": "not_host"}
	var refusal: String = AdminCommand.refusal(command, admin_state())
	if not refusal.is_empty():
		return {"accepted": false, "reason": refusal}
	var request: int = intents.next_admin_request()
	_send(Protocol.encode_admin(request, command), true, Protocol.CH_RELIABLE)
	return {"accepted": false, "pending": true, "request": request}


## Latches the buttons so the click that closed the panel is not a shot. The panel handles the mouse itself.
func _on_admin_panel_toggled(open: bool) -> void:
	# On the results screen the controls wait for the restart event.
	if is_instance_valid(own) and not scripted and match_state.finished_match == null:
		own.set_controls_enabled(not open and not _inventory_open and not _match_menu_open)
	local_input.hold_buttons()


func _apply_admin_result(result: Dictionary) -> void:
	if result.is_empty():
		return
	admin_result.emit(int(result["request"]), bool(result["accepted"]), str(result["reason"]))


## A limit the admin changed arrives only here; no snapshot spends a byte on it.
func _apply_server_config(config: Dictionary) -> void:
	if not _admin.adopt(config):
		return
	ClientAdminConfig.adopt_limits(config, match_state.adopt_frag_limit, match_state.adopt_time_limit_ms)
	admin_state_changed.emit()


func select_weapon(id: String, weapon: String) -> bool:
	if not _may_send_intent(id, [weapon], true) or not _send_selection(Protocol.INTENT_SELECT_WEAPON, {"weapon": weapon}, {"kind": "weapon", "weapon_id": weapon}):
		return false
	_begin_predicted_switch(weapon)
	return true


func select_instance(id: String, instance: String) -> bool:
	if not _may_send_intent(id, [instance], true) or not _send_selection(Protocol.INTENT_SELECT_INSTANCE, {"instance": instance}, {"kind": "instance", "instance_id": instance}):
		return false
	_begin_predicted_switch(_weapon_holding(instance))
	return true


func select_pistol_pair(id: String, left: String, right: String) -> bool:
	if not _may_send_intent(id, [left, right], true) or not _send_selection(Protocol.INTENT_SELECT_PISTOL_PAIR, {"left": left, "right": right}, {"kind": "pistol_pair", "left_instance_id": left, "right_instance_id": right}):
		return false
	# Only the trigger's rule starts here; the drawn drop and raise are the pair's composition.
	var link_ms: int = int(ceil(_server_answer_allowance_ms()))
	if match_state.own_replica != null and str(match_state.own_replica.inventory.get("selected_instance_id", "")) == left:
		predicted_weapon.wait_out_link(link_ms)
	else:
		predicted_weapon.begin_switch("", link_ms)
	return true


## The original runs `PM_BeginWeaponChange` locally on the press (`bg_pmove.c:3150`,
## `cg_predict.c:1175`); the change itself stays the server's.
func _begin_predicted_switch(weapon: String) -> void:
	switch_latency.requests = int(switch_latency.requests) + 1
	_switch_pressed_at_ms = _now_ms()
	# Begin the switch whatever `predict_weapon_switch` says; without this a shot is predicted through a refused change.
	predicted_weapon.begin_switch(weapon, int(ceil(_server_answer_allowance_ms())))
	if not predict_weapon_switch or presenter == null or not presenter.configured:
		return
	presenter.begin_owner_weapon_switch(weapon)
	_note_switch_latency()


## A change the server made on its own is not a wait.
func _note_switch_latency() -> void:
	if _switch_pressed_at_ms < 0.0 or presenter == null or not presenter.configured:
		return
	if str((presenter.owner_weapon_switch_state() as Dictionary).get("phase", "")).is_empty():
		return
	var elapsed: float = maxf(0.0, _now_ms() - _switch_pressed_at_ms)
	_switch_pressed_at_ms = -1.0
	switch_latency.count = int(switch_latency.count) + 1
	switch_latency.sum_ms = float(switch_latency.sum_ms) + elapsed
	switch_latency.max_ms = maxf(float(switch_latency.max_ms), elapsed)


func switch_latency_average_ms() -> float:
	var count: int = int(switch_latency.count)
	return float(switch_latency.sum_ms) / float(count) if count > 0 else -1.0


## "" leaves the raise waiting for the server to name the gun.
func _weapon_holding(instance: String) -> String:
	if match_state.own_replica == null or instance.is_empty():
		return ""
	for entry: Variant in match_state.own_replica.inventory.get("weapons", []):
		if not (entry is Dictionary):
			continue
		for held: Variant in (entry as Dictionary).get("instances", []):
			if held is Dictionary and str((held as Dictionary).get("instance_id", "")) == instance:
				return str((entry as Dictionary).get("id", ""))
	return ""


func _send_selection(kind: String, fields: Dictionary, selection: Dictionary) -> bool:
	var request: int = _send_intent(kind, fields)
	intents.await_selection(request, selection)
	return request > 0


## Refused outright only when the server would drop the ask unanswered.
func purchase(id: String, item: String) -> Dictionary:
	var refused: Dictionary = {"accepted": false, "reason": "", "item_id": item, "before": {}, "after": {}, "effects": {}}
	if id.is_empty() or id != view_owner_id():
		refused.reason = "unknown_participant"
		return refused
	if not welcomed or not connection.connected:
		refused.reason = "not_connected"
		return refused
	if not _may_send_intent(id, [item], true):
		refused.reason = "unknown_or_unbuyable_item"
		return refused
	var request: int = _send_intent(Protocol.INTENT_PURCHASE, {"item": item})
	return {"accepted": false, "pending": true, "reason": PURCHASE_PENDING, "request": request, "item_id": item, "before": {}, "after": {}, "effects": {}}


## `for_body`: about the body in their hands, so asked by its id, as the server routes it.
func _may_send_intent(id: String, tokens: Array = [], for_body: bool = false) -> bool:
	if id.is_empty() or id != (view_owner_id() if for_body else owner_id()) or not welcomed or not connection.connected or not ready_sent:
		return false
	return intents.tokens_fit(tokens)


## Returns the number the answer will carry.
func _send_intent(kind: String, fields: Dictionary) -> int:
	var request: int = intents.next_request()
	_send(Protocol.encode_intent(kind, request, fields), true, Protocol.CH_RELIABLE)
	counters.intents_sent += 1
	return request


## A scripted or bot client only disconnects and keeps its tree.
func leave_match() -> void:
	last_reason = LEFT_REASON
	disconnect_from_server()
	_set_notice("You left the match.")
	if scripted or bot:
		return
	left_for_menu.emit()
	var trouble: String = MenuReturn.enter(get_tree(), self, home_scene)
	if trouble.is_empty():
		return
	push_error("[client] " + trouble)
	_set_notice(trouble)


## Esc cannot wait for `_unhandled_input`, because the body controller deeper in the tree
## answers it there first. This runs after every `_input`, so an open picker still closes on Esc.
func _shortcut_input(event: InputEvent) -> void:
	# This node can hear the key before the panel, whose Esc closes it.
	if scripted or _side_panel_open():
		return
	var key: InputEventKey = event as InputEventKey
	if key == null or not key.pressed or key.echo or key.physical_keycode != KEY_ESCAPE:
		return
	get_viewport().set_input_as_handled()
	if _connection_layer != null:
		leave_match()
	else:
		_toggle_match_menu()


func _unhandled_input(event: InputEvent) -> void:
	if scripted or _side_panel_open():
		return
	# Nothing is sent, because no other client is told where a spectator looks.
	if _spectator.handle_input(event):
		return
	if spectator_view.active and event.is_action_pressed(TAKE_OVER_ACTION):
		_ask_to_take_over()
		return
	if event.is_action_pressed(SPECTATE_ACTION):
		_toggle_spectating()
		return


## Built once, in `_ready`, so Quit is there on the connection screen too.
func _build_debug_panel() -> void:
	_debug_layer = CanvasLayer.new()
	_debug_layer.name = "DebugPanelLayer"
	_debug_layer.layer = 100
	add_child(_debug_layer)
	debug_panel = DebugPanel.new()
	_debug_layer.add_child(debug_panel)
	debug_panel.toggled.connect(_on_side_panel_toggled)
	debug_panel.add_action(&"quit", "Window", "Quit", BrowserPage.quit.bind(get_tree()))
	debug_panel.add_toggle(&"shot_debug", "Shot lines", _shot_lines_drawn, _set_shot_lines, _shot_lines_unavailable)
	debug_panel.add_cycle(&"prediction_debug", "Prediction view", _prediction_layer_name, _cycle_prediction_view, _prediction_view_unavailable)
	DebugPanelRows.add_aim_rows(debug_panel, _own_body)


func _side_panel_open() -> bool:
	return (debug_panel != null and debug_panel.is_open()) or (_vote_overlay != null and _vote_overlay.is_open())


## The mouse mode the panel gives back goes stale while it is up: a death, the results, a lost link, another panel.
func _on_side_panel_toggled(open: bool) -> void:
	if is_instance_valid(own) and match_state.finished_match == null:
		own.set_controls_enabled(not _holding_still())
	local_input.hold_buttons()
	if not open and not _inventory_open:
		var playing: bool = welcomed and _connection_layer == null and match_state.finished_match == null and not _holding_still() and match_state.own_alive and not _spectating()
		MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED if playing else Input.MOUSE_MODE_VISIBLE)


func _own_body() -> Node:
	return own if is_instance_valid(own) else null


func _shot_lines_drawn() -> bool:
	return shot_debug_view != null and bool(shot_debug_view.get("drawing"))


func _set_shot_lines(on: bool) -> void:
	if shot_debug_view != null and _shot_lines_drawn() != on:
		print("[client] shot debug drawing %s" % ("on" if bool(shot_debug_view.call("toggle_drawing")) else "off"))


func _shot_lines_unavailable() -> String:
	return "" if shot_debug_view != null else "start with --shot-debug"


func _prediction_layer_name() -> String:
	if prediction_debug_view == null:
		return "-"
	return PredictionDebugView.LAYER_NAMES[int(prediction_debug_view.get("layer"))].to_lower()


func _cycle_prediction_view() -> void:
	print("[client] prediction debug drawing %s" % str(prediction_debug_view.call("cycle")))


func _prediction_view_unavailable() -> String:
	return "" if prediction_debug_view != null else "start with --prediction-debug"


func _set_notice(text: String) -> void:
	notice = text
	match ClientStatusText.screen_for_notice(_silence_state, text, welcomed and ready_sent and not _awaiting_first_body):
		ClientStatusText.SCREEN_SHOW:
			_show_connection_screen(text)
		ClientStatusText.SCREEN_HIDE:
			_hide_connection_screen()
	if is_instance_valid(hud):
		_update_hud()


func _end_first_body_wait() -> void:
	if not _awaiting_first_body:
		return
	_awaiting_first_body = false
	# A disconnection's or silence's notice stays.
	if notice == ENTERING_NOTICE:
		_set_notice("")


## The mouse is not taken back when the server answers again, because grabbing it unasked is worse than asking for a click.
func check_server_silence() -> void:
	if not welcomed or not connection.connected or not ready_sent or _last_snapshot_ms < 0.0:
		return
	var was_state: int = _silence_state
	var was_seconds: int = int(server_silent_ms / 1000.0)
	_silence_watch.configure(server_silence_warning_ms, server_silence_lost_ms)
	var state: int = _silence_watch.observe(_now_ms(), _last_snapshot_ms)
	var silent: float = _silence_watch.silent_ms
	server_silent_ms = silent
	if state == ServerSilenceWatch.ANSWERING:
		if was_state != ServerSilenceWatch.ANSWERING:
			print("[client] the server is answering again after %.1f s" % (silent / 1000.0))
			_set_notice(ENTERING_NOTICE if _awaiting_first_body else "")
			server_silent.emit(0.0)
		return
	if was_state != state:
		if was_state == ServerSilenceWatch.ANSWERING:
			counters.server_silences += 1
		print("[client] the server has not answered for %.1f s" % (silent / 1000.0))
		server_silent.emit(silent)
	elif int(silent / 1000.0) == was_seconds:
		return
	_set_notice(_silence_watch.notice(silent))


## The button takes no focus. Over a silent server they can still walk, and a focused button would take their Space.
func _show_connection_screen(text: String) -> void:
	if bot:
		return
	_close_match_menu()
	if _connection_layer == null:
		_build_connection_screen()
	var fault: bool = ClientStatusText.fault(_silence_state, _link_ended, last_reason == LEFT_REASON)
	_connection_title.text = ClientStatusText.title(fault, _silence_state, last_reason == LEFT_REASON)
	_connection_label.text = text
	MenuLook.set_tone(_connection_label, MenuLook.WARNING_LABEL if fault else MenuLook.MUTED_LABEL)
	_mark_waiting(not fault and last_reason != LEFT_REASON)
	_connection_text = ClientStatusText.screen_text(text, _connection_hint())
	if not scripted and DisplayServer.get_name() != "headless":
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)


func _mark_waiting(waiting: bool) -> void:
	(_connection_layer.find_child("WaitingSign", true, false) as Control).visible = waiting
	var leave := _connection_layer.find_child("MainMenuButton", true, false) as Button
	MenuLook.menu_row(leave, not waiting)
	if waiting:
		leave.theme_type_variation = MenuLook.TOOL_BUTTON
	leave.size_flags_horizontal = Control.SIZE_SHRINK_END if waiting else Control.SIZE_FILL
	leave.custom_minimum_size.y = 0.0 if waiting else UiScale.space(MatchPanelLook.ROW_HEIGHT)


static func _connection_hint() -> String:
	return ClientStatusText.PAGE_HINT if BrowserPage.is_here() else ClientStatusText.CONNECTION_HINT


func _build_connection_screen() -> void:
	_connection_layer = CanvasLayer.new()
	_connection_layer.name = "ConnectionScreen"
	# Over the HUD, which a lost connection leaves standing underneath.
	_connection_layer.layer = 20
	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = MenuLook.scrim(MenuLook.SOLID_SCRIM_OPACITY)
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_connection_layer.add_child(backdrop)
	var hd_backdrop: TextureRect = null
	if hd_connection and not scripted and DisplayServer.get_name() != "headless":
		hd_backdrop = TableConnection.create()
	if hd_backdrop != null:
		_connection_layer.add_child(hd_backdrop)
	var centre := CenterContainer.new()
	centre.name = "Centre"
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_connection_layer.add_child(centre)
	var panel := PanelContainer.new()
	panel.name = "Panel"
	MatchPanelLook.dress_panel(panel)
	if hd_backdrop != null:
		panel.theme = TableMenuTheme.make(panel.theme)
	centre.add_child(panel)
	var column := VBoxContainer.new()
	column.name = "Column"
	column.custom_minimum_size.x = UiScale.space(MatchPanelLook.COLUMN_WIDTH)
	column.add_theme_constant_override("separation", UiScale.gap(MatchPanelLook.COLUMN_GAP))
	panel.add_child(column)
	_connection_title = _connection_screen_label("ConnectionTitle", MatchPanelLook.TITLE_SIZE)
	column.add_child(_connection_title)
	_connection_label = _connection_screen_label("ConnectionText", MatchPanelLook.LINE_SIZE)
	MatchPanelLook.dress_head(_connection_title, _connection_label)
	if hd_backdrop != null:
		_connection_title.uppercase = true
		_connection_title.add_theme_font_override("font", panel.theme.get_font("title", "TableMenu"))
	column.add_child(_connection_label)
	column.add_child(WaitingSign.new())
	var leave := Button.new()
	leave.name = "MainMenuButton"
	leave.text = "Main menu"
	leave.pressed.connect(leave_match)
	column.add_child(leave)
	var hint := _connection_screen_label("ConnectionHint", 16)
	hint.text = _connection_hint()
	MenuLook.set_tone(hint, MenuLook.MUTED_LABEL)
	column.add_child(hint)
	add_child(_connection_layer)


func _connection_screen_label(label_name: String, size: int) -> Label:
	var label := Label.new()
	label.name = label_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", UiScale.font(size))
	return label


func _hide_connection_screen() -> void:
	if _connection_layer != null:
		_connection_layer.queue_free()
	_connection_layer = null
	_connection_title = null
	_connection_label = null
	_connection_text = ""


func connection_screen_text() -> String:
	return _connection_text if _connection_layer != null else ""


## The menu has no PAUSED title, because the server keeps running, and no Settings row, because
## the settings screens belong to the local app the join hands away from.
func _toggle_match_menu() -> void:
	if _match_menu == null:
		_open_match_menu()
	else:
		_close_match_menu()


func match_menu_open() -> bool:
	return _match_menu != null


func _open_match_menu() -> void:
	if bot or scripted or _match_menu != null:
		return
	if not welcomed or not connection.connected or match_state.finished_match != null or _connection_layer != null:
		return
	set_inventory_open(view_owner_id(), false)
	_match_menu = MatchEscMenu.open_layer(self, _match_menu_spec())
	_hold_for_match_menu(true)


## No Restart row, because the match belongs to the server.
func _match_menu_spec() -> MatchEscMenu.Spec:
	var spec := MatchEscMenu.Spec.new(MatchEscMenu.ONLINE_WORDS)
	spec.resume = _close_match_menu
	# The bot the player drives is not theirs to end, as offline.
	if match_state.is_driving():
		pass
	elif match_state.own_alive:
		spec.suicide = func() -> void:
			request_suicide(owner_id())
			_close_match_menu()
	elif not _spectating():
		# A watching player's way back is the Rejoin row; a Respawn row could only refuse.
		spec.respawn = func() -> void:
			request_respawn(owner_id())
			_close_match_menu()
	spec.spectating = _spectating()
	spec.spectate = func() -> void:
		_toggle_spectating()
		_close_match_menu()
	# The wait is this client's estimate of the server's five seconds.
	spec.team_rows = HudText.team_switch_rows_for(match_replica(), match_state.slot_of(owner_id()), team_switch_wait_ms(owner_id()))
	spec.switch_team = func(team: String) -> void:
		request_team_switch(owner_id(), team)
		_close_match_menu()
	if hud != null and hud.admin_available() and not admin_state().is_empty():
		spec.admin = func() -> void:
			_close_match_menu()
			hud.open_admin_panel()
	if _vote_overlay != null:
		spec.extra_rows = _vote_overlay.menu_rows()
	spec.leave = leave_match
	return spec


func _close_match_menu() -> void:
	if _match_menu == null:
		return
	_match_menu.queue_free()
	_match_menu = null
	_hold_for_match_menu(false)


func _spectating() -> bool:
	return int(match_state.owner_state.get("spectating", 0)) != SpectatorState.NOT


func _hold_for_match_menu(open: bool) -> void:
	_match_menu_open = open
	if is_instance_valid(own) and not scripted:
		own.set_controls_enabled(not open)
	if open:
		# Latch the buttons, or the click that opened this becomes a shot on the tick it closes.
		local_input.hold_buttons()
	if scripted or DisplayServer.get_name() == "headless":
		return
	if open or not match_state.own_alive or _spectating():
		# A dead or watching player is left the cursor, as the HUD leaves it to them.
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
	else:
		MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED)


## While true the owner sends commands that only aim.
func _holding_still() -> bool:
	return _inventory_open or _match_menu_open or (hud != null and hud.is_admin_panel_open()) or _side_panel_open()


## -1 without a live link.
func rtt_ms() -> int:
	return connection.rtt_ms()


func _update_hud() -> void:
	_hud_accumulator_ms = 0.0
	hud.set_net_stats(ClientStatusText.hud_text(address, match_state.slot, link_description(), match_state.latest_server_tick, predict, network_status_line(), notice))
	if presenter != null and presenter.presentation_warning != _fed_asset_warning:
		_fed_asset_warning = presenter.presentation_warning
		hud.set_asset_warning(_fed_asset_warning)


func network_status_line() -> String:
	return ClientStatusText.status_line(_frame_recent_ms, _rtt_recent_ms, float(_snapshot_gaps.stddev()), snapshot_loss(),
		int(counters.corrections), float(counters.max_correction))


func link_description() -> String:
	if connection.uplink == null:
		return ClientStatusText.UNCONDITIONED
	return ClientStatusText.link_line(net_preset, connection.uplink.stats())


func configure_link() -> String:
	_command_uplink.size_rings()
	_command_at_ms.resize(TRIGGER_CLOCK_RING)
	_command_at_seq.resize(TRIGGER_CLOCK_RING)
	_command_at_seq.fill(-1)
	var error: String = connection.configure_link(net_preset, net_latency_ms, net_jitter_ms, net_loss_percent, net_seed)
	if error.is_empty() and connection.uplink != null:
		print("[client] link conditioned: %s" % link_description())
	return error


## Every packet goes through here, so a suite that replaces it sees everything that goes out.
func _send(bytes: PackedByteArray, reliable: bool, channel: int) -> Error:
	return connection.send(bytes, reliable, channel)


func _now_ms() -> float:
	return float(Time.get_ticks_usec()) / 1000.0


## Counted from MSG_READY.
func snapshot_loss() -> float:
	return _link_report.snapshot_loss()



func _process(delta: float) -> void:
	if not _waiting_welcome.is_empty():
		_keep_seat_while_fetching()
	if not welcomed:
		return
	_turn_by_keys(delta)
	_present_frame(delta)
	_link_report.note_frame(delta)


## Runs per rendered frame, because the original turns by each client frame's own length (`CL_AdjustAngles`).
func _turn_by_keys(delta: float) -> void:
	if bot or scripted or drive or watch_slot >= 0:
		return
	if spectator_view.active:
		spectator_input.advance_keys(delta)
		return
	if _holding_still() or not match_state.own_alive:
		return
	LookControls.turn_body(own, delta)


## Physics interpolation is off, so models are placed every frame, not in 60 Hz steps.
func _present_frame(delta: float) -> void:
	if presenter == null or not presenter.configured:
		return
	if render_tick >= 0.0:
		_render_time = _draw_clock.time_at(clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0))
		_note_drawn_delay()
	_frame_elapsed_ms += delta * 1000.0
	var elapsed: int = int(_frame_elapsed_ms)
	if elapsed < 1:
		return
	_frame_elapsed_ms -= float(elapsed)
	# Advance this before the presenter reads the record, or the 30 Hz suffix steps the gun
	# while the camera it hangs on moves every frame.
	_advance_aim_prediction(elapsed)
	presenter.advance(elapsed)
	_note_switch_latency()
	if death_view.active:
		death_view.advance(elapsed)
	_sync_spectating()
	if spectator_view.active:
		_advance_spectator_view(float(elapsed) / 1000.0)


func _note_drawn_delay() -> void:
	if ready_sent and _render_time >= 0.0:
		_link_report.note_drawn((float(match_state.latest_server_tick) - _render_time) * 1000.0 / float(maxi(1, match_state.tick_rate)))


## Placed at the server's record of the death, because the owner's hidden view hangs from an anchor nobody moves.
func _begin_death_view(replica: ParticipantReplica) -> void:
	if presenter == null or not presenter.configured or presenter.owner_body_visible or not is_instance_valid(own):
		return
	if spectator_view.active:
		# Spectating kills the owner on the server (`g_cmds.c:826-831`) after the free camera
		# took the view; two cameras on one node strand it at the origin.
		return
	var dead_id: String = view_owner_id()
	death_view.begin(own.get_camera(), presenter.view_of(dead_id),Transform3D(Basis(Vector3.UP, replica.yaw), replica.position), {
		"owner": own,
		"exclude": [own.get_rid()],
		# The snapshot can say dead before the death event; the view poses the body until then.
		"pose_body": func() -> bool: return presenter.death == null or not presenter.death.is_dead(dead_id),
	})


## Follows the owner state, never the key, because a refused press leaves them playing.
func _sync_spectating() -> void:
	var watching: bool = int(match_state.owner_state.get("spectating", 0)) != SpectatorState.NOT
	if watching == spectator_view.active:
		return
	if watching:
		_begin_spectator_view()
	else:
		_end_spectator_view()


## A team spectator in a round mode has no play to join, so their key is `team s` again.
func _toggle_spectating() -> void:
	var id: String = owner_id()
	if id.is_empty():
		return
	if int(match_state.owner_state.get("spectating", 0)) != SpectatorState.NOT \
			and not TeamState.is_team_spectator(int(match_replica().teams.get(match_state.slot_of(id), TeamState.TEAM_FREE))):
		request_join_play(id)
	else:
		request_spectate(id)


func _begin_spectator_view() -> void:
	_spectator.begin()


func _end_spectator_view() -> void:
	_spectator.end()


func _advance_spectator_view(delta: float) -> void:
	_spectator.advance(delta)


func _stop_following(slot: int) -> void:
	_spectator.stop_following(slot)


func _followed_id(slot: int) -> String:
	return _spectator.followed_id(slot)


func _refresh_followable(viewer: int) -> void:
	_spectator.refresh_followable(viewer)


func _cycle_spectator_follow(direction: int) -> void:
	_spectator.cycle_follow(direction)


## A client has no bodies but its own, so the followed player's eye comes from a replica.
class ClientSpectatorPort extends SpectatorDirector.Port:
	var _client: Node

	func _init(client: Node) -> void:
		_client = client

	func state() -> SpectatorState:
		return _client.spectators

	func viewer_slot() -> int:
		return _client.match_state.slot_of(_client.owner_id())

	func viewer_body() -> CharacterBody3D:
		return _client.own if is_instance_valid(_client.own) else null

	func end_death_view() -> void:
		_client.death_view.end()

	func watch_begun(slot: int) -> void:
		_client.spectators.configure(_client.match_state.roster.size())
		if slot >= 0:
			_client.spectators.begin_spectating(slot)

	func roster_size() -> int:
		return _client.match_state.roster.size()

	func roster_id(index: int) -> String:
		return str(_client.match_state.roster[index]) if index >= 0 and index < _client.match_state.roster.size() else ""

	func match_replica() -> RefCounted:
		return _client.match_replica()

	func is_standing(index: int) -> bool:
		var other: ParticipantReplica = _client.replica_of(str(_client.match_state.roster[index]), false)
		return other != null and other.alive and other.spawned

	func follow_eye(index: int) -> SpectatorDirector.Eye:
		var followed: ParticipantReplica = _client.replica_of(str(_client.match_state.roster[index]), false)
		if followed == null:
			return null
		var height: float = _client._eye_profile.crouching_eye_height if followed.crouched else _client._eye_profile.standing_eye_height
		return SpectatorDirector.Eye.new(followed.position + Vector3.UP * height,
			Vector2(followed.yaw, followed.pitch), followed.velocity)

	## In Duel the press walks the map parts instead (`g_active.c:682-719`), unbound here.
	func reverse_cycle_bound() -> bool:
		return _client.match_state.gametype != Gametype.GT_DUEL

	func presenter() -> Object:
		return _client.presenter

	func hud() -> Object:
		return _client.hud


func input_rtt_summary() -> Dictionary:
	return _command_uplink.input_rtt.summary(1)


func build_report() -> Dictionary:
	return _link_report.build(Time.get_ticks_usec(),
		{"role": "client", "name": player_name, "bot": bot, "slot": match_state.slot, "participant_id": owner_id(), "welcomed": welcomed},
		last_reason, _brain_report(), net_preset, connection, rtt_ms(),
		map_interactions.call("prediction_counters") if is_instance_valid(map_interactions) else {"enabled": predict_door_press},
		map_load_ms, aim_prediction_report(), presenter.get_diagnostics() if presenter != null else {})


func aim_prediction_report() -> Dictionary:
	if aim_predictor == null or not aim_predictor.configured:
		return {"enabled": false, "reason": aim_predictor.last_error if aim_predictor != null else ("off" if not predict_aim else "not_built")}
	return ClientDiagnosis.aim_report(aim_predictor.counters as Dictionary)


func _brain_report() -> Dictionary:
	if bot_brain == null:
		return {}
	var diagnosis: Dictionary = bot_brain.diagnostics()
	# The report is written from `_exit_tree`, after the predicted body has left the tree.
	var at: Vector3 = match_state.own_replica.position if match_state.own_replica != null else Vector3.INF
	return ClientDiagnosis.brain_report(diagnosis, at)


func write_report(path: String) -> String:
	var absolute: String = ProjectSettings.globalize_path(path) if path.begins_with("res://") or path.begins_with("user://") else path
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	var file: FileAccess = FileAccess.open(absolute, FileAccess.WRITE)
	if file == null:
		return "cannot_write:%s" % error_string(FileAccess.get_open_error())
	file.store_string(JSON.stringify(build_report(), "  "))
	file.close()
	return ""


func get_diagnostics() -> Dictionary:
	return {"slot": match_state.slot, "welcomed": welcomed, "connected": connection.connected, "own_alive": match_state.own_alive, "latest_server_tick": match_state.latest_server_tick, "render_tick": render_tick, "counters": counters.duplicate(true)}


## `--quit-after` tears the tree down on the way out, so the report is written here.
func _exit_tree() -> void:
	if not report_path.is_empty() and not _report_written:
		_report_written = true
		var trouble: String = write_report(report_path)
		print("[client] report %s" % (report_path if trouble.is_empty() else trouble))
	disconnect_from_server()
