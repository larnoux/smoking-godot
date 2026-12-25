# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rule adaptation: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c CheckVote (:3578-3605);
# code/game/g_cmds.c Cmd_CallVote_f (:2076-2095) and Cmd_Vote_f (:2102-2145).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## One vote: who may answer, how it stands and when it lands. The owner supplies the time.
## Unlike the original, a vote fails only once a majority is out of reach, and an answer
## counts only while its voter is still here.

const LENGTH_MS := 30000
const LANDING_MS := 3000

const PHASE_IDLE := ""
const PHASE_OPEN := "open"
const PHASE_PASSED := "passed"

var _phase: String = PHASE_IDLE
var _id: int = 0
var _by: String = ""
var _package: Dictionary = {}
var _voters: Array[int] = []
var _answers: Dictionary[int, bool] = {}
var _remaining_ms: int = 0


func open(vote_id: int, called_by: int, caller_name: String, voted_package: Dictionary, voters: Array[int]) -> void:
	_phase = PHASE_OPEN
	_id = vote_id
	_by = caller_name
	_package = voted_package.duplicate(true)
	_voters = voters.duplicate()
	_answers = {called_by: true}
	_remaining_ms = LENGTH_MS


func cast(voter: int, vote_id: int, answer: bool) -> String:
	if _phase != PHASE_OPEN:
		return "no_vote"
	if vote_id != _id:
		return "stale_vote"
	if not _voters.has(voter):
		return "not_a_voter"
	if _answers.has(voter):
		return "already_voted"
	_answers[voter] = answer
	return ""


func set_voters(voters: Array[int]) -> void:
	_voters = voters.duplicate()


## "failed" and "land" end the vote, but what it was about stays readable until `clear`.
func advance(elapsed_ms: int) -> String:
	if _phase == PHASE_IDLE:
		return ""
	_remaining_ms = maxi(0, _remaining_ms - maxi(0, elapsed_ms))
	if _phase == PHASE_PASSED:
		return "" if _remaining_ms > 0 else _finish("land")
	var half: int = floori(_voters.size() / 2.0)
	# The time comes first, as in the original: a majority reached on the last tick is too late.
	if _remaining_ms == 0 or _voters.size() - no() <= half:
		return _finish("failed")
	if yes() > half:
		_phase = PHASE_PASSED
		_remaining_ms = LANDING_MS
		return "passed"
	return ""


func clear() -> void:
	_phase = PHASE_IDLE
	_id = 0
	_by = ""
	_package = {}
	_voters = []
	_answers = {}
	_remaining_ms = 0


func phase() -> String:
	return _phase


func id() -> int:
	return _id


func package() -> Dictionary:
	return _package


func by() -> String:
	return _by


func voter_count() -> int:
	return _voters.size()


func yes() -> int:
	return _count(true)


func no() -> int:
	return _count(false)


func remaining_ms() -> int:
	return _remaining_ms


func _count(answer: bool) -> int:
	var total: int = 0
	for voter: int in _voters:
		if _answers.has(voter) and _answers[voter] == answer:
			total += 1
	return total


func _finish(verdict: String) -> String:
	_phase = PHASE_IDLE
	_remaining_ms = 0
	return verdict
