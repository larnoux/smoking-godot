# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived scoring/exit-rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_combat.c AddScore
# and player_die; code/game/g_main.c CheckExitRules and ScoreIsTied.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## A match's bookkeeping: phase, clock, roster, alive set, score table and respawn timers.

const ParticipantRoster = preload("res://scripts/domain/match/participant_roster.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")
const DeathmatchRules = preload("res://scripts/domain/modes/deathmatch_rules.gd")

const PLAYER_ID: String = "player"
const BOT_ID: String = "bot"
const RESPAWN_DELAY_MS: int = DeathmatchRules.RESPAWN_DELAY_MS
const DEFAULT_FRAG_LIMIT: int = DeathmatchRules.DEFAULT_SCORE_LIMIT
const DEFAULT_TIME_LIMIT_SECONDS: int = 180

var phase: String = "idle"
var elapsed_ms: int = 0
## Declared ahead of `frag_limit`, which is a view onto it.
var rules: MatchRules = DeathmatchRules.new()
var frag_limit: int:
	get:
		return rules.score_limit
	set(value):
		rules.score_limit = value
var time_limit_ms: int = DEFAULT_TIME_LIMIT_SECONDS * 1000
var participant_ids: Array[String] = [PLAYER_ID, BOT_ID]
var scores: Dictionary = {PLAYER_ID: 0, BOT_ID: 0}
var deaths: Dictionary = {PLAYER_ID: 0, BOT_ID: 0}
var alive: Dictionary = {PLAYER_ID: true, BOT_ID: true}

## Who competes for the lead (`ScoreIsTied`, `g_main.c:1145-1239`); the host says who does not count.
var _ranked: Dictionary = {PLAYER_ID: true, BOT_ID: true}

var _winner_id: String = ""
var _end_reason: String = ""
var _overtime: bool = false
var _respawn_at_ms: Dictionary = {}
## Tells a held-out body from one with no death on the books: a rematch marks everybody dead.
var _disposition_at_death: Dictionary = {}

var _rules_score_a_team_table: bool = false

## Fed at the death ahead of the end check, as `AddScore` does (`g_combat.c:69-72`).
var _rules_keep_a_frag_table: bool = false

## `CheckExitRules` reads the cvars every frame (`g_main.c:4119`): a lowered limit must not wait for a kill.
var _limit_recheck_due: bool = false


func configure(config: Dictionary) -> String:
	for key: Variant in config:
		if key != "frag_limit" and key != "time_limit_seconds":
			return "unknown_config_key"
	var next_frag_limit: int = frag_limit
	var next_time_limit_ms: int = time_limit_ms
	if config.has("frag_limit"):
		var requested_frag_limit: Variant = config["frag_limit"]
		# The shared cvar's ceiling; the floor 0 is the source's "no limit" (`g_main.c:1981-1982`, `:2033`).
		if not requested_frag_limit is int or requested_frag_limit < 0 or requested_frag_limit > DeathmatchRules.MAX_SCORE_LIMIT:
			return "invalid_frag_limit"
		next_frag_limit = requested_frag_limit
	if config.has("time_limit_seconds"):
		var requested_seconds: Variant = config["time_limit_seconds"]
		if not requested_seconds is int or requested_seconds < 0 or requested_seconds > 1800:
			return "invalid_time_limit_seconds"
		next_time_limit_ms = requested_seconds * 1000
	frag_limit = next_frag_limit
	time_limit_ms = next_time_limit_ms
	return ""


## 0 is no limit. A limit moved past the clock, or removed, ends overtime.
func set_time_limit_ms(limit_ms: int) -> void:
	time_limit_ms = maxi(0, limit_ms)
	if _overtime and (time_limit_ms <= 0 or time_limit_ms > elapsed_ms):
		_overtime = false
	request_end_recheck()


func request_end_recheck() -> void:
	_limit_recheck_due = true


