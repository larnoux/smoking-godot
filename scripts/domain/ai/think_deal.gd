# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Accumulate shared think credit in whole milliseconds per living bot and spend one
## interval per turn in roster order. Only living seats with a brain enter the ring.
## No wall clock or random draws may affect the deal.
extends RefCounted

const ThinkRate = preload("res://scripts/domain/ai/think_rate.gd")

## Milliseconds the living bots have earned and no think has spent.
var credit: int = 0
## The roster index the next think is looked for from.
var cursor: int = 0
## Bot id -> true, in the order dealt. Cleared in place, never replaced: owners lend these tables out.
var due: Dictionary = {}
## Bot id -> true for the bots the next tick's deal could reach, so their aim arrives on this one.
var arriving: Dictionary = {}
## The `elapsed` of the last three dealt ticks, newest first; 0 for a tick there has not been.
var _elapsed_1: int = 0
var _elapsed_2: int = 0
var _elapsed_3: int = 0


func restart() -> void:
	credit = 0
	cursor = 0
	due.clear()
	arriving.clear()
	_elapsed_1 = 0
	_elapsed_2 = 0
	_elapsed_3 = 0


func is_due(id: String) -> bool:
	return due.has(id)


func is_arriving(id: String) -> bool:
	return arriving.has(id)


## Once a tick, before the bots' turns. An interval of 0 deals nothing and keeps nothing.
func begin_tick(elapsed: int, interval_ms: int, roster: Array[String], in_ring: Callable) -> void:
	due.clear()
	arriving.clear()
	if interval_ms <= 0:
		return
	_elapsed_3 = _elapsed_2
	_elapsed_2 = _elapsed_1
	_elapsed_1 = elapsed
	var elapsed_peak: int = maxi(_elapsed_1, maxi(_elapsed_2, _elapsed_3))
	var living: int = 0
	for id: String in roster:
		if in_ring.call(id):
			living += 1
	if living == 0:
		return
	var interval: int = maxi(interval_ms, elapsed)
	# Left-over credit is cut short of an interval before the tick's own is added: after the interval is
	# shortened, the tick could otherwise deal one bot more than ceil(living x elapsed / interval).
	credit = mini(credit, interval - 1) + living * elapsed
	var seats: int = roster.size()
	var dealt: int = 0
	while credit >= interval and dealt < living:
		for _seat: int in seats:
			cursor = cursor % seats
			var id: String = roster[cursor]
			cursor += 1
			if in_ring.call(id):
				due[id] = true
				break
		credit -= interval
		dealt += 1
	_mark_arriving(interval_ms, living, elapsed_peak, roster, in_ring)


## The most generous guess at the next tick's deal: the longest of the last three ticks and the shortest
## interval the stretch could move to. A bot marked and not dealt arrives a tick early and holds its aim.
func _mark_arriving(interval_ms: int, living: int, elapsed_peak: int, roster: Array[String], in_ring: Callable) -> void:
	var interval: int = maxi(1, ThinkRate.soonest_ms(interval_ms))
	var reach: int = mini(living, (mini(credit, interval - 1) + living * elapsed_peak) / interval)
	var seats: int = roster.size()
	var offset: int = 0
	while reach > 0 and offset < seats:
		var id: String = roster[(cursor + offset) % seats]
		offset += 1
		if in_ring.call(id):
			arriving[id] = true
			reach -= 1


## Milliseconds until the deal reaches bot `id` again, as things stand at its think: its place among the
## living from the cursor, the credit in hand, and what three ticks earn (a 60 Hz match runs 16, 17, 17 ms,
## and one of them alone is off by a tick in six). At least a tick, at most an interval and a tick.
func wait_ms(id: String, elapsed: int, interval: int, roster: Array[String], in_ring: Callable) -> int:
	var seats: int = roster.size()
	var living: int = 0
	var place: int = 0
	for offset: int in seats:
		var other: String = roster[(cursor + offset) % seats]
		if in_ring.call(other):
			living += 1
			if other == id:
				place = living
	if place == 0 or elapsed <= 0:
		return interval
	var span: int = 3 * elapsed
	if _elapsed_1 == elapsed and _elapsed_2 > 0 and _elapsed_3 > 0:
		span = _elapsed_1 + _elapsed_2 + _elapsed_3
	var earned: int = living * span
	var ticks: int = maxi(1, (3 * (place * interval - mini(credit, interval - 1)) + earned - 1) / earned)
	return clampi(ticks * span / 3, elapsed, interval + elapsed)
