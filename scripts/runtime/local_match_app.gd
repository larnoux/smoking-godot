extends Node3D
## Local checkpoint shell: menus, music, loading screen and match flow around a match the
## roster host runs. Menus send requests; the session owns gameplay truth.

const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const MultiMenuSession = preload("res://scripts/runtime/local_match_handle.gd")
const MatchConfigBuilder = preload("res://scripts/gameplay/match/match_config_builder.gd")
const BotViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const GraphicsSettings = preload("res://scripts/adapters/graphics/graphics_settings.gd")
const PerformanceOverlay = preload("res://scripts/presentation/debug/performance_overlay.gd")
const CollisionDebugView = preload("res://scripts/presentation/debug/collision_debug_view.gd")
const DebugPanel = preload("res://scripts/presentation/debug/debug_panel.gd")
const DebugPanelRows = preload("res://scripts/presentation/debug/debug_panel_rows.gd")
const SessionTelemetry = preload("res://scripts/presentation/match/session_telemetry.gd")
const PrivateMusicAudio = preload("res://scripts/presentation/music/private_music_audio.gd")
const LoadingScreen = preload("res://scripts/presentation/ui/table_loading_screen.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const SpawnProvenance = preload("res://scripts/domain/maps/spawn_provenance.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MapSupply = preload("res://scripts/adapters/maps/map_supply.gd")
const AimSettingsLoader = preload("res://scripts/adapters/aim/aim_settings_loader.gd")
const AimDebugViews = preload("res://scripts/domain/aim/aim_debug_views.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")
const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const JoinTarget = preload("res://scripts/domain/network_match/join_target.gd")
const JoinHandoff = preload("res://scripts/presentation/network_match/join_handoff.gd")
const JoinMemory = preload("res://scripts/adapters/network_match/join_memory.gd")
const ServerProcess = preload("res://scripts/adapters/network_match/server_process.gd")
const ContentSetupHost = preload("res://scripts/runtime/content_setup_host.gd")
const AssetAudit = preload("res://scripts/runtime/asset_audit.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")
const MovementMatchRules = preload("res://scripts/adapters/movement/movement_match_rules.gd")
const LoadingRuleLines = preload("res://scripts/domain/match/loading_rule_lines.gd")
const RematchConfig = preload("res://scripts/domain/match/rematch_config.gd")
const SetupRowValues = preload("res://scripts/domain/match/setup_row_values.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const MapLightmapPages = preload("res://scripts/presentation/shadows/map_lightmap_pages.gd")
const RaytracedBakeLocator = preload("res://scripts/adapters/graphics/raytraced_bake_locator.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const SETTINGS_FAMILY := "settings"
## Gameplay rows kept in the graphics file. Each applies alone when touched, and Graphics'
## Apply, Defaults and revert leave them as they are.
const IMMEDIATE_GRAPHICS: Array[String] = [GraphicsSettings.KEY_AIM_MODE, GraphicsSettings.KEY_BOT_THINK_OFFTHREAD,
	GraphicsSettings.KEY_SHOW_PERFORMANCE_OVERLAY, GraphicsSettings.KEY_SHOW_COLLISION_DEBUG]
const PRESET_ROW := "gameplay.preset"
const GRAPHICS_STORE_PREFIX := "graphics."
const GRAPHICS_RESOLUTION_ROW := "graphics.windowed_resolution"

const GRAPHICS_NOTE := "A change to the window is previewed first and kept only if you say so."
const GRAPHICS_NOTE_IN_PAGE := "Changes on this page are used once you press Apply."
const GRAPHICS_PENDING_NOTE := "Not applied yet. Press Apply to keep your changes."
## Degrees of bend; the eye's travel has its own lower bound (`LeanSettings.MAX_DISTANCE_UNITS`).
const LEAN_BEND_MIN: float = 0.0
const LEAN_BEND_MAX: float = 40.0
const LEAN_BEND_STEP: float = 1.0
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MatchEscMenu = preload("res://scripts/presentation/match/match_esc_menu.gd")
const MenuRouter = preload("res://scripts/presentation/menu/menu_router.gd")
const MenuDataSource = preload("res://scripts/adapters/menu/menu_data_source.gd")
const MenuCleanSkin = preload("res://scripts/presentation/menu/menu_clean_skin.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const MatchPanelLook = preload("res://scripts/presentation/ui/match_panel_look.gd")
const SettingsStore = preload("res://scripts/gameplay/settings/settings_store.gd")
const MenuRenderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const SettingsCaptions = preload("res://scripts/presentation/menu/settings_captions.gd")
const MatchSetup = preload("res://scripts/presentation/menu/match_setup.gd")
const ControlsScreen = preload("res://scripts/presentation/menu/controls_screen.gd")
const CreateServerScreen = preload("res://scripts/presentation/menu/create_server_screen.gd")
const SetupScreen = preload("res://scripts/presentation/menu/setup_screen.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const HDMenuHome = preload("res://scripts/runtime/hd_menu_home.gd")
const HDMenuPages = preload("res://scripts/runtime/hd_menu_pages.gd")
const HDMenuAssets = preload("res://scripts/presentation/ui/table_menu_assets.gd")
const LaunchArguments = preload("res://scripts/domain/launch/launch_arguments.gd")
const Presets = preload("res://scripts/domain/settings/settings_presets.gd")
const StartingAimMode = preload("res://scripts/runtime/starting_aim_mode.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")
const BrowserJoinScreen = preload("res://scripts/presentation/menu/browser_join_screen.gd")
const KeptSettings = preload("res://scripts/adapters/settings/kept_settings.gd")

## The screen id from `screens.json`, or this app's own `playing`, `paused`, `loading` or `results`.
var screen: String = "main"
var session: Node3D
var _match_starts: int = 0
var last_config: Dictionary = {"frag_limit": 20, "score_limit": 10, "duel_limit": 3, "time_limit_seconds": 0, "bot_difficulty": "easy", "bot_explore": "explore", "bot_plans": true, "bot_count": 4, "fixture": "dm_canyon", "loadout_profile": EconomyRules.PROFILE_ECONOMY, "friendly_fire": true, "br_teamrole": 0, "br_respawns": WaveRespawns.RESPAWNS_NONE, "br_tickets": WaveRespawns.DEFAULT_TICKETS, "br_wave_seconds": WaveRespawns.DEFAULT_WAVE_SECONDS, "sight_cone_degrees": BotViewCone.DEFAULT_DEGREES, "gametype": MapCatalogue.GAMETYPE_DEATHMATCH}
## A map's prefix may override the mode asked for, and `last_config` holds the running one.
var _asked_gametype: String = MapCatalogue.GAMETYPE_DEATHMATCH
var _canvas: Control
var _backdrop: ColorRect
var _menu: CenterContainer
var _router: MenuRouter
var _create_server: CreateServerScreen
var _setup: SetupScreen
var _browser_join: BrowserJoinScreen
var _kept: KeptSettings
var _store: SettingsStore
var _menu_error: String = ""
var _simple: PanelContainer
var _content: VBoxContainer
var _loading_screen: LoadingScreen
var _spawn_kind_error: String = ""
var _performance: Control
## Freed with the world; the setting and `--collision-debug` decide only its starting state.
var _collision_debug: Node3D
var _collision_debug_wanted: bool = false
var debug_panel: DebugPanel
var _debug_paused_match: bool = false
var _launch: LaunchArguments = null
## `--rt-lightmaps=<dir>` or SMOKING_RT_LIGHTMAPS makes this run raytraced and leaves the saved setting alone.
var rt_lightmaps_dir: String = ""
## {"lighting": "original" | "raytraced", "map", "dir" ("" for original), "split" ({} for
## original), "why"}, as `lighting_for_match` decided it for the last match. Empty before one.
var match_lighting: Dictionary = {}
var _graphics_baseline: Dictionary = {}
## Set while `_derive_preset` writes the quick setup row, so the write is not taken for a choice.
var _deriving_preset: bool = false
var _preview_label: Label
var _preview_timer: Timer
var _seconds_remaining: int = 0
var graphics_config_path: String = GraphicsSettings.CONFIG_PATH
var join_memory_path: String = JoinMemory.CONFIG_PATH
var kept_settings_path: String = KeptSettings.CONFIG_PATH
## The settings a launcher settled for this run through `last_config`, a default value included.
var decided_settings: Array[String] = []
var _music: PrivateMusicAudio
var _hd_home: HDMenuHome
var _hd_pages: HDMenuPages
var _hd_frontend_ready := false
var _general_volume_db := 0.0
var recoil_strength: float = AimSettingsLoader.shared().recoil_strength
var recoil_recovery: float = AimSettingsLoader.shared().recoil_recovery
var _lean_profile := MovementSettingsLoader.profile()
## `lean_distance_units` turns it into the distance the settings, hit model and wire use.
var lean_bend_degrees: float = roundf(LeanRules.bend_degrees(LeanSettingsLoader.shared(), _lean_profile))
var _music_volume_db := 0.0
var _effects_volume_db := 0.0
var match_hud: MatchHud
## Opened from the pause menu (and goes back to it) rather than from F5 (and resumes play).
var _admin_from_menu: bool = false
var _fed_asset_warning: String = ""
var _profile_capture_at_usec: int = -1


func _init() -> void:
	if _is_unattended_run():
		kept_settings_path = ""
	AimDebugViews.bind_settings_source(AimSettingsLoader.shared)


func _ready() -> void:
	# First, so no early return can skip it; the audit itself starts deferred.
	AssetAudit.queue_start(self)
	# A refused content start builds nothing: no menu, no catalogue, no READY line.
	if not ContentServices.refusal().is_empty():
		set_process(false)
		set_physics_process(false)
		set_process_input(false)
		set_process_shortcut_input(false)
		set_process_unhandled_input(false)
		set_process_unhandled_key_input(false)
		return
	# Asked before anything is built, because this process may not be a game at all.
	if _boot_as_server():
		return
	if ContentSetupHost.wanted():
		ContentSetupHost.take_over(self)
		return
	_build_shell()
	# Over the menus and the loading screen, under the performance overlay.
	match_hud = MatchHud.new()
	_canvas.add_child(match_hud)
	match_hud.rematch_requested.connect(_rematch)
	match_hud.main_menu_requested.connect(show_main_menu)
	match_hud.results_shown.connect(_on_results_shown)
	match_hud.admin_panel_toggled.connect(_on_admin_panel_toggled)
	var graphics: Dictionary = GraphicsSettings.apply_saved()
	graphics[GraphicsSettings.KEY_AIM_MODE] = StartingAimMode.of(graphics)
	_graphics_baseline = graphics
	_performance = PerformanceOverlay.new()
	_canvas.add_child(_performance)
	_performance.position = Vector2(UiScale.space(20.0), UiScale.space(96.0))
	_performance.set_enabled(bool(graphics[GraphicsSettings.KEY_SHOW_PERFORMANCE_OVERLAY]))
	_collision_debug_wanted = bool(graphics[GraphicsSettings.KEY_SHOW_COLLISION_DEBUG]) or _launch_arguments().has_flag("--collision-debug")
	rt_lightmaps_dir = _read_rt_lightmaps()
	if not rt_lightmaps_dir.is_empty():
		print("LIGHTING developer override: raytraced for every match of this run, from the bake in %s (the saved setting is unchanged)" % rt_lightmaps_dir)
	# Before any map loads. A rejected value is shown on the setup screen, not widened back.
	_spawn_kind_error = SpawnProvenance.apply_command_line(_launch_arguments().all())
	if not _spawn_kind_error.is_empty():
		printerr("SPAWN_FILTER_REJECTED %s" % _spawn_kind_error)
	print("SPAWN_FILTER %s" % SpawnProvenance.apply_play_default())
	_apply_profiler_arguments()
	# After the overlays exist, because the graphics screen wires into them.
	_build_menus()
	# Last on the canvas, so it is drawn over everything and is the first to hear F12 and Esc.
	_build_debug_panel()
	show_main_menu()
	_setup_hd_home()
	print("LOCAL_MATCH_APP_READY")
	_apply_smoke_arguments()


## Through the menu's own seam, so a release check tests the path testers take.
func _apply_smoke_arguments() -> void:
	var arguments := _launch_arguments().all()
	# For a release gate; `boxes` are code-built, always playable, and a gate subtracts them.
	var entries: Array = MapCatalogueSource.shared().ordered()
	var playable: int = 0
	var boxes: int = 0
	for item: MapCatalogue.Entry in entries:
		if item.playable:
			playable += 1
		if item.is_box():
			boxes += 1
	print("MAP_CATALOGUE playable=%d of %d boxes=%d" % [playable, entries.size(), boxes])
	if arguments.has("--smoke-match"):
		var error := start_match(_setup_config())
		if error.is_empty():
			print("SMOKE_MATCH_STARTED")
		else:
			print("SMOKE_MATCH_FAILED %s" % error)
	for argument: String in arguments:
		if argument.begins_with("--smoke-join="):
			# Deferred, because the root refuses `add_child` while setting up its children in `_ready`.
			_smoke_join.call_deferred(argument.trim_prefix("--smoke-join="))
			return


## Reports only that it dialled. The server's `peer N joined as SLOT` is the evidence of a join.
func _smoke_join(typed: String) -> void:
	var target: Dictionary = JoinTarget.parse(typed)
	if not bool(target["ok"]):
		print("SMOKE_JOIN_FAILED %s" % str(target["error"]))
		return
	var trouble := _hand_over(target)
	if not trouble.is_empty():
		print("SMOKE_JOIN_FAILED %s" % trouble)
		return
	print("SMOKE_JOIN_DIALLED %s:%d" % [target["address"], target["port"]])


func _apply_profiler_arguments() -> void:
	var detail: int = -1
	var capture_seconds: float = 0.0
	for argument: String in _launch_arguments().all():
		if argument == "--profile":
			detail = maxi(detail, PerformanceOverlay.Detail.BREAKDOWN)
		elif argument == "--profile-session":
			detail = maxi(detail, PerformanceOverlay.Detail.BREAKDOWN)
			if not is_instance_valid(get_node_or_null("SessionTelemetry")):
				var telemetry: Node = SessionTelemetry.new()
				telemetry.set("screen_source", func() -> String: return screen)
				telemetry.set("stage_source", func() -> String: return str(_loading_screen.stage) if screen == "loading" else "")
				telemetry.set("match_source", func() -> Object: return session.call("match_source") if is_instance_valid(session) and session.has_method("match_source") else null)
				add_child(telemetry)
		elif argument == "--profile-detail":
			detail = PerformanceOverlay.Detail.DETAIL
		elif argument.begins_with("--profile-capture="):
			capture_seconds = maxf(0.0, argument.trim_prefix("--profile-capture=").to_float())
			detail = maxi(detail, PerformanceOverlay.Detail.BREAKDOWN)
	if detail < 0:
		return
	_performance.set_enabled(true)
	_performance.call("set_detail", detail)
	if capture_seconds > 0.0:
		_profile_capture_at_usec = Time.get_ticks_usec() + int(capture_seconds * 1_000_000.0)


func _service_profile_capture() -> void:
	if _profile_capture_at_usec < 0 or Time.get_ticks_usec() < _profile_capture_at_usec:
		return
	_profile_capture_at_usec = -1
	_performance.set("capture_label", "%s %s %d bots" % [
		screen, str(last_config.get("fixture", "western")), int(last_config.get("bot_count", 1)),
	])
	var path: String = str(_performance.call("write_report"))
	print("LOCAL_MATCH_PROFILE_WRITTEN %s" % (path if not path.is_empty() else "failed"))


func _build_shell() -> void:
	var layer := CanvasLayer.new()
	layer.name = "LocalMatchUI"
	add_child(layer)
	_music = PrivateMusicAudio.new()
	_music.name = "PrivateMusic"
	add_child(_music)
	_canvas = Control.new()
	_canvas.name = "Canvas"
	_canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.theme = UiScale.menu_theme()
	layer.add_child(_canvas)
	_backdrop = ColorRect.new()
	_backdrop.color = Color("201b16")
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_canvas.add_child(_backdrop)
	_menu = CenterContainer.new()
	_menu.name = "Menu"
	_menu.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_menu.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.add_child(_menu)
	_router = MenuRouter.new()
	_router.name = "MenuRouter"
	_menu.add_child(_router)
	_create_server = CreateServerScreen.new(
		func() -> MenuRenderer: return _router.renderer_for("create_server") if _router != null else null,
		func(id: String) -> Variant: return _store.value(id),
		_hand_over,
		func(line: String) -> void: DisplayServer.clipboard_set(line),
		func() -> RefCounted: return ServerProcess.new(), _keep_setting)
	_setup = SetupScreen.new(
		func() -> MenuRenderer: return _router.renderer_for("setup") if _router != null else null,
		func(id: String) -> Variant: return _store.value(id),
		func() -> Dictionary: return last_config,
		func() -> String: return _spawn_kind_error, _keep_setting)
	_simple = PanelContainer.new()
	_simple.name = "SimplePanel"
	MatchPanelLook.dress_panel(_simple)
	_menu.add_child(_simple)
	_content = VBoxContainer.new()
	_content.custom_minimum_size.x = UiScale.space(MatchPanelLook.COLUMN_WIDTH)
	_content.add_theme_constant_override("separation", UiScale.gap(MatchPanelLook.COLUMN_GAP))
	_simple.add_child(_content)
	_loading_screen = LoadingScreen.new()
	_loading_screen.tabletop_enabled = _launch_arguments().has_flag("--tabletop-loading")
	_canvas.add_child(_loading_screen)
	_loading_screen.hide()


## A manifest that will not load is reported on screen with a way out, instead of a black window.
func _build_menus() -> void:
	var loaded: Dictionary = MenuDataSource.load_all()
	if not bool(loaded["ok"]):
		_menu_error = ", ".join(loaded["errors"] as Array)
		push_error("MENU_DATA_REJECTED %s" % _menu_error)
		return
	_store = SettingsStore.new()
	_store.configure((loaded["settings"] as Dictionary)["by_id"])
	var adopted_ids: Array[String] = []
	var problem: String = _router.configure(
		(loaded["screens"] as Dictionary)["by_id"], _store, MenuCleanSkin.new(), "main",
		adopted_ids, {"setup": MatchSetup, "create_server": MatchSetup, "controls": ControlsScreen})
	if not problem.is_empty():
		_menu_error = problem
		push_error("MENU_ROUTER_REFUSED %s" % problem)
		return
	for id: String in adopted_ids:
		var adopted: String = _router.adopt(id, _screen_body(id))
		if not adopted.is_empty():
			push_error("MENU_ADOPT_REFUSED %s" % adopted)
	# It is not in the manifest because nothing navigates to it. The app opens it for a display change.
	var confirm: String = _router.adopt("graphics_confirm", _build_graphics_confirm())
	if not confirm.is_empty():
		push_error("MENU_ADOPT_REFUSED %s" % confirm)
	_router.intent_requested.connect(_on_menu_intent)
	_router.screen_changed.connect(_on_menu_screen)
	_router.exit_requested.connect(_on_menu_exit)
	_store.changed.connect(_on_setting_changed)
	_seed_store()
	_load_kept_settings()
	_bind_captions()
	_setup.bind()
	_create_server.bind()
	if BrowserPage.is_here():
		_bind_browser()


func _keep_setting(id: String, value: Variant) -> void:
	_store.set_value(id, value)


func _is_unattended_run() -> bool:
	var arguments := _launch_arguments()
	return arguments.has_flag("--smoke-match") or arguments.has_value("--smoke-join") or arguments.float_value("--profile-capture") > 0.0


## A seeded value away from its declared default is this run's own, not the player's.
func _load_kept_settings() -> void:
	if kept_settings_path.is_empty():
		return
	var decided := decided_settings.duplicate()
	if SpawnProvenance.chosen():
		decided.append("match.spawn_kinds")
	var values := _store.values()
	for id: String in values:
		if values[id] != _store.entry(id).default_value:
			decided.append(id)
	_kept = KeptSettings.new(_store, kept_settings_path, decided)


func _bind_browser() -> void:
	if not BrowserPage.player_name().is_empty():
		_store.set_value("player.name", BrowserPage.player_name())
	_browser_join = BrowserJoinScreen.new(func() -> MenuRenderer: return _router.renderer_for("join"),
		_store, BrowserPage.site_match, BrowserPage.is_secure())
	_browser_join.bind()


## An exported build aborts on `--scene` (editor-only), so `server_process.gd` passes a flag
## after `--` and the boot scene loads the server itself.
func _boot_as_server() -> bool:
	var wanted := ServerProcess.boot_scene_for_args(_launch_arguments().all())
	if wanted.is_empty():
		return false
	# Nothing of this app is built, so nothing of it may tick while the swap is pending.
	set_process(false)
	set_physics_process(false)
	set_process_unhandled_input(false)
	print("[boot] %s requested; starting %s instead of the game" % [
		"a dedicated server" if wanted == ServerProcess.SERVER_SCENE else "the server console",
		wanted])
	# A tree cannot change scene inside `_ready`; an unreported failure looks like a refusing server.
	get_tree().call_deferred("change_scene_to_file", wanted)
	_report_failed_boot.call_deferred(wanted)
	return true


## Deferred a second time so it runs after the swap it checks.
func _report_failed_boot(wanted: String) -> void:
	if not is_inside_tree() or get_tree() == null:
		return
	if get_tree().current_scene != null and get_tree().current_scene != self:
		return
	printerr("[boot] FAILED to start %s; this process is running nothing and will open no "
		% wanted + "port. The scene is missing from this build.")

## The store only starts from these values. `config/aiming.cfg` and `config/lean.cfg` remain their owners.
func _seed_store() -> void:
	_store.set_value("gameplay.recoil_strength", recoil_strength)
	_store.set_value("gameplay.recoil_recovery", recoil_recovery)
	_store.set_value("audio.general_volume_db", _general_volume_db)
	_store.set_value("audio.music_volume_db", _music_volume_db)
	_store.set_value("audio.effects_volume_db", _effects_volume_db)
	_store.set_value("gameplay.lean_bend_degrees", lean_bend_degrees)
	_store.set_value("match.frag_limit", int(last_config.get("frag_limit", 20)))
	_store.set_value("match.score_limit", int(last_config.get("score_limit", 10)))
	_store.set_value("match.duel_limit", int(last_config.get("duel_limit", 3)))
	_store.set_value("match.time_limit_seconds", int(last_config.get("time_limit_seconds", 0)))
	_store.set_value("match.bot_count", int(last_config.get("bot_count", 1)))
	_store.set_value("match.bot_difficulty", str(last_config.get("bot_difficulty", "easy")))
	_store.set_value("match.bot_explore", str(last_config.get("bot_explore", "explore")))
	_store.set_value("match.bot_plans", bool(last_config.get("bot_plans", true)))
	_store.set_value("match.sight_cone_degrees", SetupRowValues.configured_cone(last_config))
	_store.set_value("match.loadout_profile", str(last_config.get("loadout_profile",
		EconomyRules.PROFILE_SANDBOX)))
	_store.set_value("match.friendly_fire", bool(last_config.get("friendly_fire", true)))
	_store.set_value("match.br_teamrole", int(last_config.get("br_teamrole", 0)))
	_store.set_value("match.br_respawns", str(last_config.get("br_respawns", WaveRespawns.RESPAWNS_NONE)))
	_store.set_value("match.br_tickets", int(last_config.get("br_tickets", WaveRespawns.DEFAULT_TICKETS)))
	_store.set_value("match.movement_model", str(last_config.get("movement_model",
		MovementMatchRules.default_model())))
	_store.set_value("match.velocity_step_msec", int(last_config.get("velocity_step_msec",
		MovementMatchRules.VELOCITY_STEP_VANILLA_MSEC)))
	_store.set_value("match.gametype", str(last_config.get("gametype",
		MapCatalogue.GAMETYPE_DEATHMATCH)))
	_store.set_value("match.spawn_kinds", SetupRowValues.configured_spawn_kinds(SpawnProvenance.allowed()))
	if not _graphics_baseline.is_empty():
		_seed_graphics_store(_graphics_baseline)


func _on_setting_changed(id: String, value: Variant) -> void:
	match id:
		"audio.general_volume_db":
			_set_general_volume(float(value))
		"audio.music_volume_db":
			_set_music_volume(float(value))
		"audio.effects_volume_db":
			_set_effects_volume(float(value))
		"gameplay.recoil_strength", "gameplay.recoil_recovery":
			if id == "gameplay.recoil_strength":
				recoil_strength = float(value)
			else:
				recoil_recovery = float(value)
			if is_instance_valid(session):
				session.call("set_recoil", recoil_strength, recoil_recovery)
		"gameplay.lean_bend_degrees":
			lean_bend_degrees = float(value)
			LeanSettingsLoader.set_distance_override(lean_distance_units())
		"player.name":
			BrowserPage.remember_name(str(value))
			if is_instance_valid(session):
				session.call("set_player_name", str(value))
		"player.body":
			# A running match dresses the player in it at their next spawn, and its Restart keeps it.
			if is_instance_valid(session):
				session.call("set_player_body", str(value))
		"match.gametype":
			_setup.refresh()
		"match.spawn_kinds":
			SpawnProvenance.restrict_to(SetupRowValues.spawn_kinds_for(str(value)))
			_setup.say_note("")
		"aim.debug_overlay":
			AimDebugViews.set_overlay_shown(bool(value))
		"network.host_port":
			_create_server.say_advertised()
		"network.host_gametype":
			_create_server.refilter_maps()
		"network.host_bot_count", "network.host_slots":
			_create_server.say_note()
		PRESET_ROW:
			# The row written back from what is in force (`_derive_preset`) is not a choice.
			if not _deriving_preset:
				_choose_preset(str(value))
		_:
			if id.begins_with("aim.debug_"):
				AimDebugViews.set_shown(StringName(id.trim_prefix("aim.debug_")), bool(value))
			elif id.begins_with(GRAPHICS_STORE_PREFIX) and IMMEDIATE_GRAPHICS.has(id.trim_prefix(GRAPHICS_STORE_PREFIX)):
				_put_immediate_graphics(id.trim_prefix(GRAPHICS_STORE_PREFIX), value)
			elif id.begins_with(GRAPHICS_STORE_PREFIX) and screen == "graphics":
				_say_graphics_pending()


func _bind_captions() -> void:
	var audio_screen: MenuRenderer = _router.renderer_for("audio")
	if audio_screen == null:
		return
	for id: String in ["audio.general_volume_db", "audio.music_volume_db",
			"audio.effects_volume_db"]:
		audio_screen.set_caption(id, SettingsCaptions.decibel)
	var gameplay: MenuRenderer = _router.renderer_for("gameplay")
	if gameplay == null:
		return
	gameplay.set_caption("gameplay.recoil_strength", SettingsCaptions.recoil)
	gameplay.set_caption("gameplay.recoil_recovery", SettingsCaptions.recovery)
	gameplay.set_caption("gameplay.lean_bend_degrees",
			func(held: Variant) -> String: return SettingsCaptions.lean(held, lean_distance_units))
	var graphics: MenuRenderer = _router.renderer_for("graphics")
	if graphics == null:
		return
	graphics.set_caption(GRAPHICS_STORE_PREFIX + GraphicsSettings.KEY_GUN_AMBIENT_LIGHT, _gun_light_caption)


func _gun_light_caption(held: Variant) -> String:
	var percent: int = int(round(float(held)))
	if percent >= 100:
		return "100%  ·  the gun carries its own light"
	if percent <= 0:
		return "0%  ·  lit by the map, like everything else"
	return "%d%%  ·  and %d%% of the map's own light" % [percent, 100 - percent]


func _screen_body(_id: String) -> Control:
	return null


func _screen_column(title: String, subtitle: String) -> VBoxContainer:
	var column := VBoxContainer.new()
	column.name = "Screen_" + title.to_snake_case()
	column.custom_minimum_size.x = UiScale.space(MatchPanelLook.COLUMN_WIDTH)
	column.add_theme_constant_override("separation", UiScale.gap(MatchPanelLook.COLUMN_GAP))
	var heading := _label(title, MatchPanelLook.TITLE_SIZE)
	heading.name = "ScreenTitle"
	column.add_child(heading)
	if not subtitle.is_empty():
		column.add_child(_label(subtitle, MatchPanelLook.LINE_SIZE))
	return column


func _on_menu_intent(action: StringName) -> void:
	match String(action):
		"start_match":
			_start_from_setup()
		"quit":
			_quit()
		"apply":
			_apply_graphics()
		"defaults":
			_graphics_defaults()
		"join_server":
			_join_server()
		"host_server":
			_create_server.host()
		"copy_address":
			_create_server.copy_address()


func _join_server() -> void:
	var typed := str(_store.value("network.join_address"))
	var parse := _join_parser()
	var target: Dictionary = parse.call(typed)
	if not bool(target["ok"]):
		_say_on("join", str(target["error"]))
		return
	# Remember it before the handoff frees this scene, because a refused address is the one a player most wants back.
	var unwritten := JoinMemory.remember(typed, join_memory_path, parse)
	if unwritten != OK:
		push_warning("[menu] could not remember the join address: %s" % error_string(unwritten))
	_say_on("join", "Connecting to %s:%d..." % [target["address"], target["port"]])
	var trouble := _hand_over(target)
	if not trouble.is_empty():
		_say_on("join", trouble)


func _join_parser() -> Callable:
	return _browser_join.parse if _browser_join != null else JoinTarget.parse


func _wants_hd_look() -> bool:
	return _hd_frontend_ready


## The client returns to this app's scene file when the player leaves.
func _hand_over(target: Dictionary) -> String:
	var hd := _wants_hd_look() and screen in ["join", "create_server"]
	return JoinHandoff.enter(get_tree(), target, str(_store.value("player.name")), scene_file_path, hd)


func _say_on(screen_id: String, words: String) -> void:
	var screen: Object = _router.renderer_for(screen_id)
	if screen != null:
		screen.call("set_row_text", "status", words)


## The store holds a resolution as `1280x720` and antialiasing as an index into `MSAA_VALUES`,
## so a settings file a person edits holds words.
func _graphics_selection() -> Dictionary:
	var size := Vector2i(1280, 720)
	var parts: PackedStringArray = str(_store.value(GRAPHICS_RESOLUTION_ROW)).split("x")
	if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
		size = Vector2i(int(parts[0]), int(parts[1]))
	var msaa_index: int = clampi(int(_store.value(GRAPHICS_STORE_PREFIX + GraphicsSettings.KEY_MSAA)), 0,
		GraphicsSettings.MSAA_VALUES.size() - 1)
	var selected: Dictionary = {
		GraphicsSettings.KEY_WINDOWED_SIZE: size,
		GraphicsSettings.KEY_MSAA: GraphicsSettings.MSAA_VALUES[msaa_index],
	}
	for key: String in GraphicsSettings.TABLE:
		if not selected.has(key):
			selected[key] = type_convert(_store.value(GRAPHICS_STORE_PREFIX + key),
				int((GraphicsSettings.TABLE[key] as Dictionary)["type"]))
	return GraphicsSettings.normalize_settings(selected)


func _seed_graphics_store(settings: Dictionary, keys: Array = []) -> void:
	if keys.is_empty() or keys.has(GraphicsSettings.KEY_WINDOWED_SIZE):
		var size: Vector2i = settings[GraphicsSettings.KEY_WINDOWED_SIZE]
		_store.set_value(GRAPHICS_RESOLUTION_ROW, "%dx%d" % [size.x, size.y])
	for key: String in GraphicsSettings.TABLE:
		if key == GraphicsSettings.KEY_WINDOWED_SIZE or not (keys.is_empty() or keys.has(key)):
			continue
		if key == GraphicsSettings.KEY_MSAA:
			_store.set_value(GRAPHICS_STORE_PREFIX + key,
				maxi(0, GraphicsSettings.MSAA_VALUES.find(int(settings[key]))))
			continue
		_store.set_value(GRAPHICS_STORE_PREFIX + key,
			type_convert(settings[key], int((GraphicsSettings.TABLE[key] as Dictionary)["type"])))
	_derive_preset()


## A display mode a monitor cannot show must be reversible, so a fullscreen or window-size
## change is previewed and kept only if confirmed within fifteen seconds.
func _apply_graphics() -> void:
	if screen != "graphics":
		return
	var selected := _graphics_selection()
	if _needs_display_confirmation(selected):
		GraphicsSettings.begin_preview(selected)
		_seconds_remaining = 15
		_preview_tick_text()
		_router.open("graphics_confirm")
		_preview_timer.start()
		return
	_save_graphics(selected)


func _needs_display_confirmation(selected: Dictionary) -> bool:
	if _graphics_baseline.is_empty() or BrowserPage.is_here():
		return false
	return (selected[GraphicsSettings.KEY_FULLSCREEN] != _graphics_baseline[GraphicsSettings.KEY_FULLSCREEN]
		or (not bool(selected[GraphicsSettings.KEY_FULLSCREEN])
			and selected[GraphicsSettings.KEY_WINDOWED_SIZE] != _graphics_baseline[GraphicsSettings.KEY_WINDOWED_SIZE]))


func _save_graphics(selected: Dictionary) -> void:
	var error := GraphicsSettings.save_settings(selected, graphics_config_path)
	if error != OK:
		_say_on_graphics("Could not save graphics settings: %s" % error_string(error))
		return
	GraphicsSettings.apply_now(selected)
	BrowserPage.set_full_screen(bool(selected[GraphicsSettings.KEY_FULLSCREEN]))
	_graphics_in_force(selected)
	_say_on_graphics("Graphics settings saved.")


func _graphics_in_force(settings: Dictionary, live: Dictionary = {}) -> void:
	var overlay: bool = bool(settings[GraphicsSettings.KEY_SHOW_PERFORMANCE_OVERLAY])
	# Only when it moved: the debug panel or `--profile` may show the overlay for this run alone.
	if overlay != _graphics_baseline.get(GraphicsSettings.KEY_SHOW_PERFORMANCE_OVERLAY):
		_performance.set_enabled(overlay)
	_graphics_baseline = settings
	get_tree().call_group(GraphicsSettings.LIVE_GROUP, &"apply_live_graphics", settings if live.is_empty() else live)
	_set_collision_debug(bool(settings[GraphicsSettings.KEY_SHOW_COLLISION_DEBUG]))
	_derive_preset()


## Built on the baseline, never on the Graphics rows, so a Graphics change not yet applied
## stays pending. A failed save puts the row back.
func _put_immediate_graphics(key: String, value: Variant) -> void:
	var settings := GraphicsSettings.normalize_settings(_graphics_baseline)
	var held: Variant = settings[key]
	var wanted: Variant = type_convert(value, int((GraphicsSettings.TABLE[key] as Dictionary)["type"]))
	if held == wanted:
		return
	settings[key] = wanted
	settings = GraphicsSettings.normalize_settings(settings)
	var error := GraphicsSettings.save_settings(settings, graphics_config_path)
	if error != OK:
		push_warning("Could not save graphics setting %s: %s" % [key, error_string(error)])
		_store.set_value(GRAPHICS_STORE_PREFIX + key, held)
		return
	_graphics_in_force(settings, {key: settings[key]})


## Graphics' Apply with the preset's own values only, built on the baseline, so other pending
## Graphics rows keep their changes.
func _choose_preset(preset: String) -> void:
	var in_force := GraphicsSettings.normalize_settings(_graphics_baseline)
	var wanted: Dictionary = Presets.values(preset)
	if wanted.is_empty():
		_derive_preset()
		return
	var settings := GraphicsSettings.normalize_settings(Presets.applied(in_force, preset))
	var moved: Dictionary = {}
	for key: String in wanted:
		if settings[key] != in_force[key]:
			moved[key] = settings[key]
	if moved.is_empty():
		_derive_preset()
		return
	var error := GraphicsSettings.save_settings(settings, graphics_config_path)
	if error != OK:
		push_warning("Could not save the %s settings: %s" % [preset, error_string(error)])
		_derive_preset()
		return
	_graphics_in_force(settings, moved)
	_seed_graphics_store(settings, wanted.keys())


func _derive_preset() -> void:
	if _store == null or not _store.has(PRESET_ROW):
		return
	_deriving_preset = true
	_store.set_value(PRESET_ROW, Presets.matching(GraphicsSettings.normalize_settings(_graphics_baseline)))
	_deriving_preset = false


## Resets this page's rows only. Resetting `IMMEDIATE_GRAPHICS` here would put them in force behind
## a page that says "Press Apply".
func _graphics_defaults() -> void:
	if screen != "graphics":
		return
	var defaults := GraphicsSettings.default_settings()
	var in_force := GraphicsSettings.normalize_settings(_graphics_baseline)
	for key: String in IMMEDIATE_GRAPHICS:
		defaults[key] = in_force[key]
	_seed_graphics_store(defaults)
	_say_on_graphics("Defaults loaded. Press Apply to keep them.")


func _keep_graphics() -> void:
	_preview_timer.stop()
	var error := GraphicsSettings.keep_preview(graphics_config_path)
	if error == OK:
		_graphics_in_force(_graphics_selection())
		_router.back()
		_say_on_graphics("Graphics settings saved.")
		return
	# A failed save must not leave the display in a mode nothing on disk agrees with.
	GraphicsSettings.revert_preview()
	_seed_graphics_store(_graphics_baseline)
	_router.back()
	_say_on_graphics("Could not save graphics settings: %s" % error_string(error))


func _revert_graphics() -> void:
	_preview_timer.stop()
	GraphicsSettings.revert_preview()
	_seed_graphics_store(_graphics_baseline)
	if _router.current_screen() == "graphics_confirm":
		_router.back()
	_say_on_graphics("Display change reverted.")


func _preview_tick() -> void:
	_seconds_remaining -= 1
	if _seconds_remaining <= 0:
		_revert_graphics()
		return
	_preview_tick_text()


func _preview_tick_text() -> void:
	if is_instance_valid(_preview_label):
		_preview_label.text = ("Keep these display settings? Reverting in %d seconds."
			% _seconds_remaining)


func graphics_pending() -> bool:
	if _graphics_baseline.is_empty():
		return false
	return _graphics_selection() != GraphicsSettings.normalize_settings(_graphics_baseline)


func _say_graphics_pending() -> void:
	var idle := GRAPHICS_NOTE_IN_PAGE if BrowserPage.is_here() else GRAPHICS_NOTE
	_say_on_graphics(GRAPHICS_PENDING_NOTE if graphics_pending() else idle)


func _say_on_graphics(text: String) -> void:
	var graphics: MenuRenderer = _router.renderer_for("graphics")
	if graphics != null:
		graphics.set_row_text("preview_note", text)


## Over a paused match (settings opened from its Esc menu) the match's music goes on.
func _on_menu_screen(screen_id: String) -> void:
	screen = screen_id
	_refresh_screen(screen_id)
	_enter_menus()
	if is_instance_valid(_music) and not _router.in_detour():
		_music.play_menu()


func _refresh_screen(screen_id: String) -> void:
	if screen_id == "setup":
		_setup.refresh()
		return
	if screen_id == "create_server":
		_create_server.refresh()
		return
	if screen_id == "join":
		_refresh_join()
		return
	if screen_id == "graphics":
		if BrowserPage.is_here():
			_adopt_page_screen()
		_say_graphics_pending()
		return
	if screen_id != "gameplay":
		return
	# The store signals no unmoved value, so this cannot loop back through `_on_setting_changed`.
	for id: StringName in AimDebugViews.IDS:
		_store.set_value("aim.debug_" + String(id), AimDebugViews.shown(id))
	_store.set_value("aim.debug_overlay", AimDebugViews.overlay_shown())


## The player also leaves full screen with the browser's own keys, which nothing here hears.
func _adopt_page_screen() -> void:
	_graphics_baseline[GraphicsSettings.KEY_FULLSCREEN] = BrowserPage.is_full_screen()
	_store.set_value(GRAPHICS_STORE_PREFIX + GraphicsSettings.KEY_FULLSCREEN, BrowserPage.is_full_screen())


## Fills only an empty box, so a file never corrects what a player typed.
func _refresh_join() -> void:
	if _browser_join != null:
		_browser_join.refresh(JoinMemory.last_address(join_memory_path, _join_parser()))
		return
	if not str(_store.value("network.join_address")).strip_edges().is_empty():
		return
	var remembered := JoinMemory.last_address(join_memory_path)
	if not remembered.is_empty():
		_store.set_value("network.join_address", remembered)


## Keep the ordinary router as the navigation stack and the asset-free fallback.
func _setup_hd_home() -> void:
	if not _menu_error.is_empty() or DisplayServer.get_name() == "headless" or _launch_arguments().has_flag("--text-menu"):
		return
	_hd_pages = HDMenuPages.new()
	_canvas.add_child(_hd_pages)
	_canvas.move_child(_hd_pages, _menu.get_index())
	_hd_home = HDMenuHome.new()
	_hd_home.original_only = BrowserPage.is_here() and not HDMenuAssets.from_page()
	_canvas.add_child(_hd_home)
	_canvas.move_child(_hd_home, _menu.get_index() + 1)
	_hd_home.page_requested.connect(_go)
	_hd_home.art_verified.connect(_hd_pages.prepare)
	_hd_home.fell_back.connect(BrowserPage.note.bind("The HD menu cannot be shown here, so you get the normal menu."))
	_menu.visibility_changed.connect(_on_menu_visibility)
	_sync_hd_home()


func _on_menu_visibility() -> void:
	# Both the original menu and a match take exclusive ownership of the window.
	if not _menu.visible and is_instance_valid(_hd_home):
		_hd_pages.discard()
		_hd_home.discard()


func _sync_hd_home() -> void:
	if not is_instance_valid(_hd_home):
		return
	var frontend := session == null and _menu.visible and not _router.in_detour()
	if not frontend or screen == "main":
		_hd_pages.cover()
	if frontend and screen == "main" and _hd_home.present():
		_hd_frontend_ready = not _hd_home.original_only
		_hd_pages.original_only = _hd_home.original_only
		_router.frame_for("main").hide()
		_backdrop.hide()
	else:
		_hd_home.cover()
		if frontend and screen != "main" and _hd_home.has_art():
			_hd_pages.present(_router, screen, _hd_home.classic)


func _enter_menus() -> void:
	if is_instance_valid(match_hud):
		match_hud.set_playing(false)
	if is_instance_valid(_loading_screen):
		_loading_screen.hide()
	_menu.show()
	if is_instance_valid(_simple):
		_simple.hide()
	if is_instance_valid(_router):
		_router.show()
	_backdrop.show()
	_backdrop.color = Color("201b16") if session == null else MenuLook.scrim()
	MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
	_sync_hd_home()


func visible_menu_body() -> Control:
	if is_instance_valid(_simple) and _simple.visible:
		return _simple
	if not is_instance_valid(_router):
		return null
	return _router.body_for(_router.current_screen())


func _label(value: String, font_size: int = 20, centered: bool = false) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", UiScale.font(font_size))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if centered:
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return label


func _button(value: String, action: Callable, button_name: String) -> Button:
	var button := Button.new()
	button.name = button_name
	button.text = value
	button.custom_minimum_size.y = UiScale.space(MatchPanelLook.ROW_HEIGHT)
	button.pressed.connect(action)
	return button


func _clear_menu(title: String, subtitle: String) -> void:
	if is_instance_valid(_hd_pages):
		_hd_pages.cover()
	if is_instance_valid(match_hud):
		match_hud.set_playing(false)
	if is_instance_valid(_loading_screen):
		_loading_screen.hide()
	_content.add_theme_constant_override("separation", UiScale.gap(MatchPanelLook.COLUMN_GAP))
	for child: Node in _content.get_children():
		_content.remove_child(child)
		child.queue_free()
	var head := _label(title, MatchPanelLook.TITLE_SIZE)
	var line := _label(subtitle, MatchPanelLook.LINE_SIZE)
	MatchPanelLook.dress_head(head, line)
	_content.add_child(head)
	_content.add_child(line)
	_menu.show()
	_simple.show()
	_router.hide()
	_backdrop.show()
	_backdrop.color = Color("201b16") if session == null else MenuLook.scrim()
	MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)


## `reset()` pops the stack rather than pushing, so no trail of screens is left behind Esc.
func show_main_menu() -> void:
	_dispose_session()
	if _menu_error.is_empty():
		_router.reset()
	else:
		_show_menu_error()
	_enter_menus()
	if is_instance_valid(_music):
		_music.play_menu()


func _show_menu_error() -> void:
	screen = "main"
	_clear_menu("Menus unavailable", "The menu data could not be loaded.")
	var fault := _label(_menu_error, 16)
	MenuLook.set_tone(fault, MenuLook.WARNING_LABEL)
	_content.add_child(fault)
	_content.add_child(_button("Quit game", _quit, "QuitButton"))


func show_setup() -> void:
	_go("setup")


## The router refuses to re-open the screen showing, so it is refreshed instead.
func _go(screen_id: String) -> void:
	if _router.current_screen() == screen_id:
		_refresh_screen(screen_id)
		return
	_router.open(screen_id)


func show_graphics() -> void:
	_go("graphics")


func _build_graphics_confirm() -> Control:
	var column := _screen_column("Display changed", "")
	_preview_label = _label("", 20)
	MenuLook.set_tone(_preview_label, MenuLook.MUTED_LABEL)
	column.add_child(_preview_label)
	var keep := _button("Keep these settings", _keep_graphics, "KeepGraphicsButton")
	var revert := _button("Put it back", _revert_graphics, "RevertGraphicsButton")
	for button: Button in [keep, revert]:
		MenuLook.menu_row(button, button == keep)
		column.add_child(button)
	_preview_timer = Timer.new()
	_preview_timer.name = "GraphicsPreviewTimer"
	_preview_timer.wait_time = 1.0
	_preview_timer.timeout.connect(_preview_tick)
	column.add_child(_preview_timer)
	return column

func show_gameplay() -> void:
	_go("gameplay")


## Eye travel in source units, as the match configuration and `config/lean.cfg` hold it.
func lean_distance_units(degrees: float = lean_bend_degrees) -> float:
	return LeanRules.distance_for_bend(degrees, LeanSettingsLoader.shared(), _lean_profile)


func show_audio() -> void:
	_go("audio")


func _set_music_volume(value: float) -> void:
	_music_volume_db = value
	if is_instance_valid(_music):
		_music.set_volume_offset(_music_volume_db - _effects_volume_db)


func _set_general_volume(value: float) -> void:
	_general_volume_db = value
	_apply_master_volume()


func _set_effects_volume(value: float) -> void:
	_effects_volume_db = value
	_apply_master_volume()
	if is_instance_valid(_music):
		_music.set_volume_offset(_music_volume_db - _effects_volume_db)


func _apply_master_volume() -> void:
	var master_bus := AudioServer.get_bus_index("Master")
	if master_bus >= 0:
		AudioServer.set_bus_volume_db(master_bus, _general_volume_db + _effects_volume_db)


func _setup_config() -> Dictionary:
	return {
		"frag_limit": int(_store.value("match.frag_limit")),
		"score_limit": int(_store.value("match.score_limit")),
		"duel_limit": int(_store.value("match.duel_limit")),
		"time_limit_seconds": int(_store.value("match.time_limit_seconds")),
		"bot_difficulty": str(_store.value("match.bot_difficulty")),
		"bot_explore": str(_store.value("match.bot_explore")),
		"bot_plans": bool(_store.value("match.bot_plans")),
		"bot_count": int(_store.value("match.bot_count")),
		"fixture": _setup.chosen_map(),
		"gametype": str(_store.value("match.gametype")),
		"loadout_profile": str(_store.value("match.loadout_profile")),
		"friendly_fire": bool(_store.value("match.friendly_fire")),
		"br_teamrole": int(_store.value("match.br_teamrole")),
		"br_respawns": str(_store.value("match.br_respawns")),
		"br_tickets": int(_store.value("match.br_tickets")),
		"movement_model": str(_store.value("match.movement_model")),
		"velocity_step_msec": int(_store.value("match.velocity_step_msec")),
		# The interval has no row, because the setup screen must not scroll.
		"br_wave_seconds": int(last_config.get("br_wave_seconds", WaveRespawns.DEFAULT_WAVE_SECONDS)),
		"player_name": str(_store.value("player.name")),
		"player_body": str(_store.value("player.body")),
		"sight_cone_degrees": float(_store.value("match.sight_cone_degrees")),
		"recoil_strength": recoil_strength,
		"recoil_recovery": recoil_recovery,
		"lean_distance_units": lean_distance_units(),
		# For the admin's Add bot; a caller that omits it gets exactly `bot_count + 1` participants.
		"spare_bot_slots": true,
	}


func _start_from_setup() -> void:
	if _setup.has_no_map():
		_setup.say_note("")
		return
	var error := start_match(_setup_config())
	if not error.is_empty():
		_setup.say_note("Unable to start: %s" % error)


func start_match(config: Dictionary) -> String:
	var error: String = MatchConfigBuilder.app_start_refusal(config, func() -> MapCatalogue: return MapCatalogueSource.shared())
	if not error.is_empty():
		return error
	var defaults: Dictionary = MatchConfigBuilder.app_start_defaults()
	var count: int = config.get("bot_count", defaults["bot_count"])
	var fixture_value: String = config.get("fixture", defaults["fixture"])
	var mode_value: String = config.get("gametype", defaults["gametype"])
	_match_starts += 1
	var chosen: MapCatalogue.Entry = MapCatalogueSource.shared().entry(fixture_value)
	if chosen != null and not MapSupply.is_here(chosen.id):
		_start_once_fetched(config, chosen.id)
		return ""
	_asked_gametype = mode_value if not mode_value.is_empty() \
		else MapCatalogue.GAMETYPE_DEATHMATCH
	var next: Node3D = MultiMenuSession.new()
	# A watched match degrades rather than run slower than real time; headless keeps one rate.
	next.adaptive_thinking = DisplayServer.get_name() != "headless"
	# These three start from the graphics in force; a later save reaches the match through the live group.
	next.interpolate_bodies = bool(GraphicsSettings.normalize_settings(_graphics_baseline)[GraphicsSettings.KEY_SMOOTH_OTHER_PLAYERS])
	next.bot_think_offthread = bool(GraphicsSettings.normalize_settings(_graphics_baseline)[GraphicsSettings.KEY_BOT_THINK_OFFTHREAD])
	next.human_aim_mode = StartingAimMode.of(_graphics_baseline)
	error = MatchConfigBuilder.app_late_refusal(config)
	if not error.is_empty():
		return error
	var session_config: Dictionary = config.duplicate(true)
	session_config.bot_difficulty = config.get("bot_difficulty", defaults["bot_difficulty"])
	session_config.sight_cone_degrees = float(config.get("sight_cone_degrees", defaults["sight_cone_degrees"]))
	session_config.bot_count = count
	session_config.fixture = fixture_value
	session_config.loadout_profile = config.get("loadout_profile", defaults["loadout_profile"])
	session_config.gametype = mode_value
	# A Restart, a rematch or a suite gets what the settings hold now.
	if not session_config.has("player_name"):
		session_config.player_name = str(_store.value("player.name")) if _store != null else ""
	if not session_config.has("player_body"):
		session_config.player_body = str(_store.value("player.body")) if _store != null else ""
	if not session_config.has("recoil_strength"):
		session_config.recoil_strength = recoil_strength
	if not session_config.has("recoil_recovery"):
		session_config.recoil_recovery = recoil_recovery
	# "Too few starts" is measured against the roster played, not the build's maximum.
	SpawnProvenance.require_seats(count + 1)
	error = next.call("configure", session_config)
	if not error.is_empty():
		next.free()
		return error
	_dispose_session()
	session = next
	session.name = "LocalMatchSession"
	screen = "loading"
	_clear_menu("Loading match", "Preparing the arena and %d opponent%s…" % [count, "" if count == 1 else "s"])
	_show_loading_screen(str(fixture_value), config)
	session.connect("load_progress", _loading_screen.set_progress)
	session.connect("session_ready", _on_session_ready.bind(session))
	session.connect("reconfigure_requested", _on_reconfigure_requested)
	# Decided before anything loads: the handle adds its host inside the add_child below, and
	# `_hand_raytraced_bake` hears that before the host's `_ready` configures the presenter.
	match_lighting = lighting_for_match(fixture_value)
	print("LIGHTING %s for %s: %s" % [str(match_lighting["lighting"]), fixture_value, str(match_lighting["why"])])
	if str(match_lighting["lighting"]) == "raytraced":
		session.child_entered_tree.connect(_hand_raytraced_bake.bind(session))
	session.child_entered_tree.connect(_hand_graphics_in_force.bind(session))
	add_child(session)
	return ""


func _start_once_fetched(config: Dictionary, map_id: String) -> void:
	_dispose_session()
	screen = "loading"
	_clear_menu("Loading match", "")
	_show_loading_screen(map_id, config)
	var mine: int = _match_starts
	var error: String = await MapSupply.fetch(map_id)
	var left_or_superseded: bool = screen != "loading" or mine != _match_starts
	if left_or_superseded:
		return
	if error.is_empty():
		error = start_match(config)
	if not error.is_empty():
		show_setup()
		_setup.say_note("Unable to start: %s" % error)


## Hands the host the graphics in force before its `_ready` builds the presenter; otherwise the
## presenter reads the saved file itself, which is not this app's under a suite.
func _hand_graphics_in_force(node: Node, handle: Node) -> void:
	if not is_instance_valid(handle) or node != handle.get("host") or _graphics_baseline.is_empty():
		return
	# A suite's choice, set earlier on SceneTree.node_added, is left as it is.
	var chosen: Variant = node.get("presenter_graphics")
	if chosen is Dictionary and not (chosen as Dictionary).is_empty():
		return
	node.set("presenter_graphics", GraphicsSettings.normalize_settings(_graphics_baseline))


func _show_loading_screen(fixture: String, config: Dictionary) -> void:
	_menu.hide()
	var rules: Array[String] = LoadingRuleLines.lines(fixture, config)
	var item: MapCatalogue.Entry = MapCatalogueSource.shared().entry(fixture)
	_loading_screen.refreshed = _wants_hd_look() and not _loading_screen.tabletop_enabled
	_loading_screen.map_author = item.author if item != null else ""
	if item == null:
		_loading_screen.configure(fixture, fixture, rules)
	else:
		_loading_screen.configure(item.id, item.label(), rules, item.levelshot_path)
	_loading_screen.show()


func _on_session_ready(error: String, ready_session: Node3D) -> void:
	# Logged, because a dropped end of load would otherwise leave the loading screen up with no trace.
	if ready_session != session or screen != "loading":
		print("SESSION_READY ignored: same_session=%s screen=%s" % [ready_session == session, screen])
		return
	print("SESSION_READY %s" % ("ok" if error.is_empty() else error))
	if not error.is_empty():
		_dispose_session()
		show_setup()
		_setup.say_note("Unable to start: %s" % error)
		return
	var lacking: Array[String] = match_hud.configure(session.call("match_source"), {"input_blocked": _debug_panel_open, "admin_source": session})
	if not lacking.is_empty():
		_dispose_session()
		show_setup()
		_setup.say_note("Unable to start: the match is not a match source (%s)" % ", ".join(lacking))
		return
	# Bank Robbery's escape arrow (`CG_DrawEscapeIndicators`); the arena is the host's.
	var match_host: Variant = session.get("host")
	match_hud.set_escape_arena((match_host as Object).get("arena") as Object if match_host is Object else null)
	# The host builds no HUD for the human; it needs this one to say whom a spectator follows.
	if match_host is Object:
		(match_host as Object).set("hud", match_hud)
	_begin_rt_lightmaps()
	_enter_match()
	_report_rt_sun_shadows()


func _enter_match() -> void:
	GraphicsSettings.apply_antialiasing(int(GraphicsSettings.load_settings().msaa))
	var configured: Dictionary = session.call("get_match_snapshot")
	var default_fixture: String = MapCatalogueSource.shared().default_id()
	last_config = RematchConfig.from_snapshot(configured, _asked_gametype, default_fixture, MovementMatchRules.default_model())
	screen = "playing"
	print("MATCH_ENTERED %s" % str(last_config.get("fixture", "")))
	_menu.hide()
	_loading_screen.hide()
	_backdrop.hide()
	# Unpaused at once; the host's tick cap bounds the catch-up of this slow frame.
	session.call("pause_match", false)
	if is_instance_valid(_music):
		var played: String = str(last_config.get("fixture", ""))
		_music.play_fixture_match(played, PrivateMusicAudio.intro_index_for(played))
	_feed_match_hud()
	_build_collision_debug()
	match_hud.set_playing(true)


func _read_rt_lightmaps() -> String:
	return RaytracedBakeLocator.rt_lightmaps_from(_launch_arguments().all(), DevSwitches.text(DevSwitches.RT_LIGHTMAPS))


func _launch_arguments() -> LaunchArguments:
	if _launch == null:
		_launch = LaunchArguments.new(OS.get_cmdline_user_args())
	return _launch


func lighting_for_match(fixture: String) -> Dictionary:
	return RaytracedBakeLocator.lighting_for_match(fixture,
		str(GraphicsSettings.normalize_settings(_graphics_baseline)[GraphicsSettings.KEY_LIGHTING]), rt_lightmaps_dir)


func raytraced_bake_for(map_id: String) -> Dictionary:
	return RaytracedBakeLocator.raytraced_bake_for(map_id, rt_lightmaps_dir)


static func rt_sun_split_from(dir: String) -> Dictionary:
	return RaytracedBakeLocator.rt_sun_split_from(dir)


## Runs before the host's `_ready`, so before the presenter gathers the map's pages.
func _hand_raytraced_bake(node: Node, handle: Node) -> void:
	if not is_instance_valid(handle) or node != handle.get("host"):
		return
	var split: Dictionary = match_lighting.get("split", {})
	if not bool(split.get("ok", false)):
		var why: String = "the raytraced bake has no sun split of its own (%s), and one fitted to the map's original pages would be wrong under it" % str(split.get("reason", ""))
		node.set("live_shadows_withheld", why)
		print("RT_LIGHTMAPS sun_split none: live shadows, if chosen, are withheld and the blob is drawn: %s" % why)
		return
	var options: Dictionary = (node.get("sun_shadow_options") as Dictionary).duplicate() if node.get("sun_shadow_options") is Dictionary else {}
	options["cache_dir"] = str(split["cache_dir"])
	node.set("sun_shadow_options", options)
	print("RT_LIGHTMAPS sun_split=%s cache_dir=%s key=%s (a live load whose key differs builds into that directory and prunes the bake's file there: accepted)" % [
		str(split["file"]), str(split["cache_dir"]), str(split["key"]).substr(0, 12)])


## Must run after the presenter is configured, once the live shadow node has the original pages.
func _begin_rt_lightmaps() -> Node:
	if str(match_lighting.get("lighting", "")) != "raytraced" or not is_instance_valid(session):
		return null
	var world: Variant = session.get("host")
	if not (world is Node3D):
		return null
	var arena: Variant = (world as Node3D).get("arena")
	var dir: String = str(match_lighting["dir"])
	var node: Node = MapLightmapPages.new()
	node.name = "LightmapPages"
	(world as Node3D).add_child(node)
	var status: Dictionary = node.call("begin", arena as RefCounted if arena is RefCounted else null, {"dir": dir})
	print("RT_LIGHTMAPS state=%s dir=%s pages=%d source=%s applied=%d error=%s" % [str(status["state"]), dir,
		int(status["pages"]), str(status["source"]), int(status["applied"]), str(status["error"])])
	if str(status["state"]) != MapLightmapPages.STATE_READY:
		print("LIGHTING original for %s: the raytraced bake was not applied (%s: %s)" % [str(match_lighting.get("map", "")),
			str(status["state"]), str(status["error"])])
	return node


func _report_rt_sun_shadows() -> void:
	if str(match_lighting.get("lighting", "")) != "raytraced" or not is_instance_valid(session):
		return
	var world: Variant = session.get("host")
	var presenter: Variant = (world as Node3D).get("presenter") if world is Node3D else null
	var node: Variant = (presenter as Node).call("sun_shadows") if presenter is Node and is_instance_valid(presenter as Node) else null
	if not (node is Node):
		print("RT_LIGHTMAPS sun_shadows none")
		return
	var status: Dictionary = (node as Node).call("status")
	var notes: Dictionary = status.get("notes", {}) if status.get("notes") is Dictionary else {}
	var live_key: String = str(status.get("key", ""))
	var bake_key: String = str((match_lighting.get("split", {}) as Dictionary).get("key", ""))
	print("RT_LIGHTMAPS sun_shadows state=%s source=%s key=%s bake_key=%s same_key=%s path=%s rejected=%s" % [str(status.get("state", "")),
		str(status.get("source", "")), live_key.substr(0, 12), bake_key.substr(0, 12), str(not bake_key.is_empty() and live_key == bake_key),
		str(status.get("path", "")), str(notes.get("cache_rejected", ""))])


## Always built, so the debug panel's row works mid-match; inert until switched on.
func _build_collision_debug() -> void:
	_collision_debug = null
	if not is_instance_valid(session):
		return
	var world: Node = session.get("host")
	if not world is Node3D:
		return
	var view: Node3D = CollisionDebugView.new()
	view.set("own_keys", false)
	(world as Node3D).add_child(view)
	view.call("configure", world as Node3D, _local_player_body())
	view.set("player_source", Callable(self, "_local_player_body"))
	_collision_debug = view
	if _collision_debug_wanted:
		view.call("set_enabled", true)


func _local_player_body() -> CollisionObject3D:
	if not is_instance_valid(session):
		return null
	var host: Variant = session.get("host")
	if not host is Node:
		return null
	var running: Variant = (host as Node).get("session")
	if not running is Node:
		return null
	var actors: Variant = (running as Node).get("actors")
	if not actors is Dictionary:
		return null
	return (actors as Dictionary).get(str((running as Node).get("human_id"))) as CollisionObject3D


func _set_collision_debug(enabled: bool) -> void:
	_collision_debug_wanted = enabled
	if is_instance_valid(_collision_debug):
		_collision_debug.call("set_enabled", enabled)


func _build_debug_panel() -> void:
	debug_panel = DebugPanel.new()
	_canvas.add_child(debug_panel)
	debug_panel.toggled.connect(_on_debug_panel_toggled)
	debug_panel.add_toggle(&"performance_overlay", "Performance overlay",
		func() -> bool: return bool(_performance.enabled),
		func(on: bool) -> void: _performance.call("set_enabled", on))
	debug_panel.add_cycle(&"performance_detail", "Performance detail",
		func() -> String: return str(_performance.call("detail_name")),
		func() -> void: _performance.call("cycle_detail"),
		func() -> String: return "" if bool(_performance.enabled) else "overlay off")
	debug_panel.add_action(&"performance_report", "Performance report", "Write report", _write_performance_report,
		_performance_report_unavailable)
	DebugPanelRows.add_bot_label_row(debug_panel, _bot_labels)
	debug_panel.add_toggle(&"collision_shapes", "Collision shapes",
		func() -> bool: return is_instance_valid(_collision_debug) and bool(_collision_debug.call("is_enabled")),
		_set_collision_debug,
		func() -> String: return "" if is_instance_valid(_collision_debug) else DebugPanelRows.NO_MATCH)
	debug_panel.add_cycle(&"collision_filter", "Collision shapes shown",
		func() -> String: return str(_collision_debug.call("shown_category")),
		_cycle_collision_filter,
		func() -> String: return "" if is_instance_valid(_collision_debug) else DebugPanelRows.NO_MATCH)
	DebugPanelRows.add_aim_rows(debug_panel, _aim_body)

func _debug_panel_open() -> bool:
	return is_instance_valid(debug_panel) and debug_panel.is_open()


## Pauses a match in play, so nothing done at the panel moves or fires. The mouse is the panel's.
func _on_debug_panel_toggled(open: bool) -> void:
	if open:
		_debug_paused_match = screen == "playing" and is_instance_valid(session)
		if _debug_paused_match:
			session.call("pause_match", true)
			screen = "paused"
		return
	if _debug_paused_match and screen == "paused" and is_instance_valid(session):
		resume_game()
	_debug_paused_match = false


func _match_host() -> Node:
	if not is_instance_valid(session):
		return null
	var host: Variant = session.get("host")
	return host as Node if host is Node and is_instance_valid(host) else null


func _bot_labels() -> Node:
	var host: Node = _match_host()
	if host == null:
		return null
	var labels: Variant = host.get("bot_labels")
	return labels as Node if labels is Node and is_instance_valid(labels) else null


func _aim_body() -> Node:
	var host: Node = _match_host()
	if host == null:
		return null
	var running: Variant = host.get("session")
	if not running is Node or not (running as Node).has_method("view_owner_id"):
		return null
	var actors: Variant = (running as Node).get("actors")
	if not actors is Dictionary:
		return null
	var body: Variant = (actors as Dictionary).get(str((running as Node).call("view_owner_id")))
	return body as Node if body is Node and is_instance_valid(body) and (body as Node).has_method("set_aim_visuals_visible") else null


func _cycle_collision_filter() -> void:
	if not bool(_collision_debug.call("is_enabled")):
		_set_collision_debug(true)
	_collision_debug.call("cycle")


func _performance_report_unavailable() -> String:
	if not bool(_performance.enabled):
		return "overlay off"
	return "needs breakdown" if int(_performance.call("detail")) == PerformanceOverlay.Detail.SUMMARY else ""


func _write_performance_report() -> String:
	var path: String = str(_performance.call("write_report"))
	if BrowserPage.download(path):
		return "Report downloaded as %s" % path.get_file()
	return "Report written to %s" % path if not path.is_empty() else "The report could not be written"


func _feed_match_hud() -> void:
	match_hud.set_aim_mode(str(session.call("aim_mode")))
	var warning: String = str(session.call("presentation_warning"))
	if warning != _fed_asset_warning or not match_hud.is_playing():
		_fed_asset_warning = warning
		match_hud.set_asset_warning(warning)


func _physics_process(_delta: float) -> void:
	# A parent ticks before its descendants, so the crosshair follows on the same tick.
	if screen == "playing" and is_instance_valid(session) and match_hud.is_playing():
		_feed_match_hud()


func _on_results_shown() -> void:
	screen = "results"
	if is_instance_valid(_music):
		_music.stop()


func pause_game() -> void:
	if screen != "playing" or not is_instance_valid(session):
		return
	match_hud.set_playing(false)
	session.call("pause_match", true)
	_show_pause_menu(MatchEscMenu.RESUME_NODE)


func _show_pause_menu(focus_row: String) -> void:
	screen = "paused"
	var spec := MatchEscMenu.Spec.new(MatchEscMenu.LOCAL_WORDS)
	_clear_menu(str(spec.words.title), str(spec.words.subtitle))
	spec.resume = resume_game
	spec.settings = _open_settings_over_match
	# Not while the player drives a bot, because the row would end the bot's life, not their own.
	if match_hud.owner_alive() and not match_hud.owner_driving():
		spec.suicide = _suicide
	# `ui/ingame_join.menu`'s Join and Auto TEAM; disabled while the five-second clock runs.
	spec.team_rows = match_hud.team_switch_rows()
	spec.switch_team = _switch_team
	if match_hud.admin_available():
		spec.admin = _open_admin_panel
	spec.restart = _rematch
	spec.leave = show_main_menu
	MatchEscMenu.fill(_content, spec, _button)
	MatchEscMenu.focus(_content, focus_row)


## Settings here are a detour. Back or Esc from any page ends at `_on_menu_exit`, which brings the pause menu back.
func _open_settings_over_match() -> void:
	if screen != "paused" or not is_instance_valid(session) or not _menu_error.is_empty():
		return
	var pages: Array[String] = _router.family(SETTINGS_FAMILY)
	if not pages.is_empty():
		_router.begin_detour(pages[0])


## `back` with nothing to go back to: nothing at the main menu, the pause menu from a detour.
func _on_menu_exit() -> void:
	if not _router.in_detour():
		return
	_router.end_detour()
	if is_instance_valid(session):
		_show_pause_menu(MatchEscMenu.SETTINGS_NODE)


func resume_game() -> void:
	if screen != "paused" or not is_instance_valid(session):
		return
	screen = "playing"
	_menu.hide()
	_backdrop.hide()
	session.call("pause_match", false)
	_feed_match_hud()
	match_hud.set_playing(true)


func _open_admin_panel() -> void:
	if screen == "paused" and is_instance_valid(session):
		match_hud.open_admin_panel()


## `screen` reads "paused" meanwhile, so the focus-loss pause cannot put the menu over the panel.
func _on_admin_panel_toggled(open: bool) -> void:
	if not is_instance_valid(session) or screen not in ["playing", "paused"]:
		return
	if open:
		_admin_from_menu = screen == "paused"
		if screen == "playing":
			session.call("pause_match", true)
			screen = "paused"
		_menu.hide()
		_backdrop.hide()
		return
	if screen != "paused":
		return
	if _admin_from_menu:
		screen = "playing"
		pause_game()
	else:
		resume_game()


## What the admin set by hand travels as the old session's seat plan into the new session.
func _rematch() -> void:
	var carry: Dictionary = {}
	if is_instance_valid(session) and session.has_method("next_match_carry"):
		carry = session.call("next_match_carry")
	start_match(_carried_config(carry))


func _carried_config(carry: Dictionary) -> Dictionary:
	return RematchConfig.carried(last_config, carry)


## Deferred, because the new match frees the wrapper making this call and the panel on the stack.
func _on_reconfigure_requested(carry: Dictionary) -> void:
	call_deferred("_reconfigure", carry)


func _reconfigure(carry: Dictionary) -> void:
	if not is_instance_valid(session) or screen not in ["playing", "paused"]:
		return
	var error: String = start_match(_carried_config(carry))
	if not error.is_empty():
		push_warning("the admin's change was not applied: %s" % error)


func _respawn() -> void:
	if screen == "playing" and is_instance_valid(session):
		match_hud.request_respawn()


func _suicide() -> void:
	if screen == "paused" and is_instance_valid(session):
		if match_hud.request_suicide() and screen == "paused":
			resume_game()


## Resumes first, unlike `_suicide`, because the session refuses a switch while paused.
func _switch_team(team: String) -> void:
	if screen == "paused" and is_instance_valid(session):
		resume_game()
		match_hud.request_team_switch(team)


func _input(event: InputEvent) -> void:
	# The debug panel owns the keyboard while it is open; its own `_shortcut_input` closes it on Esc.
	if _debug_panel_open():
		return
	if match_hud.owns_input():
		return
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	var code: int = event.physical_keycode if event.physical_keycode != 0 else event.keycode
	if code == KEY_ESCAPE:
		_escape()
		get_viewport().set_input_as_handled()


## While a menu covers the paused match, a game control key stops here: after the menu's own
## controls have had it, before `_unhandled_input`, where the match would act on it unseen.
func _shortcut_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not is_instance_valid(session):
		return
	if screen != "paused" and not (is_instance_valid(_router) and _router.in_detour()):
		return
	for control: Dictionary in ControlBindings.shared().actions():
		if event.is_action(StringName(str(control["id"]))):
			get_viewport().set_input_as_handled()
			return


func _escape() -> void:
	if screen == "playing":
		pause_game()
	elif screen == "paused":
		resume_game()
	elif screen in ["results", "loading"]:
		show_main_menu()
	elif screen == "graphics_confirm":
		# Reverting is the safe answer, because with a mode the monitor cannot show, the buttons are unreadable.
		_revert_graphics()
	elif _router.frame_for(screen) != null:
		_router.back()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and screen == "playing" and is_instance_valid(session):
		pause_game()


func _dispose_session() -> void:
	if is_instance_valid(_music):
		_music.stop()
	_debug_paused_match = false
	if is_instance_valid(match_hud):
		# While the session can still hear it, so neither is open in the next match.
		match_hud.set_buy_menu_open(false)
		match_hud.set_inventory_open(false)
		match_hud.release()
	_fed_asset_warning = ""
	if is_instance_valid(_collision_debug):
		_collision_debug.call("release")
	_collision_debug = null
	if is_instance_valid(_router):
		_router.end_detour()
	if is_instance_valid(session):
		session.call("pause_match", true)
		session.set_process_mode(Node.PROCESS_MODE_DISABLED)
		remove_child(session)
		session.queue_free()
	session = null
	MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)


func _quit() -> void:
	_dispose_session()
	BrowserPage.quit(get_tree())


func _exit_tree() -> void:
	MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)


func _process(_delta: float) -> void:
	_service_profile_capture()
	if MapSupply.fetching():
		var received := MapSupply.progress()
		_loading_screen.set_progress(MapSupply.progress_text(), received.x / maxf(received.y, 1.0))
	if is_instance_valid(_performance):
		_performance.visible = bool(_performance.enabled) and not match_hud.is_inventory_expanded() and not match_hud.is_buy_menu_open() \
				and not (BrowserPage.is_here() and is_instance_valid(_router) and _router.frame_for(screen) != null)
