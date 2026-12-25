# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_cmds.c Cmd_CallVote_f
# (:1833-1865, :2082-2083); code/game/g_main.c:322-324 for g_voteMinLevelTime,
# g_voteDelay and g_maxVote.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## How soon and how often one player may call a vote. Counts start again with each match.

const START_WAIT_MS := 40000
const CALL_GAP_MS := 60000
const MAX_CALLS := 4

var _began_ms: int = 0
var _calls: Dictionary[int, int] = {}
var _last_call_ms: Dictionary[int, int] = {}


func refusal(caller: int, now_ms: int) -> Dictionary:
	if now_ms < _began_ms + START_WAIT_MS:
		return _refused("match_just_began", _began_ms + START_WAIT_MS - now_ms)
	if _calls.get(caller, 0) >= MAX_CALLS:
		return _refused("too_many_calls", 0)
	if _last_call_ms.has(caller) and now_ms < _last_call_ms[caller] + CALL_GAP_MS:
		return _refused("called_too_soon", _last_call_ms[caller] + CALL_GAP_MS - now_ms)
	return _refused("", 0)


func called(caller: int, now_ms: int) -> void:
	_calls[caller] = _calls.get(caller, 0) + 1
	_last_call_ms[caller] = now_ms


func match_began(now_ms: int) -> void:
	_began_ms = now_ms
	_calls.clear()
	_last_call_ms.clear()


func forget(caller: int) -> void:
	_calls.erase(caller)
	_last_call_ms.erase(caller)


## Rounded up, where the original rounds down: a player who waits as told is not refused again.
func _refused(reason: String, wait_ms: int) -> Dictionary:
	return {"reason": reason, "wait_seconds": ceili(wait_ms / 1000.0)}
