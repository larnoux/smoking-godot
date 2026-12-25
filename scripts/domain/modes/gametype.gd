# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived gametype enum and map-prefix rule: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/bg_public.h gametype_t,
# code/game/bg_misc.c BG_MapPrefix, code/game/g_main.c G_InitGame's g_gametype
# overwrite, code/game/g_spawn.c G_SpawnGEntityFromSpawnVars' gametypeNames.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## Keep source mode integers stable across spawn filters, spread and comparisons.
## Map both catalogue names such as deathmatch and spawn keys such as ffa here.
## Keep this module dependency-free so every domain component can use it.

## `bg_public.h:199-222` gametype_t under SMOKINGUNS: `GT_TOURNAMENT` is `GT_DUEL`, and
## Quake's CTF values do not exist, so 4 and 5 are Round Teamplay and Bank Robbery.
const GT_FFA := 0
const GT_DUEL := 1
const GT_SINGLE_PLAYER := 2
const GT_TEAM := 3
const GT_RTP := 4
const GT_BR := 5
const GT_MAX_GAME_TYPE := 6

## `g_spawn.c`'s gametypeNames, in enum order. `map_item_rules.gd`'s `GAMETYPE_NAMES`
## must equal it; that copy exists because the map bake hashes that file.
const SPAWN_KEYS: Array[String] = ["ffa", "duel", "single", "team", "rtp", "br"]


static func is_valid(gametype: int) -> bool:
	return gametype >= GT_FFA and gametype < GT_MAX_GAME_TYPE


## `bg_public.h`'s "team games go after this" boundary: `g_gametype.integer >= GT_TEAM`.
static func is_team_gametype(gametype: int) -> bool:
	return gametype >= GT_TEAM and gametype < GT_MAX_GAME_TYPE


## `BG_MapPrefix` (`bg_misc.c:3384-3409`). A three-character prefix ending in `_`
## forces the mode the map was built for; on any other map a request for Single
## Player, Duel or anything at or above Bank Robbery falls back to free-for-all.
## `G_InitGame` (`g_main.c:761-765`) overwrites `g_gametype` with the result, so the
## effective mode is the only mode: callers ask once and carry the answer.
static func gametype_for_map(map_id: String, requested: int) -> int:
	# Q_stricmp: the prefix test ignores case.
	var lowered: String = map_id.to_lower()
	if lowered.length() >= 3 and lowered[2] == "_":
		var prefix: String = lowered.substr(0, 3)
		if prefix == "br_":
			return GT_BR
		if prefix == "du_":
			return GT_DUEL
	if requested == GT_SINGLE_PLAYER or requested == GT_DUEL or requested >= GT_BR:
		return GT_FFA
	return requested


static func is_requested_gametype_kept(map_id: String, requested: int) -> bool:
	return gametype_for_map(map_id, requested) == requested


## The name a map entity's `gametype` field is written in. Empty outside the enum.
static func spawn_key_for(gametype: int) -> String:
	if not is_valid(gametype) or gametype >= SPAWN_KEYS.size():
		return ""
	return SPAWN_KEYS[gametype]


## -1 for a key the source does not name.
static func gametype_for_spawn_key(spawn_key: String) -> int:
	var index: int = SPAWN_KEYS.find(spawn_key)
	return index if index >= 0 else -1


## What a map row says it was authored for. `map_catalogue.gd`'s `GAMETYPE_*` are these.
const CATALOGUE_DEATHMATCH := "deathmatch"
const CATALOGUE_TEAM_DEATHMATCH := "team_deathmatch"
const CATALOGUE_ROUND := "round_deathmatch"
const CATALOGUE_DUEL := "duel"
const CATALOGUE_BANK_ROBBERY := "bank_robbery"


## Empty for Single Player: no map is listed for it.
static func catalogue_id_for(gametype: int) -> String:
	match gametype:
		GT_FFA:
			return CATALOGUE_DEATHMATCH
		GT_DUEL:
			return CATALOGUE_DUEL
		GT_TEAM:
			return CATALOGUE_TEAM_DEATHMATCH
		GT_RTP:
			return CATALOGUE_ROUND
		GT_BR:
			return CATALOGUE_BANK_ROBBERY
	return ""


## -1 for anything the catalogue does not name.
static func gametype_for_catalogue_id(catalogue_id: String) -> int:
	match catalogue_id:
		CATALOGUE_DEATHMATCH:
			return GT_FFA
		CATALOGUE_DUEL:
			return GT_DUEL
		CATALOGUE_TEAM_DEATHMATCH:
			return GT_TEAM
		CATALOGUE_ROUND:
			return GT_RTP
		CATALOGUE_BANK_ROBBERY:
			return GT_BR
	return -1
