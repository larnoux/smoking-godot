# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Each audited map's spawn and objective counts (`normalized_class_counts`) and the modes they allow.
## Source: Smokin' Guns v1.1 (633725a6276cf2ab1be878d37fde0c953e79668a).

## Counts of `team_CTF_redplayer`, `team_CTF_redspawn`, `team_CTF_blueplayer` and
## `team_CTF_bluespawn`.
const KEY_RED_PLAYER := "team_red_player"
const KEY_RED_SPAWN := "team_red_spawn"
const KEY_BLUE_PLAYER := "team_blue_player"
const KEY_BLUE_SPAWN := "team_blue_spawn"
## `info_player_deathmatch`: the pool of free-for-all, Team Deathmatch and Duel
## (`g_client.c:2054-2081`).
const KEY_DEATHMATCH_STARTS := "deathmatch_starts"
## `info_player_start`: read by no gametype dispatch in the source.
const KEY_PLAYER_STARTS := "player_starts"
## `info_player_intermission`. Informational: none falls back to a spawn point (`g_main.c:1460-1512`).
const KEY_INTERMISSION_POINTS := "intermission_points"
## `item_money`. All bags share one `g_goldescaped` (`g_trigger.c:112-136`): the first out wins.
const KEY_MONEY_BAGS := "money_bags"
## `trigger_escape`.
const KEY_ESCAPE_TRIGGERS := "escape_triggers"

