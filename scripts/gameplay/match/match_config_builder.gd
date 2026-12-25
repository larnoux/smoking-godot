# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Builds match configuration using each launch surface's defaults.
## Check order determines which error the caller sees first.

const MatchConfig = preload("res://scripts/domain/match/match_config.gd")
const Match = preload("res://scripts/domain/match/match_state.gd")
const Roster = preload("res://scripts/domain/match/participant_roster.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const ModeConfig = preload("res://scripts/domain/modes/mode_config.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")
const DeathmatchRules = preload("res://scripts/domain/modes/deathmatch_rules.gd")
const TeamDeathmatchRules = preload("res://scripts/domain/modes/team_deathmatch_rules.gd")
const RoundRules = preload("res://scripts/domain/modes/round_rules.gd")
const BankRobberyRules = preload("res://scripts/domain/modes/bank_robbery_rules.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const DuelRules = preload("res://scripts/domain/modes/duel_rules.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const Difficulty = preload("res://scripts/domain/ai/bot_difficulty.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const RecoilTuning = preload("res://scripts/domain/aim/recoil_tuning.gd")
const LeanSettings = preload("res://scripts/domain/movement/lean_settings.gd")
const ViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const ExploreOptions = preload("res://scripts/domain/ai/explore_options.gd")
const PlanOptions = preload("res://scripts/domain/ai/plan_options.gd")
const MovementRuleChoices = preload("res://scripts/domain/movement/movement_rule_choices.gd")
const ClientLaunchOptions = preload("res://scripts/domain/match/client_launch_options.gd")

## Spawn records naming a Duel part, in `bind_arena`'s `mode_facts`; absent reads as none.
const FACT_DUEL_PART_SPAWNS: String = "duel_part_spawns"

const CHECK_KNOWN_KEYS: String = "known_keys"
const CHECK_PLAYER_NAME: String = "player_name"
const CHECK_INCLUDE_HUMAN: String = "include_human"
const CHECK_HUMAN_SLOTS: String = "human_slots"
const CHECK_VACANT_SLOTS: String = "vacant_slots"
const CHECK_BOT_COUNT: String = "bot_count"
## Assumes exactly one human seated, whatever the dictionary says, because the offline surfaces always seat one.
const CHECK_BOT_COUNT_BESIDE_ONE_HUMAN: String = "bot_count_beside_one_human"
const CHECK_BOT_SLOTS_TOTAL: String = "bot_slots_total"
const CHECK_SEED: String = "seed"
const CHECK_BOT_DIFFICULTY: String = "bot_difficulty"
const CHECK_LOADOUT_PROFILE: String = "loadout_profile"
const CHECK_RECOIL_STRENGTH: String = "recoil_strength"
const CHECK_RECOIL_RECOVERY: String = "recoil_recovery"
const CHECK_LEAN_DISTANCE: String = "lean_distance_units"
const CHECK_SIGHT_CONE: String = "sight_cone_degrees"
const CHECK_EXPLORE: String = "explore"
const CHECK_BOT_PLANS: String = "bot_plans"
const CHECK_BOT_STANCES: String = "bot_stances"
const CHECK_BOT_THINK_OFFTHREAD: String = "bot_think_offthread"
const CHECK_TEAM_BALANCE: String = "team_balance"
const CHECK_FRAG_LIMIT: String = "frag_limit"
const CHECK_SCORE_LIMIT: String = "score_limit"
const CHECK_DUEL_LIMIT: String = "duel_limit"
const CHECK_TIME_LIMIT: String = "time_limit_seconds"
const CHECK_MATCH_LIMITS: String = "match_limits"
const CHECK_ROSTER: String = "roster"
## Keys the menu wrapper keeps for itself; where they are checked decides which refusal a caller reads.
const CHECK_CARRY_PLAN: String = "carry_plan"
## Checks only that it is a String. Which ids are bodies is the session's question.
const CHECK_PLAYER_BODY: String = "player_body"
const CHECK_FRIENDLY_FIRE: String = "friendly_fire"
const CHECK_BR_TEAMROLE: String = "br_teamrole"
## The Bank Robbery wave variant, a port invention with no source rule to cite.
const CHECK_BR_WAVES: String = "br_waves"
## Last of the value checks in each list, so no earlier refusal changed its name.
const CHECK_MOVEMENT_RULES: String = "movement_rules"
const CHECK_GAMETYPE_NAME: String = "gametype_name"
## The catalogue holds the id, playable or not.
const CHECK_MAP_LISTED: String = "map_listed"
const CHECK_MAP_ENTRY: String = "map_entry"
const CHECK_MAP_PLAYABLE: String = "map_playable"
## `ModeChoice.error` of the map as the caller spelled it; the bare token.
const CHECK_MODE_ON_MAP: String = "mode_on_map"
const CHECK_MODE_ON_ENTRY: String = "mode_on_entry"
## `CHECK_MODE_ON_MAP` worded as the diagnostic host words it: "token: mode on map".
const CHECK_MODE_SENTENCE: String = "mode_sentence"
## The same, worded as the dedicated server words each of the three refusals.
const CHECK_SERVER_MODE_SENTENCE: String = "server_mode_sentence"
## Asked before the session's options, so the refusal names both numbers.
const CHECK_SERVER_ROSTER_SIZE: String = "server_roster_size"
## The sandbox is single player only. Asked after the session's `loadout_profile` check, so a word
## that is no profile at all is still refused as one.
const CHECK_SERVER_LOADOUT: String = "server_loadout"
const CHECK_ARENA: String = "arena"

## Untyped, because a key of another type is looked up and must not be found.
const SESSION_KEYS: Array = [
	"bot_count", "include_human", "seed", "bot_difficulty", "frag_limit", "score_limit", "duel_limit",
	"time_limit_seconds", "loadout_profile", "human_slots", "vacant_slots", "recoil_strength", "recoil_recovery",
	"lean_distance_units", "sight_cone_degrees", "player_name", "bot_explore", "explore_sharing",
	"team_report_delay_ms", "bot_plans", "bot_stances", "team_balance", "bot_slots_total", "bot_think_offthread",
	"br_respawns", "br_tickets", "br_wave_seconds", "movement_model", "velocity_step_msec",
]

## A check may read a value an earlier one has already found valid.
const SESSION_CHECKS: Array[String] = [
	CHECK_KNOWN_KEYS, CHECK_PLAYER_NAME, CHECK_INCLUDE_HUMAN, CHECK_HUMAN_SLOTS, CHECK_VACANT_SLOTS,
	CHECK_BOT_COUNT, CHECK_BOT_SLOTS_TOTAL, CHECK_SEED, CHECK_BOT_DIFFICULTY, CHECK_LOADOUT_PROFILE,
	CHECK_RECOIL_STRENGTH, CHECK_RECOIL_RECOVERY, CHECK_LEAN_DISTANCE, CHECK_SIGHT_CONE, CHECK_EXPLORE,
	CHECK_BOT_PLANS, CHECK_BOT_STANCES, CHECK_BOT_THINK_OFFTHREAD, CHECK_TEAM_BALANCE, CHECK_BR_WAVES, CHECK_SCORE_LIMIT,
	CHECK_DUEL_LIMIT, CHECK_MATCH_LIMITS, CHECK_ROSTER, CHECK_MOVEMENT_RULES,
]

## The menu wrapper's keys (`local_match_handle.gd`). It reads the last three itself, not from the value.
const OFFLINE_KEYS: Array = [
	"bot_count", "fixture", "frag_limit", "score_limit", "duel_limit", "time_limit_seconds", "bot_difficulty",
	"bot_explore", "bot_plans", "seed", "loadout_profile", "recoil_strength", "recoil_recovery",
	"lean_distance_units", "sight_cone_degrees", "gametype", "friendly_fire", "br_teamrole",
	"br_respawns", "br_tickets", "br_wave_seconds", "player_body", "movement_model", "velocity_step_msec",
	"player_name", "spare_bot_slots", "carry_plan",
]

const OFFLINE_CHECKS: Array[String] = [
	CHECK_KNOWN_KEYS, CHECK_CARRY_PLAN, CHECK_RECOIL_STRENGTH, CHECK_SIGHT_CONE,
	CHECK_FRIENDLY_FIRE, CHECK_BR_TEAMROLE, CHECK_BR_WAVES, CHECK_GAMETYPE_NAME, CHECK_RECOIL_RECOVERY, CHECK_LEAN_DISTANCE,
	CHECK_LOADOUT_PROFILE, CHECK_BOT_COUNT_BESIDE_ONE_HUMAN, CHECK_MAP_LISTED, CHECK_MODE_ON_MAP,
	CHECK_FRAG_LIMIT, CHECK_SCORE_LIMIT, CHECK_DUEL_LIMIT, CHECK_TIME_LIMIT, CHECK_BOT_DIFFICULTY,
	CHECK_EXPLORE, CHECK_BOT_PLANS, CHECK_SEED, CHECK_PLAYER_BODY, CHECK_MOVEMENT_RULES,
]

## The local app's `start_match` (`local_match_app.gd`) refuses first, before the menu wrapper, in
## two runs with a write between them: these before it has written anything, ...
const APP_START_CHECKS: Array[String] = [
	CHECK_LOADOUT_PROFILE, CHECK_BOT_COUNT_BESIDE_ONE_HUMAN, CHECK_MAP_ENTRY, CHECK_MAP_PLAYABLE,
	CHECK_GAMETYPE_NAME, CHECK_MODE_ON_ENTRY,
]

## ... and this check after it has remembered the mode that was asked for. Then the wrapper's
## whole list runs on the dictionary the app hands on.
const APP_LATE_CHECKS: Array[String] = [CHECK_SIGHT_CONE]

const HOST_KEYS: Array = [
	"bot_count", "include_human", "seed", "bot_difficulty", "bot_explore", "bot_plans", "frag_limit",
	"score_limit", "duel_limit", "time_limit_seconds", "loadout_profile", "recoil_strength", "recoil_recovery",
	"lean_distance_units", "sight_cone_degrees", "bot_slots_total", "fixture", "gametype", "friendly_fire",
	"br_teamrole", "br_respawns", "br_tickets", "br_wave_seconds",
]

## The session's own order, because the host hands its options to the session unchecked.
const HOST_CHECKS: Array[String] = [
	CHECK_KNOWN_KEYS, CHECK_PLAYER_NAME, CHECK_INCLUDE_HUMAN, CHECK_HUMAN_SLOTS, CHECK_VACANT_SLOTS,
	CHECK_BOT_COUNT, CHECK_BOT_SLOTS_TOTAL, CHECK_SEED, CHECK_BOT_DIFFICULTY, CHECK_LOADOUT_PROFILE,
	CHECK_RECOIL_STRENGTH, CHECK_RECOIL_RECOVERY, CHECK_LEAN_DISTANCE, CHECK_SIGHT_CONE, CHECK_EXPLORE,
	CHECK_BOT_PLANS, CHECK_BOT_STANCES, CHECK_BOT_THINK_OFFTHREAD, CHECK_TEAM_BALANCE, CHECK_BR_WAVES, CHECK_SCORE_LIMIT,
	CHECK_DUEL_LIMIT, CHECK_MATCH_LIMITS, CHECK_ROSTER, CHECK_MOVEMENT_RULES, CHECK_MODE_SENTENCE,
]

const SERVER_KEYS: Array = [
	"bot_count", "human_slots", "vacant_slots", "seed", "bot_slots_total", "bot_difficulty", "bot_explore", "bot_plans",
	"frag_limit", "score_limit", "duel_limit", "time_limit_seconds", "loadout_profile", "sight_cone_degrees",
	"fixture", "gametype", "friendly_fire", "br_teamrole", "br_respawns", "br_tickets", "br_wave_seconds",
	"movement_model", "velocity_step_msec",
]

const SERVER_CHECKS_BEFORE: Array[String] = [CHECK_SERVER_ROSTER_SIZE]

const SERVER_CHECKS_AFTER: Array[String] = [CHECK_SERVER_LOADOUT, CHECK_ARENA, CHECK_SERVER_MODE_SENTENCE]

## `--bots=0` is one bot on the diagnostic host.
const DIAGNOSTIC_ARGUMENT_MIN_BOTS: int = 1
const SERVER_ARGUMENT_MIN_BOTS: int = 0
const SERVER_ARGUMENT_MIN_CLIENTS: int = 1
const SERVER_ARGUMENT_MAX_CLIENTS: int = Roster.MAX_BOTS
## A screen renders a bool as `true`/`false`; a person typing the flag writes the cvar's `1`/`0`.
const ARGUMENT_OFF_WORDS: Array[String] = ["0", "false", "no", "off"]
const ARGUMENT_ON_WORDS: Array[String] = ["1", "true", "yes", "on"]
## The match state's own ceiling, in seconds.
const ARGUMENT_MAX_TIME_LIMIT_SECONDS: int = 1800


## A key with no entry has no default (`bot_slots_total` is `bot_count`). The diagnostic numbers
## are also `local_match_host.gd`'s exported literals; a suite keeps the two equal.
static func profile_defaults(profile: String) -> Dictionary:
	var defaults: Dictionary = {
		"bot_count": 2, "include_human": false, "human_slots": MatchConfig.HUMAN_SLOTS_UNSET, "vacant_slots": false,
		"seed": 1858, "player_name": "", "player_body": "", "bot_difficulty": "easy", "loadout_profile": EconomyRules.PROFILE_SANDBOX,
		"recoil_strength": 1.0, "recoil_recovery": 1.0, "lean_distance_units": LeanSettings.UNSET_DISTANCE,
		"sight_cone_degrees": ViewCone.DEFAULT_DEGREES,
		"bot_explore": ExploreOptions.MODE_EXPLORE, "explore_sharing": "",
		"team_report_delay_ms": ExploreOptions.DEFAULT_DELAY_MS, "bot_plans": PlanOptions.DEFAULT_ENABLED,
		"bot_stances": true, "bot_think_offthread": false, "team_balance": "enforced",
		"br_respawns": WaveRespawns.RESPAWNS_NONE, "br_tickets": WaveRespawns.DEFAULT_TICKETS,
		"br_wave_seconds": WaveRespawns.DEFAULT_WAVE_SECONDS,
		# Left unsaid, so the session resolves it where `config/movement.cfg` is read.
		"movement_model": MovementRuleChoices.MODEL_UNSAID,
		"velocity_step_msec": MovementRuleChoices.VELOCITY_STEP_VANILLA_MSEC,
		# The port's own; every mode but free-for-all installs its registration default instead.
		"unasked_frag_limit": 5, "unasked_time_limit_seconds": 180,
	}
	match profile:
		MatchConfig.PROFILE_SESSION:
			return defaults
		MatchConfig.PROFILE_OFFLINE:
			# Round and Duel limits are the registration defaults (`g_main.c:248-249`), so a lone frag
			# limit is never read as rounds. The friendly-fire default is the source's (`g_main.c:267`).
			defaults.merge({
				"include_human": true, "fixture": "covered", "gametype": "",
				"frag_limit": 5, "score_limit": RoundRules.DEFAULT_SCORE_LIMIT,
				"duel_limit": DuelRules.DEFAULT_DUEL_LIMIT, "time_limit_seconds": 180,
				"friendly_fire": true, "br_teamrole": 0,
				"spare_bot_slots": false, "carry_plan": {},
			}, true)
			return defaults
		MatchConfig.PROFILE_DIAGNOSTIC:
			defaults.merge(_diagnostic_options(), true)
			return defaults
		MatchConfig.PROFILE_PRACTICE:
			defaults.merge(_diagnostic_options(), true)
			defaults.merge({
				"bot_count": 1, "include_human": true, "fixture": "western", "frag_limit": 1,
				"time_limit_seconds": 0, "bot_difficulty": "normal",
			}, true)
			return defaults
		MatchConfig.PROFILE_SERVER:
			# No `bot_slots_total`: the server always says how wide its roster is.
			defaults.merge({
				"bot_count": 3, "human_slots": 8, "vacant_slots": true, "fixture": "covered", "gametype": "",
				"frag_limit": 20, "score_limit": RoundRules.DEFAULT_SCORE_LIMIT, "duel_limit": DuelRules.DEFAULT_DUEL_LIMIT,
				"time_limit_seconds": 0, "loadout_profile": EconomyRules.PROFILE_ECONOMY,
				"friendly_fire": true, "br_teamrole": 0,
			}, true)
			return defaults
	return {}


static func checks_for(profile: String) -> Array[String]:
	match profile:
		MatchConfig.PROFILE_SESSION:
			return SESSION_CHECKS
		MatchConfig.PROFILE_OFFLINE:
			return OFFLINE_CHECKS
		MatchConfig.PROFILE_DIAGNOSTIC, MatchConfig.PROFILE_PRACTICE:
			return HOST_CHECKS
		MatchConfig.PROFILE_SERVER:
			var checks: Array[String] = []
			checks.append_array(SERVER_CHECKS_BEFORE)
			checks.append_array(SESSION_CHECKS)
			checks.append_array(SERVER_CHECKS_AFTER)
			return checks
	return []


## The mode, friendly fire and the robbery role are the session's own properties here, not keys.
static func from_session_dictionary(config: Dictionary, requested_gametype: int, friendly_fire: bool, br_teamrole: int) -> Dictionary:
	var defaults: Dictionary = profile_defaults(MatchConfig.PROFILE_SESSION)
	var error: String = _first_refusal(SESSION_CHECKS, config, defaults, SESSION_KEYS, Callable())
	if not error.is_empty():
		return _refused(error)
	var built: MatchConfig = MatchConfig.new()
	built.profile = MatchConfig.PROFILE_SESSION
	built.requested_gametype = requested_gametype
	built.friendly_fire = friendly_fire
	built.br_teamrole = br_teamrole
	_fill(built, config, defaults)
	built.seal()
	return {"error": "", "config": built}


## The wrapper decides three things itself, after this: the human's name (so `player_name` is
## empty in the value), `spare_bot_slots` (it widens the roster with `with_bot_slots`), and
## `carry_plan`, which is not part of the match rules.
static func from_menu_dictionary(config: Dictionary, catalogue: Callable) -> Dictionary:
	var defaults: Dictionary = profile_defaults(MatchConfig.PROFILE_OFFLINE)
	var error: String = _first_refusal(OFFLINE_CHECKS, config, defaults, OFFLINE_KEYS, catalogue)
	if not error.is_empty():
		return _refused(error)
	var built: MatchConfig = MatchConfig.new()
	built.profile = MatchConfig.PROFILE_OFFLINE
	_fill_request(built, config, defaults)
	_fill(built, config, defaults)
	built.player_name = ""
	built.seal()
	return {"error": "", "config": built}


## Not the wrapper's defaults, because the local app's bare `start_match` plays one bot in the Western yard.
static func app_start_defaults() -> Dictionary:
	return {
		"loadout_profile": EconomyRules.PROFILE_SANDBOX, "bot_count": 1, "fixture": "western", "gametype": "",
		"sight_cone_degrees": ViewCone.DEFAULT_DEGREES, "bot_difficulty": "easy",
	}


## Refuses an unplayable map by name rather than failing inside the loader.
static func app_start_refusal(config: Dictionary, catalogue: Callable) -> String:
	return _first_refusal(APP_START_CHECKS, config, app_start_defaults(), [], catalogue)


static func app_late_refusal(config: Dictionary) -> String:
	return _first_refusal(APP_LATE_CHECKS, config, app_start_defaults(), [], Callable())


## A host states all four limits, so none is ever unasked here.
static func from_host_values(profile: String, values: Dictionary) -> Dictionary:
	if profile != MatchConfig.PROFILE_DIAGNOSTIC and profile != MatchConfig.PROFILE_PRACTICE:
		return _refused("invalid_match_profile")
	var defaults: Dictionary = profile_defaults(profile)
	var error: String = _first_refusal(HOST_CHECKS, values, defaults, HOST_KEYS, Callable())
	if not error.is_empty():
		return _refused(error)
	var built: MatchConfig = MatchConfig.new()
	built.profile = profile
	_fill_request(built, values, defaults)
	_fill(built, values, defaults)
	built.seal()
	return {"error": "", "config": built}


## `arena` answers the arena's own refusal, or "".
static func from_server_values(values: Dictionary, arena: Callable) -> Dictionary:
	var defaults: Dictionary = profile_defaults(MatchConfig.PROFILE_SERVER)
	var error: String = _first_refusal(checks_for(MatchConfig.PROFILE_SERVER), values, defaults, SERVER_KEYS, Callable(), arena)
	if not error.is_empty():
		return _refused(error)
	var built: MatchConfig = MatchConfig.new()
	built.profile = MatchConfig.PROFILE_SERVER
	_fill_request(built, values, defaults)
	_fill(built, values, defaults)
	built.seal()
	return {"error": "", "config": built}


## Returns only the options the arguments name, and the later of two wins. A number out of range is
## clamped and a word reads as 0; a map or a mode is refused by name when the host starts.
static func diagnostic_arguments(arguments: PackedStringArray) -> Dictionary:
	var options: Dictionary = {}
	for argument: String in arguments:
		if argument == "--human":
			options["include_human"] = true
		elif argument == "--no-human":
			options["include_human"] = false
		elif argument.begins_with("--bots="):
			options["bot_count"] = clampi(argument.trim_prefix("--bots=").to_int(), DIAGNOSTIC_ARGUMENT_MIN_BOTS, Roster.MAX_BOTS)
		else:
			_shared_argument(argument, options)
	return options


## `max_clients` is its human slots. A server-only option given a value nobody has is left alone
## rather than read as off or clamped. `--loadout=sandbox` is refused by name when the server starts.
static func server_arguments(arguments: PackedStringArray) -> Dictionary:
	var options: Dictionary = {}
	for argument: String in arguments:
		if argument.begins_with("--max-clients="):
			options["max_clients"] = clampi(argument.trim_prefix("--max-clients=").to_int(), SERVER_ARGUMENT_MIN_CLIENTS, SERVER_ARGUMENT_MAX_CLIENTS)
		elif argument.begins_with("--bots="):
			options["bot_count"] = clampi(argument.trim_prefix("--bots=").to_int(), SERVER_ARGUMENT_MIN_BOTS, Roster.MAX_BOTS)
		elif argument.begins_with("--mode="):
			options["gametype"] = argument.trim_prefix("--mode=")
		elif argument.begins_with("--friendly-fire="):
			_switch_argument(argument.trim_prefix("--friendly-fire="), "friendly_fire", options)
		elif argument.begins_with("--voting="):
			_switch_argument(argument.trim_prefix("--voting="), "voting", options)
		elif argument.begins_with("--br-teamrole="):
			# The source's five; it treats others as 0 (`default:`), as leaving it alone does.
			var requested_role: String = argument.trim_prefix("--br-teamrole=")
			if requested_role.is_valid_int() and int(requested_role) >= 0 and int(requested_role) <= 4:
				options["br_teamrole"] = int(requested_role)
		elif argument.begins_with("--br-respawns="):
			var requested_respawns: String = argument.trim_prefix("--br-respawns=")
			if WaveRespawns.is_respawns_choice(requested_respawns):
				options["br_respawns"] = requested_respawns
		elif argument.begins_with("--br-tickets="):
			var requested_tickets: String = argument.trim_prefix("--br-tickets=")
			if requested_tickets.is_valid_int() and WaveRespawns.is_tickets_value(int(requested_tickets)):
				options["br_tickets"] = int(requested_tickets)
		elif argument.begins_with("--br-wave-seconds="):
			var requested_wave: String = argument.trim_prefix("--br-wave-seconds=")
			if requested_wave.is_valid_int() and WaveRespawns.is_wave_seconds_value(int(requested_wave)):
				options["br_wave_seconds"] = int(requested_wave)
		elif argument.begins_with("--movement-model="):
			var requested_model: String = argument.trim_prefix("--movement-model=")
			if requested_model in MovementRuleChoices.MODEL_CHOICES:
				options["movement_model"] = requested_model
		elif argument.begins_with("--velocity-step-msec="):
			var requested_step: String = argument.trim_prefix("--velocity-step-msec=")
			if requested_step.is_valid_int() and int(requested_step) in MovementRuleChoices.VELOCITY_STEP_CHOICES:
				options["velocity_step_msec"] = int(requested_step)
		elif argument.begins_with("--bot-explore="):
			var requested_explore: String = argument.trim_prefix("--bot-explore=")
			if requested_explore in ExploreOptions.MODES:
				options["bot_explore"] = requested_explore
		elif argument.begins_with("--bot-plans="):
			_switch_argument(argument.trim_prefix("--bot-plans="), "bot_plans", options)
		elif argument.begins_with("--view-cone="):
			var requested_cone: float = argument.trim_prefix("--view-cone=").to_float()
			if ViewCone.error(requested_cone).is_empty():
				options["sight_cone_degrees"] = requested_cone
		elif argument.begins_with("--loadout="):
			var requested_loadout: String = argument.trim_prefix("--loadout=")
			if requested_loadout in ["economy", EconomyRules.PROFILE_ECONOMY]:
				options["loadout_profile"] = EconomyRules.PROFILE_ECONOMY
			elif requested_loadout in ["sandbox", EconomyRules.PROFILE_SANDBOX]:
				options["loadout_profile"] = EconomyRules.PROFILE_SANDBOX
		elif argument == "--economy":
			options["loadout_profile"] = EconomyRules.PROFILE_ECONOMY
		else:
			_shared_argument(argument, options)
	return options


static func client_arguments(arguments: PackedStringArray) -> Dictionary:
	return ClientLaunchOptions.from_arguments(arguments)


static func _shared_argument(argument: String, options: Dictionary) -> void:
	if argument.begins_with("--seed="):
		options["seed"] = maxi(0, argument.trim_prefix("--seed=").to_int())
	elif argument.begins_with("--frag-limit="):
		# 0 is "no limit" (`g_main.c:1981-1982`); the ceiling is the shared cvar's.
		options["frag_limit"] = clampi(argument.trim_prefix("--frag-limit=").to_int(), 0, DeathmatchRules.MAX_SCORE_LIMIT)
	elif argument.begins_with("--score-limit="):
		# `scorelimit`, the round modes' rounds-won limit (`g_main.c:2033`). Same range.
		options["score_limit"] = clampi(argument.trim_prefix("--score-limit=").to_int(), 0, DeathmatchRules.MAX_SCORE_LIMIT)
	elif argument.begins_with("--duel-limit="):
		# `duellimit`, Duel's rounds-won limit (`g_main.c:1959`). Same range.
		options["duel_limit"] = clampi(argument.trim_prefix("--duel-limit=").to_int(), 0, DeathmatchRules.MAX_SCORE_LIMIT)
	elif argument.begins_with("--time-limit="):
		options["time_limit_seconds"] = clampi(argument.trim_prefix("--time-limit=").to_int(), 0, ARGUMENT_MAX_TIME_LIMIT_SECONDS)
	elif argument.begins_with("--fixture=") or argument.begins_with("--map="):
		options["fixture"] = argument.split("=", true, 1)[1]
	elif argument.begins_with("--gametype="):
		# Refused later rather than clamped, because a misspelled mode has no sensible neighbour.
		options["gametype"] = argument.trim_prefix("--gametype=")
	elif argument.begins_with("--difficulty="):
		var requested_difficulty: String = argument.trim_prefix("--difficulty=")
		if requested_difficulty in Difficulty.IDS:
			options["bot_difficulty"] = requested_difficulty


static func _switch_argument(word: String, option: String, options: Dictionary) -> void:
	if word.to_lower() in ARGUMENT_OFF_WORDS:
		options[option] = false
	elif word.to_lower() in ARGUMENT_ON_WORDS:
		options[option] = true


## The slots past `bot_count` sleep. Refused as a dictionary's `bot_slots_total` would be.
static func with_bot_slots(config: MatchConfig, total: int) -> Dictionary:
	if config == null or not config.is_sealed():
		return _refused("invalid_match_config")
	var error: String = _slots_total_error(total, config.bot_count, config.human_count())
	if error.is_empty():
		error = _roster_error(human_ids(config), total)
	if not error.is_empty():
		return _refused(error)
	var widened: MatchConfig = config.unsealed_copy() as MatchConfig
	widened.bot_slots_total = total
	widened.seal()
	return {"error": "", "config": widened}


## Reports what the session's mode installation will do. The session stays the one place that
## decides it. An unstated limit is the schema's default, except free-for-all's two.
static func bind_arena(config: MatchConfig, arena_map_id: String, mode_facts: Dictionary) -> Dictionary:
	if config == null or not config.is_sealed():
		return _refused("invalid_match_config")
	var bound: MatchConfig = config.unsealed_copy()
	var effective: int = Gametype.gametype_for_map(arena_map_id, config.requested_gametype)
	bound.map_id = arena_map_id
	bound.effective_gametype = effective
	bound.fall_through = _fall_through(arena_map_id, effective, mode_facts)
	bound.mode_schema_error = ""
	bound.mode = null
	if bound.fall_through.is_empty():
		var rules: MatchRules = _rules_for(effective)
		var mode: ModeConfig = ModeConfig.new()
		var limits: Dictionary = config.asked_limits(mode.schema_for(rules).keys())
		if rules.gametype() == Gametype.GT_FFA:
			if not limits.has("frag_limit"):
				limits["frag_limit"] = config.unasked_frag_limit
			if not limits.has("time_limit_seconds"):
				limits["time_limit_seconds"] = config.unasked_time_limit_seconds
		var schema_error: String = mode.configure(config.requested_gametype, arena_map_id, limits, rules)
		if schema_error.is_empty():
			bound.mode = mode
		else:
			bound.mode_schema_error = schema_error
	bound.seal()
	return {"error": "", "config": bound}


## Remote seats are `player_01` onward, so a host cannot mistake one for its own "player".
static func human_ids(config: MatchConfig) -> Array[String]:
	return _human_ids(config.include_human, config.human_slots)


static func _refused(error: String) -> Dictionary:
	return {"error": error, "config": null}


static func _diagnostic_options() -> Dictionary:
	return {
		"bot_count": 5, "fixture": "covered", "gametype": "",
		"frag_limit": 20, "score_limit": RoundRules.DEFAULT_SCORE_LIMIT, "duel_limit": DuelRules.DEFAULT_DUEL_LIMIT,
		"time_limit_seconds": 0, "friendly_fire": true, "br_teamrole": 0,
	}


static func _human_ids(include_human: bool, human_slots: int) -> Array[String]:
	var humans: Array[String] = []
	if human_slots >= 0:
		for index: int in human_slots:
			humans.append("player_%02d" % (index + 1))
	elif include_human:
		humans.append(Roster.PLAYER_ID)
	return humans


static func _bot_ids(slots_total: int) -> Array[String]:
	var bots: Array[String] = []
	for index: int in slots_total:
		bots.append("bot_%02d" % (index + 1))
	return bots


static func _first_refusal(checks: Array[String], raw: Dictionary, defaults: Dictionary, known_keys: Array, catalogue: Callable, arena: Callable = Callable()) -> String:
	for check: String in checks:
		var error: String = _check(check, raw, defaults, known_keys, catalogue, arena)
		if not error.is_empty():
			return error
	return ""


static func _check(check: String, raw: Dictionary, defaults: Dictionary, known_keys: Array, catalogue: Callable, arena: Callable) -> String:
	match check:
		CHECK_KNOWN_KEYS:
			for key: Variant in raw:
				if key not in known_keys:
					return "unknown_config_key"
		CHECK_PLAYER_NAME:
			if not _given(raw, defaults, "player_name") is String:
				return "invalid_player_name"
		CHECK_INCLUDE_HUMAN:
			if not _given(raw, defaults, "include_human") is bool:
				return "invalid_include_human"
		CHECK_HUMAN_SLOTS:
			var slots: Variant = _given(raw, defaults, "human_slots")
			if not slots is int or slots < -1 or slots > Roster.MAX_BOTS:
				return "invalid_human_slots"
		CHECK_VACANT_SLOTS:
			if not _given(raw, defaults, "vacant_slots") is bool:
				return "invalid_vacant_slots"
		CHECK_BOT_COUNT:
			return _bot_count_error(_given(raw, defaults, "bot_count"), _human_count(raw, defaults))
		CHECK_BOT_COUNT_BESIDE_ONE_HUMAN:
			return _bot_count_error(_given(raw, defaults, "bot_count"), 1)
		CHECK_BOT_SLOTS_TOTAL:
			# Checked only when asked for, so the refusals a roster has always given keep their names.
			if raw.has("bot_slots_total"):
				return _slots_total_error(raw["bot_slots_total"], _given(raw, defaults, "bot_count"), _human_count(raw, defaults))
		CHECK_SEED:
			var requested_seed: Variant = _given(raw, defaults, "seed")
			if not requested_seed is int or requested_seed < 0 or requested_seed > 2147483647:
				return "invalid_seed"
		CHECK_BOT_DIFFICULTY:
			var difficulty: Variant = _given(raw, defaults, "bot_difficulty")
			if not difficulty is String or difficulty not in Difficulty.IDS:
				return "invalid_bot_difficulty"
		CHECK_LOADOUT_PROFILE:
			var loadout: Variant = _given(raw, defaults, "loadout_profile")
			if not loadout is String or loadout not in [EconomyRules.PROFILE_SANDBOX, EconomyRules.PROFILE_ECONOMY]:
				return "invalid_loadout_profile"
		CHECK_RECOIL_STRENGTH:
			return RecoilTuning.strength_error(_given(raw, defaults, "recoil_strength"))
		CHECK_RECOIL_RECOVERY:
			return RecoilTuning.recovery_error(_given(raw, defaults, "recoil_recovery"))
		CHECK_LEAN_DISTANCE:
			return LeanSettings.distance_error(_given(raw, defaults, "lean_distance_units"))
		CHECK_SIGHT_CONE:
			return ViewCone.error(_given(raw, defaults, "sight_cone_degrees"))
		CHECK_EXPLORE:
			return ExploreOptions.config_error(_given(raw, defaults, "bot_explore"), _given(raw, defaults, "explore_sharing"), _given(raw, defaults, "team_report_delay_ms"))
		CHECK_BOT_PLANS:
			return PlanOptions.config_error(_given(raw, defaults, "bot_plans"))
		CHECK_BOT_STANCES:
			if not _given(raw, defaults, "bot_stances") is bool:
				return "invalid_bot_stances"
		CHECK_BOT_THINK_OFFTHREAD:
			if not _given(raw, defaults, "bot_think_offthread") is bool:
				return "invalid_bot_think_offthread"
		CHECK_TEAM_BALANCE:
			if _given(raw, defaults, "team_balance") not in ["enforced", "free"]:
				return "invalid_team_balance"
		CHECK_FRAG_LIMIT:
			return Match.new().configure({"frag_limit": _given(raw, defaults, "frag_limit")})
		CHECK_SCORE_LIMIT:
			# An int from 0 ("no limit": `g_main.c:2033` and `:1959` guard on non-zero) to the
			# shared cvar ceiling. Neither given nor defaulted means not asked for.
			if _is_stated(raw, defaults, "score_limit") and not _is_shared_limit(_stated(raw, defaults, "score_limit")):
				return "invalid_score_limit"
		CHECK_DUEL_LIMIT:
			if _is_stated(raw, defaults, "duel_limit") and not _is_shared_limit(_stated(raw, defaults, "duel_limit")):
				return "invalid_duel_limit"
		CHECK_TIME_LIMIT:
			return Match.new().configure({"time_limit_seconds": _given(raw, defaults, "time_limit_seconds")})
		CHECK_MATCH_LIMITS:
			return Match.new().configure({
				"frag_limit": _stated_or(raw, defaults, "frag_limit", defaults["unasked_frag_limit"]),
				"time_limit_seconds": _stated_or(raw, defaults, "time_limit_seconds", defaults["unasked_time_limit_seconds"]),
			})
		CHECK_ROSTER:
			return _roster_error(
				_human_ids(bool(_given(raw, defaults, "include_human")), int(_given(raw, defaults, "human_slots"))),
				int(raw.get("bot_slots_total", _given(raw, defaults, "bot_count"))))
		CHECK_CARRY_PLAN:
			if not _given(raw, defaults, "carry_plan") is Dictionary:
				return "invalid_carry_plan"
		CHECK_PLAYER_BODY:
			if not _given(raw, defaults, "player_body") is String:
				return "invalid_player_body"
		CHECK_FRIENDLY_FIRE:
			if not _given(raw, defaults, "friendly_fire") is bool:
				return "invalid_friendly_fire"
		CHECK_BR_TEAMROLE:
			# The source's five values (`g_main.c:254`). Test with `typeof`, not `is int`, so that a
			# bool or a float is refused rather than coerced.
			var role: Variant = _given(raw, defaults, "br_teamrole")
			if typeof(role) != TYPE_INT or int(role) < 0 or int(role) > 4:
				return "invalid_br_teamrole"
		CHECK_BR_WAVES:
			# All three whatever `br_respawns` says, so a bad number never waits for waves to switch on.
			if not WaveRespawns.is_respawns_choice(_given(raw, defaults, "br_respawns")):
				return "invalid_br_respawns"
			if not WaveRespawns.is_tickets_value(_given(raw, defaults, "br_tickets")):
				return "invalid_br_tickets"
			if not WaveRespawns.is_wave_seconds_value(_given(raw, defaults, "br_wave_seconds")):
				return "invalid_br_wave_seconds"
		CHECK_MOVEMENT_RULES:
			# Tested with `typeof` and not `is`, as for `br_teamrole`, so another type is refused rather than coerced.
			if not MovementRuleChoices.is_model_value(_given(raw, defaults, "movement_model")):
				return "invalid_movement_model"
			if not MovementRuleChoices.is_velocity_step_value(_given(raw, defaults, "velocity_step_msec")):
				return "invalid_velocity_step_msec"
		CHECK_GAMETYPE_NAME:
			if not _given(raw, defaults, "gametype") is String:
				return "invalid_gametype"
		CHECK_MAP_LISTED:
			var listed: Variant = _given(raw, defaults, "fixture")
			if not listed is String or not (catalogue.call() as MapCatalogue).has(str(listed)):
				return "invalid_fixture"
		CHECK_MAP_ENTRY:
			if _map_entry(raw, defaults, catalogue) == null:
				return "invalid_fixture"
		CHECK_MAP_PLAYABLE:
			var chosen: MapCatalogue.Entry = _map_entry(raw, defaults, catalogue)
			if not chosen.playable:
				return "%s: %s" % [chosen.reason, chosen.id]
		CHECK_MODE_ON_MAP:
			return ModeChoice.error(str(_given(raw, defaults, "fixture")), str(_given(raw, defaults, "gametype")))
		CHECK_MODE_ON_ENTRY:
			return ModeChoice.error(_map_entry(raw, defaults, catalogue).id, str(_given(raw, defaults, "gametype")))
		CHECK_MODE_SENTENCE:
			var world: String = str(_given(raw, defaults, "fixture"))
			var asked: String = str(_given(raw, defaults, "gametype"))
			var unusable: String = ModeChoice.error(world, asked)
			if not unusable.is_empty():
				return "%s: %s on %s" % [unusable, asked, world]
		CHECK_SERVER_MODE_SENTENCE:
			var server_world: String = str(_given(raw, defaults, "fixture"))
			var server_asked: String = str(_given(raw, defaults, "gametype"))
			var refused: String = ModeChoice.error(server_world, server_asked)
			match refused:
				"unknown_gametype":
					return "unknown_gametype: '%s' is not a mode this catalogue names" % server_asked
				"unimplemented_gametype":
					return "unimplemented_gametype: '%s' is named but this build does not have it" % server_asked
				"gametype_unavailable_on_map":
					return "gametype_unavailable_on_map: '%s' cannot run '%s'" % [server_world, server_asked]
			return refused
		CHECK_SERVER_ROSTER_SIZE:
			# Refused with a sentence, because the roster's bare token reads like a network fault.
			var bots: Variant = _given(raw, defaults, "bot_count")
			var seats: Variant = _given(raw, defaults, "human_slots")
			if bots is int and seats is int and bots + seats > Roster.MAX_PARTICIPANTS:
				return "roster_too_big: %d bots and %d human slots is %d, over the %d a match holds" % [bots, seats, bots + seats, Roster.MAX_PARTICIPANTS]
		CHECK_SERVER_LOADOUT:
			var server_loadout: String = str(_given(raw, defaults, "loadout_profile"))
			if server_loadout != EconomyRules.NETWORK_PROFILE:
				return "single_player_loadout: '%s' is played in single player only; a server plays '%s'" % [server_loadout, EconomyRules.NETWORK_PROFILE]
		CHECK_ARENA:
			if arena.is_valid():
				return str(arena.call())
	return ""


static func _given(raw: Dictionary, defaults: Dictionary, key: String) -> Variant:
	return raw.get(key, defaults[key])


static func _is_stated(raw: Dictionary, defaults: Dictionary, key: String) -> bool:
	return raw.has(key) or defaults.has(key)


## Read only when `_is_stated`.
static func _stated(raw: Dictionary, defaults: Dictionary, key: String) -> Variant:
	return raw[key] if raw.has(key) else defaults[key]


static func _stated_or(raw: Dictionary, defaults: Dictionary, key: String, otherwise: Variant) -> Variant:
	return _stated(raw, defaults, key) if _is_stated(raw, defaults, key) else otherwise


## Read only after `include_human` and `human_slots` were found valid.
static func _human_count(raw: Dictionary, defaults: Dictionary) -> int:
	return _human_ids(bool(_given(raw, defaults, "include_human")), int(_given(raw, defaults, "human_slots"))).size()


static func _bot_count_error(count: Variant, humans: int) -> String:
	if not count is int or count < 0 or count > Roster.MAX_BOTS or count + humans < Roster.MIN_PARTICIPANTS:
		return "invalid_bot_count"
	return ""


static func _slots_total_error(requested_total: Variant, bot_count: Variant, humans: int) -> String:
	if not requested_total is int or requested_total < bot_count or requested_total > Roster.MAX_BOTS:
		return "invalid_bot_slots_total"
	if humans + int(requested_total) > Roster.MAX_PARTICIPANTS:
		return "bot_slots_exceed_roster"
	return ""


static func _roster_error(humans: Array[String], slots_total: int) -> String:
	var ids: Array[String] = humans.duplicate()
	ids.append_array(_bot_ids(slots_total))
	var roster: Roster = Roster.new()
	var error: String = roster.configure_ids(ids)
	if error.is_empty():
		error = Match.new().configure_roster(roster.ids())
	return error


static func _is_shared_limit(value: Variant) -> bool:
	return value is int and value >= 0 and value <= RoundRules.MAX_SCORE_LIMIT


static func _map_entry(raw: Dictionary, defaults: Dictionary, catalogue: Callable) -> MapCatalogue.Entry:
	var asked: Variant = _given(raw, defaults, "fixture")
	if not asked is String:
		return null
	return (catalogue.call() as MapCatalogue).entry(str(asked))


## The map stays as the caller spelled it. An empty mode means nothing was asked. It becomes free-for-all's
## integer, as a session nobody told otherwise holds, and the map's prefix decides.
static func _fill_request(built: MatchConfig, raw: Dictionary, defaults: Dictionary) -> void:
	built.map_id = str(_given(raw, defaults, "fixture"))
	var asked: String = str(_given(raw, defaults, "gametype"))
	built.requested_gametype = Gametype.GT_FFA if asked.is_empty() else Gametype.gametype_for_catalogue_id(asked)
	built.friendly_fire = bool(_given(raw, defaults, "friendly_fire"))
	built.br_teamrole = int(_given(raw, defaults, "br_teamrole"))


static func _fill(built: MatchConfig, raw: Dictionary, defaults: Dictionary) -> void:
	built.bot_count = int(_given(raw, defaults, "bot_count"))
	built.bot_slots_total = int(raw.get("bot_slots_total", built.bot_count))
	built.include_human = bool(_given(raw, defaults, "include_human"))
	built.human_slots = int(_given(raw, defaults, "human_slots"))
	built.vacant_slots = bool(_given(raw, defaults, "vacant_slots"))
	built.seed = int(_given(raw, defaults, "seed"))
	built.player_name = str(_given(raw, defaults, "player_name"))
	built.player_body = str(_given(raw, defaults, "player_body"))
	built.bot_difficulty = str(_given(raw, defaults, "bot_difficulty"))
	built.loadout_profile = str(_given(raw, defaults, "loadout_profile"))
	built.recoil_strength = float(_given(raw, defaults, "recoil_strength"))
	built.recoil_recovery = float(_given(raw, defaults, "recoil_recovery"))
	built.lean_distance_units = float(_given(raw, defaults, "lean_distance_units"))
	built.sight_cone_degrees = float(_given(raw, defaults, "sight_cone_degrees"))
	built.bot_explore = str(_given(raw, defaults, "bot_explore"))
	built.explore_sharing = str(_given(raw, defaults, "explore_sharing"))
	built.team_report_delay_ms = int(_given(raw, defaults, "team_report_delay_ms"))
	built.bot_plans = bool(_given(raw, defaults, "bot_plans"))
	built.bot_stances = bool(_given(raw, defaults, "bot_stances"))
	built.bot_think_offthread = bool(_given(raw, defaults, "bot_think_offthread"))
	built.team_balance = str(_given(raw, defaults, "team_balance"))
	built.br_respawns = str(_given(raw, defaults, "br_respawns"))
	built.br_tickets = int(_given(raw, defaults, "br_tickets"))
	built.br_wave_seconds = int(_given(raw, defaults, "br_wave_seconds"))
	built.movement_model = str(_given(raw, defaults, "movement_model"))
	built.velocity_step_msec = int(_given(raw, defaults, "velocity_step_msec"))
	for limit: String in MatchConfig.LIMIT_KEYS:
		built.set(limit, int(_stated_or(raw, defaults, limit, MatchConfig.LIMIT_UNASKED)))
	built.unasked_frag_limit = int(defaults["unasked_frag_limit"])
	built.unasked_time_limit_seconds = int(defaults["unasked_time_limit_seconds"])


## A mode with no installation of its own gets free-for-all's rules, which the session leaves in place.
static func _rules_for(effective: int) -> MatchRules:
	match effective:
		Gametype.GT_TEAM:
			return TeamDeathmatchRules.new()
		Gametype.GT_RTP:
			return RoundRules.new()
		Gametype.GT_BR:
			return BankRobberyRules.new()
		Gametype.GT_DUEL:
			return DuelRules.new()
	return DeathmatchRules.new()


## Why the session's mode installation will log an error and return, or "". It asks what the session asks.
static func _fall_through(map_id: String, effective: int, mode_facts: Dictionary) -> String:
	match effective:
		Gametype.GT_RTP:
			if MapCatalogue.mode_refused_by_map(map_id, MapCatalogue.GAMETYPE_ROUND):
				return MatchConfig.FALL_THROUGH_ROUND_REFUSED_BY_MAP
		Gametype.GT_BR:
			if MapCatalogue.mode_refused_by_map(map_id, MapCatalogue.GAMETYPE_BANK_ROBBERY):
				return MatchConfig.FALL_THROUGH_ROBBERY_REFUSED_BY_MAP
		Gametype.GT_DUEL:
			if int(mode_facts.get(FACT_DUEL_PART_SPAWNS, 0)) <= 0:
				return MatchConfig.FALL_THROUGH_DUEL_WITHOUT_PART_SPAWN
	return ""
