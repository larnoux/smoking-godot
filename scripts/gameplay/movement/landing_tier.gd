# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed naming: Smokin' Guns v1.1 commit 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/bg_pmove.c:1255-1302 (PM_CrashLand's five landing events) and
# code/cgame/cg_event.c:820-927 (what a client does with each).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
## The tier a landing is published as, from the pmove event that raised it. The server's
## session and a client's own predicted body both read this table, so they name a landing
## alike. Only the original's movement rules raise these events.
extends RefCounted

const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")

const VERY_SHORT := "very_short"
const SHORT := "short"
const MEDIUM := "medium"
const FAR := "far"
const VERY_FAR := "very_far"
## Least to most.
const TIERS: PackedStringArray = [VERY_SHORT, SHORT, MEDIUM, FAR, VERY_FAR]

const BY_EVENT: Dictionary = {
	SourcePmove.EV_FALL_VERY_SHORT: VERY_SHORT,
	SourcePmove.EV_FALL_SHORT: SHORT,
	SourcePmove.EV_FALL_MEDIUM: MEDIUM,
	SourcePmove.EV_FALL_FAR: FAR,
	SourcePmove.EV_FALL_VERY_FAR: VERY_FAR,
}


## "" for an event that is not a landing.
static func of_event(event_name: String) -> String:
	return str(BY_EVENT.get(event_name, ""))


## Oldest first.
static func of_events(events: Array) -> PackedStringArray:
	var tiers := PackedStringArray()
	for event: Variant in events:
		if event is SourcePmove.Event:
			var tier: String = of_event((event as SourcePmove.Event).name)
			if not tier.is_empty():
				tiers.append(tier)
	return tiers
