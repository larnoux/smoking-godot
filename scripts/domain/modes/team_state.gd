# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from Smokin' Guns 1.1 (633725a6276cf2ab1be878d37fde0c953e79668a): bg_public.h,
# g_client.c, g_team.c, g_combat.c, g_main.c, g_active.c, g_local.h.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## Side membership, scores and names; counts are `TeamCount` membership, never liveness.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## `team_t` (`bg_public.h:1122-1133`). Zero, so a freshly sized roster needs no fill.
const TEAM_FREE := 0
const TEAM_RED := 1
const TEAM_BLUE := 2
const TEAM_SPECTATOR := 3
const TEAM_RED_SPECTATOR := 4
const TEAM_BLUE_SPECTATOR := 5
## `teamScores[TEAM_NUM_TEAMS]` (`g_local.h:588`).
const TEAM_NUM_TEAMS := 6

const TEAM_NONE := -1

## `winner + 3` (`g_main.c:2599`), `sessionTeam - 3` (`g_active.c:569`); sides only.
const SPECTATOR_OFFSET := 3

## `g_redteam`'s default (`bg_public.h:99`, `g_main.c:347`).
const DEFAULT_RED_TEAM_NAME := "Lawmen"
## `g_blueteam`'s default (`bg_public.h:100`, `g_main.c:348`).
const DEFAULT_BLUE_TEAM_NAME := "Outlaws"

var _team := PackedByteArray()

## Stands in for `TeamCount`'s `pers.connected` tests.
var _eligible := PackedByteArray()

## All six slots: `AddScore` indexes it with `PERS_TEAM` unchecked (`g_combat.c:71`).
var _team_scores := PackedInt32Array()

var _red_team_name: String = DEFAULT_RED_TEAM_NAME
var _blue_team_name: String = DEFAULT_BLUE_TEAM_NAME


func _init() -> void:
	_team_scores.resize(TEAM_NUM_TEAMS)


static func is_valid_team(team: int) -> bool:
	return team >= TEAM_FREE and team < TEAM_NUM_TEAMS


static func is_side(team: int) -> bool:
	return team == TEAM_RED or team == TEAM_BLUE


static func is_team_spectator(team: int) -> bool:
	return team == TEAM_RED_SPECTATOR or team == TEAM_BLUE_SPECTATOR


static func is_real_spectator(team: int) -> bool:
	return team == TEAM_SPECTATOR


## `winner + 3` (`g_main.c:2599`, `:2605`, `:2368`, `:2374`); `TEAM_NONE` for a non-side.
static func spectator_of(side: int) -> int:
	if side == TEAM_RED or side == TEAM_BLUE:
		return side + SPECTATOR_OFFSET
	return TEAM_NONE


## `sessionTeam - 3` (`g_active.c:569`); `TEAM_NONE` for all but a team spectator.
static func side_of_spectator(team: int) -> int:
	if team == TEAM_RED_SPECTATOR or team == TEAM_BLUE_SPECTATOR:
		return team - SPECTATOR_OFFSET
	return TEAM_NONE


## `g_main.c:2598-2599`: playing on the side or watching from it.
static func is_on_side(team: int, side: int) -> bool:
	if not is_side(side):
		return false
	return team == side or team == side + SPECTATOR_OFFSET


static func opposing_side(side: int) -> int:
	if side == TEAM_RED:
		return TEAM_BLUE
	if side == TEAM_BLUE:
		return TEAM_RED
	return TEAM_NONE


func resize(count: int) -> void:
	var wanted: int = maxi(count, 0)
	var previous: int = _team.size()
	_team.resize(wanted)
	_eligible.resize(wanted)
	for index: int in range(previous, wanted):
		_team[index] = TEAM_FREE
		_eligible[index] = 1


func size() -> int:
	return _team.size()


func clear() -> void:
	resize(0)


## `TEAM_NONE` outside the roster, the source's `!ent->client`.
func team_of(index: int) -> int:
	if index < 0 or index >= _team.size():
		return TEAM_NONE
	return _team[index]


func set_team(index: int, team: int) -> bool:
	if index < 0 or index >= _team.size():
		return false
	if not is_valid_team(team):
		return false
	_team[index] = team
	return true


func is_eligible(index: int) -> bool:
	if index < 0 or index >= _eligible.size():
		return false
	return _eligible[index] != 0


func set_eligible(index: int, eligible: bool) -> bool:
	if index < 0 or index >= _eligible.size():
		return false
	_eligible[index] = 1 if eligible else 0
	return true


