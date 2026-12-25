## Visual and measurement host around MultiMatchSession, which stays the authoritative host.
extends Node3D

signal host_ready(error: String)
## `stage` uses the original's wording. A frame is then yielded so a loading screen can repaint.
signal load_progress(stage: String, fraction: float)

const MatchRuntimeBuilder = preload("res://scripts/runtime/match_runtime_builder.gd")
const MatchRuntime = preload("res://scripts/runtime/match_runtime.gd")
const LocalCommandProvider = preload("res://scripts/adapters/input/local_command_provider.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const Fixtures = preload("res://scripts/adapters/arenas/diagnostic_fixtures.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MapDressing = preload("res://scripts/presentation/maps/map_dressing.gd")
const Presenter = preload("res://scripts/presentation/match/match_presenter.gd")
const DiagnosticWorldView = preload("res://scripts/presentation/environments/diagnostic_world_view.gd")
const ProjectileView = preload("res://scripts/presentation/weapons/projectile_world_view.gd")
const BotLabelView = preload("res://scripts/presentation/debug/bot_label_view.gd")
const DebugPanel = preload("res://scripts/presentation/debug/debug_panel.gd")
const DebugPanelRows = preload("res://scripts/presentation/debug/debug_panel_rows.gd")
const DeathViewCamera = preload("res://scripts/presentation/death/death_view_camera.gd")
const SpectatorViewCamera = preload("res://scripts/presentation/spectating/spectator_view_camera.gd")
const SpectatorLocalInput = preload("res://scripts/presentation/spectating/spectator_local_input.gd")
const SpectatorDirector = preload("res://scripts/presentation/spectating/spectator_director.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")
const RecoilTuning = preload("res://scripts/domain/aim/recoil_tuning.gd")
const ViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const MatchConfig = preload("res://scripts/domain/match/match_config.gd")
const MatchConfigBuilder = preload("res://scripts/gameplay/match/match_config_builder.gd")
const RoundRules = preload("res://scripts/domain/modes/round_rules.gd")
const DuelRules = preload("res://scripts/domain/modes/duel_rules.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const PlayerViewRig = preload("res://scripts/presentation/player/player_view_rig.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const LookControls = preload("res://scripts/adapters/input/look_controls.gd")
const DiagnosticHudText = preload("res://scripts/domain/match/diagnostic_hud_text.gd")

const HUD_REFRESH_INTERVAL_MS: float = 100.0
## Godot's default of 8 turns one slow frame into a spiral of slower ones; past this the clock slips.
const MAX_TICKS_PER_FRAME: int = 3

@export_range(1, 20) var bot_count: int = 5
## Those past `bot_count` begin asleep for the admin's Add bot. 0 is no spare slots.
@export_range(0, 20) var bot_slots_total: int = 0
## `MultiMatchSession.export_seat_plan` from the match this one replaces.
var seat_plan: Dictionary = {}
@export var include_human: bool = false
@export var seed: int = 1858
## The original's limits (`g_main.c:243`, `:248`, `:249`); 0 is none. The mode reads its own.
@export_range(0, 999) var frag_limit: int = 20
@export_range(0, 999) var score_limit: int = RoundRules.DEFAULT_SCORE_LIMIT
@export_range(0, 999) var duel_limit: int = DuelRules.DEFAULT_DUEL_LIMIT
@export_range(0, 1800) var time_limit_seconds: int = 0
## It is checked at _ready rather than by an enum, because an enum cannot list a lane this machine may lack.
@export var fixture: String = "covered"
@export_enum("easy", "normal", "hard") var bot_difficulty: String = "easy"
@export_enum("explore", "classic") var bot_explore: String = "explore"
@export var bot_plans: bool = true
## Degrees either side of the look; one cone for every difficulty.
@export_range(ViewCone.MIN_DEGREES, ViewCone.MAX_DEGREES, 0.25) var sight_cone_degrees: float = ViewCone.DEFAULT_DEGREES
@export_enum("sandbox_all_weapons", "source_dm_economy") var loadout_profile: String = EconomyRules.PROFILE_SANDBOX
@export var gametype: String = ""

## `g_friendlyFire` (`g_main.c:267`). Smokin' Guns defaults it on, the opposite of Quake.
@export var friendly_fire: bool = true

## `br_teamrole` (`g_main.c:254`), valued as `robbery_state.gd` `TEAMROLE_*`.
@export_range(0, 4) var br_teamrole: int = 0
## Wave respawns are a port invention, not in 1.1.
@export_enum("none", "waves") var br_respawns: String = WaveRespawns.RESPAWNS_NONE
@export_range(WaveRespawns.MIN_TICKETS, WaveRespawns.MAX_TICKETS) var br_tickets: int = WaveRespawns.DEFAULT_TICKETS
@export_range(WaveRespawns.MIN_WAVE_SECONDS, WaveRespawns.MAX_WAVE_SECONDS) var br_wave_seconds: int = WaveRespawns.DEFAULT_WAVE_SECONDS
@export var read_command_line: bool = true
## Whoever sets it sets the options to the same match: the world and the cameras still read them.
var match_config: MatchConfig = null
## V2 recoil multiplier handed to the local session (1 = original animation).
@export_range(RecoilTuning.STRENGTH_MIN, RecoilTuning.STRENGTH_MAX, RecoilTuning.STRENGTH_STEP) var recoil_strength: float = RecoilTuning.DEFAULT
## V2 recovery speed after the kick (1 = original animation).
@export_range(RecoilTuning.RECOVERY_MIN, RecoilTuning.RECOVERY_MAX, RecoilTuning.RECOVERY_STEP) var recoil_recovery: float = RecoilTuning.DEFAULT
## Source units a full lean carries the eye. -1 leaves config/lean.cfg deciding.
@export_range(-1.0, 14.0, 0.1) var lean_distance_units: float = -1.0
@export var embedded: bool = false
## Which body every participant wears; null is the Smokin' Guns character.
var character_kit: RefCounted = null
var bot_config_path: String = "res://config/bots.cfg"
## The presenter reads these three once when it is built, so set them before `_ready`.
var sun_shadow_options: Dictionary = {}
var live_shadows_withheld: String = ""
## Empty reads the player's saved file; a missing key takes its declared default.
var presenter_graphics: Dictionary = {}

## A refused start keeps what it built up to the refusal.
var runtime: MatchRuntime = null
var session: Node3D
var arena: RefCounted
var initialized: bool = false
var presenter: Presenter
## This host holds its sound to the match: through a pause, silent once the match is over.
var projectile_view: ProjectileView
var bot_labels: BotLabelView
## Never built when embedded, where the app owns the one panel.
var debug_panel: DebugPanel = null
var _debug_paused: bool = false
## The original binds no key (`g_cmds.c:1140-1170`); not F3, which the performance overlay takes.
const SPECTATE_ACTION: StringName = &"spectate"
## The Activate key, which a spectator has no other use for.
const TAKE_OVER_ACTION: StringName = &"use"

var death_view: DeathViewCamera = DeathViewCamera.new()
## This is presentation, not session state, because the original predicts `PM_SPECTATOR` client-side.
var _spectator: SpectatorDirector = SpectatorDirector.new(HostSpectatorPort.new(self))
var spectator_view: SpectatorViewCamera:
	get:
		return _spectator.view
## "Following <name>" (`CG_DrawFollow`, `cg_draw.c:3316-3324`); the embedder assigns it, or null.
var hud: Object = null
var spectator_input: SpectatorLocalInput:
	get:
		return _spectator.input
	set(value):
		_spectator.input = value
var original_view_count: int:
	get:
		return presenter.original_view_count if is_instance_valid(presenter) else 0
var timing: Dictionary = {"geometry_us": 0, "navigation_us": 0, "participants_us": 0, "original_views_us": 0, "startup_us": 0, "presentation_us_total": 0, "presentation_ticks": 0, "presentation_samples_us": []}
var _observer: Camera3D
var _status_label: Label
var _score_label: Label
var _warning_label: Label
var _notice_label: Label
## The HUD text has its own clock, because rebuilding it every tick cost as much as posing every character.
var _hud_refresh_accumulator_ms: float = HUD_REFRESH_INTERVAL_MS
var _diagnostic_hud: CanvasLayer
var presentation_warning: String = ""
var _previous_max_ticks: int = 8
## Off by default so a suite or a benchmark measures one think rate whatever the machine does.
var adaptive_thinking: bool = false
## Up to 1 + `body_draw_delay` ticks behind the simulation.
var interpolate_bodies: bool = false:
	set(value):
		interpolate_bodies = value
		if is_instance_valid(presenter):
			presenter.interpolate_bodies = value
		if not value:
			draw_clock.release()
		_sync_draw_clock()
const DrawClock = preload("res://scripts/presentation/timing/draw_clock.gd")
## `&"frame"`, the engine's fraction at the start of the main-loop iteration, is kept for an A/B.
var body_clock: StringName = &"draw":
	set(value):
		body_clock = &"frame" if value == &"frame" else &"draw"
		if body_clock != &"draw":
			draw_clock.release()
		_sync_draw_clock()
## In ticks, 0 to 1.
var body_draw_delay: float = DrawClock.DEFAULT_DELAY_TICKS:
	set(value):
		draw_clock.delay_ticks = value
		body_draw_delay = draw_clock.delay_ticks
var draw_clock: DrawClock = DrawClock.new()
const LocalShotRewind = preload("res://scripts/gameplay/combat/local_shot_rewind.gd")
## Tests the local shot against the bodies as last drawn, as 1.1 does (`g_delagHitscan 1`).
var local_shot_rewind: bool = true:
	set(value):
		local_shot_rewind = value
		_bind_local_shot_rewind()
var local_rewind: LocalShotRewind = null
var _unpresented_s: float = 0.0
var _observer_offset := Vector3(0.0, 20.0, 22.0)
var _observer_yaw := 0.0
var _observer_pitch := 0.0
var _observer_distance := Vector3(0.0, 20.0, 22.0).length()
var _observer_dragging := false

const OBSERVER_MIN_DISTANCE := 14.0
const OBSERVER_MAX_DISTANCE := 42.0
const OBSERVER_PITCH_LIMIT := 0.70


func _init() -> void:
	ControlBindings.ensure_installed()


func _ready() -> void:
	var startup_started_us := Time.get_ticks_usec()
	_previous_max_ticks = Engine.max_physics_steps_per_frame
	Engine.max_physics_steps_per_frame = MAX_TICKS_PER_FRAME
	if read_command_line:
		configure_from_args(OS.get_cmdline_user_args())
	var built: MatchRuntime = await MatchRuntimeBuilder.build(_match_request())
	runtime = built
	_adopt(built)
	var error: String = built.error
	if error == MatchRuntimeBuilder.ERROR_ABANDONED:
		# This host left the tree while loading; the builder has freed what it built.
		return
	if not built.steps.has("hook world_built"):
		timing.geometry_us = int(built.timing["world_us"])
	if not error.is_empty():
		# A refused start is told a frame later, and the session is never stepped.
		await get_tree().process_frame
	timing.startup_us = Time.get_ticks_usec() - startup_started_us
	load_progress.emit("", 1.0)
	# At a step's start, so a listener awaiting one physics frame sees exactly one tick.
	await get_tree().physics_frame
	print("HOST_READY %s" % ("ok" if error.is_empty() else error))
	host_ready.emit(error)


func _enter_tree() -> void:
	_sync_draw_clock()
	if local_rewind != null:
		local_rewind.follow(get_tree())


func _exit_tree() -> void:
	Engine.max_physics_steps_per_frame = _previous_max_ticks
	DrawClock.clear_current(get_tree(), draw_clock)
	if local_rewind != null:
		local_rewind.release()


## A restart's new session gets a new one.
func _bind_local_shot_rewind() -> void:
	if local_rewind != null and local_rewind.session != session:
		local_rewind.release()
		local_rewind = null
	var wanted: bool = local_shot_rewind and include_human and is_instance_valid(session) and is_inside_tree()
	if wanted == (local_rewind != null):
		return
	if wanted:
		local_rewind = LocalShotRewind.new(session)
		local_rewind.follow(get_tree())
		session.shot_rewind = local_rewind
	else:
		local_rewind.release()
		if is_instance_valid(session) and session.shot_rewind == local_rewind:
			session.shot_rewind = null
		local_rewind = null


## Active exactly while it draws the bodies, so the human's camera reads the same answer.
func _sync_draw_clock() -> void:
	if not is_inside_tree():
		return
	if interpolate_bodies and body_clock == &"draw":
		DrawClock.set_current(get_tree(), draw_clock)
	else:
		DrawClock.clear_current(get_tree(), draw_clock)


func _load_stage(stage: String, fraction: float) -> void:
	if not is_inside_tree():
		return
	load_progress.emit(stage, fraction)
	# A hang while loading then names its stage in the log.
	print("LOAD_STAGE %s %.2f" % [stage if not stage.is_empty() else "-", fraction])
	timing["load_frames"] = int(timing.get("load_frames", 0)) + 1
	await get_tree().process_frame


## An id the catalogue does not hold is refused by name at startup.
func configure_from_args(arguments: PackedStringArray) -> void:
	var named: Dictionary = MatchConfigBuilder.diagnostic_arguments(arguments)
	for option: String in named:
		set(option, named[option])


func set_automatic_simulation(enabled: bool) -> void:
	# Off is always allowed; on only for a match whose build was not refused.
	if runtime != null and (runtime.is_ok() or not enabled):
		runtime.set_ticking(enabled)


func _build_bot_labels() -> void:
	bot_labels = BotLabelView.new()
	bot_labels.name = "BotLabels"
	add_child(bot_labels)
	bot_labels.configure(session)


var _local_input: LocalCommandProvider = null


## A real map with nobody at the keyboard is refused `canyon_requires_human`. Its spawn
## set was validated for a human seat, so a bots-only match would be half-seated.
func _match_request() -> MatchRuntimeBuilder.Request:
	var request: MatchRuntimeBuilder.Request = MatchRuntimeBuilder.Request.new()
	request.profile = MatchRuntime.PROFILE_LOCAL
	request.parent = self
	request.world_id = fixture
	request.world_stage = _world_id()
	request.roster_size = _participant_count()
	request.map_load_extension = MapDressing.new()
	request.map_needs_local_human = true
	request.has_local_human = include_human
	request.config_source = _launch_for
	request.seat_plan = seat_plan
	# Built even without a human, because an observer's match still hands the cursor back on a pause.
	_local_input = LocalCommandProvider.new()
	request.local_input = _local_input
	request.stage_relay = _relay_stage
	# Only a warning. Without visibility data every cell in cone and range is seen.
	request.visibility_warning = "the map offers no visibility data, the bots' exploration rules nothing out: %s"
	request.hooks = HostHooks.new(self)
	return request


## The runtime is adopted first, so a `load_progress` listener finds the members as far along as the stage.
func _relay_stage(stage: String, fraction: float) -> void:
	if runtime != null:
		_adopt(runtime)
	await _load_stage(stage, fraction)


func _adopt(built: MatchRuntime) -> void:
	if is_instance_valid(built.session):
		session = built.session
	if built.arena != null:
		arena = built.arena
	timing.navigation_us = int(built.timing["navigation_us"])
	timing.participants_us = int(built.timing["participants_us"])


## A bad option or a mode the map does not offer is refused by name, never snapped.
func _launch_for(_built_arena: RefCounted) -> Dictionary:
	if match_config != null:
		return {"error": "", "config": match_config}
	var options: Dictionary = {"bot_count": bot_count, "include_human": include_human, "seed": seed, "bot_difficulty": bot_difficulty, "bot_explore": bot_explore, "bot_plans": bot_plans, "frag_limit": frag_limit, "score_limit": score_limit, "duel_limit": duel_limit, "time_limit_seconds": time_limit_seconds, "loadout_profile": loadout_profile, "recoil_strength": recoil_strength, "recoil_recovery": recoil_recovery, "lean_distance_units": lean_distance_units, "sight_cone_degrees": sight_cone_degrees, "fixture": fixture, "gametype": gametype, "friendly_fire": friendly_fire, "br_teamrole": br_teamrole,
		"br_respawns": br_respawns, "br_tickets": br_tickets, "br_wave_seconds": br_wave_seconds}
	if bot_slots_total > 0:
		options["bot_slots_total"] = bot_slots_total
	return MatchConfigBuilder.from_host_values(MatchConfig.PROFILE_DIAGNOSTIC, options)


## Each hook calls the host's own method, so a subclass of the host can override it.
class HostHooks extends MatchRuntimeBuilder.Hooks:
	var _host: Node

	func _init(host: Node) -> void:
		_host = host

	func world_built(built: MatchRuntime) -> void:
		_host.call(&"_on_world_built", built)

	func session_created(built: MatchRuntime) -> void:
		_host.call(&"_on_session_created", built)

	func session_initialized(built: MatchRuntime) -> void:
		_host.call(&"_on_session_initialized", built)

	func services_ready(built: MatchRuntime) -> String:
		return str(_host.call(&"_on_services_ready", built))

	func attach_views(built: MatchRuntime) -> String:
		return str(await _host.call(&"_attach_views", built))


class HostSpectatorPort extends SpectatorDirector.Port:
	var _host: Node

	func _init(host: Node) -> void:
		_host = host

	func state() -> SpectatorState:
		return _host.session.spectators

	func viewer_slot() -> int:
		return _host.session.roster_index(_host.session.human_id)

	## False when the session ended their spectating unasked, as the next round does.
	func still_watching(slot: int) -> bool:
		return slot >= 0 and _host.session.spectators != null and _host.session.spectators.is_spectating(slot)

	func viewer_body() -> CharacterBody3D:
		var actor: CharacterBody3D = _host.session.actors.get(_host.session.human_id) as CharacterBody3D
		return actor if is_instance_valid(actor) else null

	func end_death_view() -> void:
		_host.death_view.end()

	func roster_size() -> int:
		return _host.session.match_state.participant_ids.size()

	func roster_id(index: int) -> String:
		return _host.session.roster_id(index)

	func match_replica() -> RefCounted:
		return _host.session.match_replica()

	func is_standing(index: int) -> bool:
		var id: String = _host.session.roster_id(index)
		return bool(_host.session.match_state.alive.get(id, false)) and not _host.session.vacant.has(id)

	func follow_eye(index: int) -> SpectatorDirector.Eye:
		var followed: CharacterBody3D = _host.session.actors.get(_host.session.roster_id(index)) as CharacterBody3D
		if not is_instance_valid(followed):
			return null
		var eye: Camera3D = followed.get_camera()
		return SpectatorDirector.Eye.new(eye.global_position if eye != null else followed.global_position,
			followed.get_aim(), followed.velocity)

	## In Duel FIRE2 walks the map parts (`g_active.c:682-719`), which this host does not bind.
	func reverse_cycle_bound() -> bool:
		return _host.session.duel_schedule == null

	func presenter() -> Object:
		return _host.presenter

	func hud() -> Object:
		return _host.hud


## Runs whether or not a map's load succeeded.
func _on_world_built(built: MatchRuntime) -> void:
	var started_us := Time.get_ticks_usec()
	runtime = built
	_adopt(built)
	if not built.is_map:
		DiagnosticWorldView.dress(built.world_root, fixture)
		_observer = Camera3D.new()
		_observer.name = "ObserverCamera"
		_observer.position = _observer_offset
		add_child(_observer)
		_observer.look_at(Vector3(0.0, 0.0, 0.0))
	_build_hud()
	timing.geometry_us = int(built.timing["world_us"]) + Time.get_ticks_usec() - started_us


func _on_session_created(built: MatchRuntime) -> void:
	runtime = built
	_adopt(built)
	session.bot_config_path = bot_config_path
	session.adaptive_thinking = adaptive_thinking


## Nothing has ticked yet, so no missile is without a view. Every body gets the input state,
## because the keyboard's seat can move to any body (a dead player taking a bot over).
func _on_session_initialized(_built: MatchRuntime) -> void:
	projectile_view = ProjectileView.new()
	projectile_view.name = "ProjectileWorldView"
	projectile_view.attach(session.projectiles)
	for actor: CharacterBody3D in session.actors.values():
		PlayerViewRig.attach_to(actor)
		actor.set_input_state(_local_input.input_state)


## Connects before the presenter's listeners, so the projectile view's sound follows pause and end first.
func _on_services_ready(built: MatchRuntime) -> String:
	timing.visibility_us = int(built.timing["visibility_us"])
	if is_instance_valid(built.interactions):
		for actor: CharacterBody3D in session.actors.values():
			actor.get_camera().far = 1500.0
	session.combat_event.connect(_on_combat_event)
	session.participant_respawned.connect(_on_participant_respawned)
	session.match_finished.connect(_on_match_finished)
	_bind_local_shot_rewind()
	return ""


## `initialized` is set here: `_process` presents during the frame the builder still waits.
func _attach_views(_built: MatchRuntime) -> String:
	await _load_stage("graphics", 0.6)
	if not is_inside_tree():
		return ""
	var presenter_error: String = _build_presenter()
	if not presenter_error.is_empty():
		return presenter_error
	var views_work_us: int = await _load_actor_views()
	if not is_inside_tree():
		return ""
	# Count the work only. The frames yielded between views belong to the loading screen.
	timing.original_views_us = int(timing.original_views_us) + views_work_us
	if not include_human:
		_observer.current = true
	elif session.actors.has(session.human_id):
		(session.actors[session.human_id] as Node).get_camera().make_current()
	_update_hud()
	initialized = true
	_build_bot_labels()
	return ""


func _entry_is_map() -> bool:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(fixture)
	return entry != null and entry.is_map()


func _world_id() -> String:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(fixture)
	return entry.id if entry != null else fixture


## Counts the sleeping bot slots too, because a bot the admin wakes needs a lane and a start.
func _participant_count() -> int:
	return maxi(bot_count, bot_slots_total) + (1 if include_human else 0)


func _lane_centers() -> Array[float]:
	return Fixtures.lane_centers(_participant_count())


## `map_arena.gd` does not expose this, because editing a file the bundle key hashes refuses every baked bundle.
func _map_light_grid() -> RefCounted:
	if arena == null or not is_instance_valid(arena.get("model_lighting") as Node):
		return null
	var grid: Variant = (arena.get("model_lighting") as Node).get("grid")
	return grid as RefCounted if grid is RefCounted else null


## The actors are only parents for the character views; the presenter never reads them.
func _build_presenter() -> String:
	var started_us := Time.get_ticks_usec()
	presenter = Presenter.new()
	presenter.name = "MatchPresenter"
	add_child(presenter)
	if interpolate_bodies:
		presenter.interpolate_bodies = true
	var owner_actor: Node3D = null
	if include_human and session.actors.has(session.human_id):
		owner_actor = session.actors[session.human_id] as Node3D
	var resolver: RefCounted = null
	if _entry_is_map() and arena != null and is_instance_valid(arena.reader):
		resolver = arena.reader.resolver
	var options: Dictionary = {
		"world_parent": self,
		"owner_actor": owner_actor,
		"actor_nodes": session.actors.duplicate(),
		"breakables": _entry_is_map(),
		"map_resolver": resolver,
		"light_grid": _map_light_grid(),
		"map_arena": arena if _entry_is_map() else null,
		"character_kit": character_kit,
		# The session's projectile world already draws the missiles.
		"missiles_drawn_by_source": true,
		"sun_shadows": sun_shadow_options.duplicate(),
		"live_shadows_withheld": live_shadows_withheld,
	}
	if not presenter_graphics.is_empty():
		options["graphics"] = presenter_graphics.duplicate()
	var error: String = presenter.configure(session, options)
	timing.original_views_us = Time.get_ticks_usec() - started_us
	return error


## One model per loading-screen frame, so none loads during play. Microseconds of work only.
func _load_actor_views() -> int:
	var total: int = maxi(1, presenter.pending_view_count())
	var index := 0
	var work_us: int = 0
	while presenter.pending_view_count() > 0:
		if index > 0:
			await _load_stage("clients", 0.6 + 0.35 * float(index) / float(total))
			if not is_inside_tree():
				return work_us
		var spent: int = presenter.load_next_view()
		if spent < 0:
			break
		work_us += spent
		index += 1
	presentation_warning = presenter.presentation_warning
	if not presentation_warning.is_empty():
		_warning_label.text = presentation_warning
	return work_us


func _physics_process(delta: float) -> void:
	_unpresented_s += maxf(0.0, delta)


## Runs once per rendered frame after a tick. Run per tick, a slow frame would draw everyone several times.
func _present() -> void:
	if _unpresented_s <= 0.0:
		return
	var delta: float = _unpresented_s
	_unpresented_s = 0.0
	if not initialized or not is_instance_valid(session) or not is_instance_valid(presenter):
		return
	FrameProfiler.begin(&"presentation/tick")
	_hud_refresh_accumulator_ms += delta * 1000.0
	if session.paused or str(session.match_state.phase) != "playing":
		_update_hud_if_due()
		FrameProfiler.end(&"presentation/tick")
		return
	var presentation_started_us := Time.get_ticks_usec()
	presenter.advance(maxi(1, int(round(delta * 1000.0))))
	if death_view.active:
		FrameProfiler.begin(&"visuals/death_view")
		death_view.advance(maxi(1, int(round(delta * 1000.0))))
		FrameProfiler.end(&"visuals/death_view")
	_sync_spectating()
	if spectator_view.active:
		FrameProfiler.begin(&"visuals/spectator_view")
		_advance_spectator_view(delta)
		FrameProfiler.end(&"visuals/spectator_view")
	FrameProfiler.begin(&"hud/host")
	_update_hud_if_due()
	FrameProfiler.end(&"hud/host")
	var presentation_elapsed_us := Time.get_ticks_usec() - presentation_started_us
	timing.presentation_us_total = int(timing.presentation_us_total) + presentation_elapsed_us
	timing.presentation_ticks = int(timing.presentation_ticks) + 1
	(timing.presentation_samples_us as Array).append(presentation_elapsed_us)
	if (timing.presentation_samples_us as Array).size() > 600:
		(timing.presentation_samples_us as Array).pop_front()
	FrameProfiler.end(&"presentation/tick")


func _process(delta: float) -> void:
	# The look keys first, so the frame presented shows this frame's turn.
	if initialized and include_human:
		_turn_by_keys(delta)
	_present()
	if interpolate_bodies and is_instance_valid(presenter):
		if body_clock == &"frame":
			presenter.place_bodies(Engine.get_physics_interpolation_fraction())
		else:
			presenter.place_bodies_behind(draw_clock.behind_now(get_tree()))
	# After the placement, so the next shot is tested where the others were drawn.
	if local_rewind != null:
		local_rewind.note_frame(LocalShotRewind.drawn_frame(Engine.get_physics_frames(),
			interpolate_bodies and is_instance_valid(presenter), body_clock == &"frame",
			Engine.get_physics_interpolation_fraction(), draw_clock.last_behind))
	if initialized and not include_human:
		_update_observer_camera()


## Per rendered frame: the original turns by each client frame's length (`CL_AdjustAngles`),
## or a 144 Hz screen would turn in 60 Hz stairs.
func _turn_by_keys(delta: float) -> void:
	if spectator_view.active:
		spectator_input.advance_keys(delta)
		return
	var id: String = session.view_owner_id()
	if id.is_empty() or session.paused or session.is_inventory_open(id):
		return
	LookControls.turn_body(session.actors.get(id) as CharacterBody3D, delta)


func _update_observer_camera() -> void:
	if not is_instance_valid(_observer):
		return
	var direction := _observer_offset.normalized()
	var orbit := Basis(Vector3.UP, _observer_yaw) * Basis(Vector3.RIGHT, _observer_pitch)
	_observer.position = orbit * direction * _observer_distance
	_observer.look_at(Vector3.ZERO)


func get_diagnostics() -> Dictionary:
	return {"timing": timing.duplicate(), "original_view_count": original_view_count, "navigation_build_count": arena.navigation_build_count if arena != null else 0}


func reset_presentation_measurements() -> void:
	timing.presentation_us_total = 0
	timing.presentation_ticks = 0
	timing.presentation_samples_us = []


func _on_combat_event(event: Dictionary) -> void:
	var kind := str(event.get("kind", ""))
	if kind == "pause":
		if is_instance_valid(projectile_view):
			projectile_view.set_audio_paused(bool(event.get("paused", false)))
	elif kind == "death":
		_notice_label.text = "%s eliminated %s" % [str(event.get("actor_id", "world")), str(event.get("victim_id", ""))]
		if include_human and str(event.get("victim_id", "")) == session.human_id:
			_begin_death_view()
	elif kind == "restart":
		_notice_label.text = ""
		reset_presentation_measurements()
		death_view.end()
	elif kind == "take_over" and include_human and str(event.get("actor_id", "")) == session.human_id:
		_begin_driving(str(event.get("target_id", "")))
	elif kind == "take_over_end" and include_human and str(event.get("actor_id", "")) == session.human_id:
		_end_driving()


func _on_match_finished(_snapshot: Dictionary) -> void:
	if is_instance_valid(projectile_view):
		projectile_view.stop_audio()


func _begin_driving(bot_id: String) -> void:
	if not session.actors.has(bot_id):
		return
	death_view.end()
	if spectator_view.active:
		_end_spectator_view()
	if is_instance_valid(presenter):
		presenter.set_view_owner(bot_id, session.actors[bot_id] as Node3D)
	if is_instance_valid(hud) and hud.has_method(&"set_view_owner"):
		hud.call(&"set_view_owner", bot_id)


## Still dead until the next round, so the spectator sync takes the camera back next step.
func _end_driving() -> void:
	var home: String = session.human_id
	if not session.actors.has(home):
		return
	if is_instance_valid(presenter):
		presenter.set_view_owner(home, session.actors[home] as Node3D)
	if is_instance_valid(hud) and hud.has_method(&"set_view_owner"):
		hud.call(&"set_view_owner", home)


func _is_driving() -> bool:
	return include_human and not session.human_id.is_empty() and not session.driven_bot_of(session.human_id).is_empty()


func _on_participant_respawned(id: String) -> void:
	if id == session.human_id:
		death_view.end()


## Skipped in third person, as the original skips its first-person death view.
func _begin_death_view() -> void:
	if not is_instance_valid(presenter) or presenter.owner_body_visible or not session.actors.has(session.human_id):
		return
	if spectator_view.active:
		# Spectating kills the player on the way out (`g_cmds.c:826-831`); a death view would fight it.
		return
	var actor: CharacterBody3D = session.actors[session.human_id] as CharacterBody3D
	var dead_id: String = session.human_id
	death_view.begin(actor.get_camera(), presenter.view_of(dead_id),actor.global_transform, {
		"owner": actor,
		"exclude": [actor.get_rid()],
		# The view poses the hidden body only until the presenter has its death event.
		"pose_body": func() -> bool: return presenter.death == null or not presenter.death.is_dead(dead_id),
	})


## A round mode's corpse joins the spectators unasked (`g_active.c:1793-1817`).
func _sync_spectating() -> void:
	if not include_human or spectator_view.active or session.human_id.is_empty() or session.spectators == null:
		return
	if _is_driving():
		return
	var slot: int = session.roster_index(session.human_id)
	if slot >= 0 and session.spectators.is_spectating(slot):
		_begin_spectator_view()


## `team s` and `team free`; a round mode's team spectator waits for `Setup_NewRound`.
func _toggle_spectating() -> void:
	if session.human_id.is_empty() or session.spectators == null:
		return
	if spectator_view.active and not TeamState.is_team_spectator(_owner_team()):
		if session.request_join_play(session.human_id):
			var slot: int = session.roster_index(session.human_id)
			if slot < 0 or not session.spectators.is_spectating(slot):
				_end_spectator_view()
		return
	if not session.request_spectate(session.human_id):
		return
	if not spectator_view.active:
		_begin_spectator_view()
	else:
		# `SetTeam` resets `spectatorClient` (`g_cmds.c:639`), so the followed player is let go.
		_stop_following(session.roster_index(session.human_id))


## `sessionTeam` of the owner: 0 in a mode without teams.
func _owner_team() -> int:
	var slot: int = session.roster_index(session.human_id)
	return int(session.match_replica().teams.get(slot, TeamState.TEAM_FREE))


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


## Checked before the respawn click, because a spectator is also not alive.
func _spectator_input(event: InputEvent) -> bool:
	if not spectator_view.active:
		return false
	if _spectator.handle_input(event):
		return true
	if event.is_action_pressed(TAKE_OVER_ACTION):
		return _ask_to_take_over()
	return false


## Through the HUD when there is one, which words a refusal. False when the player follows nobody.
func _ask_to_take_over() -> bool:
	if session.human_id.is_empty() or session.spectators == null:
		return false
	var slot: int = session.roster_index(session.human_id)
	if slot < 0:
		return false
	var target: String = _followed_id(slot)
	if target.is_empty():
		return false
	if is_instance_valid(hud) and hud.has_method(&"request_take_over"):
		hud.call(&"request_take_over", target)
	else:
		session.request_take_over(session.human_id, target)
	return true


func _sync_player_weapon_presentation() -> void:
	if is_instance_valid(presenter):
		presenter.sync_owner_weapon()


func _unhandled_input(event: InputEvent) -> void:
	if not initialized:
		return
	if embedded:
		# The embedding app owns pause, restart, quit and respawn; spectating is read here.
		if include_human and not _spectator_input(event) and event.is_action_pressed(SPECTATE_ACTION):
			_toggle_spectating()
		return
	if not include_human:
		if event is InputEventMouseButton:
			if event.button_index == MOUSE_BUTTON_RIGHT:
				_observer_dragging = event.pressed
				return
			if event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
				_observer_distance = clampf(_observer_distance - 2.0, OBSERVER_MIN_DISTANCE, OBSERVER_MAX_DISTANCE)
				return
			if event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_observer_distance = clampf(_observer_distance + 2.0, OBSERVER_MIN_DISTANCE, OBSERVER_MAX_DISTANCE)
				return
		elif event is InputEventMouseMotion and _observer_dragging:
			_observer_yaw -= event.relative.x * 0.012
			_observer_pitch = clampf(_observer_pitch - event.relative.y * 0.012, -OBSERVER_PITCH_LIMIT, OBSERVER_PITCH_LIMIT)
			return
	if include_human and _spectator_input(event):
		return
	# Not while the player drives a bot, because their own seat is not what they look through.
	if event is InputEventMouseButton and event.pressed and not session.human_id.is_empty() and not bool(session.match_state.alive.get(session.human_id, false)) and not _is_driving():
		session.request_human_respawn()
		return
	# Read actions, not keys, because either may be bound to a mouse button.
	if event.is_action_pressed(&"jump"):
		if not session.human_id.is_empty() and not bool(session.match_state.alive.get(session.human_id, false)):
			if not _is_driving():
				session.request_human_respawn()
		return
	if event.is_action_pressed(SPECTATE_ACTION):
		_toggle_spectating()
		return
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	if not include_human and event.physical_keycode == KEY_LEFT:
		_observer_yaw += 0.16
	elif not include_human and event.physical_keycode == KEY_RIGHT:
		_observer_yaw -= 0.16
	elif not include_human and event.physical_keycode == KEY_UP:
		_observer_pitch = clampf(_observer_pitch - 0.10, -OBSERVER_PITCH_LIMIT, OBSERVER_PITCH_LIMIT)
	elif not include_human and event.physical_keycode == KEY_DOWN:
		_observer_pitch = clampf(_observer_pitch + 0.10, -OBSERVER_PITCH_LIMIT, OBSERVER_PITCH_LIMIT)
	elif event.physical_keycode == KEY_P:
		runtime.pause(not session.paused)


## Until the panel exists F12 builds it and other function keys are swallowed.
func _shortcut_input(event: InputEvent) -> void:
	if embedded or debug_panel != null:
		return
	var key: InputEventKey = event as InputEventKey
	if key == null:
		return
	var code: Key = key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
	if code == DebugPanel.TOGGLE_KEY:
		if key.pressed and not key.echo:
			ensure_debug_panel().set_open(true)
		get_viewport().set_input_as_handled()
	elif DebugPanel.is_function_key(code):
		get_viewport().set_input_as_handled()


func ensure_debug_panel() -> DebugPanel:
	if debug_panel != null:
		return debug_panel
	var layer := CanvasLayer.new()
	layer.name = "DebugPanelLayer"
	layer.layer = 100
	add_child(layer)
	debug_panel = DebugPanel.new()
	layer.add_child(debug_panel)
	debug_panel.toggled.connect(_on_debug_panel_toggled)
	debug_panel.add_action(&"restart", "Match", "Restart", _restart_from_panel, _no_match_reason)
	debug_panel.add_action(&"quit", "Window", "Quit", get_tree().quit)
	DebugPanelRows.add_bot_label_row(debug_panel, _bot_labels)
	if include_human:
		DebugPanelRows.add_aim_rows(debug_panel, _human_body)
	return debug_panel


func _no_match_reason() -> String:
	return "" if initialized and runtime != null else DebugPanelRows.NO_MATCH


func _restart_from_panel() -> void:
	debug_panel.set_open(false)
	runtime.restart()


func _bot_labels() -> Node:
	return bot_labels


func _human_body() -> Node:
	if not initialized or not is_instance_valid(session) or session.human_id.is_empty():
		return null
	return session.actors.get(session.human_id) as Node


func _on_debug_panel_toggled(open: bool) -> void:
	if open:
		_debug_paused = initialized and runtime != null and not session.paused
		if _debug_paused:
			runtime.pause(true)
		return
	if _debug_paused and initialized and session.paused:
		runtime.pause(false)
	_debug_paused = false


func _build_hud() -> void:
	var canvas := CanvasLayer.new()
	canvas.name = "DiagnosticHUD"
	_diagnostic_hud = canvas
	canvas.visible = not embedded
	add_child(canvas)
	_status_label = Label.new()
	_status_label.position = Vector2(18.0, 14.0)
	_status_label.add_theme_font_size_override("font_size", 18)
	canvas.add_child(_status_label)
	_score_label = Label.new()
	_score_label.position = Vector2(18.0, 68.0)
	_score_label.add_theme_font_size_override("font_size", 16)
	canvas.add_child(_score_label)
	_warning_label = Label.new()
	_warning_label.position = Vector2(18.0, 104.0)
	_warning_label.modulate = Color("ffcc88")
	canvas.add_child(_warning_label)
	_notice_label = Label.new()
	_notice_label.position = Vector2(18.0, 152.0)
	_notice_label.modulate = Color("ffdda3")
	canvas.add_child(_notice_label)


## A caller that needs the text to match a just-changed state calls `_update_hud`.
func _update_hud_if_due() -> void:
	if _hud_refresh_accumulator_ms < HUD_REFRESH_INTERVAL_MS:
		return
	_update_hud()


func _update_hud() -> void:
	_hud_refresh_accumulator_ms = 0.0
	# Live fields, not get_snapshot(), which deep-copies the whole roster's state.
	var counters: Dictionary = session.counters
	_status_label.text = DiagnosticHudText.status_text(fixture, bot_count, session._ids.size(), original_view_count, include_human)
	var score_rows: Array[String] = DiagnosticHudText.score_rows(session.match_state.scores)
	var human_line := ""
	if include_human and session.participants.has(session.view_owner_id()):
		var human: RefCounted = session.participants[session.view_owner_id()]
		human_line = DiagnosticHudText.human_line(int(human.target.health), int(human.weapon.loaded), int(human.weapon.reserve), str(human.weapon.reloading))
	var score_text: String = DiagnosticHudText.score_text(str(session.match_state.phase), counters, score_rows, human_line)
	if score_text == _score_label.text:
		return
	_score_label.text = score_text
	# get_minimum_size() forces a text layout, so it only runs when the rows changed.
	_notice_label.position.y = _score_label.position.y + _score_label.get_minimum_size().y + 8.0
	_warning_label.position.y = _notice_label.position.y + 28.0
