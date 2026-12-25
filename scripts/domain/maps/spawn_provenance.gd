# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Which population a start came from (`kind_of`), and the process-wide launch filter
## that restricts a match to some of them. Empty means every kind: a filter only
## restricts. A host seating a match applies `PLAY_DEFAULT` unless a human chose; tools,
## bakes and suites stay unfiltered.

## In the order a report prints them.
const KINDS: Array[String] = ["authored", "authored_nobots", "derived", "team"]

## Every population except `derived`, the only one whose hand review found bad starts.
const PLAY_DEFAULT: Array[String] = ["authored", "authored_nobots", "team"]

## `participant_roster.MAX_BOTS` bots plus one human. `map_arena` refuses a filtered pool
## with fewer proven starts than the match needs, rather than serving the full pool.
const ROSTER_SEATS: int = 21

## Empty is every kind. Read by `map_arena.usable_records`.
static var _allowed := PackedStringArray()

## `ROSTER_SEATS` until a host that knows its roster says otherwise.
static var _required_seats: int = ROSTER_SEATS

## Whether a human named the populations (setup screen, `--spawn-kinds=`, `restrict_to`);
## `apply_play_default` reads only this. `all` is a choice like any other.
static var _chosen: bool = false


static func load_test() -> bool:
	return false


static func required_seats() -> int:
	return _required_seats


static func require_seats(seats: int) -> void:
	_required_seats = maxi(1, seats)


static func reset_seats() -> void:
	_required_seats = ROSTER_SEATS


## Empty for all kinds.
static func allowed() -> PackedStringArray:
	return _allowed.duplicate()


static func active() -> bool:
	return not _allowed.is_empty()


## Records a human choice. Empty, or every kind, clears the restriction.
static func restrict_to(kinds: PackedStringArray) -> void:
	_set_allowed(kinds)
	_chosen = true


static func chosen() -> bool:
	return _chosen


## Only for a host about to play a game. Idempotent: it never records a choice. Returns
## the banner line.
static func apply_play_default() -> String:
	if not _chosen:
		_set_allowed(PackedStringArray(PLAY_DEFAULT))
	return describe()


static func clear() -> void:
	_allowed = PackedStringArray()
	_chosen = false


## Restricts without recording a choice.
static func _set_allowed(kinds: PackedStringArray) -> void:
	var kept := PackedStringArray()
	for kind: String in kinds:
		var cleaned := kind.strip_edges().to_lower()
		if KINDS.has(cleaned) and not kept.has(cleaned):
			kept.append(cleaned)
	_allowed = PackedStringArray() if kept.size() == KINDS.size() else kept


## `tier` before `origin`: a team point carrying `nobots` is `team`, not `authored_nobots`.
static func kind_of(record: Dictionary) -> String:
	var tier := str(record.get("tier", "")).to_lower()
	if tier == "derived":
		return "derived"
	if tier == "team":
		return "team"
	var origin := str(record.get("origin", "")).to_lower()
	return origin if KINDS.has(origin) else "authored"


static func permits(record: Dictionary) -> bool:
	if _allowed.is_empty():
		return true
	return _allowed.has(kind_of(record))


## Every kind is a key, so a report prints a zero rather than a hole.
static func census(records: Array) -> Dictionary:
	var counts := {}
	for kind: String in KINDS:
		counts[kind] = 0
	for raw: Variant in records:
		var record := raw as Dictionary
		if record == null:
			continue
		var kind := kind_of(record)
		counts[kind] = int(counts.get(kind, 0)) + 1
	return counts


## A comma-separated list of kinds, or `all`: `{"kinds", "error"}`. An unknown word is an
## error, never skipped, so a typo cannot quietly widen the pool.
static func parse(text: String) -> Dictionary:
	var kinds := PackedStringArray()
	var cleaned := text.strip_edges().to_lower()
	if cleaned.is_empty() or cleaned == "all":
		return {"kinds": kinds, "error": ""}
	for raw: String in cleaned.split(",", false):
		var word := raw.strip_edges()
		if word.is_empty():
			continue
		if not KINDS.has(word):
			return {"kinds": PackedStringArray(),
				"error": "unknown spawn kind '%s'; expected any of %s, or 'all'"
					% [word, ", ".join(KINDS)]}
		if not kinds.has(word):
			kinds.append(word)
	return {"kinds": kinds, "error": ""}


static func apply_command_line(arguments: PackedStringArray) -> String:
	for argument: String in arguments:
		if not argument.begins_with("--spawn-kinds="):
			continue
		var parsed := parse(argument.trim_prefix("--spawn-kinds="))
		if not str(parsed["error"]).is_empty():
			return str(parsed["error"])
		restrict_to(parsed["kinds"] as PackedStringArray)
		return ""
	return ""


static func describe() -> String:
	var filter := "every start (no filter)" if _allowed.is_empty() \
		else "only " + ", ".join(_allowed)
	return filter
