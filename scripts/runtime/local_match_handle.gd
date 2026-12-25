## Expose local match lifecycle to menus. The diagnostic host owns geometry and views,
## while the match owns combat and the roster. Give the HUD the live match_source()
## without taking per-tick snapshots or touching the mouse.
extends Node3D

signal session_ready(error: String)
signal load_progress(stage: String, fraction: float)
## `request` is `_carry`'s shape. The app answers with a deferred `start_match` that
## frees this node; the old match goes on until then.
signal reconfigure_requested(request: Dictionary)

const DiagnosticHost = preload("res://scripts/runtime/local_match_host.gd")
const MatchConfig = preload("res://scripts/domain/match/match_config.gd")
const MatchConfigBuilder = preload("res://scripts/gameplay/match/match_config_builder.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MatchAdmin = preload("res://scripts/gameplay/admin/match_admin.gd")
const AdminPending = preload("res://scripts/domain/admin/admin_pending.gd")
const ReconfigureCheck = preload("res://scripts/domain/admin/reconfigure_check.gd")
const ArenaFactory = preload("res://scripts/adapters/maps/map_arena_factory.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const Roster = preload("res://scripts/domain/match/participant_roster.gd")
const GraphicsSettings = preload("res://scripts/adapters/graphics/graphics_settings.gd")
const MatchBotDriver = preload("res://scripts/gameplay/ai/match_bot_driver.gd")

var host: Node3D
var _config: Dictionary = {}
## The sealed value `configure` built from `_config`.
var _launch: MatchConfig = null
var _configured := false
var _ready_started := false
var _ready_emitted := false
var _match_ready := false
## Bumped on each accepted admin command, so an open panel's poll sees a new state.
var _admin_revision: int = 0
## A zero countdown, because the panel holds the local match still while it is open.
var _pending: AdminPending = AdminPending.new(0)


func configure(config: Dictionary) -> String:
	if _ready_started:
		return "already_ready"
	if _configured:
		return "already_configured"
	# Every check is the builder's `offline` profile; nothing is checked again here.
	var built: Dictionary = MatchConfigBuilder.from_menu_dictionary(config, _map_catalogue)
	if not str(built["error"]).is_empty():
		return str(built["error"])
	var launch: MatchConfig = built["config"]
	var defaults: Dictionary = MatchConfigBuilder.profile_defaults(MatchConfig.PROFILE_OFFLINE)
	_config = {"bot_count": launch.bot_count, "fixture": launch.map_id, "frag_limit": launch.frag_limit, "score_limit": launch.score_limit, "duel_limit": launch.duel_limit, "time_limit_seconds": launch.time_limit_seconds, "bot_difficulty": launch.bot_difficulty, "seed": launch.seed}
	_config.bot_explore = launch.bot_explore
	_config.bot_plans = launch.bot_plans
	_config.loadout_profile = launch.loadout_profile
	_config.recoil_strength = launch.recoil_strength
	_config.recoil_recovery = launch.recoil_recovery
	_config.sight_cone_degrees = launch.sight_cone_degrees
	_config.lean_distance_units = launch.lean_distance_units
	# Empty leaves the map's prefix to decide.
	_config.gametype = str(config.get("gametype", defaults["gametype"]))
	_config.friendly_fire = launch.friendly_fire
	_config.br_teamrole = launch.br_teamrole
	_config.br_respawns = launch.br_respawns
	_config.br_tickets = launch.br_tickets
	_config.br_wave_seconds = launch.br_wave_seconds
	_config.movement_model = launch.movement_model
	_config.velocity_step_msec = launch.velocity_step_msec
	# Empty leaves the original's "UnnamedPlayer".
	_config.player_name = str(config.get("player_name", defaults["player_name"]))
	_config.spare_bot_slots = bool(config.get("spare_bot_slots", defaults["spare_bot_slots"]))
	_config.carry_plan = (config.get("carry_plan", defaults["carry_plan"]) as Dictionary).duplicate(true)
	_launch = launch
	_configured = true
	return ""


func _map_catalogue() -> RefCounted:
	return MapCatalogueSource.shared()


## Bots think less often while the tick is over budget. A suite leaves it off.
var adaptive_thinking: bool = false
## The `smooth_other_players` setting, which draws the other players between ticks.
var interpolate_bodies: bool = false:
	set(value):
		interpolate_bodies = value
		if is_instance_valid(host):
			host.interpolate_bodies = value
## The `bot_think_offthread` setting. Bots think on a worker, one tick late. A change
## goes into the launch not yet handed over, or to the running session.
var bot_think_offthread: bool = false:
	set(value):
		bot_think_offthread = value
		if not is_instance_valid(host):
			return
		if is_instance_valid(host.session):
			var mode: int = MatchBotDriver.THINK_NEXT_TICK_WORKER if value else MatchBotDriver.THINK_IN_TICK
			var refused: String = str(host.session.set_think_mode(mode))
			if not refused.is_empty():
				push_warning("the bots go on thinking in the tick: " + refused)
		elif host.match_config != null:
			host.match_config = _with_think_offthread(host.match_config, value)


## The `aim_mode` setting. It applies to the human's own body only, and a bot they have taken
## over keeps its own. Empty keeps the body's starting mode, original.
var human_aim_mode: String = "":
	set(value):
		human_aim_mode = value
		_put_aim_mode()


## Called through `GraphicsSettings.LIVE_GROUP`. The presenter, in the same group, takes the rest.
func apply_live_graphics(settings: Dictionary) -> void:
	if settings.has(GraphicsSettings.KEY_SMOOTH_OTHER_PLAYERS):
		interpolate_bodies = bool(settings[GraphicsSettings.KEY_SMOOTH_OTHER_PLAYERS])
	if settings.has(GraphicsSettings.KEY_BOT_THINK_OFFTHREAD) \
			and bool(settings[GraphicsSettings.KEY_BOT_THINK_OFFTHREAD]) != bot_think_offthread:
		bot_think_offthread = bool(settings[GraphicsSettings.KEY_BOT_THINK_OFFTHREAD])
	if settings.has(GraphicsSettings.KEY_AIM_MODE):
		human_aim_mode = str(settings[GraphicsSettings.KEY_AIM_MODE])


func _put_aim_mode() -> void:
	if human_aim_mode.is_empty() or not _match_ready or not is_instance_valid(host) or not is_instance_valid(host.session):
		return
	var body: Node = host.session.actors.get(host.session.human_id) as Node
	if is_instance_valid(body) and body.has_method(&"set_aim_mode_name"):
		body.call(&"set_aim_mode_name", human_aim_mode)


## A new sealed value, or `config` itself when it already says so.
static func _with_think_offthread(config: MatchConfig, value: bool) -> MatchConfig:
	if config.bot_think_offthread == value:
		return config
	var changed: MatchConfig = config.unsealed_copy() as MatchConfig
	changed.bot_think_offthread = value
	changed.seal()
	return changed


func _ready() -> void:
	add_to_group(GraphicsSettings.LIVE_GROUP)
	if not _configured:
		var default_error := configure({})
		if not default_error.is_empty():
			_emit_ready(default_error)
			return
	_ready_started = true
	host = DiagnosticHost.new()
	host.name = "EmbeddedMultiMatchHost"
	host.bot_count = int(_config.bot_count)
	# The most slots, so the admin's Add bot can wake any; only when asked, because each
	# sleeping slot costs load time and a presentation pass.
	host.bot_slots_total = Roster.MAX_BOTS if bool(_config.get("spare_bot_slots", false)) else 0
	host.include_human = true
	host.seed = int(_config.seed)
	host.fixture = str(_config.fixture)
	host.frag_limit = int(_config.frag_limit)
	host.score_limit = int(_config.score_limit)
	host.duel_limit = int(_config.duel_limit)
	host.time_limit_seconds = int(_config.time_limit_seconds)
	host.bot_difficulty = str(_config.bot_difficulty)
	host.bot_explore = str(_config.bot_explore)
	host.bot_plans = bool(_config.bot_plans)
	host.loadout_profile = str(_config.loadout_profile)
	host.recoil_strength = float(_config.recoil_strength)
	host.recoil_recovery = float(_config.recoil_recovery)
	host.sight_cone_degrees = float(_config.sight_cone_degrees)
	host.lean_distance_units = float(_config.lean_distance_units)
	host.gametype = str(_config.gametype)
	host.friendly_fire = bool(_config.friendly_fire)
	host.br_teamrole = int(_config.br_teamrole)
	host.br_respawns = str(_config.br_respawns)
	host.br_tickets = int(_config.br_tickets)
	host.br_wave_seconds = int(_config.br_wave_seconds)
	host.seat_plan = _config.carry_plan
	# A refusal leaves null; the host then builds the launch from the options above and
	# reports the refusal itself.
	host.match_config = _launch
	if host.bot_slots_total > 0:
		host.match_config = MatchConfigBuilder.with_bot_slots(_launch, host.bot_slots_total)["config"]
	if host.match_config != null:
		host.match_config = _with_think_offthread(host.match_config, bot_think_offthread)
	host.read_command_line = false
	host.embedded = true
	host.adaptive_thinking = adaptive_thinking
	host.interpolate_bodies = interpolate_bodies
	host.host_ready.connect(_on_host_ready)
	host.load_progress.connect(func(stage: String, fraction: float) -> void: load_progress.emit(stage, fraction))
	add_child(host)


func _on_host_ready(error: String) -> void:
	if not is_inside_tree():
		return
	if not error.is_empty() or not is_instance_valid(host) or not is_instance_valid(host.session):
		_emit_ready(error if not error.is_empty() else "host_session_unavailable")
		return
	# Frozen until the app moves from loading to play.
	host.session.pause_match(true)
	if not str(_config.player_name).is_empty():
		host.session.set_display_name(host.session.human_id, str(_config.player_name))
	_match_ready = true
	# Dynamic aim needs the view rig, which every body has by now.
	_put_aim_mode()
	_emit_ready("")


## Null until the match is ready.
func match_source() -> Node3D:
	return host.session if _match_ready else null


func presentation_warning() -> String:
	if not _match_ready or not is_instance_valid(host.presenter):
		return ""
	return str(host.presenter.presentation_warning)


## "boxed_v2", "boxed_unsupported" or "vanilla", for the body whose eyes the player looks
## through. The answer decides whether the HUD draws the crosshair.
func aim_mode() -> String:
	if not _match_ready or host.session.human_id.is_empty():
		return "vanilla"
	var human_actor: CharacterBody3D = host.session.actors.get(host.session.view_owner_id()) as CharacterBody3D
	if not is_instance_valid(human_actor):
		return "vanilla"
	return str(human_actor.call("hud_aim_mode"))


func pause_match(should_pause: bool) -> void:
	if _match_ready:
		host.session.pause_match(should_pause)


## Before the match is ready it is only remembered, and `_on_host_ready` applies it.
func set_player_name(chosen: String) -> void:
	_config.player_name = chosen
	if _match_ready:
		host.session.set_display_name(host.session.human_id, chosen)


## Goes through `admin_set_model`, as the start did, so the admin panel shows it at once,
## the player's body follows at the next spawn, and a Restart's seat plan keeps it.
func set_player_body(chosen: String) -> void:
	if not _match_ready or chosen.is_empty():
		return
	var answer: Dictionary = host.session.admin_set_model(host.session.human_id, chosen)
	if not bool(answer.get("accepted", false)):
		push_warning("the body %s was not put on the human's seat: %s" % [chosen, answer.get("reason", "")])


## Before the match is ready it is only remembered; the launch keeps the starting values.
func set_recoil(strength: float, recovery: float) -> void:
	_config.recoil_strength = strength
	_config.recoil_recovery = recovery
	if _match_ready:
		host.session.set_recoil(strength, recovery)


func request_player_respawn() -> bool:
	return bool(host.session.request_human_respawn()) if _match_ready else false


func request_player_suicide() -> bool:
	return bool(host.session.request_suicide(host.session.human_id)) if _match_ready else false


## Deep-copies the session, so never call it per tick.
func get_match_snapshot() -> Dictionary:
	var result := {"ready": false, "phase": "loading", "bot_count": int(_config.get("bot_count", 0)), "fixture": str(_config.get("fixture", "covered")), "bot_difficulty": str(_config.get("bot_difficulty", "easy")), "presentation_warning": "", "player_health": 0, "player_ammo_loaded": 0, "player_ammo_reserve": 0, "player_reloading": false}
	if not _match_ready:
		return result
	var human_id: String = host.session.human_id
	var snapshot: Dictionary = host.session.get_snapshot()
	var player: Dictionary = snapshot.get("participants", {}).get(human_id, {})
	snapshot["ready"] = true
	snapshot["bot_count"] = int(_config.bot_count)
	snapshot["fixture"] = str(_config.fixture)
	snapshot["bot_difficulty"] = str(_config.bot_difficulty)
	snapshot["bot_explore"] = str(_config.bot_explore)
	snapshot["bot_plans"] = bool(_config.bot_plans)
	snapshot["sight_cone_degrees"] = float(_config.sight_cone_degrees)
	snapshot["friendly_fire"] = bool(_config.friendly_fire)
	snapshot["br_teamrole"] = int(_config.br_teamrole)
	snapshot["br_respawns"] = str(_config.br_respawns)
	snapshot["br_tickets"] = int(_config.br_tickets)
	snapshot["br_wave_seconds"] = int(_config.br_wave_seconds)
	# What the match ran, after `config/movement.cfg` and the environment overrides; a
	# rematch reuses them, so they must be values the two settings know.
	snapshot["movement_model"] = str(host.session.movement_model)
	snapshot["velocity_step_msec"] = int(host.session.movement_rules.menu_velocity_step_msec())
	snapshot["spare_bot_slots"] = bool(_config.get("spare_bot_slots", false))
	# `snapshot["frag_limit"]` is the standing limit (rounds in a round mode); a rematch
	# reads these instead.
	snapshot["configured_frag_limit"] = int(_config.frag_limit)
	snapshot["configured_score_limit"] = int(_config.score_limit)
	snapshot["configured_duel_limit"] = int(_config.duel_limit)
	snapshot["presentation_warning"] = presentation_warning()
	snapshot["player_health"] = int(player.get("health", 0))
	snapshot["player_ammo_loaded"] = int(player.get("ammo", 0))
	snapshot["player_ammo_reserve"] = int(player.get("reserve", 0))
	snapshot["player_reloading"] = bool(player.get("reloading", false))
	snapshot["player_inventory"] = host.session.get_player_inventory_snapshot()
	var human_actor: CharacterBody3D = host.session.actors.get(human_id) as CharacterBody3D
	snapshot["aim_mode"] = aim_mode()
	snapshot["gun_offset"] = human_actor.call("get_boxed_aim_offset") if is_instance_valid(human_actor) else Vector2.ZERO
	snapshot["loadout_profile"] = str(_config.loadout_profile)
	snapshot["economy"] = get_economy_snapshot()
	return snapshot


## Counts the admin's wakes and sleeps, unlike the snapshot's `bot_count`. Before the
## match is ready it is the configured count.
func live_bot_count() -> int:
	if not _match_ready:
		return int(_config.get("bot_count", 0))
	return int(host.session.awake_bot_count())


func get_economy_snapshot() -> Dictionary:
	return host.session.economy_snapshot(host.session.human_id) if _match_ready else {}

func set_inventory_open(value: bool) -> void:
	if _match_ready: host.session.set_human_inventory_open(value)

func is_inventory_open() -> bool:
	return bool(host.session.is_human_inventory_open()) if _match_ready else false

func select_player_weapon(id: String) -> bool:
	return bool(host.session.select_player_weapon(id)) if _match_ready else false

func select_player_instance(id: String) -> bool:
	return bool(host.session.select_player_instance(id)) if _match_ready else false

func select_player_pistol_pair(left: String, right: String) -> bool:
	return bool(host.session.select_player_pistol_pair(left, right)) if _match_ready else false


## This node is the HUD's `admin_source` and `MatchAdmin`'s host. `{}` before the
## match is ready.
func admin_state() -> Dictionary:
	if not _match_ready:
		return {}
	var ids: Array = host.session.participant_ids()
	return MatchAdmin.state(host.session, ids.find(host.session.human_id), _admin_revision, self)


## Returns `{"accepted", "reason"}`. A command applies whether the match is paused or running,
## because the session's forced move ignores the pause the open panel holds.
func request_admin(command: Dictionary) -> Dictionary:
	if not _match_ready:
		return {"accepted": false, "reason": "not_ready"}
	var session: Node = host.session
	var answer: Dictionary = MatchAdmin.apply(session, command, str(session.call("display_name", host.session.human_id)), self)
	if bool(answer.get("accepted", false)):
		_admin_revision += 1
	return answer


func admin_pending() -> AdminPending:
	return _pending


func admin_reconfigurable() -> Dictionary:
	return {"gametype": true, "loadout": true, "map": true}


## A refusal keeps the staged entries and the old match.
func admin_apply_due() -> Dictionary:
	if not _match_ready:
		return {"accepted": false, "reason": "not_ready"}
	var refused: String = _change_error(_pending.peek_change())
	if not refused.is_empty():
		return {"accepted": false, "reason": refused}
	reconfigure_requested.emit(_carry(_pending.take_change()))
	return {"accepted": true, "reason": ""}


## For Restart and Rematch. The change held for the match's end is applied only once
## the match has finished, and dropped with a warning if it cannot be played.
func next_match_carry() -> Dictionary:
	if not _match_ready:
		return {}
	var change: Dictionary = {"map": "", "options": {}}
	if str(host.session.match_state.phase) == "finished" and _pending.match_finished():
		var refused: String = _change_error(_pending.peek_change())
		if refused.is_empty():
			change = _pending.take_change()
		else:
			push_warning("the change held for the match's end was dropped: %s" % refused)
	return _carry(change)


## Checked here, before `start_match` tears anything down, so that the refusal reaches the
## panel while the old match is still whole.
func _change_error(change: Dictionary) -> String:
	var live: Dictionary = {"map": str(_config.fixture), "gametype": _live_mode(), "loadout": str(_config.loadout_profile)}
	return ReconfigureCheck.error(change, live, ReconfigureCheck.solo(), MapCatalogueSource.shared(),
		func(entry: MapCatalogue.Entry) -> bool: return ArenaFactory.for_map(entry) != null)


func _live_mode() -> String:
	return Gametype.catalogue_id_for(int(host.session.match_state.gametype()))


## The mode is named whenever anything changes, so a new map keeps the pair the panel
## showed. If the plan has every bot asleep, the first one wakes, because a match must have a bot.
func _carry(change: Dictionary) -> Dictionary:
	var plan: Dictionary = host.session.export_seat_plan()
	var awake: int = 0
	var first_asleep: Dictionary = {}
	for seat: Dictionary in plan.get("seats", []):
		if str(seat["kind"]) != "bot":
			continue
		if str(seat["state"]) == "awake":
			awake += 1
		elif first_asleep.is_empty():
			first_asleep = seat
	if awake == 0 and not first_asleep.is_empty():
		first_asleep["state"] = "awake"
		awake = 1
	var options: Dictionary = (change.get("options", {}) as Dictionary).duplicate()
	if not str(change.get("map", "")).is_empty() or not options.is_empty():
		if not options.has("gametype"):
			options["gametype"] = _live_mode()
	return {"change": {"map": str(change.get("map", "")), "options": options}, "plan": plan, "bot_count": clampi(awake, 1, 20)}


func _emit_ready(error: String) -> void:
	if _ready_emitted:
		print("SESSION_READY_AGAIN ignored: %s" % error)
		return
	print("SESSION_READY_EMIT %s" % ("ok" if error.is_empty() else error))
	_ready_emitted = true
	session_ready.emit(error)
