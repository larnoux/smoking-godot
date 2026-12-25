# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Bank Robbery roles, role rotation and bag rules: Smokin' Guns v1.1
# commit 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c --
# SetSpawnPos's GT_BR arm (:2193-2213), BankRobbed (:2343-2420) with its team point
# (:2347-2348), its settlement (:2360-2384) and its role rotation (:2386-2410),
# CheckRound's role rotation after an elimination or a timeout (:2657-2685), the
# g_goldescaped / g_robbed globals (:70-71) and their clear in Setup_NewRound
# (:2325-2326), the PERS_ROBBER assignment (:2304-2307) and the cvar table (:254,
# :375) -- code/game/g_trigger.c (Touch_Escape :113-137, SP_trigger_escape :139-157),
# code/game/bg_misc.c (BG_CanItemBeGrabbed's PW_GOLD branch :2464-2478),
# code/game/g_items.c (the bag's pickup and its respawn :124-146),
# code/game/g_team.c (SelectRandomTeamSpawnPoint's GT_BR arm :1071-1077),
# code/game/g_client.c (the robber's dynamite floor :2251-2254) and
# code/game/bg_public.h (the reward clamp :129-130, PERS_ROBBER :452).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## Bank Robbery's roles, their rotation, the one-shot escape and the bag. A role is a
## side (`g_robteam`), not a flag on a player.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## `team_t` (`bg_public.h:1122-1133`). `SIDE_NONE` is `TEAM_FREE`: both globals before
## `SetSpawnPos`, and `winner` on a tie (`g_main.c:2535`).
const SIDE_NONE := 0
const SIDE_RED := 1
const SIDE_BLUE := 2

## `br_teamrole` (`g_main.c:254`); 0 is every switch's `default`, "winner defends". Cases 1
## to 3: `g_main.c:2660`, `g_main.c:2665-2667`, `g_main.c:2670-2672` (and `:2390-2402`).
const TEAMROLE_DEFAULT := 0
const TEAMROLE_WINNER_ATTACKS := 1
const TEAMROLE_RED_DEFENDS := 2
const TEAMROLE_BLUE_DEFENDS := 3
## The only `CheckRound` arm that reads `g_robteam`, not `winner` (`g_main.c:2675-2677`).
const TEAMROLE_ALWAYS_SWAP := 4

## `bg_public.h:129-130`, `g_main.c:375`; clamped at the escape (`g_trigger.c:131-132`).
const MIN_ROBBER_REWARD := 0
const MAX_ROBBER_REWARD := 5
const DEFAULT_ROBBER_REWARD := 2

## `g_main.c:2348`; the escaping robber is paid separately, in individual score.
const ROBBERY_TEAM_SCORE := 1

## `m_teamwin.integer + 25` (`g_main.c:2370-2371`): a literal in the original, no cvar.
const ROBBERY_MONEY_BONUS := 25

## `g_items.c:124-126`: a flat 10 in Bank Robbery, not the entity's `count`.
const BAG_PICKUP_MONEY := 10

## `g_items.c:145-146`: in Bank Robbery the bag never respawns until the round resets.
const BAG_NEVER_RESPAWNS := 0

## `g_client.c:2251-2254`: a floor, not a grant; a robber who bought three keeps three.
const ROBBER_DYNAMITE_FLOOR := 2

const ROBBER_SPAWN_CLASS := "team_CTF_blueplayer"
const DEFENDER_SPAWN_CLASS := "team_CTF_redplayer"

const REFUSAL_NONE := ""
## `bg_misc.c:2472-2474`; a dead robber's team-spectator side never matches either.
const REFUSAL_NOT_ROBBER := "not_robber"
## `bg_misc.c:2466-2467`: one player, one bag, tested above the `PW_GOLD` branch.
const REFUSAL_ALREADY_CARRYING := "already_carrying"
## `bg_misc.c:2476`, the non-Bank-Robbery arm: money at `BG_MAX_MONEY()`.
const REFUSAL_MONEY_FULL := "money_full"


var rng := RandomNumberGenerator.new()

var _teamrole: int = TEAMROLE_DEFAULT
var _robber_reward: int = DEFAULT_ROBBER_REWARD

var _robber_side: int = SIDE_NONE
var _defender_side: int = SIDE_NONE

## `PERS_ROBBER`'s side (`g_main.c:2304-2307`); lags `_robber_side` through the gap.
var _round_robber_side: int = SIDE_NONE

