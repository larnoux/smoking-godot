# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Bank Robbery rules object: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c -- CheckRound's escape
# branch (:2519-2528), BankRobbed (:2343-2420) with its team point (:2347-2348), its
# settlement (:2360-2384) and its role rotation (:2386-2410), CheckRound's own
# rotation (:2657-2685), the defenders' timeout win (:2546-2551), SetSpawnPos's role
# assignment (:2193-2213) and Setup_NewRound's PERS_ROBBER (:2304-2307) --
# code/game/g_team.c (SelectRandomTeamSpawnPoint's GT_BR arm :1071-1077),
# code/game/g_trigger.c (Touch_Escape :113-137), code/game/g_client.c (the robber's
# dynamite floor :2251-2254), code/game/bg_misc.c (BG_CanItemBeGrabbed's PW_GOLD
# branch :2464-2478) and code/game/bg_public.h (gametype_t :199-222).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends "res://scripts/domain/modes/round_rules.gd"
## Bank Robbery: Round Teamplay plus a bag; the overrides are `CheckRound`'s `GT_BR`
## branches (`g_main.c:2494-2695`).

const RobberyState = preload("res://scripts/domain/modes/robbery_state.gd")

## `AddScoreRTPTeam(g_robteam, 1)` (`g_main.c:2348`).
const ROBBERY_ROUND_SCORE := RobberyState.ROBBERY_TEAM_SCORE

var robbery_state: RobberyState = null

var _robbery_paid_side: int = RobberyState.SIDE_NONE


func _init() -> void:
	super()
	_gametype = Gametype.GT_BR
	robbery_state = RobberyState.new()
	# Or a session that never calls `configure_round` runs Round Teamplay's rules.
	round_state.configure(_gametype)


## `br_teamrole` (`g_main.c:254`) and `g_robberReward` (`:375`).
func configure_robbery(teamrole: int = RobberyState.TEAMROLE_DEFAULT, robber_reward: int = RobberyState.DEFAULT_ROBBER_REWARD) -> void:
	robbery_state.configure(teamrole, robber_reward)


## Seeds the role coin (`g_main.c:2209`, `(rand()%2)+1`). Unseeded, it is random.
func set_robbery_seed(value: int) -> void:
	robbery_state.set_seed(value)


## `Setup_NewRound` (`g_main.c:2248-2341`) after the idempotent `SetSpawnPos` (`:2193-2212`);
## the rotation is `on_tick`'s and must not run here.
func begin_round(now_ms: int) -> void:
	robbery_state.assign_initial_roles()
	_publish_roles()
	robbery_state.clear_escape()
	# `PERS_ROBBER` is written after `SetSpawnPos` (`g_main.c:2270`, `:2304-2307`).
	robbery_state.snapshot_round_roles()
	super(now_ms)


## For the defenders' timeout win (`g_main.c:2546-2551`) and the gap (`:2650-2651`).
func _publish_roles() -> void:
	round_state.set_roles(robbery_state.robber_side(), robbery_state.defender_side())


## `g_robteam`, rotated at the verdict (`g_main.c:2657-2685`, `:2386-2410`).
func robber_side() -> int:
	return robbery_state.robber_side()


func defender_side() -> int:
	return robbery_state.defender_side()


## `PERS_ROBBER`'s side (`g_main.c:2304-2307`): the bag and the HUD lag through the gap.
func round_robber_side() -> int:
	return robbery_state.round_robber_side()


func is_robber(index: int) -> bool:
	return robbery_state.is_robber(team_state.team_of(index))


func is_defender(index: int) -> bool:
	return robbery_state.is_defender(team_state.team_of(index))


## `Touch_Escape` (`g_trigger.c:113-137`): the score to award, or -1. The round ends on
## the next [method on_tick] (`g_main.c:2519`).
func record_escape(index: int, carries_bag: bool) -> int:
	if index < 0 or index >= team_state.size():
		return -1
	return robbery_state.escape(carries_bag)


## `g_goldescaped` (`g_main.c:70`).
func has_gold_escaped() -> bool:
	return robbery_state.has_gold_escaped()


