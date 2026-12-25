# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## One match launch as a value, filled and sealed by `MatchConfigBuilder`; it validates
## nothing and holds no surface's defaults. A sealed value ignores and counts every write.

const ModeConfig = preload("res://scripts/domain/modes/mode_config.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")

const LIMIT_UNASKED: int = -1
const HUMAN_SLOTS_UNSET: int = -1
const GAMETYPE_UNBOUND: int = -1

## Which surface's defaults and refusals built the value.
const PROFILE_SESSION: String = "session"
const PROFILE_OFFLINE: String = "offline"
const PROFILE_DIAGNOSTIC: String = "diagnostic"
const PROFILE_SERVER: String = "server"
const PROFILE_PRACTICE: String = "practice"
const PROFILES: Array[String] = [PROFILE_SESSION, PROFILE_OFFLINE, PROFILE_DIAGNOSTIC, PROFILE_SERVER, PROFILE_PRACTICE]

const LIMIT_KEYS: Array[String] = ["frag_limit", "score_limit", "duel_limit", "time_limit_seconds"]

## Why the session will log an error and keep free-for-all's rules although
## `effective_gametype` names another mode.
const FALL_THROUGH_ROUND_REFUSED_BY_MAP: String = "round_teamplay_refused_by_map"
const FALL_THROUGH_ROBBERY_REFUSED_BY_MAP: String = "bank_robbery_refused_by_map"
const FALL_THROUGH_DUEL_WITHOUT_PART_SPAWN: String = "duel_without_part_spawn"

const FIELDS: Array[String] = [
	"profile", "map_id", "requested_gametype", "effective_gametype",
	"frag_limit", "score_limit", "duel_limit", "time_limit_seconds",
	"unasked_frag_limit", "unasked_time_limit_seconds",
	"bot_count", "bot_slots_total", "include_human", "human_slots", "vacant_slots",
	"seed", "player_name", "player_body",
	"bot_difficulty", "bot_explore", "explore_sharing", "team_report_delay_ms", "bot_plans", "bot_stances",
	"bot_think_offthread", "sight_cone_degrees", "team_balance",
	"loadout_profile", "friendly_fire", "br_teamrole", "br_respawns", "br_tickets", "br_wave_seconds",
	"movement_model", "velocity_step_msec", "recoil_strength", "recoil_recovery", "lean_distance_units",
	"fall_through", "mode_schema_error", "mode",
]

var _sealed: bool = false
var _rejected_writes: int = 0

var profile: String = "":
	set(value):
		if _writable(): profile = value
## Empty until a surface that knows it says so; a bare session learns it at `bind_arena`.
var map_id: String = "":
	set(value):
		if _writable(): map_id = value
## Not validated: the prefix rule turns an integer no mode has into free-for-all, as the
## original does.
var requested_gametype: int = Gametype.GT_FFA:
	set(value):
		if _writable(): requested_gametype = value
var effective_gametype: int = GAMETYPE_UNBOUND:
	set(value):
		if _writable(): effective_gametype = value
## `fraglimit`: free-for-all and Team Deathmatch. 0 is no limit.
var frag_limit: int = LIMIT_UNASKED:
	set(value):
		if _writable(): frag_limit = value
## `scorelimit`: rounds a side must win, Round Teamplay and Bank Robbery.
var score_limit: int = LIMIT_UNASKED:
	set(value):
		if _writable(): score_limit = value
## `duellimit`: rounds a player must win.
var duel_limit: int = LIMIT_UNASKED:
	set(value):
		if _writable(): duel_limit = value
## `timelimit`. 0 is no clock.
var time_limit_seconds: int = LIMIT_UNASKED:
	set(value):
		if _writable(): time_limit_seconds = value
## Held by the match state until the effective mode installs its own default.
var unasked_frag_limit: int = 0:
	set(value):
		if _writable(): unasked_frag_limit = value
var unasked_time_limit_seconds: int = 0:
	set(value):
		if _writable(): unasked_time_limit_seconds = value
var bot_count: int = 0:
	set(value):
		if _writable(): bot_count = value
## Never below `bot_count`; the slots past it start asleep.
var bot_slots_total: int = 0:
	set(value):
		if _writable(): bot_slots_total = value
## One local, device-driven human. Ignored when `human_slots` is set.
var include_human: bool = false:
	set(value):
		if _writable(): include_human = value
## Remote human seats.
var human_slots: int = HUMAN_SLOTS_UNSET:
	set(value):
		if _writable(): human_slots = value
var vacant_slots: bool = false:
	set(value):
		if _writable(): vacant_slots = value
var seed: int = 0:
	set(value):
		if _writable(): seed = value
## What an empty one becomes is the session's rule.
var player_name: String = "":
	set(value):
		if _writable(): player_name = value
## A character id, or "" for the seat's own; a server gives its players theirs.
var player_body: String = "":
	set(value):
		if _writable(): player_body = value