func configure_rules(candidate: MatchRules) -> String:
	if candidate == null:
		return "invalid_rules"
	if phase == "playing":
		return "match_in_progress"
	# Duel's `score_limit` counts round wins (`g_main.c:3424`): it carries over only within one gametype.
	var standing_limit: int = frag_limit
	var outgoing_gametype: int = rules.gametype()
	rules = candidate
	_rules_score_a_team_table = candidate.has_method("leader_team")
	_rules_keep_a_frag_table = candidate.has_method("apply_frag_for_death")
	if candidate.gametype() == outgoing_gametype:
		frag_limit = standing_limit
	return ""


func gametype() -> int:
	return rules.gametype()


func configure_roster(ids: Variant) -> String:
	var candidate := ParticipantRoster.new()
	var validation: String = candidate.configure_ids(ids)
	if not validation.is_empty():
		return validation
	if phase == "playing":
		return "match_in_progress"
	participant_ids = candidate.ids()
	# Setup snapshots must contain the configured identities before start as well.
	start()
	phase = "idle"
	return ""


func start() -> void:
	phase = "playing"
	elapsed_ms = 0
	scores = {}
	deaths = {}
	alive = {}
	_ranked = {}
	for actor: String in participant_ids:
		scores[actor] = 0
		deaths[actor] = 0
		alive[actor] = true
		_ranked[actor] = true
	_respawn_at_ms = {}
	_disposition_at_death = {}
	_winner_id = ""
	_end_reason = ""
	_overtime = false
	if _rules_keep_a_frag_table:
		rules.call("reset_frags")


func advance_ms(elapsed: int) -> void:
	if phase != "playing" or elapsed <= 0:
		return
	if time_limit_ms <= 0 or _overtime:
		elapsed_ms += elapsed
		return
	var target_elapsed_ms: int = elapsed_ms + elapsed
	var remaining_until_limit: int = time_limit_ms - elapsed_ms
	if remaining_until_limit > elapsed:
		elapsed_ms = target_elapsed_ms
		return
	# `maxi`: a limit lowered under the time already played (`set_time_limit_ms`) must not wind the clock back.
	elapsed_ms = maxi(elapsed_ms, time_limit_ms)
	_evaluate_time_limit()
	# A tie keeps the time past the boundary, which a dead actor's respawn delay may span.
	if _overtime:
		elapsed_ms = target_elapsed_ms


func record_death(victim: String, killer: String) -> bool:
	if phase != "playing" or not _is_actor(victim) or not alive[victim]:
		return false
	if killer != "" and not _is_actor(killer):
		return false

	# Roster indices, never ids: a mode question asked per actor per tick must not hash.
	var victim_index: int = participant_ids.find(victim)
	var killer_index: int = participant_ids.find(killer) if killer != "" else -1

	deaths[victim] = int(deaths[victim]) + 1
	alive[victim] = false
	var disposition: int = rules.death_disposition(victim_index)
	_disposition_at_death[victim] = disposition
	if disposition == MatchRules.DEATH_RESPAWN:
		_respawn_at_ms[victim] = elapsed_ms + rules.respawn_delay_ms(victim_index)
	_apply_death_score(victim_index, killer_index)
	_evaluate_after_score_change()
	return true


## A `MatchRules.DEATH_*` value, or -1 when no death of the actor's is on the books.
func death_disposition_of(actor: String) -> int:
	return int(_disposition_at_death.get(actor, -1))


func is_held_out(actor: String) -> bool:
	if not _is_actor(actor) or bool(alive[actor]):
		return false
	var disposition: int = death_disposition_of(actor)
	return disposition >= 0 and disposition != MatchRules.DEATH_RESPAWN


func held_out_ids() -> Array[String]:
	var result: Array[String] = []
	for actor: String in participant_ids:
		if is_held_out(actor):
			result.append(actor)
	return result


func release_held_out(actor: String) -> bool:
	if not is_held_out(actor):
		return false
	_disposition_at_death.erase(actor)
	_respawn_at_ms.erase(actor)
	return true


func can_respawn(actor: String) -> bool:
	# No recorded death means no wait: `restart_match` spawns everybody through this gate.
	return phase == "playing" and _is_actor(actor) and not bool(alive[actor]) and not is_held_out(actor) and time_until_respawn_ms(actor) == 0


func respawn(actor: String) -> bool:
	if not can_respawn(actor):
		return false
	alive[actor] = true
	_respawn_at_ms.erase(actor)
	_disposition_at_death.erase(actor)
	return true


