# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## Sets live models, skill, limits and friendly fire. Seat assignment belongs to seat policy.
## Change brains and vacant in place. Read the roster, bookkeeping and body records through
## their callbacks every time because a running match can replace them.

const CharacterRoster = preload("res://scripts/domain/characters/character_roster.gd")
const BotProfileLoad = preload("res://scripts/gameplay/ai/bot_profile_load.gd")
const Difficulty = preload("res://scripts/domain/ai/bot_difficulty.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const DeathmatchRules = preload("res://scripts/domain/modes/deathmatch_rules.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")

## participant id -> model. The key is the seat, not the player in it, so a seat given up keeps its body for
## whoever sits in it next. An untouched seat is absent and wears its slot's own.
var admin_models: Dictionary = {}
## Ids whose `bodies` record has not caught up with `admin_models`; it is rebuilt at the next spawn.
var admin_model_due: Dictionary = {}
## bot id -> skill; an untouched bot is absent and plays `bot_difficulty`.
var bot_skills: Dictionary = {}
## Limit id ("frag_limit", "score_limit", "duel_limit", "time_limit") -> the value last set; an untouched
## limit is absent. The session's seat plan replaces it whole when one is imported.
var admin_limits: Dictionary = {}

var brains: Dictionary
## Human slots nobody currently occupies.
var vacant: Dictionary

var _ids_now: Callable
var _match_state_now: Callable
var _bodies_now: Callable
var _initialized_now: Callable
var _is_human: Callable
var _bot_difficulty_now: Callable
var _bot_config_path_now: Callable
var _stance_table_now: Callable
var _team_state_now: Callable
var _join_think_batch: Callable
var _set_friendly_fire: Callable

var _ids: Array[String]:
	get:
		return _ids_now.call() as Array[String]
var match_state: RefCounted:
	get:
		return _match_state_now.call() as RefCounted
var bodies: RefCounted:
	get:
		return _bodies_now.call() as RefCounted
var initialized: bool:
	get:
		return bool(_initialized_now.call())
## The skill every bot the admin never touched plays at.
var bot_difficulty: String:
	get:
		return str(_bot_difficulty_now.call())
var bot_config_path: String:
	get:
		return str(_bot_config_path_now.call())
## The stance session's turn rates, or null.
var stance_table: RefCounted:
	get:
		return _stance_table_now.call() as RefCounted
## Null in a mode without sides.
var _team_state: RefCounted:
	get:
		return _team_state_now.call() as RefCounted


func _init(
		brain_table_ref: Dictionary, vacant_table_ref: Dictionary,
		ids_now: Callable, match_state_now: Callable, bodies_now: Callable, initialized_now: Callable,
		is_human: Callable, bot_difficulty_now: Callable, bot_config_path_now: Callable, stance_table_now: Callable,
		team_state_now: Callable, join_think_batch: Callable, set_friendly_fire: Callable) -> void:
	brains = brain_table_ref
	vacant = vacant_table_ref
	_ids_now = ids_now
	_match_state_now = match_state_now
	_bodies_now = bodies_now
	_initialized_now = initialized_now
	_is_human = is_human
	_bot_difficulty_now = bot_difficulty_now
	_bot_config_path_now = bot_config_path_now
	_stance_table_now = stance_table_now
	_team_state_now = team_state_now
	_join_think_batch = join_think_batch
	_set_friendly_fire = set_friendly_fire


## The admin's choice for the seat, else its slot's model, and "" for an id off the roster. The replica, the
## snapshot and the admin state all read this one answer.
func admin_model_of(id: String) -> String:
	var slot: int = _ids.find(id)
	if slot < 0:
		return ""
	return str(admin_models.get(id, CharacterRoster.character_for_slot(slot)))


## 1.1 has no counterpart, because there the model is the player's own `model` userinfo. A vacant human slot
## is `bad_slot`, as `AdminCommand` refuses it. `admin_model_of` changes at once. The server-side body record
## waits for the next spawn (`apply_admin_model`), which is safe because the four models share the same
## server timings (`ParticipantBodies.config_for`). Answers `{"accepted", "reason"}`; allowed while paused.
func admin_set_model(id: String, model: String) -> Dictionary:
	if not initialized or _ids.find(id) < 0 or (_is_human.call(id) and vacant.has(id)):
		return {"accepted": false, "reason": "bad_slot"}
	if not CharacterRoster.CHARACTER_IDS.has(model):
		return {"accepted": false, "reason": "bad_model"}
	if admin_model_of(id) != model:
		admin_models[id] = model
		admin_model_due[id] = true
	return {"accepted": true, "reason": ""}


## Called as the seat spawns. The record is replaced whole, so `reset` clears the old one from the dying list first.
func apply_admin_model(id: String) -> void:
	if not admin_model_due.erase(id):
		return
	bodies.reset(id)
	bodies.add(id, admin_model_of(id))


## "" for a human or an id off the roster.
func admin_skill_of(id: String) -> String:
	if _ids.find(id) < 0 or _is_human.call(id):
		return ""
	return str(bot_skills.get(id, bot_difficulty))


func admin_skills() -> Array:
	var skills: Array = []
	for skill: String in Difficulty.IDS:
		skills.append({"id": skill, "label": skill.capitalize()})
	return skills


## In 1.1 `skill` is one cvar for all bots. Here the bot gets its own profile, never the shared one, and the
## session's `_reset_brain` leaves the policy alone, so the skill survives a respawn and a
## `restart_match`. Answers `{"accepted", "reason"}`; allowed while paused.
func admin_set_skill(id: String, skill: String) -> Dictionary:
	_join_think_batch.call()
	if _ids.find(id) < 0:
		return {"accepted": false, "reason": "bad_slot"}
	if _is_human.call(id):
		return {"accepted": false, "reason": "not_a_bot"}
	if not brains.has(id):
		return {"accepted": false, "reason": "bad_slot"}
	var profile: RefCounted = profile_for_skill(skill)
	if profile == null:
		return {"accepted": false, "reason": "bad_skill"}
	brains[id].policy.profile = profile
	bot_skills[id] = skill
	return {"accepted": true, "reason": ""}


## Builds the profile the way `initialize_match` builds the shared one. Null for an unknown skill.
func profile_for_skill(skill: String) -> RefCounted:
	return BotProfileLoad.load_profile(skill, bot_config_path, stance_table)["profile"]


## The one score limit this mode reads: `g_fraglimit` (frags) for free-for-all and Team Deathmatch,
## `g_scorelimit` (rounds won) for the round modes, `g_duellimit` for Duel (`g_main.c:1981-1982`, `:2033`,
## `:1959`). All three are `match_state.frag_limit` here, so a mode is offered only its own.
func admin_limit_id() -> String:
	match match_state.gametype():
		Gametype.GT_DUEL:
			return "duel_limit"
		Gametype.GT_RTP, Gametype.GT_BR:
			return "score_limit"
	return "frag_limit"


## 0 is "no limit".
func admin_limit() -> int:
	return match_state.frag_limit


## 0 is "no limit".
func admin_time_limit_seconds() -> int:
	return match_state.time_limit_ms / 1000


## The original changes these cvars from a console and `CheckExitRules` rereads them every frame. `kind` is
## "score" (`admin_limit_id`) or "time" (seconds); 0 is "no limit". Only the number is written here. A limit
## already passed ends the match on the next mode tick through `request_end_recheck`, never from here,
## because a match finished outside `advance_simulation` is never announced. Allowed while paused.
func admin_set_limit(kind: String, value: Variant) -> Dictionary:
	if not initialized or match_state.phase != "playing":
		return {"accepted": false, "reason": "not_playing"}
	match kind:
		"score":
			if typeof(value) != TYPE_INT or int(value) < 0 or int(value) > DeathmatchRules.MAX_SCORE_LIMIT:
				return {"accepted": false, "reason": "bad_value"}
			match_state.frag_limit = int(value)
			admin_limits[admin_limit_id()] = int(value)
			match_state.request_end_recheck()
		"time":
			if typeof(value) != TYPE_INT or int(value) < 0 or int(value) > 1800:
				return {"accepted": false, "reason": "bad_value"}
			match_state.set_time_limit_ms(int(value) * 1000)
			admin_limits["time_limit"] = int(value)
		_:
			return {"accepted": false, "reason": "bad_option"}
	return {"accepted": true, "reason": ""}


## `g_friendlyFire` is read at each hit (`g_combat.c:1694-1706`). Writes both places the option lives: the
## session's field, which `configure` defaults from, and the rules object's, which the damage path reads.
func admin_set_friendly_fire(on: bool) -> Dictionary:
	if not initialized or _team_state == null:
		return {"accepted": false, "reason": "no_teams"}
	_set_friendly_fire.call(on)
	match_state.rules.friendly_fire = MatchRules.DEFAULT_FRIENDLY_FIRE if on else 0
	return {"accepted": true, "reason": ""}