var bot_difficulty: String = "":
	set(value):
		if _writable(): bot_difficulty = value
var bot_explore: String = "":
	set(value):
		if _writable(): bot_explore = value
## Empty means the mode's own: per team in a team mode, per bot otherwise.
var explore_sharing: String = "":
	set(value):
		if _writable(): explore_sharing = value
var team_report_delay_ms: int = 0:
	set(value):
		if _writable(): team_report_delay_ms = value
var bot_plans: bool = false:
	set(value):
		if _writable(): bot_plans = value
var bot_stances: bool = false:
	set(value):
		if _writable(): bot_stances = value
## Bots think on a worker between ticks, against a private mirror of the space.
var bot_think_offthread: bool = false:
	set(value):
		if _writable(): bot_think_offthread = value
## Degrees either side of a bot's facing.
var sight_cone_degrees: float = 0.0:
	set(value):
		if _writable(): sight_cone_degrees = value
## "enforced" or "free".
var team_balance: String = "":
	set(value):
		if _writable(): team_balance = value
var loadout_profile: String = "":
	set(value):
		if _writable(): loadout_profile = value
var friendly_fire: bool = false:
	set(value):
		if _writable(): friendly_fire = value
## Bank Robbery's role policy.
var br_teamrole: int = 0:
	set(value):
		if _writable(): br_teamrole = value
## "none" (the original) or "waves", a port invention; tickets and wave length are read only
## under "waves".
var br_respawns: String = "":
	set(value):
		if _writable(): br_respawns = value
var br_tickets: int = 0:
	set(value):
		if _writable(): br_tickets = value
var br_wave_seconds: int = 0:
	set(value):
		if _writable(): br_wave_seconds = value
## "original" (ported line by line), "legacy" (the port's approximation), or "" for
## `config/movement.cfg`'s default, which the session reads.
var movement_model: String = "":
	set(value):
		if _writable(): movement_model = value
## As the menu states it: 8 is the original's command length, 16 one velocity step a tick.
var velocity_step_msec: int = 0:
	set(value):
		if _writable(): velocity_step_msec = value
var recoil_strength: float = 0.0:
	set(value):
		if _writable(): recoil_strength = value
var recoil_recovery: float = 0.0:
	set(value):
		if _writable(): recoil_recovery = value
var lean_distance_units: float = 0.0:
	set(value):
		if _writable(): lean_distance_units = value
## Empty when the effective mode will install.
var fall_through: String = "":
	set(value):
		if _writable(): fall_through = value
## Set when the surface accepts a limit the mode's schema refuses; the match still starts,
## with `mode` null.
var mode_schema_error: String = "":
	set(value):
		if _writable(): mode_schema_error = value
## Null until the arena is bound, and when the installation will fall through or the schema
## refused.
var mode: ModeConfig = null:
	set(value):
		if _writable(): mode = value


## No way back; `unsealed_copy` makes a new value.
func seal() -> void:
	_sealed = true


func is_sealed() -> bool:
	return _sealed


## Not a field: two equal values may differ in it.
func rejected_writes() -> int:
	return _rejected_writes


func unsealed_copy() -> RefCounted:
	var copy: RefCounted = (get_script() as GDScript).new()
	for field: String in FIELDS:
		copy.set(field, get(field))
	return copy


## Two values dump equal exactly when they describe the same match.
func to_dictionary() -> Dictionary:
	var dump: Dictionary = {}
	for field: String in FIELDS:
		dump[field] = get(field)
	if mode != null:
		dump["mode"] = {
			"requested_gametype": mode.requested_gametype,
			"effective_gametype": mode.effective_gametype,
			"map_id": mode.map_id,
			"limits": mode.limits.duplicate(true),
		}
	return dump


func has_local_human() -> bool:
	return include_human and human_slots < 0


func human_count() -> int:
	if human_slots >= 0:
		return human_slots
	return 1 if include_human else 0


## Asleep bot slots included.
func participant_count() -> int:
	return human_count() + bot_slots_total


func limit_was_asked(key: String) -> bool:
	return key in LIMIT_KEYS and int(get(key)) != LIMIT_UNASKED


## The rest are left to the mode schema's defaults.
func asked_limits(keys: Array) -> Dictionary:
	var asked: Dictionary = {}
	for key: Variant in keys:
		if key is String and limit_was_asked(key):
			asked[key] = int(get(key))
	return asked


func arena_is_bound() -> bool:
	return effective_gametype != GAMETYPE_UNBOUND


func mode_was_substituted() -> bool:
	return arena_is_bound() and effective_gametype != requested_gametype


## Free-for-all when the installation falls through or no mode has the integer.
func rules_gametype() -> int:
	if not arena_is_bound():
		return GAMETYPE_UNBOUND
	if not fall_through.is_empty() or not Gametype.is_valid(effective_gametype):
		return Gametype.GT_FFA
	return effective_gametype


func _writable() -> bool:
	if _sealed:
		_rejected_writes += 1
	return not _sealed
