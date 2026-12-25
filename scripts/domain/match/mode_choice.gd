# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules referenced rather than re-implemented: the map-prefix override is
# `BG_MapPrefix` (Smokin' Guns v1.1 commit 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/bg_misc.c:3384-3409) and `G_InitGame`'s g_gametype overwrite
# (code/game/g_main.c:761-765), both already ported in `gametype.gd` and asked of it here.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## What a mode picker may offer, which mode really runs and why one cannot start, for every
## setup screen. It adds no rule of its own; `gametype.gd` and `map_catalogue.gd` own them.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamDeathmatchRules = preload("res://scripts/domain/modes/team_deathmatch_rules.gd")
const RoundRules = preload("res://scripts/domain/modes/round_rules.gd")
const DuelRules = preload("res://scripts/domain/modes/duel_rules.gd")

## In picker order. `GT_SINGLE_PLAYER` is absent: `BG_MapPrefix` makes it free-for-all on
## every map. Bank Robbery is last: only a `br_` map plays it.
const GAMETYPES: Array[String] = [
	MapCatalogue.GAMETYPE_DEATHMATCH,
	MapCatalogue.GAMETYPE_TEAM_DEATHMATCH,
	MapCatalogue.GAMETYPE_ROUND,
	MapCatalogue.GAMETYPE_DUEL,
	MapCatalogue.GAMETYPE_BANK_ROBBERY,
]


static func label_for(gametype: String) -> String:
	match gametype:
		MapCatalogue.GAMETYPE_DEATHMATCH:
			return "Deathmatch"
		MapCatalogue.GAMETYPE_TEAM_DEATHMATCH:
			return "Team Deathmatch"
		MapCatalogue.GAMETYPE_ROUND:
			return "Round Teamplay"
		MapCatalogue.GAMETYPE_DUEL:
			return "Duel"
		MapCatalogue.GAMETYPE_BANK_ROBBERY:
			return "Bank Robbery"
	return gametype


## `BG_MapPrefix` has the last word: a `du_` map is Duel and a `br_` map Bank Robbery
## whatever was requested.
static func effective_gametype(map_id: String, gametype: String) -> String:
	var requested: int = Gametype.gametype_for_catalogue_id(gametype)
	if requested < 0:
		return gametype
	return Gametype.catalogue_id_for(Gametype.gametype_for_map(map_id, requested))


static func mode_is_substituted(map_id: String, gametype: String) -> bool:
	return not gametype.is_empty() and effective_gametype(map_id, gametype) != gametype


## Only a `du_`/`br_` map "always" plays its own mode; any other map falls back to
## free-for-all only for the modes it cannot play.
static func substitution_note(map_id: String, gametype: String) -> String:
	if not mode_is_substituted(map_id, gametype):
		return ""
	var running: String = label_for(effective_gametype(map_id, gametype))
	var lowered: String = map_id.to_lower()
	if lowered.length() >= 3 and lowered[2] == "_" and (lowered.begins_with("du_")
			or lowered.begins_with("br_")):
		return "%s always plays %s, so that is what will run." % [map_id, running]
	return "%s cannot play %s, so it will run %s instead." % [
		map_id, label_for(gametype), running]


## A stable token, or "" when the mode can start. The tokens are the dedicated server's
## own `configure_from_args` tokens. An empty mode lets the map's prefix decide.
static func error(map_id: String, gametype: String) -> String:
	if gametype.is_empty():
		return ""
	if Gametype.gametype_for_catalogue_id(gametype) < 0:
		return "unknown_gametype"
	if not MapCatalogue.gametype_is_implemented(gametype):
		return "unimplemented_gametype"
	# Round Teamplay on a map with no team spawn pair divides by zero in the original
	# (`g_team.c:1181-1192`). Refused only on a measurement: an unmeasured map is allowed.
	if MapCatalogue.mode_refused_by_map(map_id, gametype):
		return "gametype_unavailable_on_map"
	return ""


## `error` in words for a screen, or "".
static func refusal(map_id: String, gametype: String) -> String:
	match error(map_id, gametype):
		"unknown_gametype":
			return "%s is not a mode this game knows." % gametype
		"unimplemented_gametype":
			return "This build does not have %s yet." % label_for(gametype)
		"gametype_unavailable_on_map":
			return "%s cannot play %s: the map has no entities for it." % [
				map_id, label_for(gametype)]
	return ""


## Whether the map's archive is staged is not asked here.
static func offers(map_id: String, gametype: String) -> bool:
	if gametype.is_empty():
		return true
	return effective_gametype(map_id, gametype) == gametype and error(map_id, gametype).is_empty()


static func no_map_words(gametype: String) -> String:
	return "No map here can play %s." % label_for(gametype)


## What the one limit row a mode reads counts, where it is not plain frags, or "".
## `scorelimit` (`g_main.c:248`) and `duellimit` (`:249`) count rounds won.
static func limit_note(gametype: String) -> String:
	match gametype:
		MapCatalogue.GAMETYPE_TEAM_DEATHMATCH:
			return ("Team Deathmatch plays to the frag limit above in team frags, and 0 means no"
				+ " limit. The original's own default is %d.") % TeamDeathmatchRules.DEFAULT_SCORE_LIMIT
		MapCatalogue.GAMETYPE_ROUND, MapCatalogue.GAMETYPE_BANK_ROBBERY:
			return ("%s counts rounds won, not frags: the score limit above is how many a side"
				+ " must win, and 0 means no limit. The original's own default is %d."
				) % [label_for(gametype), RoundRules.DEFAULT_SCORE_LIMIT]
		MapCatalogue.GAMETYPE_DUEL:
			return ("Duel counts rounds won, not frags: the duel limit above is how many a man"
				+ " must win, and 0 means no limit. The original's own default is %d."
				) % DuelRules.DEFAULT_DUEL_LIMIT
	return ""


static func status_notes(map_id: String, gametype: String) -> String:
	var notes: Array[String] = []
	var overruled := substitution_note(map_id, gametype)
	if not overruled.is_empty():
		notes.append(overruled)
	var limits := limit_note(effective_gametype(map_id, gametype))
	if not limits.is_empty():
		notes.append(limits)
	return " ".join(notes)