## Roles rotate only after `evaluate` returns: the gap reads `g_robteam` first
## (`g_main.c:2650-2653` before `:2657`), or an 8 s gap becomes 6 s.
func on_tick(elapsed_ms: int, _alive_count: int) -> int:
	end_subject = -1
	end_reason = ""
	_robbery_paid_side = RobberyState.SIDE_NONE
	last_events = round_state.evaluate(
		elapsed_ms,
		team_state.team_count(TeamState.TEAM_RED),
		team_state.team_count(TeamState.TEAM_BLUE),
		team_state.team_count(TeamState.TEAM_RED_SPECTATOR),
		team_state.team_count(TeamState.TEAM_BLUE_SPECTATOR),
		robbery_state.has_gold_escaped())

	if (last_events & RoundState.EV_BANK_ROBBED) != 0:
		# Paid before this tick's rotation, which is below the money (`:2367-2374`, `:2386`).
		_robbery_paid_side = robbery_state.robber_side()
		if not round_state.robbery_was_live():
			# In the gap (`:2346`, `:2386`): money and gap, but no point and no rotation.
			return END_ROUND
		team_state.add_team_score(_robbery_paid_side, ROBBERY_ROUND_SCORE)
		robbery_state.rotate_after_robbery()
		_publish_roles()
		return _end_after_a_round_was_decided()

	if (last_events & RoundState.EV_ROUND_SETUP) != 0:
		# `g_goldescaped` clear (`:2325`); `round_state` clears its sibling `g_robbed`.
		robbery_state.clear_escape()
		robbery_state.snapshot_round_roles()
		return END_NONE

	if (last_events & RoundState.EV_ROUND_WON) == 0:
		return END_NONE

	var winner: int = round_state.winner_side()
	# `:2658`'s switch is below the tie branch: a tie rotates too, but awards nobody.
	robbery_state.rotate_after_round(winner)
	_publish_roles()
	if not TeamState.is_side(winner):
		return END_ROUND
	team_state.add_team_score(winner, ROUND_WIN_SCORE)
	return _end_after_a_round_was_decided()


## `CalculateRanks()` (`g_combat.c:82-83`), then `scorelimit` (`g_main.c:2033-2060`, `:1941`).
func _end_after_a_round_was_decided() -> int:
	refresh_playing_client_count()
	var champion: int = score_limit_winner()
	if champion == TeamState.TEAM_NONE:
		return END_ROUND
	end_subject = champion
	end_reason = "score_limit"
	return END_MATCH


## `level.nextroundstart <= level.time` (`g_main.c:2346`) at the robbery.
func robbery_was_live() -> bool:
	return round_state.robbery_was_live()


## The side `BankRobbed` paid (`g_main.c:2360-2384`): `robbery_win_award` to it and its
## team spectators, `m_teamlose` to the other. `SIDE_NONE` without `EV_BANK_ROBBED`.
func robbery_paid_side() -> int:
	return _robbery_paid_side


## `g_team.c:1071-1077`: the class follows the role, so a red robber spawns on blue.
func red_spawn_class() -> String:
	return robbery_state.spawn_class_of(TeamState.TEAM_RED)


func blue_spawn_class() -> String:
	return robbery_state.spawn_class_of(TeamState.TEAM_BLUE)


## `g_active.c:504-520`; empty for a spectator, as `G_TouchStartpoint` returns first (`:459-461`).
func spawn_class_for_side(side: int) -> String:
	if not TeamState.is_side(side):
		return ""
	return robbery_state.spawn_class_of(side)


## `g_client.c:2251-2254`, on every spawn.
func dynamite_after_spawn(index: int, dynamite: int) -> int:
	return robbery_state.dynamite_after_spawn_of(team_state.team_of(index), dynamite)


## `bg_misc.c:2464-2478` against `PERS_ROBBER`; the session traces first (`g_active.c:318-332`).
func bag_refusal(index: int, already_carrying: bool) -> String:
	return robbery_state.bag_refusal_of(Gametype.GT_BR, team_state.team_of(index), already_carrying)


func may_take_bag(index: int, already_carrying: bool) -> bool:
	return bag_refusal(index, already_carrying) == RobberyState.REFUSAL_NONE


## `g_items.c:124-126`.
func bag_pickup_money() -> int:
	return RobberyState.bag_pickup_money(Gametype.GT_BR, 0)


## `g_main.c:2370`.
func robbery_win_award(win_award: int) -> int:
	return RobberyState.robbery_win_award(win_award)
