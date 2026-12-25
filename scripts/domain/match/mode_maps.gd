# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Mode first, then its maps: which modes a list of map rows can play, and which rows a mode leaves.
## A row is the admin state's: `id`, `playable`, `reason` and `missing_for`.

const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")

## How a row's reason starts when only the mode it was judged under stands in the way.
const MODE_BLOCK_PREFIX := "Cannot play "


## In picker order. The mode being played is always one, even one no picker offers, so that a
## picker can draw itself.
static func modes(rows: Array, live_mode: String) -> Array[String]:
	var found: Array[String] = []
	for mode: String in ModeChoice.GAMETYPES:
		if mode == live_mode or not map_for(rows, mode).is_empty():
			found.append(mode)
	if not live_mode.is_empty() and not found.has(live_mode):
		found.append(live_mode)
	return found


## The maps that play `mode`, each judged for it and not for the mode the sender had in mind.
static func rows_for(rows: Array, mode: String) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for row: Dictionary in rows:
		if not ModeChoice.offers(str(row["id"]), mode):
			continue
		var judged: Dictionary = row.duplicate()
		if str(row["reason"]).begins_with(MODE_BLOCK_PREFIX):
			judged["playable"] = true
			judged["reason"] = ""
		found.append(judged)
	return found


## The first of `preferred` that plays `mode`, else the first map that does, else "".
## A map somebody lacks is never one.
static func map_for(rows: Array, mode: String, preferred: Array[String] = []) -> String:
	var fitting: Array[String] = []
	for row: Dictionary in rows_for(rows, mode):
		if bool(row["playable"]) and (row.get("missing_for", []) as Array).is_empty():
			fitting.append(str(row["id"]))
	for id: String in preferred:
		if fitting.has(id):
			return id
	return "" if fitting.is_empty() else fitting[0]
