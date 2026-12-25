# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version2 or later, WITHOUT ANY WARRANTY.
## How often the bots think: a fixed interval (the original's `bot_thinktime`, 0 thinks every tick), or one
## stretched against a tick budget while ticks cost too much and given back as the load falls. Only the bots
## give: movement, weapons and the network keep the 60 Hz tick.
extends RefCounted

const MIN_MS: int = 100
const MAX_MS: int = 250
const STEP_MS: int = 10


class Rate extends RefCounted:
	var interval_ms: int = MIN_MS

	func adapt(_spent_us: int) -> void:
		pass

	func restart() -> void:
		pass


class Fixed extends Rate:
	pass


class Adaptive extends Rate:
	## What a tick may cost: about three quarters of a 60 Hz frame, leaving the renderer the rest.
	var budget_us: int = 12000
	## Calls after a start or a restart that are not fed: every bot thinks on a match's first tick, and that one
	## tick would otherwise send the interval straight to its ceiling.
	var settle_ticks: int = 30
	## The interval moves at most once in this many calls, so it neither crosses its range in a quarter second
	## nor reverses several times a second.
	var step_ticks: int = 6
	## Smoothed, so neither one heavy tick nor one cheap one moves the interval. It outlives a restart.
	var cost_us: float = 0.0
	var _calls: int = 0
	var _last_step: int = -1000000

	func adapt(spent_us: int) -> void:
		if interval_ms <= 0:
			return
		_calls += 1
		if _calls <= settle_ticks:
			return
		cost_us = float(spent_us) if cost_us <= 0.0 else lerpf(cost_us, float(spent_us), 0.1)
		if _calls - _last_step < step_ticks:
			return
		var before: int = interval_ms
		if cost_us > float(budget_us):
			interval_ms = mini(MAX_MS, interval_ms + STEP_MS)
		elif cost_us < float(budget_us) * 0.8:
			interval_ms = maxi(MIN_MS, interval_ms - STEP_MS)
		if interval_ms != before:
			_last_step = _calls

	func restart() -> void:
		_calls = 0
		_last_step = -1000000


## `stretch` is the one adaptive rate its owner keeps, so its settings and smoothed cost survive the stretch
## being switched off and on; the interval moves across with the switch.
static func select(adaptive: bool, interval_ms: int, stretch: Adaptive) -> Rate:
	var rate: Rate = stretch if adaptive else Fixed.new()
	rate.interval_ms = interval_ms
	return rate


## The shortest interval the next tick could be dealt at: the stretch may take one step off above its floor.
static func soonest_ms(interval_ms: int) -> int:
	return interval_ms - STEP_MS if interval_ms > MIN_MS else interval_ms
