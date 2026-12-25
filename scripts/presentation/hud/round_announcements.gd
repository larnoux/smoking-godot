# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_main.c:2343-2358 (BankRobbed), :2424-2485 (Countdown),
# :2494-2630 (CheckRound), code/cgame/cg_newdraw.c:505-530 (CG_DrawRoundtime),
# :691-706 (the Bank Robbery role line), cg_draw.c:3427-3435 (Waiting for players).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends RefCounted
## Derive team round and robbery messages from the replica so both hosts agree.
## The HUD retains only the last centre print key.

const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")

## `g_main.c:2470`. The next two have a trailing newline in the source (`:2455`, `:2458`) that
## shifts them half a character left; that is not reproduced.
const TEXT_FIGHT: String = "FIGHT!"
const TEXT_ROB_THE_BANK: String = "Rob the Bank!"
const TEXT_DEFEND_THE_BANK: String = "Defend the Bank!"
## `g_main.c:2620-2624`: a tie with the clock run out, and a tie without.
const TEXT_TIME_OUT: String = "Time Out"
const TEXT_ROUND_TIED: String = "Round was tied!"
## `cg_newdraw.c:701-704`.
const TEXT_GET_THE_MONEYBAG: String = "Get the Moneybag!"
const TEXT_DEFEND_THE_MONEYBAG: String = "Defend the Moneybag!"
## `cg_draw.c:3427`.
const TEXT_WAITING_FOR_PLAYERS: String = "Waiting for players"
## A port invention: the original has no tickets.
const TEXT_TICKETS_NO_LIMIT: String = "Tickets: no limit"

## `Countdown(i_sNextCount, 1000)`.
const COUNTDOWN_STEP_MS: int = RoundState.COUNTDOWN_STEP_MS


## The two modes `CheckRound` serves; Duel's schedule is `match_hud_text.duel_center_print`.
static func is_round_mode(gametype: int) -> bool:
	return gametype == Gametype.GT_RTP or gametype == Gametype.GT_BR


## A team spectator counts as their side (`sessionTeam - 3`, `g_active.c:569`); a real
## spectator as no side.
static func playing_side_of(team: int) -> int:
	if TeamState.is_side(team):
		return team
	if TeamState.is_team_spectator(team):
		return TeamState.side_of_spectator(team)
	return TeamState.TEAM_NONE


## The setup-time robbing side (`PERS_ROBBER`'s), not the live one the verdict rotates.
static func role_robber_side(replica: MatchReplica) -> int:
	var side: int = int(replica.robber_side)
	return side if TeamState.is_side(side) else TeamState.TEAM_NONE


## `{text, age_ms, at_ms, key}` of the latest print whose instant has passed at `now_ms`
## (match-elapsed). A new `key` is when the original bangs (`cg_draw.c:2511`). The network does
## not carry `g_redteam` / `g_blueteam` (`g_main.c:347-348`).
static func center_print(replica: MatchReplica, viewer_side: int, now_ms: int,
		red_name: String = TeamState.DEFAULT_RED_TEAM_NAME,
		blue_name: String = TeamState.DEFAULT_BLUE_TEAM_NAME) -> Dictionary:
	var none: Dictionary = {"text": "", "age_ms": 0, "at_ms": -1, "key": ""}
	var gametype: int = int(replica.gametype)
	# Round 0 is no round yet, and `CheckRound` returns before `Countdown` while a side is
	# empty (`g_main.c:2505-2515`), so a waiting server says nothing.
	if not is_round_mode(gametype) or int(replica.round_index) < 1 or bool(replica.round_waiting):
		return none
	var start: int = int(replica.round_start_ms)
	var schedule: Array[Array] = []
	for step: int in 3:
		schedule.append([start + step * COUNTDOWN_STEP_MS, str(RoundState.countdown_at(step * COUNTDOWN_STEP_MS))])
	schedule.append([start + RoundState.COUNTDOWN_OFFSET_MS, _zero_mark_text(replica, viewer_side)])
	# A verdict left over from the last round is older than this round's "3", so it loses.
	if int(replica.verdict_event) != MatchReplica.VERDICT_NONE:
		schedule.append([int(replica.verdict_ms), verdict_text(replica, red_name, blue_name)])
	var best_at: int = -1
	var best_text: String = ""
	for entry: Array in schedule:
		var at: int = int(entry[0])
		var text: String = str(entry[1])
		if text.is_empty() or now_ms < at or at < best_at:
			continue
		best_at = at
		best_text = text
	if best_text.is_empty():
		return none
	return {
		"text": best_text,
		"age_ms": now_ms - best_at,
		"at_ms": best_at,
		"key": "%d|%d|%s" % [int(replica.round_index), best_at, best_text],
	}


