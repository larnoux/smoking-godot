# SPDX-License-Identifier: GPL-2.0-or-later
## The diagnostic host's on-screen text: the help line, the match counters with the score grid,
## and the local player's health and ammunition. The caller owns the labels and the session.
extends RefCounted

const SCORES_PER_ROW: int = 5


static func status_text(fixture: String, bot_count: int, participants: int, original_views: int, include_human: bool) -> String:
	var observer_controls := " arrows/RMB orbit, wheel zoom" if not include_human else ""
	return "MULTI-BOT DIAGNOSTIC  fixture=%s bots=%d participants=%d original_views=%d\nP pause / F12 debug panel (restart, bot labels, quit)%s" % [fixture, bot_count, participants, original_views, observer_controls]


## In the scores' own order.
static func score_rows(scores: Dictionary) -> Array[String]:
	var row: Array[String] = []
	var rows: Array[String] = []
	for actor_id: String in scores:
		row.append("%s %d" % [actor_id, int(scores[actor_id])])
		if row.size() == SCORES_PER_ROW:
			rows.append("  ".join(row))
			row.clear()
	if not row.is_empty():
		rows.append("  ".join(row))
	return rows


static func human_line(health: int, loaded: int, reserve: int, reloading: String) -> String:
	return "\nplayer HP=%d ammo=%d/%d reload=%s" % [health, loaded, reserve, reloading]


## A missing counter reads as 0.
static func score_text(phase: String, counters: Dictionary, rows: Array[String], player_line: String) -> String:
	return "phase=%s  kills=%d shots=%d respawns=%d moved=%.2fm\n%s%s" % [phase, int(counters.get("kills", 0)), int(counters.get("shots", 0)), int(counters.get("respawns", 0)), float(counters.get("distance_moved", 0.0)), "\n".join(rows), player_line]
