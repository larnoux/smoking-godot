# SPDX-License-Identifier: GPL-2.0-or-later
# Reuses source-derived local-match/BOT orchestration: pinned SG v1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a g_combat.c, g_active.c,
# g_main.c, g_weapon.c and bg_misc.c; existing domain/adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version2 or later, WITHOUT ANY WARRANTY.
extends Node3D
## The authoritative match. It holds the roster and the fixed-step tick, and composes the components.
## The host owns the arena geometry, and `supply_arena` must come before `initialize_match`.
signal match_finished(snapshot: Dictionary)
signal combat_event(event: Dictionary)
signal participant_respawned(actor_id: String)

const Match = preload("res://scripts/domain/match/match_state.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")
const Roster = preload("res://scripts/domain/match/participant_roster.gd")
const BotNames = preload("res://scripts/domain/match/bot_name_roster.gd")
const Participant = preload("res://scripts/domain/match/participant_state.gd")
const Controller = preload("res://scripts/adapters/movement/aiming_player_body.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const MovementMatchRules = preload("res://scripts/adapters/movement/movement_match_rules.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Movement = preload("res://scripts/domain/movement/movement_command.gd")
const ShotQuery = preload("res://scripts/adapters/aim/actor_shot_query.gd")
const PenetrationRules = preload("res://scripts/domain/weapons/surface_penetration.gd")
const FightStance = preload("res://scripts/domain/ai/behaviours/fight_stance.gd")
const Observation = preload("res://scripts/domain/ai/navigation_observation.gd")
const BotWeaponClass = preload("res://scripts/domain/ai/bot_weapon_class.gd")
const WaterStep = preload("res://scripts/gameplay/movement/water_step.gd")
const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const StrideStep = preload("res://scripts/gameplay/movement/stride_step.gd")
const LandingTier = preload("res://scripts/gameplay/movement/landing_tier.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const CommandRouter = preload("res://scripts/gameplay/match/participant_command_router.gd")
const InventoryIntents = preload("res://scripts/gameplay/match/inventory_intents.gd")
const MatchModeRuntime = preload("res://scripts/gameplay/match/match_mode_runtime.gd")
const ModeEffects = preload("res://scripts/gameplay/match/mode_effects.gd")
const ParticipantLifecycle = preload("res://scripts/gameplay/match/participant_lifecycle.gd")
const LifecycleEffects = preload("res://scripts/gameplay/match/lifecycle_effects.gd")
const TeamBalance = preload("res://scripts/gameplay/match/team_balance.gd")
const SeatPolicy = preload("res://scripts/gameplay/match/seat_policy.gd")
const SeatEffects = preload("res://scripts/gameplay/match/seat_effects.gd")
const SeatPlanCarry = preload("res://scripts/gameplay/match/seat_plan_carry.gd")
const SeatDesk = preload("res://scripts/gameplay/match/seat_desk.gd")
const WeaponSwitchRuntime = preload("res://scripts/gameplay/match/weapon_switch_runtime.gd")
const MatchInventoryAccess = preload("res://scripts/gameplay/match/match_inventory_access.gd")
const MatchItemWorldAccess = preload("res://scripts/gameplay/match/match_item_world_access.gd")
const MatchDirectorHost = preload("res://scripts/gameplay/match/match_director_host.gd")
const WeaponTurn = preload("res://scripts/gameplay/match/weapon_turn.gd")
const TakeoverRuntime = preload("res://scripts/gameplay/match/takeover_runtime.gd")
const AdminSettings = preload("res://scripts/gameplay/match/admin_settings.gd")
const GatlingRuntime = preload("res://scripts/gameplay/loadouts/gatling_runtime.gd")
const MatchBotDriver = preload("res://scripts/gameplay/ai/match_bot_driver.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const ThinkBatch = preload("res://scripts/gameplay/ai/think_batch.gd")
const ThinkScheduler = preload("res://scripts/gameplay/ai/think_scheduler.gd")
const ArsenalCatalogue = preload("res://scripts/adapters/loadouts/arsenal_catalogue.gd")
const ArsenalCombat = preload("res://scripts/gameplay/loadouts/arsenal_combat.gd")
const ProjectileWorld = preload("res://scripts/adapters/weapons/projectile_world.gd")
const MultiEconomy = preload("res://scripts/gameplay/economy/multi_match_economy.gd")
const WorldItems = preload("res://scripts/gameplay/items/world_item_service.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const NoiseLedger = preload("res://scripts/gameplay/ai/noise_ledger.gd")
const BotVisibilityInstall = preload("res://scripts/gameplay/ai/bot_visibility_install.gd")
const BotProfileLoad = preload("res://scripts/gameplay/ai/bot_profile_load.gd")
const MapVisSource = preload("res://scripts/adapters/maps/map_vis_source.gd")
const CorpseBodies = preload("res://scripts/gameplay/death/corpse_bodies.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const AimDefinitionLoader = preload("res://scripts/adapters/aim/aim_definition_loader.gd")
const DynamicAimLoader = preload("res://scripts/adapters/aim/dynamic_aim_loader.gd")
const WeaponAimRuntime = preload("res://scripts/gameplay/aim/weapon_aim_runtime.gd")
const LeanSettings = preload("res://scripts/domain/movement/lean_settings.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")
const CharacterRoster = preload("res://scripts/domain/characters/character_roster.gd")
const ParticipantBodies = preload("res://scripts/gameplay/combat/participant_bodies.gd")
const AnimState = preload("res://scripts/domain/characters/character_anim_state.gd")
const LocatedTrace = preload("res://scripts/adapters/combat/located_trace.gd")
const MatchCombat = preload("res://scripts/gameplay/combat/match_combat.gd")
const DamageModel = preload("res://scripts/domain/damage/damage_model.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const ViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const ExploreDirector = preload("res://scripts/gameplay/directors/explore_director.gd")
const PlanDirector = preload("res://scripts/gameplay/directors/plan_director.gd")
const ReflexDirector = preload("res://scripts/gameplay/directors/reflex_director.gd")
const DestroyDirector = preload("res://scripts/gameplay/directors/destroy_director.gd")
const MatchConfig = preload("res://scripts/domain/match/match_config.gd")
const MatchConfigBuilder = preload("res://scripts/gameplay/match/match_config_builder.gd")

## Degrees either side of a bot's look. Not the live camera's, which would tie it to the window shape.
var sight_cone_degrees: float = ViewCone.DEFAULT_DEGREES

var match_state := Match.new()
var participants: Dictionary = {}
var actors: Dictionary = {}
var bot_brains: Dictionary = {}
## Bot id -> `BotBrain.to_dictionary()`: a copy built at each read.
var brains: Dictionary:
	get:
		var views: Dictionary = {}
		for id: String in bot_brains:
			var brain: Variant = bot_brains[id]
			views[id] = (brain as BotBrain).to_dictionary() if brain is BotBrain else brain
		return views
var arena: Arena
var paused: bool = false
var initialized: bool = false
var seed: int = 1858
## The one human driven by this process's own input devices; "" on a dedicated server.
var human_id: String = ""
var human_ids: Array[String] = []
var before_first_bot_turn: Callable = Callable()
var _display_names: Dictionary = {}
var _command_router: CommandRouter = CommandRouter.new()
## The router's own id -> command source table. A null command makes the seat wait out the tick,
## because `ClientThink` never runs without a usercmd.
var command_providers: Dictionary:
	get:
		return _command_router.providers
	set(value):
		_command_router.providers = value
## False makes every hit, fall and drowning deal nothing (`match_combat.gd`).
var damage_enabled: bool:
	get:
		return _combat.damage_enabled
	set(value):
		_combat.damage_enabled = value
var damage_profile: int:
	get:
		return _combat.damage_profile
	set(value):
		_combat.damage_profile = value
## For practice. A bot's hits on a human do nothing, and the human's still land.
var harmless_bots: bool:
	get:
		return _combat.harmless_bots
	set(value):
		_combat.harmless_bots = value

## `g_friendlyFire`; true is Smokin' Guns' default (`g_main.c:267`), the opposite of Quake's.
var friendly_fire: bool = true

## `br_teamrole` (`g_main.c:254`); set before `initialize_match` deals the first roles.
var br_teamrole: int = 0

## Starts as a default that never gives a body an empty model or a 0 step, until `configure_match` decides.
var movement_rules: MovementMatchRules = MovementMatchRules.new()
var movement_model: String:
	get:
		return movement_rules.movement_model
## Milliseconds, 0 for off; inert unless the bodies run the original's rules.
var velocity_step_msec: int:
	get:
		return movement_rules.velocity_step_msec
## The Bank Robbery wave variant is a port invention. Nothing in 1.1 respawns inside a `GT_BR` round.
## `br_tickets` (per side per round, 0 unlimited) and `br_wave_seconds` are read only under "waves".
var br_respawns: String = WaveRespawns.RESPAWNS_NONE
var br_tickets: int = WaveRespawns.DEFAULT_TICKETS
var br_wave_seconds: int = WaveRespawns.DEFAULT_WAVE_SECONDS
var vacant: Dictionary:
	get:
		return _lifecycle.vacant
var dormant: Dictionary:
	get:
		return _lifecycle.dormant
var _dormant_at_start: Array[String] = []
var _start_vacant: bool = false
## The authority's half. The cues and the lens belong to the presenter, because this also runs as a server.
var _water_step := WaterStep.new()
var bot_difficulty: String = "easy"
var bot_config_errors: Array[String] = []
var bot_config_path: String = "res://config/bots.cfg"
## When off, every bot runs the legacy Fight routine, decision for decision.
var bot_stances: bool = true
var bot_stances_path: String = FightStance.DEFAULT_PATH
## Shared by every bot, and null when `bot_stances` is off. Sharing is safe because `params` hands out copies.
var stance_table: RefCounted = null
## When on, bots think on a worker against a private physics mirror, a tick after their deal.
var bot_think_offthread: bool = false
var counters: Dictionary = {}
var timing: Dictionary = {}
var life_generations: Dictionary:
	get:
		return _lifecycle.life_generations
## victim id -> shooter id -> match elapsed_ms of the most recent hit.
var _recent_attackers: Dictionary = {}
var _standing_spread: Dictionary = {}
var noises: NoiseLedger = _new_noise_ledger()
var _stride_step := StrideStep.new()
var explore: ExploreDirector = ExploreDirector.new()
var plans: PlanDirector = PlanDirector.new()
var reflexes: ReflexDirector = ReflexDirector.new()
var destroy: DestroyDirector = DestroyDirector.new()
var visibility: RefCounted:
	get:
		return _bots.visibility
	set(value):
		_bots.visibility = value
## "map_pvs" or "none", from `SMOKING_VISIBILITY`; any other value is reported and counts as "map_pvs".
var visibility_kind: String = BotVisibilityInstall.kind_from_environment():
	set(value):
		visibility_kind = BotVisibilityInstall.checked_kind(value, "visibility_kind")
var map_visibility_source: RefCounted = MapVisSource.new()
var adaptive_thinking: bool:
	get:
		return _bots.adaptive_thinking
	set(value):
		_bots.adaptive_thinking = value
var last_commands: Dictionary = {} # Accepted intent for presentation; never a command source.
var _movement_inputs: Dictionary = {} # One reused Movement per participant.
var _ids: Array[String] = []
var _fraction_ms: float = 0.0
var _time_limit_was_asked_for: bool = false
## Team Deathmatch keeps its own default (20) unless a limit was asked for.
var _frag_limit_was_asked_for: bool = false
## `scorelimit` (`g_main.c:248`), `duellimit` (`:249`), or -1; a lone `frag_limit` sets neither.
var _score_limit: int = -1
var _duel_limit: int = -1
## The mode asked for, before the map has its say. `match_state.gametype()` is the live answer.
var requested_gametype: int = Gametype.GT_FFA

## Null without teams, so the null check is the gametype gate (`g_team.c:202-204`).
var _team_state: TeamState:
	get:
		return _mode.team_state
var _round_rules: RefCounted:
	get:
		return _mode.round_rules
## Both null outside Duel; `duel_schedule != null` is the single test for a Duel match.
var duel_parts: RefCounted:
	get:
		return _mode.duel_parts
var duel_schedule: RefCounted:
	get:
		return _mode.duel_schedule
var spectators: RefCounted:
	get:
		return _mode.spectators
## Built in this order: the lifecycle before the mode runtime, which is handed four of its tables.
var _lifecycle_effects: LifecycleEffects = _new_lifecycle_effects()
var _lifecycle: ParticipantLifecycle = ParticipantLifecycle.new(
		_lifecycle_effects, match_state, _ids, participants, actors, combat_event, participant_respawned)
var _mode_effects: ModeEffects = _new_mode_effects()
var _mode: MatchModeRuntime = _new_mode_runtime()

## `level.time + 5000` (`g_cmds.c:1153`, `:1174`), refused inside by `Cmd_Team_f` (`:1102-1105`).
const TEAM_SWITCH_COOLDOWN_MS: int = 5000
const MAX_EXTRA_STEPS: int = 32
var team_balance_enforced: bool:
	get:
		return _balance.enforced
	set(value):
		_balance.enforced = value
var _admin_settings: AdminSettings = _new_admin_settings()
var _admin_models: Dictionary:
	get:
		return _admin_settings.admin_models
var _admin_model_due: Dictionary:
	get:
		return _admin_settings.admin_model_due
var _bot_skills: Dictionary:
	get:
		return _admin_settings.bot_skills

var seats_bounded: bool:
	get:
		return _seats.seats_bounded
	set(value):
		_seats.seats_bounded = value
var _borrowed: Dictionary:
	get:
		return _seats.borrowed
var _filler: Dictionary:
	get:
		return _seats.filler
var _filler_off: Dictionary:
	get:
		return _seats.filler_off
var reserved_seats: Dictionary:
	get:
		return _seats.reserved_seats
var _syncing_seats: bool:
	get:
		return _seats.syncing_seats
var _seat_plan: Dictionary = {}
## Carried by the seat plan, so a limit set in one mode survives a visit to a mode that does not read it.
var _admin_limits: Dictionary:
	get:
		return _admin_settings.admin_limits
	set(value):
		_admin_settings.admin_limits = value
const SWITCH_OK := SeatDesk.SWITCH_OK
const SWITCH_NOT_SEATED := SeatDesk.SWITCH_NOT_SEATED
const SWITCH_NO_TEAMS := SeatDesk.SWITCH_NO_TEAMS
const SWITCH_BAD_TEAM := SeatDesk.SWITCH_BAD_TEAM
const SWITCH_SAME_SIDE := SeatDesk.SWITCH_SAME_SIDE
const SWITCH_TOO_SOON := SeatDesk.SWITCH_TOO_SOON
const SWITCH_PAUSED := SeatDesk.SWITCH_PAUSED
const SWITCH_UNBALANCED := SeatDesk.SWITCH_UNBALANCED
const SWITCH_FULL := SeatDesk.SWITCH_FULL
const BOT_WHEN_NOW := TeamBalance.BOT_WHEN_NOW
const BOT_WHEN_NEXT_ROUND := TeamBalance.BOT_WHEN_NEXT_ROUND
const BOT_WHEN_NEXT_RESPAWN := TeamBalance.BOT_WHEN_NEXT_RESPAWN
const BOT_WHEN_CANCELLED := TeamBalance.BOT_WHEN_CANCELLED
var _duel_epoch: int:
	get:
		return _mode.duel_epoch
var _query := ShotQuery.new()
var _finished_emitted: bool = false
var loadout_profile: String = EconomyRules.PROFILE_SANDBOX
## V2 recoil multiplier. A network server never passes it, so every networked peer simulates 1.0.
var recoil_strength: float = 1.0
var recoil_recovery: float = 1.0
## Source units; -1 leaves config/lean.cfg deciding, as a network server and every suite do.
var lean_distance_units: float = LeanSettings.UNSET_DISTANCE
## The member initialiser does not run the setter.
var economy: RefCounted = null:
	set(value):
		economy = value
		_combat.bind_economy(value)
var world_items: RefCounted = null
var projectiles: Node3D:
	set(value):
		projectiles = value
		_combat.bind_projectiles(value)
var _aim_runtime: RefCounted:
	set(value):
		_aim_runtime = value
		_aim_bound_keys.clear()
		_combat.bind_aim_runtime(value)
		_weapon_turn.bind_aim_runtime(value)
var aim_binding_cache_enabled: bool:
	get:
		return _weapon_turn.aim_binding_cache_enabled
	set(value):
		_weapon_turn.aim_binding_cache_enabled = value
var _aim_bound_keys: Dictionary = {}
var _aim_tick: int:
	get:
		return _weapon_turn.aim_tick
	set(value):
		_weapon_turn.aim_tick = value
var _aim_modes: Dictionary = {}
var _aim_poses: Dictionary = {}
## Ids holding a weapon instance this life. They age every tick, even back in Vanilla.
var _aim_instanced: Dictionary = {}
var _inventory_open_ids: Dictionary = {}
var _recipes: Array[Dictionary] = []
var _weapon_traits: WeaponTraits = WeaponTraits.from_recipes(ArsenalCatalogue.recipes()) as WeaponTraits
var _clip_sizes: Dictionary = {}
## `weaponTime` across a change of gun: while it runs `PM_WeaponAction` returns before fire or
## reload (`bg_pmove.c:2612`, `:2665-2668`), so the drop and raise are dead time for the trigger.
var _weapon_switch: WeaponSwitchRuntime = WeaponSwitchRuntime.new()
var gatling_placements: Dictionary = {}
## id -> {id, origin, yaw, pitch, phase ("building", "ready", "packing"), gunner_id, builder_id,
## rounds, firing}. The source's ET_TURRET: it outlives its gunner and anyone may take it.
var gatlings: Dictionary = {}
var _gunner_gun: Dictionary = {}
var _use_down: Dictionary = {}
## `PMF_RESPAWNED` (`g_client.c:2264`) stops `PM_Weapon` (`bg_pmove.c:2971-2974`) until a command
## with neither attack nor use down (`:3868-3872`), so the click that brought the player back does not fire.
var _respawn_locked: Dictionary = {}
## Cleared with `gatlings`, because `restart` empties a client's guns and a kept one would go unsaid.
var _gatling_signatures: Dictionary = {}
var _gatling: GatlingRuntime = GatlingRuntime.new(
		gatling_placements, gatlings, _gunner_gun, _gatling_signatures, participants, actors,
		self, combat_event,
		Callable(_mode, "attack_stripped"), Callable(self, "_acts_as_human"), Callable(self, "_door_activation_distance"))
var _bots: MatchBotDriver = _new_bot_driver()
var _think_batch: ThinkBatch = ThinkBatch.new(_bots)
var _think_scheduler: ThinkScheduler = _new_think_scheduler()
var director_host: MatchDirectorHost = _new_director_host()
var bodies: RefCounted = null:
	set(value):
		bodies = value
		_combat.bind_bodies(value)
## The eight bodies `CopyToBodyQue` leaves for a shot to meet (`CONTENTS_CORPSE`).
var corpses: Node3D = null:
	set(value):
		corpses = value
		_combat.bind_corpses(value)
var shot_rewind: Object = null:
	set(value):
		shot_rewind = value
		_combat.bind_shot_rewind(value)
var shot_boxes: RefCounted:
	get:
		return _combat.shot_boxes
var _body_weapons: Dictionary = {}


func _init() -> void:
	participant_respawned.connect(func(id: String) -> void: _respawn_locked[id] = true)


func configure(config: Dictionary) -> String:
	if initialized:
		return "already_initialized"
	var built: Dictionary = MatchConfigBuilder.from_session_dictionary(config, requested_gametype, friendly_fire, br_teamrole)
	if not str(built["error"]).is_empty():
		return str(built["error"])
	return configure_match(built["config"] as MatchConfig)


func configure_match(config: MatchConfig) -> String:
	if initialized:
		return "already_initialized"
	if config == null or not config.is_sealed():
		return "invalid_match_config"
	if not config.player_body.is_empty() and not CharacterRoster.CHARACTER_IDS.has(config.player_body):
		return "invalid_player_body"
	var count: int = config.bot_count
	var slots_total: int = config.bot_slots_total
	var humans: Array[String] = MatchConfigBuilder.human_ids(config)
	# A mode install replaces an unasked limit with its own registration default.
	var time_limit_was_asked_for: bool = config.limit_was_asked("time_limit_seconds")
	var frag_limit_was_asked_for: bool = config.limit_was_asked("frag_limit")
	var candidate := Match.new()
	var error: String = candidate.configure({
		"frag_limit": config.frag_limit if frag_limit_was_asked_for else config.unasked_frag_limit,
		"time_limit_seconds": config.time_limit_seconds if time_limit_was_asked_for else config.unasked_time_limit_seconds,
	})
	if not error.is_empty():
		return error
	var roster := Roster.new()
	var ids: Array[String] = humans.duplicate()
	for index: int in slots_total:
		ids.append("bot_%02d" % (index + 1))
	error = roster.configure_ids(ids)
	if error.is_empty():
		error = candidate.configure_roster(roster.ids())
	if not error.is_empty():
		return error
	match_state = candidate
	_rebind_match_state_reads()
	_mode.bind_match_state(match_state)
	_lifecycle.bind_match_state(match_state)
	_balance.bind_match_state(match_state)
	_time_limit_was_asked_for = time_limit_was_asked_for
	_frag_limit_was_asked_for = frag_limit_was_asked_for
	_score_limit = config.score_limit
	_duel_limit = config.duel_limit
	_ids = roster.ids()
	_rebind_roster_reads()
	_mode.bind_ids(_ids)
	_lifecycle.bind_ids(_ids)
	_balance.bind_ids(_ids)
	_seats.bind_ids(_ids)
	_seat_desk.bind_ids(_ids)
	_dormant_at_start.clear()
	for index: int in range(int(count), slots_total):
		_dormant_at_start.append("bot_%02d" % (index + 1))
	seed = config.seed
	human_ids = humans
	human_id = Roster.PLAYER_ID if config.has_local_human() else ""
	_start_vacant = config.vacant_slots
	# The server picks the names from the match seed. A client is told them and never re-derives them.
	_display_names.clear()
	var bot_names: PackedStringArray = BotNames.assign(config.seed, slots_total)
	for bot_index: int in slots_total:
		_display_names["bot_%02d" % (bot_index + 1)] = bot_names[bot_index]
	if config.has_local_human():
		_display_names[Roster.PLAYER_ID] = named_or_default(config.player_name)
	# Held as an admin choice for the player's seat, so their first body is built in it. A carried seat plan wins.
	_admin_models.erase(Roster.PLAYER_ID)
	if config.has_local_human() and not config.player_body.is_empty():
		_admin_models[Roster.PLAYER_ID] = config.player_body
	bot_difficulty = config.bot_difficulty
	loadout_profile = config.loadout_profile
	recoil_strength = config.recoil_strength
	recoil_recovery = config.recoil_recovery
	lean_distance_units = config.lean_distance_units
	sight_cone_degrees = config.sight_cone_degrees
	_bots.sight_cos_half_angle = ViewCone.cosine(sight_cone_degrees)
	explore.configure(config.bot_explore, config.explore_sharing, config.team_report_delay_ms)
	plans.configure(config.bot_plans)
	bot_stances = config.bot_stances
	bot_think_offthread = config.bot_think_offthread
	team_balance_enforced = config.team_balance == "enforced"
	requested_gametype = config.requested_gametype
	friendly_fire = config.friendly_fire
	br_teamrole = config.br_teamrole
	if config.br_respawns.is_empty():
		br_respawns = WaveRespawns.RESPAWNS_NONE
		br_tickets = WaveRespawns.DEFAULT_TICKETS
		br_wave_seconds = WaveRespawns.DEFAULT_WAVE_SECONDS
	else:
		br_respawns = config.br_respawns
		br_tickets = config.br_tickets
		br_wave_seconds = config.br_wave_seconds
	movement_rules = MovementMatchRules.new(config.movement_model, config.velocity_step_msec)
	return ""

## Refused once the match is initialized; an arena that fails its own validation is not kept.
func supply_arena(definition: RefCounted) -> String:
	if initialized:
		return "already_initialized"
	if not definition is Arena:
		return "invalid_arena"
	var error: String = definition.validate()
	if error.is_empty():
		arena = definition
	return error

func initialize_match() -> String:
	if initialized or not is_inside_tree():
		return "invalid_lifecycle"
	if arena == null:
		return "missing_arena"
	var supplied: Arena = arena
	reflexes.prepare_cover_cells(supplied.navigation)
	if _ids.is_empty():
		configure({})
	# Refused by name, because a match asked to fight by stances must not quietly fight the old way.
	stance_table = null
	if bot_stances:
		var stances: Dictionary = BotProfileLoad.load_stances(bot_stances_path)
		if not str(stances["error"]).is_empty():
			return "bot_stances_table:" + str(stances["error"])
		stance_table = stances["table"]
	var began: int = Time.get_ticks_usec()
	# Before any actor or body exists, so the eye, hit model and drawn body lean by one distance.
	if lean_distance_units >= 0.0:
		LeanSettingsLoader.set_distance_override(lean_distance_units)
	var loaded: Dictionary = BotProfileLoad.load_profile(bot_difficulty, bot_config_path, stance_table)
	bot_config_errors = loaded["errors"]
	var profile: RefCounted = loaded["profile"]
	_bots.bind_match(match_state, _ids, arena)
	_recipes = ArsenalCatalogue.recipes()
	_weapon_traits = WeaponTraits.from_recipes(_recipes) as WeaponTraits
	_participant_read.bind_weapon_traits(_weapon_traits)
	_clip_sizes = ArsenalCatalogue.clip_sizes(_recipes)
	_weapon_switch.set_clips(ArsenalCatalogue.switch_clips(_recipes), _weapon_traits)
	_weapon_switch.clear()
	vacant.clear()
	dormant.clear()
	_seat_plan_prepare()
	bodies = ParticipantBodies.new()
	# A leaning body's shootable box tips with the pose the hit model tests.
	shot_boxes.lean_source = Callable(bodies, "shot_lean")
	_body_weapons.clear()
	for id: String in _ids:
		var state := Participant.new()
		state.initialize(id, not _is_human(id), seed, _recipes)
		participants[id] = state
		bodies.add(id, admin_model_of(id))
		if _start_vacant and _is_human(id):
			vacant[id] = true
		# Empty before the mode's rules are installed, so the first deal and the first count never meet them.
		if _dormant_at_start.has(id):
			vacant[id] = true
			dormant[id] = true
		var actor := Controller.new()
		actor.name = id
		movement_rules.apply_to(actor)
		add_child(actor)
		actor.set_external_driver(true)
		actor.set_controls_enabled(id == human_id)
		actor.collision_layer = 0
		actor.collision_mask = 0
		actor.set_looked_through(id == human_id)
		# Only the camera is drawn between ticks; the player's body, shots and traces stay on the tick.
		actor.set_view_smoothing_enabled(id == human_id)
		actors[id] = actor
		if state.is_bot:
			# Only under the economy, because in the sandbox "take the heaviest" would arm all with the Gatling.
			# Duel holsters for the intro, so its bots need the driver to draw again.
			var map_id: String = supplied.map_name()
			_bots.create_brain(id, state.rng_seed, profile, stance_table, loadout_profile == EconomyRules.PROFILE_ECONOMY or Gametype.gametype_for_map(map_id, requested_gametype) == Gametype.GT_DUEL)
	initialized = true
	corpses = CorpseBodies.new()
	corpses.name = "CorpseBodies"
	add_child(corpses)
	projectiles = ProjectileWorld.new()
	projectiles.name = "SharedArsenalProjectiles"
	# A missile clips MASK_SHOT (g_missile.c), so it meets a queued body as a bullet does.
	projectiles.actor_collision_mask = ShotQuery.SHOT_MASK
	add_child(projectiles)
	_combat.wire_projectiles()
	projectiles.shootable_missiles = true
	projectiles.impact_event.connect(_on_projectile_impact)
	projectiles.segment_event.connect(_on_projectile_segment)
	projectiles.missile_removed.connect(_on_missile_removed)
	var loaded_aim: Dictionary = AimDefinitionLoader.load_definitions()
	if bool(loaded_aim.get("ok", false)):
		_aim_runtime = WeaponAimRuntime.new()
		_aim_runtime.configure(loaded_aim.definitions)
		var dynamic_aim: Dictionary = DynamicAimLoader.runtime_inputs(loaded_aim.definitions)
		_aim_runtime.configure_dynamic(dynamic_aim.record, dynamic_aim.points)
		_aim_runtime.set_recoil_strength(recoil_strength)
		_aim_runtime.set_recoil_recovery(recoil_recovery)
	else:
		push_error("V2 definitions rejected: " + str(loaded_aim.get("errors", [])))
	_combat.bind_match(match_state, _ids, arena, _recipes)
	for id: String in _ids:
		_combat.add_arsenal(id)
	if loadout_profile == EconomyRules.PROFILE_ECONOMY:
		economy = MultiEconomy.new(_new_inventory_access())
		_inventory_read.bind_economy(economy)
		world_items = WorldItems.new(_new_item_world_access(), economy, projectiles, Callable(self, "_item_clock_ms"))
		world_items.trajectory_gravity = MovementSettingsLoader.trajectory_gravity()
		# `restart_match` names the mode, because the original filters the rows at every spawn pass.
		world_items.map_item_drops = supplied.item_drops()
	# Install before `restart_match`, because `configure_rules` is refused once the match is playing.
	_install_mode_rules()
	_apply_gametype_to_arsenals()
	# After the install, which replaces the rules object on four paths.
	match_state.rules.friendly_fire = MatchRules.DEFAULT_FRIENDLY_FIRE if friendly_fire else 0
	_seat_plan_apply()
	restart_match()
	explore.attach(director_host)
	plans.attach(director_host, explore, destroy)
	timing["participant_startup_us"] = Time.get_ticks_usec() - began
	return ""

func restart_match() -> void:
	if not initialized:
		return
	plans.team_planner.reset()
	if _bots.think_mode != MatchBotDriver.THINK_IN_TICK:
		_think_batch.reset()
		destroy.drop_deferred_hands()
	# Before the brains are reset, so a hand-back finds the names and sources as the takeover left them.
	_end_all_takeovers("restart")
	if is_instance_valid(arena.interactions):
		arena.interactions.reset()
	if is_instance_valid(projectiles):
		projectiles.reset_projectiles()
	match_state.start()
	_mode.reset_match()
	_fraction_ms = 0.0
	_finished_emitted = false
	_lifecycle.clear_for_restart()
	last_commands.clear()
	_movement_inputs.clear()
	_aim_modes.clear()
	_aim_poses.clear()
	_aim_instanced.clear()
	_aim_bound_keys.clear()
	_aim_tick = 0
	counters = {"ticks": 0, "shots": 0, "hits": 0, "kills": 0, "respawns": 0, "los_queries": 0, "los_reused": 0, "noises_emitted": 0, "noises_heard": 0, "los_rejected_by_geometry": 0, "glimpse_contacts": 0, "visible_observations": 0, "navigation_queries": 0, "navigation_route_ticks": 0, "memory_route_ticks": 0, "target_switches": 0, "distance_moved": 0.0, "spawn_retries": 0, "engagements": {}}
	_bots.counters = counters
	_combat.counters = counters
	_gatling.reset()
	_use_down.clear()
	_bots.forget_sightings()
	_recent_attackers.clear()
	noises.reset()
	_stride_step.reset()
	# Before `release_round_spectators` below could put a jar back into a fresh wallet.
	_mode.empty_every_jar()
	# InitBodyQue: a restart leaves no body standing (g_main.c:824).
	if is_instance_valid(corpses):
		corpses.clear()
	for id: String in _ids:
		participants[id].reset(seed)
		bodies.reset(id)
		life_generations[id] = 0
		actors[id].collision_layer = 0
		actors[id].collision_mask = 0
		actors[id].visible = false
		match_state.alive[id] = false
		_lifecycle.owe_first_placement(id)
		_reset_brain(id)
	for id: String in vacant:
		_lifecycle.waive_first_placement(id)
	# An empty seat and a player still watching do not compete for the lead. A team spectator counts as playing.
	for index: int in _ids.size():
		match_state.set_ranked(_ids[index], not vacant.has(_ids[index]) and not _is_watching(_ids[index], index))
	if economy != null:
		economy.reset_match()
	if world_items != null:
		# Set at every rematch. `G_SpawnGEntityFromSpawnVars` asks `g_gametype`, so one list serves every mode.
		world_items.gametype = match_state.gametype()
		world_items.trajectory_gravity = MovementSettingsLoader.trajectory_gravity()
		world_items.reset_match(seed)
	_mode.reset_duel_session()
	# `ClearClients(qtrue)` (`g_main.c:2732-2736`) zeroes the saved wallet, not `sessionTeam`.
	if spectators != null:
		for index: int in _ids.size():
			spectators.clear_wallet(index)
	# A team spectator is out of the round, and a restart never reaches the round's own boundary.
	_lifecycle.release_round_spectators()
	# Before the placement below, whose gate reads the team spectators this leaves.
	_mode.open_round_lead_in()
	_lifecycle.service_respawns()
	pause_match(false)
	if _think_scheduler.wanted >= 0 or bot_think_offthread or _bots.think_mode != MatchBotDriver.THINK_IN_TICK:
		var in_tree: bool = is_inside_tree()
		var think_error: String = _think_scheduler.apply(bot_think_offthread, get_world_3d() if in_tree else null, get_parent(), self,
				get_tree().process_frame if in_tree else Signal())
		if not think_error.is_empty():
			push_error("bot thinks stay in the tick: " + think_error)
	combat_event.emit({"kind": "restart"})


## Overrides `bot_think_offthread` across restarts. Returns "" when it took, or why thinks stay in the tick.
func set_think_mode(mode: int) -> String:
	var refused: String = _think_scheduler.want(mode)
	if not refused.is_empty() or not initialized:
		return refused
	var in_tree: bool = is_inside_tree()
	return _think_scheduler.apply(bot_think_offthread, get_world_3d() if in_tree else null, get_parent(), self,
			get_tree().process_frame if in_tree else Signal())


func set_recoil(strength: float, recovery: float) -> void:
	_join_think_batch()
	recoil_strength = strength
	recoil_recovery = recovery
	if _aim_runtime != null:
		_aim_runtime.set_recoil_strength(strength)
		_aim_runtime.set_recoil_recovery(recovery)


func think_mode() -> int:
	return _bots.think_mode


func think_in_flight() -> bool:
	return _think_batch.in_flight()


func join_think_batch() -> void:
	_join_think_batch()


func think_batch_stats() -> Dictionary:
	_join_think_batch()
	var result: Dictionary = _bots.think_stats.duplicate(true)
	result.merge(_think_batch.stats.duplicate(true))
	result["mode"] = _bots.think_mode
	result["mirror"] = (_think_scheduler.mirror.call("stats") as Dictionary) if _think_scheduler.mirror != null else {}
	return result


func _join_think_batch() -> void:
	if _bots.think_mode == MatchBotDriver.THINK_NEXT_TICK_WORKER and OS.get_thread_caller_id() == OS.get_main_thread_id():
		_think_batch.join()


## On `queue_free` the subtree leaves the tree before `_exit_tree` could join, and a worker think reads
## the actors' shape transforms. PREDELETE comes first. A host that uses `remove_child` pauses first.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _think_batch != null and _bots != null:
		_join_think_batch()


func _on_think_frame() -> void:
	if initialized:
		_think_scheduler.on_frame(_ids, actors)


func _think_transients() -> Array:
	var out: Array = []
	if is_instance_valid(corpses):
		for root: Variant in corpses.get("_roots"):
			if root != null and is_instance_valid(root):
				out.append(root)
	if is_instance_valid(projectiles):
		for entry: Dictionary in projectiles.get("active"):
			var body: Variant = entry.get("body")
			if body != null and is_instance_valid(body):
				out.append(body)
	for body: Variant in _gatling.get("_gatling_bodies").values():
		if body != null and is_instance_valid(body):
			out.append(body)
	return out


func _is_human(id: String) -> bool:
	return human_ids.has(id)


func occupy_slot(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.occupy_slot(id)


func vacate_slot(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.vacate_slot(id)


## No 1.1 counterpart. The name, skill and body stay with the slot.
func sleep_bot(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.sleep_bot(id)


func wake_bot(id: String, side: int) -> bool:
	_join_think_batch()
	return _lifecycle.wake_bot(id, side)


func awake_bot_count() -> int:
	return _lifecycle.awake_bot_count()


func bind_local_input(source: RefCounted) -> void:
	_command_router.bind_local_source(source)


func pause_match(value: bool) -> void:
	_join_think_batch()
	paused = value
	if value: _inventory_open_ids.clear()
	for id: String in _ids:
		participants[id].pending_command = null
		participants[id].weapon.previous_primary = false
		participants[id].weapon.previous_alternate = false
		if bot_brains.has(id):
			bot_brains[id].memory.primary_held = false
			bot_brains[id].memory.alternate_held = false
			bot_brains[id].memory.reload_held = false
		actors[id].set_controls_enabled(not paused and not _inventory_open_ids.has(id) and _is_keyboard_seat(id) and match_state.alive[id])
		if actors[id].has_method("set_menu_open"):
			actors[id].set_menu_open(paused)
		if paused:
			actors[id].velocity = Vector3.ZERO
	if paused:
		_command_router.release_pointer()
	combat_event.emit({"kind": "pause", "paused": paused})

func submit_command(id: String, command: Variant) -> bool:
	if not initialized or paused or match_state.phase != "playing" or not participants.has(id) or not match_state.alive[id]:
		return false
	if _inventory_open_ids.has(id):
		return false
	return participants[id].submit_command(command)

func _physics_process(delta: float) -> void:
	advance_simulation(delta)

func advance_simulation(delta: float) -> void:
	# Before anything else, whether or not this call ticks.
	if _bots.think_mode == MatchBotDriver.THINK_NEXT_TICK_WORKER:
		_think_batch.join()
	if not initialized or paused or match_state.phase != "playing" or not is_finite(delta) or delta <= 0.0 or delta > 1.0:
		return
	FrameProfiler.mark_physics_tick()
	FrameProfiler.begin(&"arena/tick")
	var began: int = Time.get_ticks_usec()
	if _bots.think_mode != MatchBotDriver.THINK_IN_TICK:
		FrameProfiler.begin(&"arena/owed_thinks")
		_think_batch.settle()
		destroy.apply_deferred_hands()
		FrameProfiler.end(&"arena/owed_thinks")
	if plans.team_planner_on:
		plans.team_planner.on_tick()
	timing["decision_us"] = 0
	timing["movement_us"] = 0
	timing["combat_us"] = 0
	timing["mode_us"] = 0
	_fraction_ms += delta * 1000.0
	var elapsed: int = int(floor(_fraction_ms + 0.000001))
	_fraction_ms -= elapsed
	match_state.advance_ms(elapsed)
	counters.ticks += 1
	noises.prune()
	if match_state.phase == "playing":
		FrameProfiler.begin(&"arena/respawns")
		_lifecycle.service_respawns()
		_lifecycle.tick_telefrag(elapsed)
		FrameProfiler.end(&"arena/respawns")
		if is_instance_valid(arena.interactions):
			FrameProfiler.begin(&"arena/map_interactions")
			var living: Array[CharacterBody3D] = []
			var living_ids: Array[String] = []
			for id: String in _ids:
				if match_state.alive[id]:
					living.append(actors[id])
					living_ids.append(id)
			arena.interactions.step_match(elapsed, living)
			_combat.apply_map_hurt(arena.interactions.take_hurt_touches(), living_ids)
			FrameProfiler.end(&"arena/map_interactions")
		# Outside the interactions guard, because the zones answer on a box arena with no entity world.
		FrameProfiler.begin(&"arena/round_zones")
		_mode.sweep_round_zones()
		FrameProfiler.end(&"arena/round_zones")
		_bots.begin_tick(elapsed)
		# Turns run one at a time in roster order, so a player shot dead earlier in the tick gets no live turn.
		var bots_began: bool = not before_first_bot_turn.is_valid()
		for id: String in _ids:
			if match_state.phase != "playing":
				break
			if not bots_began and not _is_human(id):
				bots_began = true
				before_first_bot_turn.call()
			if not match_state.alive[id]:
				if _is_keyboard_seat(id) and not _command_router.has(id):
					# The click that asks to come back must not be the first shot of the new life. This is
					# skipped while they drive a bot, whose sample reads the same buttons.
					_command_router.hold_local_buttons()
				continue
			var state: RefCounted = participants[id]
			var actor: CharacterBody3D = actors[id]
			var section_start: int = Time.get_ticks_usec()
			FrameProfiler.begin(&"arena/decisions")
			# Read once for the whole turn, so a takeover ended by this step's kill does not change who is asked.
			var source: Variant = _command_router.providers.get(id)
			if source is Callable:
				source = _command_router.source_for(id)
			# A bot a dead player drives takes no command, buying or weapon choice from its brain.
			var driver_seat: bool = driven.has(id)
			var thinks: bool = state.is_bot and not driver_seat and (source != null or _bots.bot_thinks_now(id))
			if thinks:
				# BotCheckBuy runs before the action state, so a gun bought now can fire this tick.
				FrameProfiler.begin(&"decide/buy")
				bot_brains[id].loadout.step(self, match_state.elapsed_ms)
				FrameProfiler.end(&"decide/buy")
			var command: RefCounted = state.consume_pending_command()
			# The commonest turn skips `route`. `numbered` still numbers it, so one owner keeps the sequence.
			var replay_turn: bool = command == null and not thinks and state.is_bot and source == null and not driver_seat
			# The first turn after an owed think lands is validated as a think's, never replayed.
			var fresh: bool = false
			if _bots.think_mode != MatchBotDriver.THINK_IN_TICK and state.is_bot and _bots.take_fresh(id):
				fresh = true
				replay_turn = false
			if replay_turn:
				FrameProfiler.begin(&"decide/command")
				command = _bots.replay_command(id, elapsed)
				FrameProfiler.end(&"decide/command")
				command = _command_router.numbered(state, command, true)
			var route: int = CommandRouter.ROUTE_PENDING if replay_turn else CommandRouter.route(command != null, state.is_bot, source != null, driver_seat, driver_seat and _is_keyboard_seat(id))
			if route != CommandRouter.ROUTE_PENDING:
				if route == CommandRouter.ROUTE_BRAIN:
					FrameProfiler.begin(&"decide/command")
					command = _bots.bot_command(id, elapsed, thinks)
					FrameProfiler.end(&"decide/command")
				elif route == CommandRouter.ROUTE_PROVIDER:
					command = _command_router.next_command(source, id, elapsed)
				elif route == CommandRouter.ROUTE_DRIVER_IDLE:
					# With nobody at the keyboard, the driven bot stands still with the aim it has.
					command = _takeover.driver_idle_command(id)
				else:
					var dual: bool = state.loadout.is_dual_wield()
					command = _command_router.local_command(id, actor, actor.accepts_local_input() and not _inventory_open_ids.has(id), dual)
				if command != null:
					# A replay between thinks only steers what the think validated, so it is taken as is.
					command = _command_router.numbered(state, command, route == CommandRouter.ROUTE_BRAIN and not thinks and not fresh)
				if command == null:
					timing.decision_us += Time.get_ticks_usec() - section_start
					FrameProfiler.end(&"arena/decisions")
					continue
			timing.decision_us += Time.get_ticks_usec() - section_start
			FrameProfiler.end(&"arena/decisions")
			_run_participant_step(id, state, actor, command, elapsed, delta)
			# A remote client is stepped once for every command that has arrived, because it already lived them.
			for _extra_step: int in MAX_EXTRA_STEPS:
				if match_state.phase != "playing" or not match_state.alive[id] or not _command_router.wants_catch_up(source):
					break
				var extra: RefCounted = _command_router.next_command(source, id, elapsed)
				if extra != null:
					extra = _command_router.numbered(state, extra, false)
				if extra == null:
					break
				_run_participant_step(id, state, actor, extra, elapsed, delta)
		# Gatling_Think runs for every gun after the clients' turns.
		_gatling.advance_standing_guns()
		_gatling.publish_gatling_changes()
		if world_items != null:
			FrameProfiler.begin(&"arena/items")
			world_items.step(elapsed)
			# Drained once, so a client rebuilds the world in the registry's order.
			_publish_item_changes()
			FrameProfiler.end(&"arena/items")
		if is_instance_valid(projectiles):
			FrameProfiler.begin(&"arena/projectiles")
			var missiles: bool = not projectiles.active.is_empty()
			if missiles:
				shot_boxes.begin(actors.values())
			projectiles.advance(elapsed)
			if missiles:
				shot_boxes.end()
			FrameProfiler.end(&"arena/projectiles")
		bodies.advance_dead(elapsed)
		# BodySink for the bodies the queue holds. They sink, then they go.
		if is_instance_valid(corpses):
			corpses.advance(match_state.elapsed_ms)
		# Before the mode's check, as `ClientThink_real` runs before `CheckRound` in `G_RunFrame`.
		_lifecycle.tick_team_exits()
		_tick_mode()
	_finish_if_needed()
	timing["simulation_us"] = Time.get_ticks_usec() - began
	_bots.adapt_think_rate(int(timing["simulation_us"]))
	FrameProfiler.gauge(&"living actors", float(_ids.size()))
	FrameProfiler.end(&"arena/tick")

## Timed every tick, whether the cadence was due or not.
func _tick_mode() -> void:
	var began: int = Time.get_ticks_usec()
	_mode.tick()
	timing["mode_us"] = Time.get_ticks_usec() - began


func _install_mode_rules() -> void:
	_mode.configure(arena, requested_gametype, br_teamrole, _time_limit_was_asked_for, _frag_limit_was_asked_for, _score_limit, _duel_limit, br_respawns, br_tickets, br_wave_seconds)
	_mode.install_mode_rules()


## Only Duel changes anything. `FireWeapon`'s gametype block (`g_weapon.c:1954-1968`) scales every
## weapon but the Peacemaker, and `BodySink`'s Duel clauses (`g_client.c:681-698`) keep bodies.
func _apply_gametype_to_arsenals() -> void:
	var gametype: int = match_state.gametype()
	_combat.apply_gametype(gametype)
	if is_instance_valid(corpses):
		corpses.queue.no_sink = duel_schedule != null


func duel_print_of(index: int) -> Dictionary:
	return _mode.duel_print_of(index)


## `team s`, in every mode.
func request_spectate(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.request_spectate(id)


## `team free`/`team join`. In a round mode the player becomes a team spectator of the emptier side.
func request_join_play(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.request_join_play(id)


## `team red`/`team blue`/`team auto` (`Cmd_Team_f`, `g_cmds.c:1069-1175`; `SetTeam`, `:616-921`).
## The answer, the gate order and the balance rule are in the design document.
func request_team_switch(id: String, team: String) -> Dictionary:
	_join_think_batch()
	return _seat_request(id, team, "own")


## No 1.1 counterpart. `caller`: "own", "admin" (never refused for clock, balance or a full side),
## or "join" (makes a connecting player's open slot a seat on `side` and occupies nothing here).
func _seat_request(id: String, side: String, caller: String) -> Dictionary:
	if caller == "join":
		return _seat_join(id, side)
	return _switch_side(id, side, caller == "admin")


## `forced`, the admin's hand, passes the clock, a pause, `unbalanced` and `full`, and stores no
## clock and runs no balance rule. With seats accounted, the open seat they take goes to their old side.
func _switch_side(id: String, team: String, forced: bool) -> Dictionary:
	var index: int = _ids.find(id)
	if not initialized or spectators == null or index < 0 or not participants.has(id) \
			or vacant.has(id) or match_state.phase != "playing":
		return _switch_answer(SWITCH_NOT_SEATED, TeamState.TEAM_NONE, TeamState.TEAM_NONE)
	if _team_state == null:
		return _switch_answer(SWITCH_NO_TEAMS, TeamState.TEAM_NONE, TeamState.TEAM_NONE)
	# A player behind a camera who still holds a side (a round mode's corpse) is not on it.
	var real_spectator: bool = _is_watching(id, index) or _team_state.team_of(index) == TeamState.TEAM_SPECTATOR
	var from_side: int = TeamState.TEAM_SPECTATOR if real_spectator else _side_of_team(_team_state.team_of(index))
	if paused and not forced:
		return _switch_answer(SWITCH_PAUSED, from_side, TeamState.TEAM_NONE)
	var asked: int = SeatDesk.asked_side(team)
	if asked == TeamState.TEAM_NONE:
		return _switch_answer(SWITCH_BAD_TEAM, from_side, TeamState.TEAM_NONE)
	if not forced and _lifecycle.team_switch_wait_ms(id) > 0:
		return _switch_answer(SWITCH_TOO_SOON, from_side, TeamState.TEAM_NONE)
	var to_side: int = _pick_side(index) if asked == TeamState.TEAM_FREE else asked
	if to_side == from_side:
		return _switch_answer(SWITCH_SAME_SIDE, from_side, to_side)
	var plan: Dictionary = _seats.plan_seat(id, to_side, forced)
	# `g_teamForceBalance` (`g_cmds.c:721-762`), stricter here; it stores no clock.
	if _balance.refuses_move(id, to_side, plan, forced):
		return _switch_answer(SWITCH_UNBALANCED, from_side, to_side)
	if str(plan["kind"]) == SeatPolicy.SEAT_FULL:
		return _switch_answer(SWITCH_FULL, from_side, to_side)
	# Once nothing can refuse, a player leaving their side hands their bot back, and a moved bot is nobody's to drive.
	end_takeover(driven_bot_of(id), "left")
	end_takeover(id, "admin")
	if real_spectator:
		_lifecycle.join_play(id, index, to_side)
		if _round_rules == null:
			_team_state.set_team(index, to_side)
			# Their stashed score came back in `join_play` and stays (`g_cmds.c:916-918`).
			_lifecycle.begin_again_on_the_spot(id, true)
		combat_event.emit({"kind": "join_play", "actor_id": id, "time_ms": match_state.elapsed_ms})
	elif _lifecycle.switches_at_once(id, index):
		_lifecycle.switch_at_once(id, index, to_side)
	else:
		_lifecycle.move_to_side(id, index, to_side)
	_lifecycle.cancel_pending_side(id)
	if not forced:
		_lifecycle.stamp_team_switch(id, TEAM_SWITCH_COOLDOWN_MS)
	_lifecycle.emit_team_switch(id, from_side, to_side)
	_seats.apply_seat_plan(id, plan, to_side, from_side)
	_seats.after_seat_change()
	var replaced: Dictionary = {} if forced else _balance.replace_a_bot(id, to_side)
	return _switch_answer(SWITCH_OK, from_side, to_side, str(replaced.get("bot", "")), str(replaced.get("when", "")))


func team_switch_wait_ms(id: String) -> int:
	return _lifecycle.team_switch_wait_ms(id)


## The takeover is a port addition. A player dead this round drives a living bot of their side, which
## keeps all it has but its command source and shown name. The rules are in `takeover_runtime.gd`.
const TAKE_OVER_OK := TakeoverRuntime.TAKE_OVER_OK
const TAKE_OVER_NOT_ROUND_MODE := TakeoverRuntime.TAKE_OVER_NOT_ROUND_MODE
const TAKE_OVER_PAUSED := TakeoverRuntime.TAKE_OVER_PAUSED
const TAKE_OVER_NOT_HUMAN := TakeoverRuntime.TAKE_OVER_NOT_HUMAN
const TAKE_OVER_NOT_DEAD_THIS_ROUND := TakeoverRuntime.TAKE_OVER_NOT_DEAD_THIS_ROUND
const TAKE_OVER_NOT_A_BOT := TakeoverRuntime.TAKE_OVER_NOT_A_BOT
const TAKE_OVER_TARGET_DEAD := TakeoverRuntime.TAKE_OVER_TARGET_DEAD
const TAKE_OVER_OTHER_SIDE := TakeoverRuntime.TAKE_OVER_OTHER_SIDE
const TAKE_OVER_ALREADY_DRIVEN := TakeoverRuntime.TAKE_OVER_ALREADY_DRIVEN
const TAKE_OVER_ALREADY_DRIVING := TakeoverRuntime.TAKE_OVER_ALREADY_DRIVING
const TAKE_OVER_ROUND_OVER := TakeoverRuntime.TAKE_OVER_ROUND_OVER
var driven: Dictionary = {}
var _balance: TeamBalance = _new_team_balance()
var _seats: SeatPolicy = _new_seat_policy()
var _seat_desk: SeatDesk = _new_seat_desk()
var _takeover: TakeoverRuntime = _new_takeover()


func driver_of(bot_id: String) -> String:
	return _takeover.driver_of(bot_id)


func driven_bot_of(human_id: String) -> String:
	return _takeover.driven_bot_of(human_id)


## Used for purchases, picks, the Gatling and harmlessness. Timers, round exits and `is_bot` read `_is_human`.
func _acts_as_human(id: String) -> bool:
	return _is_human(id) or driven.has(id)


func request_take_over(id: String, target_id: String) -> Dictionary:
	return _takeover.request_take_over(id, target_id)


func _is_keyboard_seat(id: String) -> bool:
	return _takeover.is_keyboard_seat(id)


func view_owner_id() -> String:
	return _takeover.view_owner_id()


func can_take_over(id: String, target_id: String) -> bool:
	return _takeover.can_take_over(id, target_id)


## The one place a takeover ends. True when one was ended.
func end_takeover(bot_id: String, reason: String = "") -> bool:
	return _takeover.end_takeover(bot_id, reason)


func _end_all_takeovers(reason: String) -> void:
	_takeover.end_all_takeovers(reason)


func submit_driver_command(human_id: String, command: Variant) -> bool:
	return _takeover.submit_driver_command(human_id, command)


func _switch_answer(reason: String, from_side: int, to_side: int, bot_moved: String = "", bot_when: String = "") -> Dictionary:
	return SeatDesk.switch_answer(reason, from_side, to_side, bot_moved, bot_when)


static func _side_of_team(team: int) -> int:
	return ParticipantLifecycle.side_of_team(team)


func _is_watching(id: String, index: int) -> bool:
	return _lifecycle.is_watching(id, index)


func set_team_balance_enforced(enforced: bool) -> void:
	team_balance_enforced = enforced


## No 1.1 counterpart. "red" and "blue" run `_switch_side` forced. A bot is refused the stands
## (`bad_team`), and "free" is the way back from them in a mode without sides.
func admin_move(id: String, side: String) -> Dictionary:
	_join_think_batch()
	var answer: Dictionary
	match side:
		"red", "blue":
			answer = _seat_request(id, side, "admin")
		"spectator", "free":
			answer = _admin_watch_or_return(id, side == "spectator")
		_:
			answer = _switch_answer(SWITCH_BAD_TEAM, TeamState.TEAM_NONE, TeamState.TEAM_NONE)
	var accepted: bool = bool(answer["accepted"])
	return {"accepted": accepted, "reason": "" if accepted else str(answer["reason"])}


func _admin_watch_or_return(id: String, to_stands: bool) -> Dictionary:
	var none: int = TeamState.TEAM_NONE
	if not initialized or spectators == null or not participants.has(id) or vacant.has(id) \
			or _ids.find(id) < 0 or match_state.phase != "playing":
		return _switch_answer(SWITCH_NOT_SEATED, none, none)
	if to_stands:
		if not _is_human(id):
			return _switch_answer(SWITCH_BAD_TEAM, none, none)
		return _switch_answer(SWITCH_OK if request_spectate(id) else SWITCH_SAME_SIDE, none, none)
	if _team_state != null:
		return _switch_answer(SWITCH_BAD_TEAM, none, none)
	return _switch_answer(SWITCH_OK if request_join_play(id) else SWITCH_SAME_SIDE, none, none)


## A team spectator is on their side, a moving bot on its new one, a vacant slot on its last player's.
func admin_side_of(id: String) -> String:
	var index: int = _ids.find(id)
	if index < 0:
		return ""
	var watching: bool = _is_watching(id, index)
	if _team_state == null:
		return "spectator" if watching else "free"
	var team: int = _team_state.team_of(index)
	if watching or team == TeamState.TEAM_SPECTATOR:
		return "spectator"
	match _side_of_team(team):
		TeamState.TEAM_RED:
			return "red"
		TeamState.TEAM_BLUE:
			return "blue"
	return "spectator"


func admin_teams() -> Dictionary:
	if _team_state == null:
		return {}
	return {
		"names": {"red": _team_state.red_name(), "blue": _team_state.blue_name()},
		"scores": {"red": _team_state.team_score(TeamState.TEAM_RED), "blue": _team_state.team_score(TeamState.TEAM_BLUE)},
	}


func _is_open_seat(id: String) -> bool:
	return _seats.is_open_seat(id)


func _seat_side(id: String) -> int:
	return _seats.seat_side(id)


func _open_seats_on(side: int) -> Array[String]:
	return _seats.open_seats_on(side)


func _free_dormant_bots() -> Array[String]:
	return _seats.free_dormant_bots()


func _fillers_on(side: int) -> Array[String]:
	return _seats.fillers_on(side)


func _after_seat_change() -> void:
	_seats.after_seat_change()


func admin_fill_short() -> int:
	return _seats.admin_fill_short()


func seat_for_join() -> Dictionary:
	return _seat_desk.seat_for_join()


func _seat_join(id: String, side_token: String) -> Dictionary:
	return _seat_desk.seat_join(id, side_token)


func admin_add_bot(side: String) -> Dictionary:
	return _seats.admin_add_bot(side)


func admin_remove_bot(id: String) -> Dictionary:
	return _seats.admin_remove_bot(id)


func admin_open_seat(side: String) -> Dictionary:
	return _seats.admin_open_seat(side)


func admin_close_seat(id: String) -> Dictionary:
	return _seats.admin_close_seat(id)


func admin_bots_option() -> String:
	return _seats.admin_bots_option()


func admin_set_bots_option(value: String) -> Dictionary:
	return _seats.admin_set_bots_option(value)


func admin_model_of(id: String) -> String:
	return _admin_settings.admin_model_of(id)


func admin_set_model(id: String, model: String) -> Dictionary:
	return _admin_settings.admin_set_model(id, model)


func _apply_admin_model(id: String) -> void:
	_admin_settings.apply_admin_model(id)


func admin_skill_of(id: String) -> String:
	return _admin_settings.admin_skill_of(id)


func admin_skills() -> Array:
	return _admin_settings.admin_skills()


func admin_set_skill(id: String, skill: String) -> Dictionary:
	return _admin_settings.admin_set_skill(id, skill)


func admin_limit_id() -> String:
	return _admin_settings.admin_limit_id()


func admin_limit() -> int:
	return _admin_settings.admin_limit()


func admin_time_limit_seconds() -> int:
	return _admin_settings.admin_time_limit_seconds()


func admin_set_limit(kind: String, value: Variant) -> Dictionary:
	return _admin_settings.admin_set_limit(kind, value)


func admin_set_friendly_fire(on: bool) -> Dictionary:
	return _admin_settings.admin_set_friendly_fire(on)


## The admin's hand-set seats as JSON-safe data; the format is in the design document.
func export_seat_plan() -> Dictionary:
	if not initialized:
		return {}
	var seats: Array = []
	for id: String in _ids:
		seats.append(_plan_seat_of(id))
	return {
		"version": SeatPlanCarry.SEAT_PLAN_VERSION,
		"gametype": Gametype.catalogue_id_for(match_state.gametype()),
		"has_sides": _team_state != null,
		"seats_bounded": seats_bounded,
		"bots": _seats.bots_option,
		"team_balance": "enforced" if team_balance_enforced else "free",
		"friendly_fire": friendly_fire,
		"limits": _admin_limits.duplicate(),
		"seats": seats,
		"filler_off": _seats.plan_filler_off(),
		"debts": _seats.plan_debts(),
	}


func _plan_seat_of(id: String) -> Dictionary:
	var human: bool = _is_human(id)
	var seat: Dictionary = {"id": id, "kind": "human" if human else "bot"}
	if dormant.has(id):
		seat["state"] = "closed" if human else "asleep"
	elif human:
		seat["state"] = "taken" if (not vacant.has(id) or reserved_seats.has(id)) else "open"
		seat["side"] = _plan_side_of(id)
	else:
		seat["state"] = "awake"
		seat["side"] = _plan_side_of(id)
		if _seats.filler.has(id):
			seat["filler"] = true
	if _admin_models.has(id):
		seat["model"] = str(_admin_models[id])
	if _bot_skills.has(id):
		seat["skill"] = str(_bot_skills[id])
	return seat


func _plan_side_of(id: String) -> String:
	if _team_state != null and _lifecycle.has_pending_side(id):
		return SeatPolicy.side_token(_lifecycle.pending_side_of(id))
	return admin_side_of(id)


## Before `initialize_match`. Checked whole, never half applied; unknown ids are ignored.
func import_seat_plan(plan: Dictionary) -> String:
	if initialized:
		return "already_initialized"
	var clean: Variant = SeatPlanCarry.parse_seat_plan(plan)
	if clean == null:
		return SeatPlanCarry.PLAN_BAD
	_seat_plan = clean as Dictionary
	return ""


func _seat_plan_prepare() -> void:
	if _seat_plan.is_empty():
		return
	var seats: Dictionary = _seat_plan["seats"]
	for id: String in _ids:
		if not seats.has(id):
			continue
		var seat: Dictionary = seats[id]
		var asleep: bool = ["asleep", "closed"].has(str(seat["state"]))
		if asleep and not _dormant_at_start.has(id):
			_dormant_at_start.append(id)
		elif not asleep and _dormant_at_start.has(id):
			_dormant_at_start.erase(id)
		if seat.has("model"):
			_admin_models[id] = str(seat["model"])


## The seat rules run last so the fillers match the seats.
func _seat_plan_apply() -> void:
	if _seat_plan.is_empty():
		return
	var plan: Dictionary = _seat_plan
	var seats: Dictionary = plan["seats"]
	if plan.has("friendly_fire"):
		friendly_fire = bool(plan["friendly_fire"])
		match_state.rules.friendly_fire = MatchRules.DEFAULT_FRIENDLY_FIRE if friendly_fire else 0
	if plan.has("team_balance"):
		team_balance_enforced = str(plan["team_balance"]) == "enforced"
	_seats.apply_plan_options(plan)
	# Every limit is kept for a later mode; the one this mode reads is written now.
	var limits: Dictionary = plan["limits"]
	_admin_limits = limits.duplicate()
	if limits.has(admin_limit_id()):
		match_state.frag_limit = int(limits[admin_limit_id()])
	if limits.has("time_limit"):
		match_state.set_time_limit_ms(int(limits["time_limit"]) * 1000)
	for id: String in _ids:
		if not bot_brains.has(id) or not seats.has(id) or not (seats[id] as Dictionary).has("skill"):
			continue
		var skill: String = str((seats[id] as Dictionary)["skill"])
		var profile: RefCounted = BotProfileLoad.load_profile(skill, bot_config_path, stance_table)["profile"]
		if profile != null:
			bot_brains[id].policy.profile = profile
			_bot_skills[id] = skill
	_seat_plan_sides(seats)
	_seats.apply_plan_seats(plan, seats)
	_seat_plan = {}
	_seats.after_seat_change()


## The rest are dealt by `pick_team` in roster order; a sleeping slot is dealt nothing.
func _seat_plan_sides(seats: Dictionary) -> void:
	if _team_state == null:
		return
	var planned: Dictionary = {}
	for index: int in _ids.size():
		var id: String = _ids[index]
		if dormant.has(id) or not seats.has(id):
			continue
		match str((seats[id] as Dictionary).get("side", "")):
			"red":
				planned[index] = TeamState.TEAM_RED
			"blue":
				planned[index] = TeamState.TEAM_BLUE
			"spectator":
				planned[index] = TeamState.TEAM_SPECTATOR
	if planned.is_empty():
		return
	# Everyone counts while the sides are dealt, as at install; empty seats stop at `refresh_team_membership`.
	var dealt: Array[int] = []
	for index: int in _ids.size():
		_team_state.set_eligible(index, true)
		if dormant.has(_ids[index]):
			continue
		if planned.has(index):
			_team_state.set_team(index, int(planned[index]))
		else:
			_team_state.set_team(index, TeamState.TEAM_FREE)
			dealt.append(index)
	for index: int in dealt:
		_team_state.set_team(index, _team_state.pick_team(index))
	_mode.refresh_team_membership()


func reseat_held(id: String) -> bool:
	return _seat_desk.reseat_held(id)


func reserve_join_seat() -> Dictionary:
	return _seat_desk.reserve_join_seat()


func activate_seat(slot: String, provider: RefCounted) -> void:
	_seat_desk.activate_seat(slot, provider)


func release_seat(slot: String) -> void:
	_seat_desk.release_seat(slot)


func hold_seat(slot: String) -> void:
	_seat_desk.hold_seat(slot)


## `g_session` as the wire carries it to a Duel client (`g_client.c:674-679`).
func duel_epoch() -> int:
	return _duel_epoch


func _in_freeze_time() -> bool:
	return _mode.in_freeze_time()


## `PickTeam` (`g_client.c:1027-1049`) counting the bots' pending moves.
func _pick_side(index: int) -> int:
	var blue: int = _team_state.side_count(TeamState.TEAM_BLUE, index) + _balance.pending_delta(TeamState.TEAM_BLUE)
	var red: int = _team_state.side_count(TeamState.TEAM_RED, index) + _balance.pending_delta(TeamState.TEAM_RED)
	if blue > red:
		return TeamState.TEAM_RED
	if red > blue:
		return TeamState.TEAM_BLUE
	if _team_state.team_score(TeamState.TEAM_BLUE) > _team_state.team_score(TeamState.TEAM_RED):
		return TeamState.TEAM_RED
	return TeamState.TEAM_BLUE


## The slot every replica and wire record is keyed by, or -1. It walks the roster, so keep it out of the tick.
func roster_index(id: String) -> int:
	return _ids.find(id)


func roster_id(index: int) -> String:
	return _ids[index] if index >= 0 and index < _ids.size() else ""


## `SetTeam(ent, "s")` on a button press (`g_active.c:1809-1821`, `:1833-1845`).
func request_duel_spectate(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.request_duel_spectate(id)


## `g_active.c:1576-1591`. A bot's loadout driver asks it here by name.
func _duel_intro_frozen(id: String) -> bool:
	return _mode.duel_intro_frozen(id)


func _run_participant_step(id: String, state: RefCounted, actor: CharacterBody3D, command: RefCounted, elapsed: int, delta: float) -> void:
	last_commands[id] = command
	var wire_sequence: int = _command_router.wire_sequence(id, command)
	var section_start: int = Time.get_ticks_usec()
	FrameProfiler.begin(&"arena/movement")
	var movement: RefCounted = _movement_inputs.get(id)
	if movement == null:
		movement = Movement.new()
		_movement_inputs[id] = movement
	# Read through a flag, not written into the command, because a bot's command object is replayed between thinks.
	# Pmove still runs, so a body frozen in the air still falls, as the source's does.
	var duel_intro: bool = _duel_intro_frozen(id)
	var frozen: bool = duel_intro or _mode.round_frozen(id)
	# `pm.ps->weapon = WP_NONE` every frame (`g_active.c:1583-1585`). Otherwise a pistol bought
	# during the intro would be in their hands at once, and a bot would draw on its next think.
	if duel_intro and state.loadout != null:
		state.loadout.holster()
	movement.move = Vector2.ZERO if frozen else command.move
	movement.jump_held = command.jump_held and not frozen
	movement.crouch_held = command.crouch_held and not frozen
	movement.walk_held = command.walk_held and not frozen
	movement.lean = 0.0 if frozen else command.lean
	movement.reload_active = state.weapon.reloading
	# Not `command.sequence`, which also counts neutral commands and would change the velocity split.
	movement.sequence = wire_sequence
	FrameProfiler.begin(&"movement/apply_aim")
	actor.apply_aim(command.aim_yaw, command.aim_pitch)
	FrameProfiler.end(&"movement/apply_aim")
	var use_edge: bool = bool(command.use_held) and not frozen and not bool(_use_down.get(id, false))
	_use_down[id] = bool(command.use_held) and not frozen
	var gun_before: bool = not _gunner_gun.is_empty() and not str(_gunner_gun.get(id, "")).is_empty()
	FrameProfiler.begin(&"movement/gatling")
	var held_at_gun: bool = _gatling.advance_gatling_mount(id, state, actor, command, use_edge, elapsed)
	FrameProfiler.end(&"movement/gatling")
	if is_instance_valid(arena.interactions):
		# One press uses one thing, so a press that took over a gun is spent.
		var door_use: bool = use_edge and (gun_before or _gunner_gun.is_empty() or str(_gunner_gun.get(id, "")).is_empty())
		# Only this host's own bots open a door without Activate: SVF_BOT (g_active.c:397-402).
		var bot_moving: bool = state.is_bot and not driven.has(id) and (command.move != Vector2.ZERO or bot_brains[id].follower.query_reason == "approach_dynamic_obstacle")
		FrameProfiler.begin(&"movement/map_actor")
		arena.interactions.prepare_actor(id, actor, _is_keyboard_seat(id), bot_moving, door_use)
		# A door still opening near a parked bot restarts its 3 s timeout. 2.5 m: route points lie
		# 0.5-1.5 m apart and a panel carries its box about a metre off.
		const STUB_DOOR_RADIUS_M: float = 2.5
		if state.is_bot and not driven.has(id) and bot_brains[id].follower.query_reason == "approach_dynamic_obstacle" \
				and arena.interactions.has_method("door_moving_near") \
				and arena.interactions.door_moving_near(actor, STUB_DOOR_RADIUS_M):
			bot_brains[id].follower.hold_stub(match_state.elapsed_ms)
		FrameProfiler.end(&"movement/map_actor")
	var before: Vector3 = actor.global_position
	var holds_gatling: bool = state.loadout != null and state.loadout.selected_weapon == "gatling"
	var stepped: bool = false
	if held_at_gun or (holds_gatling and _gatling.gatling_holds_actor(state)):
		actor.velocity = Vector3.ZERO
	else:
		FrameProfiler.begin(&"movement/step")
		actor.advance_command(movement, delta)
		FrameProfiler.end(&"movement/step")
		stepped = true
	var displacement: Vector3 = actor.global_position - before
	# Horizontal locomotion only, because initial floor settling is no evidence that a bot moved.
	var travelled: float = Vector2(displacement.x, displacement.z).length()
	counters.distance_moved += travelled
	FrameProfiler.begin(&"movement/footfall")
	_advance_footfall(id, actor, travelled, command)
	FrameProfiler.end(&"movement/footfall")
	FrameProfiler.begin(&"movement/water")
	_advance_water(id, actor)
	FrameProfiler.end(&"movement/water")
	if stepped:
		FrameProfiler.begin(&"movement/fall")
		_advance_fall(id, actor)
		FrameProfiler.end(&"movement/fall")
	FrameProfiler.begin(&"movement/aim")
	var aim_ready: bool = _weapon_turn.advance_authoritative_aim(id, actor, state.loadout, command, elapsed)
	FrameProfiler.end(&"movement/aim")
	timing.movement_us += Time.get_ticks_usec() - section_start
	FrameProfiler.end(&"arena/movement")
	section_start = Time.get_ticks_usec()
	FrameProfiler.begin(&"arena/combat")
	var turned: Vector2i = _weapon_turn.step(id, state, actor, command, elapsed, delta, frozen, aim_ready, wire_sequence)
	var fired: int = turned.x
	var reloaded: int = turned.y
	if match_state.alive[id]:
		FrameProfiler.begin(&"combat/body")
		_advance_body(id, state, actor, command, elapsed, fired, reloaded)
		FrameProfiler.end(&"combat/body")
	if match_state.phase == "playing" and actor.global_position.y < arena.world_min_y and match_state.alive[id]:
		state.target.apply_raw_damage(state.target.health)
		_lifecycle.settle_death(id, "", {"cause": DeathRecord.CAUSE_FALL})
	timing.combat_us += Time.get_ticks_usec() - section_start
	FrameProfiler.end(&"arena/combat")


func is_respawn_locked(id: String) -> bool:
	return _respawn_locked.has(id)


## Runs the animation clock where ClientThink_real does, after pmove and the weapon. The stance is
## read only on the body's 20 Hz server frame.
func _advance_body(id: String, state: RefCounted, actor: CharacterBody3D, command: RefCounted, elapsed: int, fired: int, reloaded: int) -> void:
	var changed: bool = false
	if state.loadout != null and state.loadout.selected_instance_id != _body_weapons.get(id, state.loadout.selected_instance_id):
		changed = true
		_body_weapons[id] = state.loadout.selected_instance_id
	if not bodies.turn(id, elapsed, command, actor, fired, reloaded, changed):
		return
	var live_state: Variant = state.loadout.selected_state() if state.loadout != null else state.weapon
	var ready: bool = live_state == null or (not _state_flag(live_state, "reloading") and _state_number(live_state, "cooldown_ms") <= 0)
	bodies.frame(id, command, actor, _animation_stance(state, live_state), ready)


func _animation_stance(state: RefCounted, live_state: Variant) -> int:
	if state.loadout == null:
		return AnimState.STANCE_PISTOL
	var selected: String = str(state.loadout.selected_weapon)
	var source_id: String = _weapon_traits.source_id(selected)
	var dual: bool = live_state is DualPistolState
	var built: bool = selected == "gatling" and live_state != null and _state_flag(live_state, "deployed")
	var throw_mode: bool = selected == "knife" and live_state != null and str(live_state.get("mode")) == "throw"
	return AnimState.stance_for_weapon(source_id, _weapon_traits, dual, built, throw_mode)


func _held_instance(state: RefCounted) -> String:
	return str(state.loadout.selected_instance_id) if state.loadout != null else ""


## Starts, or redirects, a change of gun; the loadout already holds the new one. The whole change
## is dead time for the trigger: WP_ANIM_DROP then WP_ANIM_CHANGE (`bg_pmove.c:1990`, `:2151`).
func _begin_weapon_switch(id: String, from_weapon: String, from_instance: String) -> void:
	if not participants.has(id) or participants[id].loadout == null:
		return
	var loadout: RefCounted = participants[id].loadout
	_weapon_switch.begin(id, from_weapon, from_instance, str(loadout.selected_weapon), str(loadout.selected_instance_id))


func weapon_switch_state(id: String) -> Dictionary:
	return _weapon_switch.state(id)


func is_weapon_switching(id: String) -> bool:
	return _weapon_switch.is_switching(id)


## A diagnostic lab times it by this name.
func _publish_authoritative_aim(id: String, actor: CharacterBody3D, bindings: Array[Dictionary]) -> bool:
	return _weapon_turn.publish_authoritative_aim(id, actor, bindings)


func authoritative_aim_state(id: String) -> Dictionary:
	return _weapon_turn.authoritative_aim_state(id)


func _clip_size(weapon_id: String) -> int:
	return int(_clip_sizes.get(_weapon_traits.source_id(weapon_id), 0))


func _standing_spread_of(id: String, weapon_id: String) -> float:
	var combat: ArsenalCombat = _combats.get(id) as ArsenalCombat
	var profile: int = combat.spread_profile if combat != null else 0
	if not _standing_spread.has(profile):
		_standing_spread[profile] = {}
	var by_weapon: Dictionary = _standing_spread[profile]
	if not by_weapon.has(weapon_id):
		var source_id: String = _weapon_traits.source_id(weapon_id)
		var recipe: Dictionary = {}
		for candidate: Dictionary in _recipes:
			if str(candidate.get("id", "")) == source_id:
				recipe = candidate
				break
		by_weapon[weapon_id] = BotWeaponClass.standing_spread(source_id, recipe, profile)
	return float(by_weapon[weapon_id])


## `kind`: `Observation.OFFERED_GOAL_KINDS`. With `hold` the bot watches there until withdrawn.
func offer_bot_goal(id: String, point: Vector3, kind: String, hold: bool = false, focus: bool = false) -> bool:
	_join_think_batch()
	return _bots.offer_bot_goal(id, point, kind, hold, focus)


func set_bot_goal_yaw(id: String, yaw: float) -> bool:
	_join_think_batch()
	return _bots.set_bot_goal_yaw(id, yaw)


func withdraw_bot_goal(id: String) -> void:
	_join_think_batch()
	_bots.withdraw_bot_goal(id)


func withdraw_bot_goal_if(id: String, kind: String, point: Vector3) -> bool:
	if not _bots.holds_goal(id, kind, point):
		return false
	_join_think_batch()
	return _bots.withdraw_bot_goal_if(id, kind, point)


func withdraw_bot_goal_of_kind(id: String, kind: String) -> bool:
	if not _bots.holds_goal_of_kind(id, kind):
		return false
	_join_think_batch()
	return _bots.withdraw_bot_goal_of_kind(id, kind)


func visible_opponents(id: String) -> Array[Dictionary]:
	if not initialized:
		return []
	_join_think_batch()
	return _bots.visible_opponents(id)


func _advance_footfall(id: String, actor: CharacterBody3D, travelled: float, command: RefCounted) -> void:
	if not _stride_step.advance(id, actor, travelled):
		return
	var level: int = int(actor.call("get_water_level"))
	# The dry step sounds only for a player neither ducked nor walking (bg_pmove.c:1826); a splash
	# plays whatever they are doing.
	var running: bool = not bool(command.crouch_held) and not bool(command.walk_held)
	combat_event.emit({"kind": "stride", "actor_id": id, "water_level": level, "running": running, "position": actor.global_position})
	noises.emit_step(id, actor.global_position, bool(command.crouch_held), bool(command.walk_held))


## P_WorldEffects' result. Its DAMAGE_NO_ARMOR needs nothing here, because armour absorbs only shot damage.
func _advance_water(id: String, actor: CharacterBody3D) -> void:
	var events: Array = _water_step.collect(actor, id, _combat.drowning_kills)
	if events.is_empty():
		return
	combat_event.emit({"kind": "water", "actor_id": id, "events": events, "position": actor.global_position})


## PM_CrashLand's events (bg_pmove.c:1255-1302) go out before ClientEvents' damage
## (g_active.c:935-981). DF_NO_FALLING skips only the damage, never the event (g_active.c:951-953).
## Only the original's movement rules raise them.
func _advance_fall(id: String, actor: CharacterBody3D) -> void:
	var events: Array = actor.call("last_source_events")
	if events.is_empty():
		return
	for event: SourcePmove.Event in events:
		var tier: String = LandingTier.of_event(event.name)
		if tier.is_empty():
			continue
		combat_event.emit({"kind": "land", "actor_id": id, "tier": tier, "position": actor.global_position})
		if not _combat.fall_damage:
			continue
		if event.damage > 0 and (event.name == SourcePmove.EV_FALL_MEDIUM or event.name == SourcePmove.EV_FALL_FAR \
				or event.name == SourcePmove.EV_FALL_VERY_FAR):
			_combat.apply_fall_damage(id, event.damage)


## Safe to skip. Until it runs, nothing is ruled out, as with a map without compiled data.
func install_visibility() -> String:
	var installed: Dictionary = BotVisibilityInstall.install(visibility_kind, map_visibility_source, arena)
	_bots.visibility = installed["provider"]
	return str(installed["error"])


func _on_projectile_impact(event: Dictionary) -> void:
	combat_event.emit({"kind": "projectile_impact", "event": event})
	if str(event.get("kind", "")) != "explosion":
		return
	var position: Variant = event.get("position")
	if not position is Vector3 or not (position as Vector3).is_finite():
		return
	noises.emit_explosion(position as Vector3)


## The missile entity relinked every server frame (g_missile.c:890, cg_ents.c:1208-1209); it
## names the missile so a client can tell two in the air apart.
func _on_projectile_segment(segment: Dictionary) -> void:
	combat_event.emit({"kind": "projectile_segment", "event": segment})


## The original drops it from the snapshot. Here it must be said, or a client keeps drawing it.
func _on_missile_removed(missile_id: String) -> void:
	combat_event.emit({"kind": "projectile_gone", "missile_id": missile_id})


func publish_map_entity(record: Dictionary) -> void:
	combat_event.emit(map_entity_event(record))


## Carries when the change was made, so a copy can run a moving door on from its start.
func map_entity_event(record: Dictionary) -> Dictionary:
	return {"kind": "map_entity", "entity_id": str(record.get("entity_id", "")), "state": record.get("state", {}), "time_ms": match_state.elapsed_ms}


## The legacy seam. No match calls it, and real shots go through the combat component.
func resolve_shot(shooter_id: String, query: Dictionary) -> Dictionary:
	return _combat.resolve_shot(shooter_id, query)

## `dropweapon`. Nothing is printed for a refusal, because the source prints nothing either.
func request_drop(id: String) -> Dictionary:
	_join_think_batch()
	return _inventory.request_drop(id)


func item_list() -> Array[Dictionary]:
	var empty: Array[Dictionary] = []
	return empty if world_items == null else world_items.item_list()


func _publish_item_changes() -> void:
	var changes: Array[Dictionary] = world_items.take_events()
	for change: Dictionary in changes:
		combat_event.emit(world_item_event(change))


## Source units. `count` is sent only for money, whose model shows it anyway (`FinishSpawningItem`),
## so a witness never learns a gun's rounds.
func world_item_event(change: Dictionary) -> Dictionary:
	var record: Dictionary = change.get("record", {})
	var item_class := str(record.get("item_class", ""))
	return {
		"kind": "world_item",
		"change": str(change.get("change", "")),
		"reason": str(change.get("reason", "")),
		"generation": int(change.get("generation", 0)),
		"item_id": int(record.get("item_id", 0)),
		"item_class": item_class,
		"count": int(record.get("count", 0)) if item_class == "pickup_money" else 0,
		"phase": str(record.get("phase", "")),
		"origin": record.get("origin", Vector3.ZERO),
		"velocity": record.get("velocity", Vector3.ZERO),
		"time_ms": match_state.elapsed_ms,
	}


## For a joiner. Hidden map items are left out; their respawn's `spawned` puts them back.
func item_events() -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if world_items == null:
		return events
	var generation: int = int(world_items.registry.generation)
	for record: Dictionary in world_items.item_list():
		events.append(world_item_event({
			"change": "spawned", "reason": "", "generation": generation, "record": record,
		}))
	return events


func request_suicide(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.request_suicide(id)


func body_events() -> Array[Dictionary]:
	return _lifecycle.body_events()


func request_human_respawn() -> bool:
	_join_think_batch()
	return _lifecycle.request_human_respawn()

## At the source's 3 s, not the host's 7. In a round mode and Duel it is an exit, not a return.
func request_respawn(id: String) -> bool:
	_join_think_batch()
	return _lifecycle.request_respawn(id)


## Declared below every table it is bound to. The economy and items are asked at each intent, because they come later.
var _inventory: InventoryIntents = InventoryIntents.new(
		participants, vacant, bot_brains, driven, _gunner_gun, _inventory_open_ids, combat_event,
		Callable(self, "owner_id"),
		func() -> bool: return initialized,
		func() -> bool: return paused,
		func() -> String: return match_state.phase,
		func(id: String) -> bool: return bool(match_state.alive.get(id, false)),
		func(id: String) -> bool: return match_state.may_buy(id),
		Callable(self, "_acts_as_human"), Callable(self, "_is_keyboard_seat"),
		Callable(_command_router, "has"), Callable(_command_router, "hold_local_buttons"),
		func(id: String, enabled: bool) -> void: actors[id].set_controls_enabled(enabled),
		Callable(self, "_begin_weapon_switch"),
		func() -> RefCounted: return economy,
		func() -> RefCounted: return world_items)


func _new_inventory_access() -> MatchInventoryAccess:
	return MatchInventoryAccess.new(
			participants, vacant, dormant, _lifecycle.round_spectators, match_state, combat_event,
			Callable(self, "owner_id"),
			func() -> bool: return paused,
			func() -> RefCounted: return spectators)


func _new_item_world_access() -> MatchItemWorldAccess:
	return MatchItemWorldAccess.new(
			participants, actors, vacant, _ids, match_state, combat_event,
			func() -> PhysicsDirectSpaceState3D: return get_world_3d().direct_space_state,
			func() -> RefCounted: return _team_state,
			func() -> RefCounted: return _round_rules,
			get_world_3d)


## All but the three tables are asked at each call, because a restart or `supply_arena` replaces them.
func _new_director_host() -> MatchDirectorHost:
	return MatchDirectorHost.new(
			bot_brains, actors, participants,
			func() -> Array: return _ids,
			func() -> Array: return human_ids,
			func() -> Dictionary: return vacant,
			func() -> Dictionary: return life_generations,
			func() -> RefCounted: return match_state,
			func() -> int: return seed,
			func() -> TeamState: return _team_state,
			func() -> RefCounted: return _round_rules,
			_in_freeze_time,
			func() -> Dictionary: return counters,
			func() -> Object: return arena,
			func() -> Node3D: return self,
			func() -> Node3D: return projectiles,
			func() -> Object: return economy,
			func() -> Object: return world_items,
			func() -> float: return sight_cone_degrees,
			func() -> RefCounted: return visibility,
			func(facing: Vector3, direction: Vector3) -> bool: return _bots._within_sight_cone(facing, direction),
			func(id: String) -> Vector3: return _bots.position_of(id),
			is_weapon_switching,
			bot_inventory_snapshot,
			bot_select_instance,
			bot_equip_pistols,
			offer_bot_goal,
			set_bot_goal_yaw,
			withdraw_bot_goal,
			withdraw_bot_goal_if,
			withdraw_bot_goal_of_kind)


func _item_clock_ms() -> int:
	return match_state.elapsed_ms


func get_player_inventory_snapshot() -> Dictionary:
	return _inventory.get_player_inventory_snapshot()


# The single-human calls apply the id-keyed intents to `human_id`. With no local human they refuse.

func select_player_weapon(weapon: String) -> bool:
	_join_think_batch()
	return _inventory.select_player_weapon(weapon)


func select_player_instance(instance_id: String) -> bool:
	_join_think_batch()
	return _inventory.select_player_instance(instance_id)


func select_player_pistol_pair(left_instance_id: String, right_instance_id: String) -> bool:
	_join_think_batch()
	return _inventory.select_player_pistol_pair(left_instance_id, right_instance_id)


## Named apart from `set_inventory_open(id, open)` because GDScript cannot overload by arity.
func set_human_inventory_open(value: bool) -> void:
	_inventory.set_human_inventory_open(value)


func is_human_inventory_open() -> bool:
	return _inventory.is_human_inventory_open()


# The `MatchSource` contract. It is keyed by id, so a server applies a client's intent as the host does.

func owner_id() -> String:
	return human_id


func participant_ids() -> Array[String]:
	return _ids.duplicate()


## "" for an unknown or empty slot; never "You", which the original does not have.
func display_name(id: String) -> String:
	return str(_display_names.get(id, ""))


func set_display_name(id: String, chosen: String, clear: bool = false) -> void:
	if clear:
		_display_names.erase(id)
	elif _ids.has(id):
		_display_names[id] = named_or_default(chosen)


## `MSG_NAMES`.
func display_names() -> PackedStringArray:
	var names := PackedStringArray()
	for id: String in _ids:
		names.append(display_name(id))
	return names


## `ClientCleanName`'s last rule (`g_client.c:1199`). Duplicates are left alone, as the original leaves them.
static func named_or_default(chosen: String) -> String:
	var trimmed: String = chosen.strip_edges()
	return trimmed if not trimmed.is_empty() else "UnnamedPlayer"


func economy_snapshot(id: String) -> Dictionary:
	return _inventory.economy_snapshot(id)


func purchase(id: String, item: String) -> Dictionary:
	_join_think_batch()
	return _inventory.purchase(id, item)


func select_weapon(id: String, weapon: String) -> bool:
	_join_think_batch()
	return _inventory.select_weapon(id, weapon)


func select_instance(id: String, instance_id: String) -> bool:
	_join_think_batch()
	return _inventory.select_instance(id, instance_id)


func select_pistol_pair(id: String, left_instance_id: String, right_instance_id: String) -> bool:
	_join_think_batch()
	return _inventory.select_pistol_pair(id, left_instance_id, right_instance_id)


func set_inventory_open(id: String, open: bool) -> void:
	_inventory.set_inventory_open(id, open)


func is_inventory_open(id: String) -> bool:
	return _inventory.is_inventory_open(id)


# BotLoadout's host seams: the bot-side twins of the human paths above, under the same rules.

func bot_economy_snapshot(actor_id: String) -> Dictionary:
	return _inventory.bot_economy_snapshot(actor_id)


func bot_purchase(actor_id: String, item_id: String) -> bool:
	return _inventory.bot_purchase(actor_id, item_id)


func bot_inventory_snapshot(actor_id: String) -> Dictionary:
	return _inventory.bot_inventory_snapshot(actor_id)


func bot_choice_view(actor_id: String) -> Dictionary:
	return _inventory.bot_choice_view(actor_id)


func bot_select_instance(actor_id: String, instance_id: String) -> bool:
	return _inventory.bot_select_instance(actor_id, instance_id)


func bot_equip_pistols(actor_id: String, left_instance_id: String, right_instance_id: String) -> bool:
	return _inventory.bot_equip_pistols(actor_id, left_instance_id, right_instance_id)


## Declared below every table it is bound to (`driven` last), because an initialiser reads only what stands above it.
var _combat: MatchCombat = _new_match_combat()
var _combats: Dictionary = _combat._combats
## Declared below `_combats`, the last table it is bound to.
var _weapon_turn: WeaponTurn = _new_weapon_turn()


## `_lifecycle` and `_mode` stand above `_combat` and are never replaced. A suite may pass a subclass.
func _new_match_combat(combat_script: GDScript = MatchCombat) -> MatchCombat:
	return combat_script.new(
			participants, actors, bot_brains, driven, _recent_attackers, _query, combat_event,
			Callable(_lifecycle, "settle_death"), Callable(_mode, "friendly_fire_lands"), Callable(self, "_acts_as_human"),
			Callable(self, "_simulation_open"), Callable(self, "_finish_if_needed")) as MatchCombat


func _new_weapon_turn() -> WeaponTurn:
	return WeaponTurn.new(
			participants, _combats, _aim_bound_keys, _aim_modes, _aim_poses, _aim_instanced, _respawn_locked,
			_weapon_switch, _gatling, _combat,
			func() -> RefCounted: return match_state,
			func() -> Dictionary: return life_generations,
			func() -> WeaponTraits: return _weapon_traits,
			func(id: String) -> bool: return _lifecycle.is_ghosted(id),
			func(id: String) -> bool: return ParticipantLifecycle.SpawnTelefrag.expired(_lifecycle.telefrag.get(id, {}) as Dictionary),
			func(id: String, elapsed_ms: int, delta: float) -> int: return _command_router.weapon_elapsed(id, elapsed_ms, delta),
			Callable(_mode, "attack_stripped"),
			func(id: String, event: Dictionary, position: Vector3, command_sequence: int) -> void: combat_event.emit({"kind": "weapon", "actor_id": id, "event": event, "position": position, "command_sequence": command_sequence}),
			noises.emit_weapon)


func _simulation_open() -> bool:
	return initialized and not paused


## The rounds in a gun are its gunner's business and are left out.
func gatling_list() -> Array[Dictionary]:
	return _gatling.gatling_list()


func gatling_events() -> Array[Dictionary]:
	return _gatling.gatling_events()


## How far an Activate press reaches the map's entities, or INF; weighed against the nearest gun.
func _door_activation_distance(actor: CharacterBody3D) -> float:
	if is_instance_valid(arena.interactions) and arena.interactions.has_method("activation_distance"):
		return float(arena.interactions.call("activation_distance", actor))
	return INF


func reload_bot_config() -> void:
	_join_think_batch()
	var loaded: Dictionary = BotProfileLoad.load_profile(bot_difficulty, bot_config_path, stance_table)
	bot_config_errors = loaded["errors"]
	var profile: RefCounted = loaded["profile"]
	for id: String in bot_brains:
		# A bot the admin gave a skill keeps it through the reload, read from the same file.
		bot_brains[id].policy.profile = BotProfileLoad.load_profile(str(_bot_skills[id]), bot_config_path, stance_table)["profile"] if _bot_skills.has(id) else profile


func _reset_brain(id: String) -> void:
	_join_think_batch()
	_bots.reset_brain(id)

func _finish_if_needed() -> void:
	if match_state.phase != "finished" or _finished_emitted:
		return
	_finished_emitted = true
	for id: String in _ids:
		participants[id].pending_command = null
		actors[id].velocity = Vector3.ZERO
		actors[id].set_controls_enabled(false)
	_command_router.release_pointer()
	match_finished.emit(get_snapshot())

func get_snapshot() -> Dictionary:
	_join_think_batch()
	var result: Dictionary = match_state.get_snapshot()
	var states: Dictionary = {}
	for id: String in _ids:
		if not participants.has(id):
			continue
		states[id] = {"health": participants[id].target.health, "ammo": participants[id].weapon.loaded, "reserve": participants[id].weapon.reserve, "reloading": participants[id].weapon.reloading, "position": actors[id].global_position, "sequence": participants[id].sequence, "life": life_generations[id]}
		if bot_brains.has(id):
			states[id]["target_id"] = bot_brains[id].selector.target_id
			states[id]["decision_reason"] = bot_brains[id].reason
			states[id]["selected_weapon"] = str(participants[id].loadout.selected_weapon) if participants[id].loadout != null else ""
			states[id]["loadout_ai"] = bot_brains[id].loadout.snapshot()
			if economy != null:
				states[id]["money"] = int(economy.snapshot(id).get("money", 0))
	var inventory := get_player_inventory_snapshot()
	result.merge({"participants": states, "participant_count": _ids.size(), "bot_count": awake_bot_count(), "human_id": human_id, "human_ids": human_ids.duplicate(), "vacant": vacant.keys(), "seed": seed, "paused": paused, "inventory_open": _inventory_open_ids.has(human_id), "player_inventory": inventory, "player_selected_weapon": str(inventory.get("selected_weapon", "")), "player_selected_instance_id": str(inventory.get("selected_instance_id", "")), "counters": counters.duplicate(true), "timing": timing.duplicate(true), "gatlings": gatling_list(), "items": item_list()})
	if economy != null:
		result["economy"] = economy.snapshot(human_id)
	return result

## A replaced object (`match_state`, `_ids`, `economy`, the mode's via `_rebind_mode_reads`) must
## be rebound on the line after each assignment, or the read model describes the old one.
const MatchReadModel = preload("res://scripts/gameplay/match/match_read_model.gd")
const RosterReadPort = preload("res://scripts/gameplay/match/read_ports/roster_read_port.gd")
const ParticipantReadPort = preload("res://scripts/gameplay/match/read_ports/participant_read_port.gd")
const ModeReadPort = preload("res://scripts/gameplay/match/read_ports/mode_read_port.gd")
const InventoryReadPort = preload("res://scripts/gameplay/match/read_ports/inventory_read_port.gd")

var _roster_read: RosterReadPort = RosterReadPort.new(_ids)
var _participant_read: ParticipantReadPort = ParticipantReadPort.new(
		participants, actors, last_commands, life_generations, vacant, _lifecycle.initial_waiting, bot_brains,
		_lifecycle.death_records, gatling_placements, match_state,
		Callable(self, "admin_model_of"), Callable(self, "authoritative_aim_state"), _weapon_traits)
var _mode_read: ModeReadPort = ModeReadPort.new(
		dormant, _mode.duel_prints, _ids, match_state,
		Callable(_mode, "round_waiting"), Callable(_mode, "published_robber_side"), Callable(_mode, "bag_carrier_slot"),
		func() -> bool: return paused,
		func() -> int: return _mode.duel_epoch,
		func() -> int: return _mode.verdict_event,
		func() -> int: return _mode.verdict_side,
		func() -> bool: return _mode.verdict_timeout,
		func() -> int: return _mode.verdict_ms)
var _inventory_read: InventoryReadPort = InventoryReadPort.new(economy)
var _read_model: MatchReadModel = _new_read_model()


func _new_read_model() -> MatchReadModel:
	var model: MatchReadModel = MatchReadModel.new()
	var refusal: String = model.configure(_roster_read, _participant_read, _mode_read, _inventory_read)
	if not refusal.is_empty():
		push_error("the match read model refused its ports: %s" % refusal)
	return model


func _new_noise_ledger() -> NoiseLedger:
	return NoiseLedger.new({}, func() -> int: return match_state.elapsed_ms, func() -> void: counters.noises_emitted += 1)


func _new_think_scheduler() -> ThinkScheduler:
	return ThinkScheduler.new(_think_batch, func() -> DestroyDirector: return destroy, Callable(self, "_think_transients"),
			func() -> Dictionary: return counters, func() -> Array: return _ids.map(func(id: String) -> Node: return actors[id]),
			Callable(self, "_on_think_frame"))


func _new_bot_driver(driver_script: GDScript = MatchBotDriver) -> MatchBotDriver:
	return driver_script.new(
			participants, actors, bot_brains, last_commands, life_generations, timing,
			_recent_attackers, noises.table,
			MatchBotDriver.ThinkSpace.eye_origin,
			func() -> TeamState: return _team_state,
			func() -> int: return seed,
			# The planners are read when a bot thinks, because a suite may replace one after this is built.
			func(id: String, actor: CharacterBody3D, observation: RefCounted, brain: BotBrain) -> Dictionary: return reflexes.fill(director_host, id, actor, observation, brain),
			func(id: String, actor: CharacterBody3D, observation: RefCounted, brain: BotBrain, route_allowed: bool) -> Dictionary: return destroy.fill(director_host, id, actor, observation, brain, route_allowed),
			func(id: String, observation: RefCounted, brain: BotBrain, sighting: bool) -> void: plans.update(id, observation, brain, sighting),
			Callable(self, "_clip_size"), Callable(self, "_standing_spread_of")) as MatchBotDriver


func _rebind_match_state_reads() -> void:
	_participant_read.bind_match_state(match_state)
	_mode_read.bind_match_state(match_state)


func _rebind_roster_reads() -> void:
	_roster_read.bind_ids(_ids)
	_mode_read.bind_ids(_ids)


func _rebind_mode_reads() -> void:
	_mode_read.bind_mode_objects(spectators, _team_state, _round_rules, duel_parts, duel_schedule)


func _new_mode_effects() -> ModeEffects:
	var effects := ModeEffects.new(
			Callable(self, "_rebind_mode_reads"), func() -> int: return seed, func() -> RefCounted: return economy)
	effects.corpses_now_call = func() -> Variant: return corpses
	effects.world_items_now_call = func() -> RefCounted: return world_items
	effects.end_all_takeovers_call = Callable(self, "_end_all_takeovers")
	effects.forget_auto_respawn_call = func(id: String) -> void: _lifecycle.forget_auto_respawn(id)
	effects.release_round_spectators_call = func() -> void: _lifecycle.release_round_spectators()
	effects.apply_pending_sides_call = func() -> void: _lifecycle.apply_pending_sides()
	effects.try_spawn_call = func(id: String, initial: bool, survivor: bool) -> bool: return _lifecycle.try_spawn(id, initial, survivor)
	effects.service_respawns_call = func() -> void: _lifecycle.service_respawns()
	effects.wait_behind_a_camera_call = func(id: String, index: int) -> void: _lifecycle.wait_behind_a_camera(id, index)
	effects.duel_leave_session_call = func(id: String) -> void: _lifecycle.duel_leave_session(id)
	effects.sync_duel_waiting_call = func() -> void: _lifecycle.sync_duel_waiting()
	effects.take_out_of_world_call = func(id: String) -> void: _lifecycle.take_out_of_world(id)
	effects.clear_gatlings_call = func() -> void: _gatling.round_reset()
	return effects


## Each reads the other, so the lifecycle is handed the runtime after it exists.
func _new_mode_runtime() -> MatchModeRuntime:
	var runtime := MatchModeRuntime.new(
			_mode_effects, match_state, _ids, _lifecycle.vacant, _lifecycle.dormant, _lifecycle.round_spectators, actors,
			_lifecycle.telefrag, participants)
	_lifecycle.bind_mode(runtime)
	return runtime


## The last three ask `_seats` when called, because the policy is built after the balance.
func _new_team_balance() -> TeamBalance:
	return TeamBalance.new(_lifecycle, _mode, match_state, _ids, _lifecycle.vacant, driven,
			Callable(self, "_is_human"), func() -> bool: return _seats.bots_option == SeatPolicy.BOTS_FIXED,
			func(plan: Dictionary, to_side: int) -> int: return _seats.stand_in_steps_off(plan, to_side),
			func(plan: Dictionary, steps_off: int) -> int: return _seats.stand_in_steps_on(plan, steps_off))


func _new_admin_settings() -> AdminSettings:
	return AdminSettings.new(
			bot_brains, _lifecycle.vacant,
			func() -> Array[String]: return _ids,
			func() -> RefCounted: return match_state,
			func() -> RefCounted: return bodies,
			func() -> bool: return initialized,
			func(id: String) -> bool: return _is_human(id),
			func() -> String: return bot_difficulty,
			func() -> String: return bot_config_path,
			func() -> RefCounted: return stance_table,
			func() -> RefCounted: return _team_state,
			func() -> void: _join_think_batch(),
			func(on: bool) -> void: friendly_fire = on)


func _new_takeover() -> TakeoverRuntime:
	return TakeoverRuntime.new(
			driven, participants, actors, bot_brains, _lifecycle.vacant, _display_names, _inventory_open_ids, _command_router,
			func() -> Array[String]: return _ids,
			func() -> RefCounted: return match_state,
			func() -> String: return human_id,
			func() -> bool: return paused,
			func() -> bool: return initialized,
			func() -> RefCounted: return _round_rules,
			func() -> TeamState: return _team_state,
			func(id: String) -> bool: return _is_human(id),
			func(id: String) -> Variant: return _lifecycle.death_record(id),
			func() -> int: return _mode.verdict_event,
			func(id: String) -> String: return display_name(id),
			func(id: String) -> bool: return command_providers.has(id),
			func(id: String) -> void: _reset_brain(id),
			func(id: String, command: Variant) -> bool: return submit_command(id, command),
			func() -> void: _join_think_batch(),
			func(id: String, target_id: String, time_ms: int) -> void: combat_event.emit({"kind": "take_over", "actor_id": id, "target_id": target_id, "time_ms": time_ms}),
			func(human: String, bot_id: String, reason: String, time_ms: int) -> void: combat_event.emit({"kind": "take_over_end", "actor_id": human, "target_id": bot_id, "reason": reason, "time_ms": time_ms}))


func _new_seat_policy() -> SeatPolicy:
	return SeatPolicy.new(_new_seat_effects(), _mode, _balance, _ids, _lifecycle.vacant, _lifecycle.dormant, driven)


## The bot changes go through `sleep_bot` and `wake_bot`, which join the think batch first.
func _new_seat_effects() -> SeatEffects:
	var effects := SeatEffects.new()
	effects.is_initialized_call = func() -> bool: return initialized
	effects.human_id_call = func() -> String: return human_id
	effects.human_ids_now_call = func() -> Array[String]: return human_ids
	effects.brains_now_call = func() -> Dictionary: return bot_brains
	effects.is_human_call = func(id: String) -> bool: return _is_human(id)
	effects.sleep_bot_call = func(id: String) -> bool: return sleep_bot(id)
	effects.wake_bot_call = func(id: String, side: int) -> bool: return wake_bot(id, side)
	return effects


func _new_seat_desk() -> SeatDesk:
	return SeatDesk.new(_mode, _seats, _balance, _ids, _lifecycle.vacant,
			func() -> bool: return initialized,
			func() -> Array[String]: return human_ids,
			func() -> Dictionary: return command_providers,
			func(index: int) -> int: return _pick_side(index),
			func(id: String) -> bool: return occupy_slot(id),
			func(id: String) -> bool: return vacate_slot(id),
			func(id: String) -> bool: return request_spectate(id),
			func(id: String) -> bool: return sleep_bot(id))


## Every effect reads its field when called, because `bodies`, `corpses` and `arena` are replaced live.
func _new_lifecycle_effects() -> LifecycleEffects:
	var effects := LifecycleEffects.new()
	effects.bodies_now_call = func() -> RefCounted: return bodies
	effects.corpses_now_call = func() -> Variant: return corpses
	effects.arena_now_call = func() -> RefCounted: return arena
	effects.economy_now_call = func() -> RefCounted: return economy
	effects.world_items_now_call = func() -> RefCounted: return world_items
	effects.human_id_call = func() -> String: return human_id
	effects.is_paused_call = func() -> bool: return paused
	effects.is_initialized_call = func() -> bool: return initialized
	effects.is_human_call = func(id: String) -> bool: return _is_human(id)
	effects.is_keyboard_seat_call = func(id: String) -> bool: return _is_keyboard_seat(id)
	effects.gunner_left_by_death_call = func(id: String) -> void: _gatling.gunner_left_by_death(id)
	effects.forget_seat_handling_call = func(id: String) -> void: _forget_seat_handling(id)
	effects.forget_seat_call = func(id: String) -> void: _forget_seat(id)
	effects.invalidate_selector_call = func(id: String, generation: int) -> void:
		for observer: String in bot_brains:
			if bot_brains[observer].selector.invalidate(id, generation, bot_brains[observer].memory):
				bot_brains[observer].follower.reset()
	effects.count_spawn_retry_call = func() -> void: counters.spawn_retries += 1
	effects.count_respawn_call = func() -> void: counters.respawns += 1
	effects.start_aim_life_call = func(id: String, generation: int) -> void: _weapon_turn.start_life(id, generation)
	effects.apply_admin_model_call = func(id: String) -> void: _apply_admin_model(id)
	effects.stand_up_armed_call = func(id: String) -> void: _stand_up_armed(id)
	effects.reset_brain_call = func(id: String) -> void: _reset_brain(id)
	effects.end_takeover_call = func(id: String, reason: String) -> void: end_takeover(id, reason)
	effects.count_kill_call = func() -> void: counters.kills += 1
	effects.finish_if_needed_call = func() -> void: _finish_if_needed()
	effects.hand_bot_back_call = func(id: String) -> void: end_takeover(driven_bot_of(id), "left")
	effects.after_seat_change_call = func() -> void: _seats.after_seat_change()
	effects.brains_now_call = func() -> Dictionary: return bot_brains
	effects.match_seed_call = func() -> int: return seed
	effects.erase_reserved_seat_call = func(id: String) -> void: _seats.reserved_seats.erase(id)
	effects.joiner_is_seated_call = func(id: String) -> void: _seats.joiner_is_seated(id)
	effects.clear_command_source_call = func(id: String) -> void: _command_router.clear(id)
	return effects


func _forget_seat_handling(id: String) -> void:
	gatling_placements.erase(id)
	_inventory_open_ids.erase(id)


func _forget_seat(id: String) -> void:
	last_commands.erase(id)
	_movement_inputs.erase(id)
	_weapon_turn.forget(id)


func _stand_up_armed(id: String) -> void:
	_body_weapons[id] = _held_instance(participants[id])
	_weapon_switch.erase(id)


## A fresh record per call.
func replica_of(id: String, include_owner: bool = true) -> ParticipantReplica:
	return _read_model.replica_of(id, include_owner)


static func _state_number(live_state: Variant, name: String) -> int:
	var value: Variant = live_state.get(name)
	return int(value) if value != null else 0


static func _state_flag(live_state: Variant, name: String) -> bool:
	var value: Variant = live_state.get(name)
	return value != null and bool(value)


func match_replica() -> MatchReplica:
	return _read_model.match_replica()


## Empty in every mode without teams. It is kept apart from `match_replica` because the server asks it every tick.
func round_state_view() -> Dictionary:
	return _mode.round_state_view()


## `ps.stats[STAT_FLAGS] & SF_CANBUY`; false off the roster and in modes without a buy zone.
func in_buy_zone_for(id: String) -> bool:
	return _mode.in_buy_zone_for(id)


func _exit_tree() -> void:
	_think_batch.reset()
	_think_scheduler.release(get_tree().process_frame if is_inside_tree() else Signal())
	plans.team_planner.reset()
	for id: String in participants:
		participants[id].pending_command = null
	_command_router.release_pointer()