## `g_goldescaped` (`g_main.c:70`); its sibling `g_robbed` is `round_state.gd`'s.
var _gold_escaped: bool = false


func _init() -> void:
	rng.randomize()


## Raw: an unknown `br_teamrole` acts as `default`; the reward clamps at the escape.
func configure(teamrole: int = TEAMROLE_DEFAULT, robber_reward: int = DEFAULT_ROBBER_REWARD) -> void:
	_teamrole = teamrole
	_robber_reward = robber_reward


func set_seed(value: int) -> void:
	rng = RandomNumberGenerator.new()
	rng.seed = value


## `g_main.c:2210`, `:2392`, `:2408`, `:2662`, `:2677`, `:2682`; `SIDE_NONE` defends red.
static func defender_for_robber(robber_side: int) -> int:
	return SIDE_BLUE if robber_side == SIDE_RED else SIDE_RED


## `g_main.c:2195-2212`, (robber, defender); `(rand()%2)+1` (`:2209`) needs red 1, blue 2.
static func initial_roles(teamrole: int, coin: int) -> Vector2i:
	match teamrole:
		TEAMROLE_RED_DEFENDS:
			return Vector2i(SIDE_BLUE, SIDE_RED)
		TEAMROLE_BLUE_DEFENDS:
			return Vector2i(SIDE_RED, SIDE_BLUE)
	var robber: int = (coin & 1) + 1
	return Vector2i(robber, defender_for_robber(robber))


## Call every round, as `SetSpawnPos` is (`g_main.c:2270`); its guard (`:2194`) makes it once.
func assign_initial_roles() -> bool:
	if _robber_side != SIDE_NONE or _defender_side != SIDE_NONE:
		return false
	var pair: Vector2i = initial_roles(_teamrole, rng.randi_range(0, 1))
	_robber_side = pair.x
	_defender_side = pair.y
	return true


## `g_main.c:2657-2685`. A tie's `SIDE_NONE` reaches this switch: `case 1` and `default`
## then put blue on the attack; `case 4` still swaps.
static func roles_after_round(teamrole: int, robber_side: int, winner_side: int) -> Vector2i:
	var robber: int = SIDE_NONE
	match teamrole:
		TEAMROLE_WINNER_ATTACKS:
			# :2661, `winner == TEAM_RED ? TEAM_RED : TEAM_BLUE`.
			robber = SIDE_RED if winner_side == SIDE_RED else SIDE_BLUE
		TEAMROLE_RED_DEFENDS:
			robber = SIDE_BLUE
		TEAMROLE_BLUE_DEFENDS:
			robber = SIDE_RED
		TEAMROLE_ALWAYS_SWAP:
			robber = SIDE_RED if robber_side == SIDE_BLUE else SIDE_BLUE
		_:
			# :2681: the winner defends.
			robber = SIDE_RED if winner_side == SIDE_BLUE else SIDE_BLUE
	return Vector2i(robber, defender_for_robber(robber))


## `g_main.c:2386-2410`: no `winner`; `case 4` and `default` are one swap (`:2405-2409`).
static func roles_after_robbery(teamrole: int, robber_side: int) -> Vector2i:
	var robber: int = SIDE_NONE
	match teamrole:
		TEAMROLE_WINNER_ATTACKS:
			# :2391, an identity: the winner already attacks.
			robber = SIDE_RED if robber_side == SIDE_RED else SIDE_BLUE
		TEAMROLE_RED_DEFENDS:
			robber = SIDE_BLUE
		TEAMROLE_BLUE_DEFENDS:
			robber = SIDE_RED
		_:
			robber = SIDE_RED if robber_side == SIDE_BLUE else SIDE_BLUE
	return Vector2i(robber, defender_for_robber(robber))


## Must run after the inter-round gap is computed: the gap reads the old `g_robteam`
## (`g_main.c:2650-2653` before `:2657`).
func rotate_after_round(winner_side: int) -> void:
	var pair: Vector2i = roles_after_round(_teamrole, _robber_side, winner_side)
	_robber_side = pair.x
	_defender_side = pair.y


## Only while the round is live (`g_main.c:2387`); the caller owns that gate.
func rotate_after_robbery() -> void:
	var pair: Vector2i = roles_after_robbery(_teamrole, _robber_side)
	_robber_side = pair.x
	_defender_side = pair.y


func teamrole() -> int:
	return _teamrole