## Team Deathmatch's team change: `SetTeam`'s `ClientBegin` has no `respawnTime` (`g_cmds.c:914-919`).
func respawn_now(actor: String) -> bool:
	if phase != "playing" or not _is_actor(actor) or bool(alive[actor]) or is_held_out(actor):
		return false
	_respawn_at_ms.erase(actor)
	return true


func time_until_respawn_ms(actor: String) -> int:
	if not _is_actor(actor) or bool(alive[actor]) or not _respawn_at_ms.has(actor):
		return 0
	return maxi(0, int(_respawn_at_ms[actor]) - elapsed_ms)


func may_buy(actor: String) -> bool:
	if not _is_actor(actor):
		return false
	return rules.may_buy(participant_ids.find(actor), elapsed_ms)


## Then the end check, as Duel's round settlement writes `sess.losses++` (`g_main.c:3424`).
func credit_score(actor: String, amount: int) -> bool:
	if phase != "playing" or not _is_actor(actor):
		return false
	scores[actor] = int(scores[actor]) + amount
	_evaluate_after_score_change()
	return true


## `SetTeam`'s refund before a team-switch death (`g_cmds.c:826-831`). Call it with that death:
## it skips the end check, so a player one frag short cannot win by walking away.
func refund_own_death(actor: String) -> bool:
	if phase != "playing" or not _is_actor(actor):
		return false
	# `STAT_HEALTH > 0` and `oldTeam < TEAM_SPECTATOR` (`bg_public.h:1124-1129`).
	if not bool(alive[actor]) or is_held_out(actor):
		return false
	var index: int = participant_ids.find(actor)
	if _rules_keep_a_frag_table:
		# Duel's `PERS_SCORE += 1`; `scores` holds round wins there and is not touched.
		rules.call("refund_frag", index)
		return true
	if rules.score_target_for_death(index, index) != MatchRules.SCORE_ACTOR:
		return false
	var subject: int = rules.score_subject_for_death(index, index)
	if subject < 0 or subject >= participant_ids.size():
		return false
	var amount: int = rules.score_amount_for_death(index, index)
	if amount == 0:
		return false
	scores[participant_ids[subject]] = int(scores[participant_ids[subject]]) - amount
	return true


## Mode checks at `sv_fps` 20, as in `G_RunFrame`; `END_ROUND` is handed back unapplied.
func tick_mode(alive_count: int) -> int:
	if phase != "playing":
		return MatchRules.END_NONE
	var outcome: int = rules.on_tick(elapsed_ms, alive_count)
	if _limit_recheck_due and outcome == MatchRules.END_NONE:
		_limit_recheck_due = false
		_evaluate_after_score_change()
		if phase == "finished":
			return MatchRules.END_MATCH
	if _rules_keep_a_frag_table and outcome == MatchRules.END_NONE:
		_evaluate_after_score_change()
		if phase == "finished":
			return MatchRules.END_MATCH
	if outcome == MatchRules.END_MATCH:
		_finish(_end_check_winner(rules.end_subject), rules.end_reason)
	return outcome


func spawn_class(actor: String) -> int:
	if not _is_actor(actor):
		return MatchRules.SPAWN_DEATHMATCH
	return rules.spawn_class(participant_ids.find(actor))


func get_snapshot() -> Dictionary:
	var remaining: Dictionary = {}
	for actor: String in participant_ids:
		remaining[actor] = time_until_respawn_ms(actor)
	return {
		"phase": phase,
		"gametype": rules.gametype(),
		"participant_ids": participant_ids.duplicate(),
		"scores": scores.duplicate(true),
		"deaths": deaths.duplicate(true),
		"alive": alive.duplicate(true),
		"elapsed_ms": elapsed_ms,
		"time_limit_ms": time_limit_ms,
		"frag_limit": frag_limit,
		"winner_id": _winner_id,
		"end_reason": _end_reason,
		"overtime": _overtime,
		"respawn_remaining_ms": remaining,
	}.duplicate(true)


