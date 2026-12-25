# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_combat.c AddScore
# (:56-73) and its `== GT_TEAM` team branch (:70-71), AddScoreRTPTeam (:76-84),
# player_die's three score calls (:731-744) and its world-death call (:780-782),
# the death respawn clock (:944); code/game/g_main.c CheckExitRules' sudden-death
# return (:1919-1922), its timelimit block with the `>= GT_RTP` warmup clause and
# the Joe Kari 15 second rule (:1927-1939), the two-client guard (:1941-1943), the
# individual/team fraglimit block it gates away from this mode (:1981-2015) and the
# scorelimit block (:2033-2060); CheckRound (:2494-2695), its waiting-for-players
# test (:2506-2515), its round-over test (:2531-2532), its winner selection
# (:2538-2555) and its `AddScoreRTPTeam(winner, 1)` (:2562); CalculateRanks'
# numPlayingClients (:1266, :1284-1292); the cvar registrations (:244, :248, :259,
# :364); code/game/g_client.c ClientSpawn's `>= GT_RTP` SelectCTFSpawnPoint branch
# (:2058-2070); code/game/g_active.c G_TouchStartpoint's buy zone (:444-523,
# :448, :497, :520) and the dead-to-team-spectator promotion (:1793-1801,
# :1811-1817); code/game/g_cmds.c Cmd_BuyItem_f's two `>= GT_RTP` gates
# (:2548-2558); code/game/bg_public.h BUY_TIME (:124), SF_CANBUY (:416),
# gametype_t (:199-222) and team_t (:1122-1133).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/modes/match_rules.gd"
## Round Teamplay: a kill moves no team total; only a won round does (`g_main.c:2562`).

const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
const DeathmatchRules = preload("res://scripts/domain/modes/deathmatch_rules.gd")

## `BUY_TIME` (`bg_public.h:124`), from the round start (`g_cmds.c:2554`).
const BUY_TIME_MS := 60000

## `AddScoreRTPTeam(winner, 1)` (`g_main.c:2562`).
const ROUND_WIN_SCORE := 1

## Joe Kari's grace window (`g_main.c:1932`).
const TIME_LIMIT_ROUND_GRACE_MS := 15000

## `scorelimit`'s registration default (`g_main.c:248`): ten rounds, not ten frags.
const DEFAULT_SCORE_LIMIT := 10

## Port-local: `g_scorelimit` is unbounded; 0 is the source's "no limit" (`g_main.c:2033`).
const MAX_SCORE_LIMIT := DeathmatchRules.MAX_SCORE_LIMIT

## Port-local: the source also takes 0 and negatives (`g_main.c:2255-2262`); the schema
## refuses them, `configure_round` does not.
const MIN_ROUND_TIME_MINUTES := 0.5
const MAX_ROUND_TIME_MINUTES := 60.0

var team_state: TeamState = null

var round_state: RoundState = null

## `level.numPlayingClients` (`g_main.c:1266`); it gates the score limit (`:1941-1943`), so
## call [method refresh_playing_client_count] on every roster or team change.
var playing_client_count: int = 0

## The last [method on_tick]'s `RoundState.EV_*` mask, which `END_*` cannot carry: the session
## respawns on `EV_ROUND_SETUP` and toggles warmup on `EV_WAITING_FOR_PLAYERS`/`EV_PLAYERS_READY`.
var last_events: int = RoundState.EV_NONE

## Not a parameter, so Round Teamplay cannot be configured with Bank Robbery's lifecycle.
var _gametype: int = Gametype.GT_RTP

## `SF_CANBUY` (`bg_public.h:416`), outside by default (`g_active.c:497`).
var _in_buy_zone := PackedByteArray()


func _init() -> void:
	score_limit = DEFAULT_SCORE_LIMIT
	team_state = TeamState.new()
	round_state = RoundState.new()


## Use this, not `team_state.resize`: a buy-zone table left short refuses purchases.
func resize_roster(count: int) -> void:
	team_state.resize(count)
	var wanted: int = maxi(count, 0)
	var previous: int = _in_buy_zone.size()
	_in_buy_zone.resize(wanted)
	for index: int in range(previous, wanted):
		_in_buy_zone[index] = 0


## `sg_rtppoints` (`g_main.c:365`), `g_roundtime` (`:364`), `g_roundNoMoveTime` (`:259`).
func configure_round(rtp_points: int = RoundState.MIN_RTP_POINTS, round_time_minutes: float = RoundState.DEFAULT_ROUND_TIME_MINUTES, no_move_seconds: float = RoundState.DEFAULT_NO_MOVE_SECONDS) -> void:
	round_state.configure(_gametype, rtp_points, round_time_minutes, no_move_seconds)


func gametype() -> int:
	return _gametype


## Team branch is `== GT_TEAM` (`g_combat.c:70`); `SCORE_TEAM` would drop `PERS_SCORE`.
func score_target_for_death(_victim: int, _killer: int) -> int:
	return SCORE_ACTOR


