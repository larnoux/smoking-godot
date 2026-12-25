# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived round money settlement, respawn money floor and loadout-survival
# predicate: Smokin' Guns v1.1 commit 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/bg_public.h MIN_MONEY (:113), DU_MIN_MONEY (:114), ROUND_WIN_MONEY (:120)
# and ROUND_LOSE_MONEY (:121), gametype_t (:199-222), pmtype_t (:288-301);
# code/game/g_main.c the g_moneyRespawn / g_maxMoney registrations (:255-256), the
# g_startingMoney / m_teamwin / m_teamlose registrations (:380-383), CheckRound's
# winner/loser/tie decision (:2530-2555), its settlement loop (:2591-2616) and its tie
# loop (:2628-2645), BankRobbed's settlement (:2360-2384) and Setup_NewRound's
# player_died handling (:2272-2308); code/game/g_client.c G_RestorePlayerStats
# (:1847-1939), ClientSpawn's player_died (:2026-2030), its three loadout decision
# sites (:2157-2165, :2226-2244, :2319-2327), its min_money block (:2282-2299) and the
# floor's application (:2329-2330), and the `player_died = qtrue` at its tail (:2399).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## Round Teamplay / Bank Robbery money at a round boundary, the respawn floor and the
## loadout predicate. Numbers in, numbers out.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")

## `MIN_MONEY` (`bg_public.h:113`), `g_startingMoney`'s default (`g_main.c:380`).
const MIN_MONEY := 20

## `ROUND_WIN_MONEY` (`bg_public.h:120`), `m_teamwin`'s default (`g_main.c:382`).
const ROUND_WIN_MONEY := 16

## `ROUND_LOSE_MONEY` (`bg_public.h:121`, `g_main.c:383`): paid to the losers, not fined.
const ROUND_LOSE_MONEY := 10

## `g_maxMoney`'s default (`g_main.c:256`); caps both the wallet and the savings jar.
const DEFAULT_MAX_MONEY := 200

## `g_moneyRespawn` (`g_main.c:255`); any other value makes the respawn floor flat.
const DEFAULT_MONEY_RESPAWN := 1

const RESPAWN_MONEY_DIVISOR := 4

## `bg_public.h:292`: an enumerator the source tests with `&` (`g_client.c:2028`).
const PM_DEAD := 3


## `g_main.c:2595-2596`.
static func floor_money(money: int, starting_money: int) -> int:
	return maxi(money, starting_money)


## `g_main.c:2612-2613`.
static func cap_money(money: int, max_money: int) -> int:
	return mini(money, max_money)


## `g_main.c:2598-2610`: team spectators are paid with their side.
static func round_award(team: int, winner: int, loser: int, win_award: int,
		lose_award: int) -> int:
	if TeamState.is_on_side(team, winner):
		return win_award
	if TeamState.is_on_side(team, loser):
		return lose_award
	return 0


## `g_main.c:2635-2639`: unlike [method round_award] it also pays `TEAM_FREE`.
static func tie_award(team: int, lose_award: int) -> int:
	if team == TeamState.TEAM_SPECTATOR:
		return 0
	return lose_award


static func is_paid(team: int, winner: int, loser: int) -> bool:
	return TeamState.is_on_side(team, winner) or TeamState.is_on_side(team, loser)


## `g_main.c:2595-2613`: floor, award, cap; another order gets a poor or a rich player wrong.
static func settled_money(money: int, team: int, winner: int, loser: int,
		starting_money: int, max_money: int, win_award: int, lose_award: int) -> int:
	var settled: int = floor_money(money, starting_money)
	settled += round_award(team, winner, loser, win_award, lose_award)
	return cap_money(settled, max_money)


## `pers.savedMoney` (`g_main.c:2602`, `:2608`, `:2614-2615`): award and cap, no floor.
static func settled_saved_money(saved_money: int, team: int, winner: int, loser: int,
		max_money: int, win_award: int, lose_award: int) -> int:
	var settled: int = saved_money + round_award(team, winner, loser, win_award,
		lose_award)
	return cap_money(settled, max_money)


## `g_main.c:2632-2642`.
static func settled_money_on_tie(money: int, team: int, starting_money: int,
		max_money: int, lose_award: int) -> int:
	var settled: int = floor_money(money, starting_money)
	settled += tie_award(team, lose_award)
	return cap_money(settled, max_money)


## `g_main.c:2638`, `:2643-2644`: no floor.
static func settled_saved_money_on_tie(saved_money: int, team: int, max_money: int,
		lose_award: int) -> int:
	return cap_money(saved_money + tie_award(team, lose_award), max_money)