## `AddScore`: the team half first (`g_combat.c:69-71`), as the end check right after reads it.
## A warmup suppresses both halves (`g_combat.c:61-63`).
func _apply_death_score(victim_index: int, killer_index: int) -> void:
	var warmup: int = _warmup_time_ms()
	if warmup != 0:
		return
	if _rules_score_a_team_table:
		rules.call("apply_team_score_for_death", victim_index, killer_index, warmup)
	if _rules_keep_a_frag_table:
		rules.call("apply_frag_for_death", victim_index, killer_index)
	if rules.score_target_for_death(victim_index, killer_index) != MatchRules.SCORE_ACTOR:
		return
	var subject: int = rules.score_subject_for_death(victim_index, killer_index)
	if subject < 0 or subject >= participant_ids.size():
		return
	var subject_id: String = participant_ids[subject]
	scores[subject_id] = int(scores[subject_id]) + rules.score_amount_for_death(victim_index, killer_index)


## `level.warmupTime`: a round mode answers -1 while it waits for players (`g_main.c:2508-2513`).
func _warmup_time_ms() -> int:
	if rules.has_method("warmup_time_ms"):
		return int(rules.call("warmup_time_ms"))
	return 0


func _evaluate_after_score_change() -> void:
	_push_standings()
	var leader: int = _end_check_leader()
	if rules.check_end(leader, _end_check_score(leader), elapsed_ms, false, _overtime) == MatchRules.END_MATCH:
		_finish(_end_check_winner(rules.end_subject), rules.end_reason)


func _evaluate_time_limit() -> void:
	_push_standings()
	var leader: int = _end_check_leader()
	if rules.check_end(leader, _end_check_score(leader), elapsed_ms, true, _overtime) == MatchRules.END_MATCH:
		_finish(_end_check_winner(rules.end_subject), rules.end_reason)
		return
	# CheckExitRules does not exit on a tie at the limit: overtime until somebody leads.
	_overtime = true


## The round wins a kill-tally mode ranks against (`SortRanks`, `g_main.c:1208-1239`).
func _push_standings() -> void:
	if not _rules_keep_a_frag_table:
		return
	var round_wins := PackedInt32Array()
	round_wins.resize(participant_ids.size())
	for index: int in participant_ids.size():
		round_wins[index] = int(scores.get(participant_ids[index], 0))
	rules.call("note_round_wins", round_wins)


func is_ranked(actor: String) -> bool:
	return bool(_ranked.get(actor, false))


func set_ranked(actor: String, ranked: bool) -> bool:
	if not _is_actor(actor):
		return false
	_ranked[actor] = ranked
	return true


## -1 when the lead is shared or nobody is ranked (`ScoreIsTied`).
func _unique_leader_index() -> int:
	var leader: int = -1
	var leader_score: int = 0
	var tied: bool = false
	for index: int in participant_ids.size():
		if not bool(_ranked.get(participant_ids[index], true)):
			continue
		var actor_score: int = int(scores[participant_ids[index]])
		if leader < 0 or actor_score > leader_score:
			leader = index
			leader_score = actor_score
			tied = false
		elif actor_score == leader_score:
			tied = true
	return -1 if tied else leader


## A team mode's end check reads the team table: a team index is not a roster index.
func _end_check_leader() -> int:
	if _rules_score_a_team_table:
		return int(rules.call("leader_team"))
	return _unique_leader_index()


func _end_check_score(index: int) -> int:
	if _rules_score_a_team_table:
		return int(rules.call("team_score_for", index))
	return _score_at(index)


func _end_check_winner(subject: int) -> String:
	if _rules_score_a_team_table:
		return str(rules.call("team_name_for", subject))
	return _id_at(subject)


func _score_at(index: int) -> int:
	if index < 0 or index >= participant_ids.size():
		return 0
	return int(scores[participant_ids[index]])


func _id_at(index: int) -> String:
	if index < 0 or index >= participant_ids.size():
		return ""
	return participant_ids[index]


func _finish(winner: String, reason: String) -> void:
	if phase == "finished":
		return
	phase = "finished"
	_winner_id = winner
	_end_reason = reason


func _is_actor(actor: String) -> bool:
	return participant_ids.has(actor)