## `g_combat.c:727-744`, `:780-782`: the killer for a kill or a teamkill, else the victim.
func score_subject_for_death(victim: int, killer: int) -> int:
	if killer >= 0 and killer != victim:
		return killer
	return victim


## +1 a kill (`g_combat.c:743`); -1 a suicide (`:734`), world death (`:781`) or teamkill (`:739`).
func score_amount_for_death(victim: int, killer: int) -> int:
	if killer < 0 or killer == victim:
		return -1
	if is_teamkill(victim, killer):
		return -1
	return 1


## `OnSameTeam` (`g_combat.c:735`, `g_team.c:202-206`) by session team: a player promoted to
## `TEAM_RED_SPECTATOR` (`g_active.c:1796-1799`) is nobody's team-mate.
func is_teamkill(victim: int, killer: int) -> bool:
	if killer < 0 or killer == victim:
		return false
	return team_state.on_same_team(victim, killer, _gametype)


## Must exist and do nothing: `match_state` calls it on every death (`g_combat.c:70`).
func apply_team_score_for_death(_victim: int, _killer: int, _warmup_time_ms: int) -> int:
	return 0


## `g_active.c:1793-1801`, `:1811-1817`; `EV_ROUND_SETUP` releases the body.
func death_disposition(_victim: int) -> int:
	return DEATH_TEAM_SPECTATE


## Not a respawn: the earliest a corpse may leave its team (`g_active.c:1779`).
func respawn_delay_ms(_victim: int) -> int:
	return RoundState.DEATH_RESPAWN_DELAY_MS


## `g_client.c:2058-2070`; the class each side gets rotates per round.
func spawn_class(_actor: int) -> int:
	return SPAWN_TEAM


## `g_cmds.c:2548-2558`; the source's strict `>` lets exactly 60000 ms buy.
func may_buy(actor: int, elapsed_ms: int) -> bool:
	if not is_in_buy_zone(actor):
		return false
	return elapsed_ms - round_state.round_start_ms() <= BUY_TIME_MS


func is_in_buy_zone(index: int) -> bool:
	if index < 0 or index >= _in_buy_zone.size():
		return false
	return _in_buy_zone[index] != 0


## From the ±300 unit box around the own side's spawn (`g_active.c:448`, `:504-520`).
func set_in_buy_zone(index: int, inside: bool) -> bool:
	if index < 0 or index >= _in_buy_zone.size():
		return false
	_in_buy_zone[index] = 1 if inside else 0
	return true


## `g_active.c:497`: clear, then the sweep re-grants.
func clear_buy_zones() -> void:
	for index: int in _in_buy_zone.size():
		_in_buy_zone[index] = 0


## Only `TEAM_SPECTATOR` is excluded (`g_main.c:1284-1292`). O(roster): not per tick.
func refresh_playing_client_count() -> int:
	var total: int = 0
	var count: int = team_state.size()
	for index: int in count:
		if not team_state.is_eligible(index):
			continue
		if TeamState.is_real_spectator(team_state.team_of(index)):
			continue
		total += 1
	playing_client_count = total
	return total


## `ScoreIsTied` (`g_main.c:1866-1881`) with its two-player guard (`:1869-1871`).
func score_is_tied() -> bool:
	if playing_client_count < 2:
		return false
	return team_state.scores_are_tied()


## Built on [method score_is_tied] so the one-player guard cannot be skipped.
func leader_team() -> int:
	if score_is_tied():
		return TeamState.TEAM_NONE
	var red: int = team_state.red_score()
	var blue: int = team_state.blue_score()
	if red > blue:
		return TeamState.TEAM_RED
	if blue > red:
		return TeamState.TEAM_BLUE
	return TeamState.TEAM_NONE


func team_score_for(team: int) -> int:
	if not TeamState.is_side(team):
		return 0
	return team_state.team_score(team)


## A team index, not a roster slot (`g_main.c:2039-2040`, `:2051-2052`).
func team_name_for(team: int) -> String:
	if not TeamState.is_side(team):
		return ""
	return team_state.name_for(team)


## Joe Kari's clause (`g_main.c:1930-1932`). With no round clock the end is 0, so the limit
## is never deferred; special-casing `NO_ROUND_CLOCK` would defer it forever.
func time_limit_may_fire(elapsed_ms: int) -> bool:
	if elapsed_ms < round_state.round_start_ms() + TIME_LIMIT_ROUND_GRACE_MS:
		return true
	return elapsed_ms > round_state.round_end_ms()


## `g_main.c:2033-2060`, guards `:1941`, `:1919`; red is tested first (`:2035`, `:2047`).
func score_limit_winner() -> int:
	if score_limit <= 0:
		return TeamState.TEAM_NONE
	if playing_client_count < 2:
		return TeamState.TEAM_NONE
	if score_is_tied():
		return TeamState.TEAM_NONE
	if team_state.red_score() >= score_limit:
		return TeamState.TEAM_RED
	if team_state.blue_score() >= score_limit:
		return TeamState.TEAM_BLUE
	return TeamState.TEAM_NONE


