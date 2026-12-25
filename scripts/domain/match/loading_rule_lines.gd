# SPDX-License-Identifier: GPL-2.0-or-later
## The rules the loading screen lists under the map: the mode that will really run, the time
## limit, and the one limit that mode reads.
extends RefCounted

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")


static func lines(fixture: String, config: Dictionary) -> Array[String]:
	# The effective mode: a `du_` map overrules the row.
	var asked: String = str(config.get("gametype", ""))
	if asked.is_empty():
		asked = MapCatalogue.GAMETYPE_DEATHMATCH
	var rules: Array[String] = [ModeChoice.label_for(
		ModeChoice.effective_gametype(fixture, asked))]
	var minutes: int = int(config.get("time_limit_seconds", 0)) / 60
	if minutes > 0:
		rules.append("timelimit %d" % minutes)
	# One limit line, the one this mode reads (`cg_info.c:454-490`): "fraglimit" for free-for-all
	# and Team Deathmatch, "Duellimit" for Duel and "Scorelimit" for the round modes.
	match ModeChoice.effective_gametype(fixture, asked):
		MapCatalogue.GAMETYPE_DUEL:
			var duels: int = int(config.get("duel_limit", 0))
			if duels > 0:
				rules.append("Duellimit %d" % duels)
		MapCatalogue.GAMETYPE_ROUND, MapCatalogue.GAMETYPE_BANK_ROBBERY:
			var score: int = int(config.get("score_limit", 0))
			if score > 0:
				rules.append("Scorelimit %d" % score)
			# The wave variant is a port invention with no `cg_info.c` line: shown only when on.
			if ModeChoice.effective_gametype(fixture, asked) == MapCatalogue.GAMETYPE_BANK_ROBBERY \
					and str(config.get("br_respawns", WaveRespawns.RESPAWNS_NONE)) == WaveRespawns.RESPAWNS_WAVES:
				rules.append(waves_rule_line(int(config.get("br_wave_seconds", WaveRespawns.DEFAULT_WAVE_SECONDS)),
					int(config.get("br_tickets", WaveRespawns.DEFAULT_TICKETS))))
		_:
			var frags: int = int(config.get("frag_limit", 0))
			if frags > 0:
				rules.append("fraglimit %d" % frags)
	return rules


## "Waves every 20 s, 6 tickets a side", or "no ticket limit" for a pool of 0.
static func waves_rule_line(wave_seconds: int, tickets: int) -> String:
	if tickets == WaveRespawns.UNLIMITED_TICKETS:
		return "Waves every %d s, no ticket limit" % wave_seconds
	return "Waves every %d s, %d ticket%s a side" % [wave_seconds, tickets, "" if tickets == 1 else "s"]
