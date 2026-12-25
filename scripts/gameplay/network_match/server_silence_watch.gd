# SPDX-License-Identifier: GPL-2.0-or-later
## Whether a server that streams snapshots has gone quiet, and what the player is told.
## The caller owns the clock and the snapshot arrival time; this only judges the gap.
extends RefCounted

const ANSWERING: int = 0
const WARNED: int = 1
## The match is no longer treated as live.
const LOST: int = 2

var warning_ms: float = 1000.0
var lost_ms: float = 4000.0
## The gap the last `observe` judged.
var silent_ms: float = 0.0
var _state: int = ANSWERING


func configure(warning: float, lost: float) -> void:
	warning_ms = warning
	lost_ms = lost


func observe(now_ms: float, last_snapshot_ms: float) -> int:
	silent_ms = maxf(0.0, now_ms - last_snapshot_ms)
	if silent_ms >= lost_ms:
		_state = LOST
	elif silent_ms >= warning_ms:
		_state = WARNED
	else:
		_state = ANSWERING
	return _state


func state() -> int:
	return _state


func reset() -> void:
	_state = ANSWERING
	silent_ms = 0.0


func notice(silent: float) -> String:
	if _state >= LOST:
		return "The server has stopped answering (%d s).\n\nYou can still walk, but nothing else you do reaches it." % int(silent / 1000.0)
	return "The server has not answered for %.1f s" % (silent / 1000.0)