## The zero mark's words for one viewer (`g_main.c:2445-2473`).
static func _zero_mark_text(replica: MatchReplica, viewer_side: int) -> String:
	var gametype: int = int(replica.gametype)
	match RoundState.terminal_at(RoundState.COUNTDOWN_OFFSET_MS, gametype):
		RoundState.TERMINAL_FIGHT:
			return TEXT_FIGHT
		RoundState.TERMINAL_PER_CLIENT:
			var robber: int = role_robber_side(replica)
			# Unknown roles: `br_terminal_for_side` would call every viewer on side 0 a robber.
			if not TeamState.is_side(robber):
				return ""
			match RoundState.br_terminal_for_side(viewer_side, robber, TeamState.opposing_side(robber)):
				RoundState.BR_MESSAGE_ROB_THE_BANK:
					return TEXT_ROB_THE_BANK
				RoundState.BR_MESSAGE_DEFEND_THE_BANK:
					return TEXT_DEFEND_THE_BANK
	return ""


## `g_main.c:2343-2358`, `:2564-2630`. "" when the replica cannot say it truthfully: no text is
## better than the wrong team's.
static func verdict_text(replica: MatchReplica, red_name: String = TeamState.DEFAULT_RED_TEAM_NAME,
		blue_name: String = TeamState.DEFAULT_BLUE_TEAM_NAME) -> String:
	var side: int = int(replica.verdict_side)
	var team_name: String = red_name if side == TeamState.TEAM_RED else blue_name
	match int(replica.verdict_event):
		MatchReplica.VERDICT_ROBBED:
			if not TeamState.is_side(side):
				return ""
			return "%s robbed the bank." % team_name
		MatchReplica.VERDICT_DECIDED:
			if not TeamState.is_side(side):
				return TEXT_TIME_OUT if bool(replica.verdict_timeout) else TEXT_ROUND_TIED
			if int(replica.gametype) == Gametype.GT_BR:
				# `if(g_defendteam != winner)` (`:2564`), read before the roles rotate.
				var robber: int = role_robber_side(replica)
				if not TeamState.is_side(robber):
					return ""
				if side == TeamState.opposing_side(robber):
					return "%s defended the bank." % team_name
			return "%s won." % team_name
	return ""


## `PERS_ROBBER`'s line (`cg_newdraw.c:691-706`), against the setup-time robbing side.
## Deliberate deviation: a viewer on no side gets no line, where the original draws "Defend
## the Moneybag!".
static func role_line(replica: MatchReplica, viewer_team: int) -> String:
	if int(replica.gametype) != Gametype.GT_BR:
		return ""
	var side: int = playing_side_of(viewer_team)
	var robber: int = role_robber_side(replica)
	if not TeamState.is_side(side) or not TeamState.is_side(robber):
		return ""
	return TEXT_GET_THE_MONEYBAG if side == robber else TEXT_DEFEND_THE_MONEYBAG


## The Bank Robbery wave variant's ticket line, a port invention: the original has no tickets.
## Nothing before round one or while waiting: the pools are filled at a round's setup.
static func tickets_line(replica: MatchReplica, viewer_team: int) -> String:
	if int(replica.gametype) != Gametype.GT_BR or str(replica.br_respawns) != WaveRespawns.RESPAWNS_WAVES:
		return ""
	if int(replica.round_index) < 1 or bool(replica.round_waiting):
		return ""
	var red: int = int(replica.tickets_red)
	var blue: int = int(replica.tickets_blue)
	if red < 0 or blue < 0:
		return TEXT_TICKETS_NO_LIMIT
	var side: int = playing_side_of(viewer_team)
	if side == TeamState.TEAM_RED:
		return "Tickets: %d yours, %d theirs" % [red, blue]
	if side == TeamState.TEAM_BLUE:
		return "Tickets: %d yours, %d theirs" % [blue, red]
	return "Tickets: red %d, blue %d" % [red, blue]


## The wave variant's "Next wave in N s", a port invention. "" while `next_wave_ms` is -1
## (before round one, waiting for players, after the verdict).
static func wave_text(replica: MatchReplica, now_ms: int) -> String:
	if int(replica.gametype) != Gametype.GT_BR or str(replica.br_respawns) != WaveRespawns.RESPAWNS_WAVES:
		return ""
	var next_ms: int = int(replica.next_wave_ms)
	if next_ms < 0:
		return ""
	return "Next wave in %d s" % maxi(0, ceili((next_ms - now_ms) / 1000.0))


## `CG_DrawRoundtime` (`cg_newdraw.c:505-530`), `"%i:%i%i"`, clamped at zero; nothing for
## `g_roundtime 0`. It keeps counting through the gap until the next round sets it.
static func round_clock_text(replica: MatchReplica, now_ms: int) -> String:
	if not is_round_mode(int(replica.gametype)) or int(replica.round_index) < 1 or int(replica.round_end_ms) <= 0:
		return ""
	var seconds: int = maxi(0, int(replica.round_end_ms) - now_ms) / 1000
	var minutes: int = seconds / 60
	seconds -= minutes * 60
	return "%d:%d%d" % [minutes, seconds / 10, seconds % 10]


## `CG_DrawWarmup`'s `cg.warmup < 0` branch.
static func waiting_text(replica: MatchReplica) -> String:
	if is_round_mode(int(replica.gametype)) and bool(replica.round_waiting):
		return TEXT_WAITING_FOR_PLAYERS
	return ""
