# SPDX-License-Identifier: GPL-2.0-or-later
## What the setup screen's spawn pool and sight cone rows hold for a given filter or config.
extends RefCounted

const SpawnProvenance = preload("res://scripts/domain/maps/spawn_provenance.gd")
const BotViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")

## What each `match.spawn_kinds` id means to `spawn_provenance.gd`; an empty array is no
## restriction. The labels are in `settings.json`.
const SPAWN_KINDS_BY_ID: Dictionary = {
	"mapper_own": ["authored", "authored_nobots", "team"],
	"all": [],
	"authored": ["authored"],
	"authored_nobots": ["authored", "authored_nobots"],
	"nobots": ["authored_nobots"],
	"derived": ["derived"],
	"team": ["team"],
}


static func spawn_kinds_for(id: String) -> PackedStringArray:
	var kinds := PackedStringArray()
	for kind: Variant in SPAWN_KINDS_BY_ID.get(id, []) as Array:
		kinds.append(str(kind))
	return kinds


## The command line can set the filter too; one that matches no row shows the default.
static func configured_spawn_kinds(current: PackedStringArray) -> String:
	for id: Variant in SPAWN_KINDS_BY_ID:
		if same_kinds(spawn_kinds_for(str(id)), current):
			return str(id)
	return "mapper_own"


static func same_kinds(left: PackedStringArray, right: PackedStringArray) -> bool:
	if left.size() != right.size():
		return false
	for kind: String in left:
		if not right.has(kind):
			return false
	return true


## Anything but the play default, or the load-test pool, whose hazard is being forgotten. A
## warning on every visit would train the player to ignore it.
static func spawn_filter_is_unusual(load_test: bool, allowed: PackedStringArray) -> bool:
	return load_test or not same_kinds(allowed,
		PackedStringArray(SpawnProvenance.PLAY_DEFAULT))


## The last cone started, snapped to the nearest declared choice.
static func configured_cone(config: Dictionary) -> float:
	var wanted: float = float(config.get("sight_cone_degrees", BotViewCone.DEFAULT_DEGREES))
	var nearest: float = BotViewCone.DEFAULT_DEGREES
	for degrees: float in BotViewCone.CHOICES:
		if absf(degrees - wanted) < absf(nearest - wanted):
			nearest = degrees
	return nearest