## The live `g_robteam`, for server-side rules; the pickup (`bg_misc.c:2471-2474`) and the
## HUD (`cg_newdraw.c:691-706`) read [method round_robber_side].
func robber_side() -> int:
	return _robber_side


func defender_side() -> int:
	return _defender_side


## `g_main.c:2304-2307`: call at round start, after the assignment and the rotation.
func snapshot_round_roles() -> void:
	_round_robber_side = _robber_side


func round_robber_side() -> int:
	return _round_robber_side


func has_roles() -> bool:
	return _robber_side != SIDE_NONE or _defender_side != SIDE_NONE


## Exact side equality: a team spectator is never a robber, and no stale flag (`:2286`).
func is_robber(session_team: int) -> bool:
	return _round_robber_side != SIDE_NONE and session_team == _round_robber_side


## The source has no `PERS_DEFENDER`; it spells this as an `else`.
func is_defender(session_team: int) -> bool:
	return _defender_side != SIDE_NONE and session_team == _defender_side


## `g_team.c:1071-1077`: `SIDE_NONE` too gets the defenders' class, as the `else` does.
static func spawn_class_for(session_team: int, robber_side: int) -> String:
	return ROBBER_SPAWN_CLASS if session_team == robber_side else DEFENDER_SPAWN_CLASS


## Against the live `g_robteam` (`g_team.c:1073`).
func spawn_class_of(session_team: int) -> String:
	return spawn_class_for(session_team, _robber_side)


static func dynamite_after_spawn(session_team: int, robber_side: int, dynamite: int) -> int:
	if session_team != robber_side:
		return dynamite
	return maxi(dynamite, ROBBER_DYNAMITE_FLOOR)


## Against the live `g_robteam`, not `PERS_ROBBER` (`g_client.c:2252`).
func dynamite_after_spawn_of(session_team: int, dynamite: int) -> int:
	return dynamite_after_spawn(session_team, _robber_side, dynamite)


## `bg_misc.c:2464-2478` in source order. Money is read only outside Bank Robbery; the
## line-of-sight trace (`g_active.c:318-332`) is the caller's.
static func bag_refusal(gametype: int, session_team: int, robber_side: int, already_carrying: bool, money: int = 0, max_money: int = 0) -> String:
	if already_carrying:
		return REFUSAL_ALREADY_CARRYING
	if gametype == Gametype.GT_BR:
		if session_team != robber_side or robber_side == SIDE_NONE:
			return REFUSAL_NOT_ROBBER
		return REFUSAL_NONE
	if max_money > 0 and money >= max_money:
		return REFUSAL_MONEY_FULL
	return REFUSAL_NONE


## Against `PERS_ROBBER` (`bg_misc.c:2473`): the round that ended, through the gap.
func bag_refusal_of(gametype: int, session_team: int, already_carrying: bool, money: int = 0, max_money: int = 0) -> String:
	return bag_refusal(gametype, session_team, _round_robber_side, already_carrying, money, max_money)


static func may_take_bag(gametype: int, session_team: int, robber_side: int, already_carrying: bool, money: int = 0, max_money: int = 0) -> bool:
	return bag_refusal(gametype, session_team, robber_side, already_carrying, money, max_money) == REFUSAL_NONE


## `g_items.c:124-128`; the caller applies the money cap (`:141-142`).
static func bag_pickup_money(gametype: int, item_count: int) -> int:
	return BAG_PICKUP_MONEY if gametype == Gametype.GT_BR else item_count


static func bag_respawn_ms(gametype: int) -> int:
	return BAG_NEVER_RESPAWNS if gametype == Gametype.GT_BR else -1


static func clamp_reward(reward: int) -> int:
	return clampi(reward, MIN_ROBBER_REWARD, MAX_ROBBER_REWARD)


func escape_reward() -> int:
	return clamp_reward(_robber_reward)


## `g_trigger.c:113-137`; the round clock is not tested (`:123-124` is commented out).
func escape(carries_bag: bool) -> int:
	if not carries_bag:
		return -1
	if _gold_escaped:
		return -1
	_gold_escaped = true
	return escape_reward()


func has_gold_escaped() -> bool:
	return _gold_escaped


## `g_main.c:2325`; `round_state.begin_round` must clear `g_robbed` too (`:2326`).
func clear_escape() -> void:
	_gold_escaped = false


## In place of the ordinary `win_award` (`g_main.c:2370`).
static func robbery_win_award(win_award: int) -> int:
	return win_award + ROBBERY_MONEY_BONUS
