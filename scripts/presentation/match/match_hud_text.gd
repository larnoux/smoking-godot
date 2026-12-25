# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# game/g_main.c:2425-2486, 3100-3443 (duel prints); game/g_cmds.c:740-760, 1102-1105 (team refusals);
# cgame/cg_newdraw.c:1306-1335 (CG_GameTypeString); cgame/cg_event.c:243-455 (CG_Obituary).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The words the match HUD prints, as pure functions of what it has read.

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const DuelIntro = preload("res://scripts/domain/modes/duel_intro.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
## Read from the scheduler rather than copied, so two clocks cannot drift.
const DuelSchedule = preload("res://scripts/domain/modes/duel_schedule.gd")

## A port invention: the original has no waves and no tickets.
const TEXT_WAVE_WAITING: String = "Back with your side at the next wave."
const TEXT_NO_TICKETS_LEFT: String = "Your side has no tickets left this round."
## Mirrors DeathRecord.CAUSE_SUICIDE and CAUSE_FALL.
const CAUSE_SUICIDE: int = 5
const CAUSE_FALL: int = 4
const SCORE_COLUMNS: PackedStringArray = ["Participant", "Score", "Deaths"]

## `CG_GameTypeString` (`cg_newdraw.c:1322-1332`) under SMOKINGUNS.
const GAMETYPE_TITLES: Dictionary = {
	Gametype.GT_FFA: "Deathmatch",
	Gametype.GT_TEAM: "Team Deathmatch",
	Gametype.GT_DUEL: "Duel",
	Gametype.GT_RTP: "Round Teamplay",
	Gametype.GT_BR: "Bank Robbery",
}

## `Countdown(du_introend, 1000)` (`g_main.c:3310`); `duel_intro.gd` owns where the boundaries fall.
const COUNTDOWN_STEP_MS: int = 1000

## `Countdown`'s Duel branch (`g_main.c:2462-2464`), not the round-teamplay branch's "FIGHT!".
const COUNTDOWN_DRAW_TEXT: String = "DRAW!"


## `reason` is a `match_session.TAKE_OVER_*` token.
static func take_over_refusal_text(reason: String) -> String:
	match reason:
		"paused":
			return "Cannot take over while the match is paused."
		"not_dead_this_round":
			return "You can take over a bot after you die this round."
		"target_dead":
			return "That bot is down."
		"other_side":
			return "You can only take over a bot of your own side."
		"already_driven":
			return "Somebody is playing that bot already."
		"already_driving":
			return "You are playing a bot already."
		"round_over":
			return "The round is not in play."
		"not_a_bot":
			return "You can only take over a bot."
		"not_round_mode":
			return "Taking over a bot is for Round Teamplay and Bank Robbery."
	return "Could not take over."


## The player's own side shown disabled is a port deviation: the original drops that request without a word
## (`g_cmds.c:1122-1124`). Names are the defaults: `g_redteam`/`g_blueteam` are not on the wire.
static func team_switch_rows_for(match_now: MatchReplica, slot: int, wait_ms: int) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	if match_now == null or slot < 0 or not Gametype.is_team_gametype(int(match_now.gametype)):
		return rows
	var team: int = int(match_now.teams.get(slot, TeamState.TEAM_FREE))
	var watching: bool = int(match_now.spectating.get(slot, 0)) != 0
	var own_side: int = TeamState.TEAM_NONE
	if TeamState.is_team_spectator(team):
		own_side = TeamState.side_of_spectator(team)
	elif TeamState.is_side(team) and not watching:
		own_side = team
	var suffix: String = "" if wait_ms <= 0 else " (%d s)" % ceili(float(wait_ms) / 1000.0)
	for side: int in [TeamState.TEAM_RED, TeamState.TEAM_BLUE]:
		var red: bool = side == TeamState.TEAM_RED
		var side_name: String = TeamState.DEFAULT_RED_TEAM_NAME if red else TeamState.DEFAULT_BLUE_TEAM_NAME
		var node_name: String = "TeamRedButton" if red else "TeamBlueButton"
		if side == own_side:
			rows.append({"team": "red" if red else "blue", "side": side, "text": "%s (your team)" % side_name,
					"enabled": false, "wait_ms": 0, "node": node_name, "own": true})
			continue
		rows.append({
			"team": "red" if red else "blue", "side": side,
			"text": "Join %s%s" % [side_name, suffix],
			"enabled": wait_ms <= 0, "wait_ms": wait_ms, "node": node_name, "own": false})
	rows.append({"team": "auto", "side": TeamState.TEAM_FREE, "text": "Auto team" + suffix,
			"enabled": wait_ms <= 0, "wait_ms": wait_ms, "node": "TeamAutoButton", "own": false})
	return rows


## What `Cmd_Team_f` prints to the asker (`g_cmds.c:1102-1105`), or the port's own line where it drops silently.
static func team_switch_refusal_text(reason: String, asked: String) -> String:
	match reason:
		"too_soon":
			return "May not switch teams more than once per 5 seconds."
		"same_side":
			return "You are already on the smaller team." if asked == "auto" else "You are already on that team."
		"paused":
			return "Teams cannot be changed while the match is paused."
		"full":
			# No 1.1 line: 1.1 has no admin seats, only the balance rule below.
			return "That team has no free seat."
		"unbalanced":
			# `g_cmds.c:745-747`, `:755-757`, with the default name of the side they asked for.
			match asked:
				"red":
					return "%s has too many players." % TeamState.DEFAULT_RED_TEAM_NAME
				"blue":
					return "%s has too many players." % TeamState.DEFAULT_BLUE_TEAM_NAME
			return "That team has too many players."
	return "Could not change team."


## CG_GetKillerText (cg_event.c 440-455): a death by the world or by their own hand prints nothing.
static func killer_text(event: Dictionary, victim_id: String, name_of: Callable) -> String:
	var killer: String = str(event.get("killer_id", event.get("actor_id", "")))
	var cause: Variant = event.get("cause")
	if killer.is_empty() or killer == victim_id or (cause is int and int(cause) == CAUSE_SUICIDE):
		return ""
	return "Killed by %s" % str(name_of.call(killer))


## The console obituary for a fall (cg_event.c:290-299, MOD_FALLING); the port has no console. No kill-feed row.
static func obituary_notice(event: Dictionary) -> String:
	var killer: String = str(event.get("killer_id", event.get("actor_id", "")))
	var cause: Variant = event.get("cause")
	if killer.is_empty() and cause is int and int(cause) == CAUSE_FALL:
		return "fell to his death"
	return ""


## `running_ms`: the time since the cached match was read, while it runs.
static func clock_text(match_now: MatchReplica, running_ms: int) -> String:
	if match_now == null:
		return ""
	if match_now.overtime:
		return "OVERTIME"
	var elapsed: int = maxi(0, match_now.elapsed_ms + running_ms)
	return "%d:%02d" % [elapsed / 60000, (elapsed / 1000) % 60]


## The two clocks of `g_active.c:1779-1817`.
static func round_out_text() -> String:
	return "Out until the next round.\nA press moves you to spectate after %d seconds,\nand you go there on your own after %d." % [
		RoundState.DEATH_RESPAWN_DELAY_MS / 1000, RoundState.TEAM_EXIT_AFTER_DEATH_MS / 1000]


static func gametype_title(gametype: int) -> String:
	return str(GAMETYPE_TITLES.get(gametype, "")).to_upper()


## The rows the HUD draws as a table, as text its hosts and suites read back.
static func roster_scores(match_now: MatchReplica, roster: Array[String], name_of: Callable) -> String:
	var rows: PackedStringArray = PackedStringArray(["PARTICIPANT       SCORE / DEATHS"])
	for row: Dictionary in roster_score_rows(match_now, roster, name_of):
		rows.append("%s       %d / %d" % [str(row["name"]), int(row["score"]), int(row["deaths"])])
	return "\n".join(rows)


static func roster_score_rows(match_now: MatchReplica, roster: Array[String], name_of: Callable) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	if match_now == null:
		return rows
	for slot: int in roster.size():
		if not match_now.scores.has(slot):
			continue
		rows.append({"slot": slot, "name": str(name_of.call(roster[slot])),
			"score": int(match_now.scores[slot]), "deaths": int(match_now.deaths.get(slot, 0))})
	return rows


## `Du_PrintVSMessage`'s `switch(numplayers)` (`g_main.c:3125-3138`). Its `default:` sends no `cp`.
static func duel_vs_text(names: PackedStringArray) -> String:
	match names.size():
		2:
			return "%s vs %s" % [names[0], names[1]]
		3:
			return "%s vs %s vs %s" % [names[0], names[1], names[2]]
		4:
			return "%s & %s vs %s & %s" % [names[0], names[1], names[2], names[3]]
	return ""


## An empty print leaves the previous one to finish its fade: the original never sends an empty `cp`.
## A negative `round_elapsed_ms` means no wave is running.
static func duel_center_print(round_elapsed_ms: int, arena_name: String, vs_text: String) -> Dictionary:
	if round_elapsed_ms < 0:
		return {"text": "", "age_ms": 0}
	var schedule: Array[Array] = [[0, arena_name], [DuelSchedule.DU_VS_MESSAGE_MS, vs_text]]
	for step: int in 4:
		var at: int = DuelIntro.INTRO_END_MS - (3 - step) * COUNTDOWN_STEP_MS
		schedule.append([at, _countdown_text(DuelIntro.countdown_number(at))])
	for index: int in range(schedule.size() - 1, -1, -1):
		var at: int = int(schedule[index][0])
		var text: String = str(schedule[index][1])
		if text.is_empty() or round_elapsed_ms < at:
			continue
		return {"text": text, "age_ms": round_elapsed_ms - at}
	return {"text": "", "age_ms": 0}


static func _countdown_text(countdown_number: int) -> String:
	if countdown_number == DuelIntro.COUNTDOWN_DRAW:
		return COUNTDOWN_DRAW_TEXT
	return str(countdown_number) if countdown_number != DuelIntro.COUNTDOWN_NONE else ""


## `g_main.c:3349-3352`, `:3378-3380`, `:3419-3428`. `winner_name` is `netname`.
static func duel_result_text(kind: int, winner_name: String) -> String:
	match kind:
		MatchReplica.DUEL_PRINT_SESSION_WON:
			return "%s won the Duel!" % winner_name
		MatchReplica.DUEL_PRINT_SESSION_TIED:
			return "Duel was tied!"
		MatchReplica.DUEL_PRINT_ROUND_WON:
			return "%s WON THE ROUND!" % winner_name
		MatchReplica.DUEL_PRINT_ROUND_TIED:
			return "ROUND WAS TIED!"
	return ""


## `frag_limit` and `score_limit` are both the mode's own limit (`g_main.c:1949-2008`, `:2043`, `:2055`);
## `duel_limit` is `LogExit("Duellimit hit.")` (`g_main.c:1972`).
const RESULTS_REASON_TEXT: Dictionary = {
	"time_limit": "Time limit reached",
	"frag_limit": "Score limit reached",
	"score_limit": "Score limit reached",
	"duel_limit": "Duel limit reached",
	"overtime": "Overtime decided",
}

## Not a limit, because a finish with no recorded reason must not read as the clock running out.
const RESULTS_REASON_UNKNOWN: String = "Match over"


static func results_reason_text(reason: String) -> String:
	return str(RESULTS_REASON_TEXT.get(reason, RESULTS_REASON_UNKNOWN))


static func free_for_all_result_title(won: bool, winner_id: String, name_of: Callable) -> String:
	return "YOU WON" if won else "%s WINS" % str(name_of.call(winner_id))


static func results_mode_text(gametype: int) -> String:
	return "%s COMPLETE" % gametype_title(gametype)


## RED and BLUE: `g_redteam`/`g_blueteam` (`g_main.c:2039-2040`) are not on the wire. An observer's `replica` is null.
static func team_result_title(match_now: MatchReplica, replica: ParticipantReplica) -> String:
	var red: int = int(match_now.red_score)
	var blue: int = int(match_now.blue_score)
	if red == blue:
		return "TIE"
	var winning_side: int = TeamState.TEAM_RED if red > blue else TeamState.TEAM_BLUE
	var own_team: int = int(match_now.teams.get(replica.slot, TeamState.TEAM_FREE)) if replica != null else TeamState.TEAM_FREE
	# Not equality: a dead team spectator still won, by the settlement's own test (`g_main.c:2598-2599`).
	if TeamState.is_on_side(own_team, winning_side):
		return "YOUR TEAM WINS"
	return "RED WINS" if winning_side == TeamState.TEAM_RED else "BLUE WINS"