## `TeamCount` (`g_client.c:937-964`): `TEAM_RED` excludes `TEAM_RED_SPECTATOR` (`:1034`).
func team_count(team: int, ignore_index: int = -1) -> int:
	var total: int = 0
	var count: int = _team.size()
	for index: int in count:
		if index == ignore_index:
			continue
		if _eligible[index] == 0:
			continue
		if _team[index] == team:
			total += 1
	return total


## As `PickTeam` (`g_client.c:1035-1036`) and the waiting test (`g_main.c:2505-2506`) sum it.
func side_count(side: int, ignore_index: int = -1) -> int:
	var spectator: int = spectator_of(side)
	if spectator == TEAM_NONE:
		return team_count(side, ignore_index)
	var total: int = 0
	var count: int = _team.size()
	for index: int in count:
		if index == ignore_index:
			continue
		if _eligible[index] == 0:
			continue
		var team: int = _team[index]
		if team == side or team == spectator:
			total += 1
	return total


## `PickTeam` (`g_client.c:1027-1049`), Smokin' Guns branch: a full tie goes to `TEAM_BLUE`.
func pick_team(ignore_index: int = -1) -> int:
	var blue: int = side_count(TEAM_BLUE, ignore_index)
	var red: int = side_count(TEAM_RED, ignore_index)
	if blue > red:
		return TEAM_RED
	if red > blue:
		return TEAM_BLUE
	if _team_scores[TEAM_BLUE] > _team_scores[TEAM_RED]:
		return TEAM_RED
	return TEAM_BLUE


## `OnSameTeam` (`g_team.c:197-211`), by session team; ignores eligibility. In a pair loop,
## hoist the gametype gate and call [method same_session_team].
func on_same_team(first: int, second: int, gametype: int) -> bool:
	var first_team: int = team_of(first)
	if first_team == TEAM_NONE:
		return false
	var second_team: int = team_of(second)
	if second_team == TEAM_NONE:
		return false
	if not Gametype.is_team_gametype(gametype):
		return false
	return first_team == second_team


func same_session_team(first: int, second: int) -> bool:
	var first_team: int = team_of(first)
	if first_team == TEAM_NONE:
		return false
	return first_team == team_of(second)


func team_score(team: int) -> int:
	if team < 0 or team >= TEAM_NUM_TEAMS:
		return 0
	return _team_scores[team]


func red_score() -> int:
	return _team_scores[TEAM_RED]


func blue_score() -> int:
	return _team_scores[TEAM_BLUE]


## Unclamped: a Team Deathmatch suicide or teamkill is -1 (`g_combat.c:734`, `:739`).
func add_team_score(team: int, amount: int) -> bool:
	if team < 0 or team >= TEAM_NUM_TEAMS:
		return false
	_team_scores[team] += amount
	return true


func set_team_score(team: int, value: int) -> bool:
	if team < 0 or team >= TEAM_NUM_TEAMS:
		return false
	_team_scores[team] = value
	return true


## A new match, not a new round: round modes accumulate toward `scorelimit`.
func reset_scores() -> void:
	for team: int in TEAM_NUM_TEAMS:
		_team_scores[team] = 0


## `ScoreIsTied`'s team half (`g_main.c:1874`); the caller holds the `< 2` guard (`:1869-1871`).
func scores_are_tied() -> bool:
	return _team_scores[TEAM_RED] == _team_scores[TEAM_BLUE]


## `if ( level.warmupTime ) return;` (`g_combat.c:60-62`, `:78-80`) is C truthiness:
## the -1 of waiting for players (`g_main.c:2508-2509`) suppresses too. Not `> 0`.
static func is_scoring_suppressed(warmup_time_ms: int) -> bool:
	return warmup_time_ms != 0


func red_name() -> String:
	return _red_team_name


func blue_name() -> String:
	return _blue_team_name


## An empty name restores the default, as an unset cvar does (`g_main.c:347-348`).
func set_team_names(red: String, blue: String) -> void:
	_red_team_name = DEFAULT_RED_TEAM_NAME if red.is_empty() else red
	_blue_team_name = DEFAULT_BLUE_TEAM_NAME if blue.is_empty() else blue


## Empty for a team spectator: resolve its side first, as the source does (`g_main.c:2564-2586`).
func name_for(side: int) -> String:
	if side == TEAM_RED:
		return _red_team_name
	if side == TEAM_BLUE:
		return _blue_team_name
	return ""