## `min_money` (`g_client.c:2287-2298`); `money` is the settled wallet.
static func respawn_min_money(money: int, gametype: int, starting_money: int,
		lose_award: int, money_respawn: int) -> int:
	var minimum: int = 0
	if money_respawn == 1:
		if gametype == Gametype.GT_BR or gametype == Gametype.GT_RTP:
			minimum = starting_money + quarter(money - lose_award)
		else:
			minimum = starting_money + quarter(money)
	if minimum < starting_money:
		minimum = starting_money
	return minimum


## Truncates toward zero as C does (`g_client.c:2290`): `-10 / 4 == -2`, not -3.
@warning_ignore("integer_division")
static func quarter(value: int) -> int:
	return value / RESPAWN_MONEY_DIVISOR


## `g_client.c:2329-2330`. `g_maxMoney` is not re-applied.
static func respawn_money(money: int, gametype: int, starting_money: int,
		lose_award: int, money_respawn: int) -> int:
	return maxi(money, respawn_min_money(money, gametype, starting_money, lose_award,
		money_respawn))


## Negates `ClientSpawn`'s fresh-spawn test (`g_client.c:2157`, `:2226`); `!= GT_DUEL` keeps Duel.
static func keeps_loadout(gametype: int, player_died: bool) -> bool:
	return not ((gametype < Gametype.GT_RTP and gametype != Gametype.GT_DUEL)
		or player_died)


## `g_client.c:2157-2165`; `STAT_MONEY` survives either way (`:1867`, `:1924`).
static func restores_player_stats(gametype: int, player_died: bool) -> bool:
	return not keeps_loadout(gametype, player_died)


## `g_client.c:2226-2227`.
static func adds_default_weapons(gametype: int, player_died: bool) -> bool:
	return not keeps_loadout(gametype, player_died)


## `g_client.c:2228-2249`.
static func refills_ammo_in_held_weapons(gametype: int, player_died: bool) -> bool:
	return keeps_loadout(gametype, player_died)


## `g_client.c:2324-2327`; Duel forces `WP_NONE` instead (`:2319-2323`).
static func forces_base_weapon_up(gametype: int, player_died: bool) -> bool:
	if gametype == Gametype.GT_DUEL:
		return false
	return gametype < Gametype.GT_RTP or player_died


static func keeps_weapon_selection(gametype: int, player_died: bool) -> bool:
	if gametype == Gametype.GT_DUEL:
		return false
	return not forces_base_weapon_up(gametype, player_died)


## `g_client.c:2026-2030`; the source's `&` on an enum reads `PM_FREEZE` alive, `PM_NOCLIP` dead.
static func effective_player_died(stored_player_died: bool, pm_type: int,
		gametype: int) -> bool:
	if gametype == Gametype.GT_DUEL:
		return stored_player_died
	return stored_player_died or (pm_type & PM_DEAD) != 0


## `g_main.c:2285-2296`: a team spectator promoted back keeps the flag.
static func clears_player_died_at_new_round(team: int) -> bool:
	return team == TeamState.TEAM_RED or team == TeamState.TEAM_BLUE


var starting_money: int = MIN_MONEY

var max_money: int = DEFAULT_MAX_MONEY

var win_award: int = ROUND_WIN_MONEY

var lose_award: int = ROUND_LOSE_MONEY

var money_respawn: int = DEFAULT_MONEY_RESPAWN


## `max_money` stays at or above `starting_money`, or the floor and the cap fight.
func configure(new_starting_money: int = MIN_MONEY,
		new_max_money: int = DEFAULT_MAX_MONEY,
		new_win_award: int = ROUND_WIN_MONEY,
		new_lose_award: int = ROUND_LOSE_MONEY,
		new_money_respawn: int = DEFAULT_MONEY_RESPAWN) -> void:
	starting_money = maxi(new_starting_money, 0)
	max_money = maxi(new_max_money, starting_money)
	win_award = new_win_award
	lose_award = new_lose_award
	money_respawn = new_money_respawn


func settle(money: int, team: int, winner: int, loser: int) -> int:
	return settled_money(money, team, winner, loser, starting_money, max_money,
		win_award, lose_award)


func settle_saved(saved_money: int, team: int, winner: int, loser: int) -> int:
	return settled_saved_money(saved_money, team, winner, loser, max_money, win_award,
		lose_award)


func settle_on_tie(money: int, team: int) -> int:
	return settled_money_on_tie(money, team, starting_money, max_money, lose_award)


func settle_saved_on_tie(saved_money: int, team: int) -> int:
	return settled_saved_money_on_tie(saved_money, team, max_money, lose_award)


func respawn(money: int, gametype: int) -> int:
	return respawn_money(money, gametype, starting_money, lose_award, money_respawn)


func respawn_floor(money: int, gametype: int) -> int:
	return respawn_min_money(money, gametype, starting_money, lose_award, money_respawn)