## One row per audited map; a suite re-derives every value from the audit.
const TABLE := {
	"br_alamo_2": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 17, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_backwater": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 19, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 3, KEY_ESCAPE_TRIGGERS: 1},
	"br_cobber": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 2},
	"br_comanchecanyon": {KEY_RED_PLAYER: 9, KEY_RED_SPAWN: 9, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 8, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 0, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_coyotebluff": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 3, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_dawnfort": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 27, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_durango": {KEY_RED_PLAYER: 11, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 12, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_elpaso": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 2},
	"br_farm": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_ghosttown": {KEY_RED_PLAYER: 14, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 15, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 2, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_hangemhigh": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_lago": {KEY_RED_PLAYER: 12, KEY_RED_SPAWN: 12, KEY_BLUE_PLAYER: 12, KEY_BLUE_SPAWN: 12, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_lake": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 12, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 1, KEY_ESCAPE_TRIGGERS: 1},
	"br_mexico": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 1, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_newtown": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 25, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 3},
	"br_nonamecity": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 9, KEY_BLUE_PLAYER: 12, KEY_BLUE_SPAWN: 12, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_santacruz": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 2, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"br_train": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 16, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 1, KEY_ESCAPE_TRIGGERS: 1},
	"dm_alamo_2": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 17, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"dm_backwater": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 19, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 3, KEY_ESCAPE_TRIGGERS: 1},
	"dm_canyon": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 15, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_coyotebluff": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 15, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_dawnfort": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 27, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 1},
	"dm_dry": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 18, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_fort": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 16, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_ghosttown": {KEY_RED_PLAYER: 0, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 0, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 24, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_hangemhigh": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 14, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_lago": {KEY_RED_PLAYER: 12, KEY_RED_SPAWN: 12, KEY_BLUE_PLAYER: 12, KEY_BLUE_SPAWN: 12, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 11, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_lake": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 12, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_mine": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 10, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 21, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_newtown": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 25, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 2, KEY_ESCAPE_TRIGGERS: 3},
	"dm_nonamecity": {KEY_RED_PLAYER: 10, KEY_RED_SPAWN: 9, KEY_BLUE_PLAYER: 12, KEY_BLUE_SPAWN: 12, KEY_DEATHMATCH_STARTS: 0, KEY_PLAYER_STARTS: 15, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_sancuchillo": {KEY_RED_PLAYER: 12, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 12, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 16, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_station": {KEY_RED_PLAYER: 0, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 0, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 24, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_steamboat": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 14, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_tillian": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 16, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"dm_train": {KEY_RED_PLAYER: 8, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 8, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 16, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 1, KEY_MONEY_BAGS: 1, KEY_ESCAPE_TRIGGERS: 0},
	"dm_xmas": {KEY_RED_PLAYER: 0, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 0, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 8, KEY_PLAYER_STARTS: 1, KEY_INTERMISSION_POINTS: 0, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"du_highnoon": {KEY_RED_PLAYER: 0, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 0, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 40, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 8, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
	"du_showdown": {KEY_RED_PLAYER: 24, KEY_RED_SPAWN: 0, KEY_BLUE_PLAYER: 24, KEY_BLUE_SPAWN: 0, KEY_DEATHMATCH_STARTS: 40, KEY_PLAYER_STARTS: 0, KEY_INTERMISSION_POINTS: 8, KEY_MONEY_BAGS: 0, KEY_ESCAPE_TRIGGERS: 0},
}


## In table order; a caller that needs the picker's order sorts by id.
static func ids() -> PackedStringArray:
	var result := PackedStringArray()
	for map_id: String in TABLE.keys():
		result.append(map_id)
	return result


static func has(map_id: String) -> bool:
	return TABLE.has(map_id)


## 0 for a map or key the table does not have; never -1. Ask `has` for "measured".
static func count(map_id: String, key: String) -> int:
	if not TABLE.has(map_id):
		return 0
	var row: Dictionary = TABLE[map_id]
	return int(row.get(key, 0))


static func team_red_player(map_id: String) -> int:
	return count(map_id, KEY_RED_PLAYER)


static func team_red_spawn(map_id: String) -> int:
	return count(map_id, KEY_RED_SPAWN)


static func team_blue_player(map_id: String) -> int:
	return count(map_id, KEY_BLUE_PLAYER)


static func team_blue_spawn(map_id: String) -> int:
	return count(map_id, KEY_BLUE_SPAWN)


static func deathmatch_starts(map_id: String) -> int:
	return count(map_id, KEY_DEATHMATCH_STARTS)


static func player_starts(map_id: String) -> int:
	return count(map_id, KEY_PLAYER_STARTS)


static func intermission_points(map_id: String) -> int:
	return count(map_id, KEY_INTERMISSION_POINTS)


static func money_bags(map_id: String) -> int:
	return count(map_id, KEY_MONEY_BAGS)


static func escape_triggers(map_id: String) -> int:
	return count(map_id, KEY_ESCAPE_TRIGGERS)


# Each predicate answers only whether the spawn call the mode makes at runtime has
# something to find (`ClientSpawn`, `g_client.c:2054-2081`).

## `GT_FFA` and `GT_TEAM` both spawn from `info_player_deathmatch`; `GT_TEAM` reads no team class.
static func deathmatch_available(map_id: String) -> bool:
	return deathmatch_starts(map_id) > 0


static func team_deathmatch_available(map_id: String) -> bool:
	return deathmatch_available(map_id)


## Duel parts ride `info_player_deathmatch` too; with none there is nothing to spawn a
## duellist on (`g_main.c:855-858`). Part well-formedness is `DuelParts`'s question.
static func duel_available(map_id: String) -> bool:
	return deathmatch_starts(map_id) > 0


## `SelectRandomTeamSpawnPoint` always draws `redplayer` and `blueplayer`; with either
## missing it reaches `rand() % 0` (`g_team.c:1192`). `redspawn`/`bluespawn` are drawn
## only once `G_InitGame` found them (`g_main.c:862-892`).
static func round_teamplay_available(map_id: String) -> bool:
	return team_red_player(map_id) > 0 and team_blue_player(map_id) > 0


## The same team pair (the `GT_BR` branch reads only the `*player` classes,
## `g_team.c:1071-1077`), plus a bag and a door out, without which no round can be won
## (`g_main.c:2519-2528`, `g_trigger.c:112-136`).
static func bank_robbery_available(map_id: String) -> bool:
	return (team_red_player(map_id) > 0 and team_blue_player(map_id) > 0
		and money_bags(map_id) > 0 and escape_triggers(map_id) > 0)