## No fraglimit (`g_main.c:1981-1982`); clock exits wait for [method time_limit_may_fire].
func check_end(leader: int, _leader_score: int, elapsed_ms: int, at_time_limit: bool, overtime: bool) -> int:
	end_subject = -1
	end_reason = ""
	if overtime or at_time_limit:
		# :1919-1922. A tie ends nothing; the caller's `leader` is ScoreIsTied.
		if not TeamState.is_side(leader):
			return END_NONE
		if not time_limit_may_fire(elapsed_ms):
			return END_NONE
		end_subject = leader
		end_reason = "overtime" if overtime else "time_limit"
		return END_MATCH
	var winner: int = score_limit_winner()
	if winner == TeamState.TEAM_NONE:
		return END_NONE
	end_subject = winner
	# LogExit("Scorelimit hit."), g_main.c:2043 and :2055.
	end_reason = "score_limit"
	return END_MATCH


## `CheckRound` (`g_main.c:2494-2695`): the only caller of `evaluate`, only writer of the table.
func on_tick(elapsed_ms: int, _alive_count: int) -> int:
	end_subject = -1
	end_reason = ""
	last_events = round_state.evaluate(
		elapsed_ms,
		team_state.team_count(TeamState.TEAM_RED),
		team_state.team_count(TeamState.TEAM_BLUE),
		team_state.team_count(TeamState.TEAM_RED_SPECTATOR),
		team_state.team_count(TeamState.TEAM_BLUE_SPECTATOR))
	if (last_events & RoundState.EV_ROUND_WON) == 0:
		return END_NONE
	var winner: int = round_state.winner_side()
	if not TeamState.is_side(winner):
		# A tie: :2558's `if (!tied)` is not entered and nobody is paid.
		return END_ROUND
	team_state.add_team_score(winner, ROUND_WIN_SCORE)
	# AddScoreRTPTeam ends in CalculateRanks() (g_combat.c:83), before the limit test.
	refresh_playing_client_count()
	var champion: int = score_limit_winner()
	if champion == TeamState.TEAM_NONE:
		return END_ROUND
	end_subject = champion
	end_reason = "score_limit"
	return END_MATCH


## For a suite; a live match uses [method open_lead_in] and waits for `EV_ROUND_SETUP`.
func begin_round(now_ms: int) -> void:
	round_state.begin_round(now_ms)


## `g_main.c:2506-2514`; at every match start, after every player is on their team spectators.
func open_lead_in() -> void:
	round_state.begin_lead_in()


## `g_round` (`g_main.c:2313`).
func round_index() -> int:
	return round_state.round_index()


func round_start_ms() -> int:
	return round_state.round_start_ms()


func round_end_ms() -> int:
	return round_state.round_end_ms()


func next_round_start_ms() -> int:
	return round_state.next_round_start_ms()


func is_waiting_for_players() -> bool:
	return round_state.is_waiting_for_players()


## `level.warmupTime` (`g_combat.c:61-63`); `g_doWarmup` is off (`g_main.c:2502-2503`) and the
## lead-in is not warmup (`:2688`).
func warmup_time_ms() -> int:
	return -1 if round_state.is_waiting_for_players() else 0


## `is_playing_team_member` is `sessionTeam < TEAM_SPECTATOR` (`g_active.c:1593-1604`).
func is_frozen(now_ms: int, is_playing_team_member: bool, dont_telefrag: bool = false) -> bool:
	return round_state.is_frozen(now_ms, is_playing_team_member, dont_telefrag)


func countdown_now(now_ms: int) -> int:
	return round_state.countdown_now(now_ms)


func terminal_now(now_ms: int) -> int:
	return round_state.terminal_now(now_ms)


func red_spawn_class() -> String:
	return round_state.red_spawn_class()


func blue_spawn_class() -> String:
	return round_state.blue_spawn_class()


## The buy-zone class (`g_active.c:467-471`); Bank Robbery overrides it (`:472-475`).
func spawn_class_for_side(side: int) -> String:
	if side == TeamState.TEAM_RED:
		return red_spawn_class()
	if side == TeamState.TEAM_BLUE:
		return blue_spawn_class()
	return ""


func winner_side() -> int:
	return round_state.winner_side()


func was_tied() -> bool:
	return round_state.was_tied()


## Defaults from `g_main.c:248`, `:364`, `:244`; no `frag_limit` (`:1981-1982`).
func config_schema() -> Dictionary:
	return {
		"score_limit": {"type": TYPE_INT, "min": 0, "max": MAX_SCORE_LIMIT, "default": DEFAULT_SCORE_LIMIT, "error": "invalid_score_limit"},
		"round_time_minutes": {"type": TYPE_FLOAT, "min": MIN_ROUND_TIME_MINUTES, "max": MAX_ROUND_TIME_MINUTES, "default": RoundState.DEFAULT_ROUND_TIME_MINUTES, "error": "invalid_round_time_minutes"},
		"time_limit_seconds": {"type": TYPE_INT, "min": 0, "max": 1800, "default": 0, "error": "invalid_time_limit_seconds"},
	}
