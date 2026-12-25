# SPDX-License-Identifier: GPL-2.0-or-later
## Numbers pending client requests and remembers the requested gun or side for refusals.
## The client supplies the time and decoded answer kind, then acts on the result.
extends RefCounted

## The server's `TEAM_SWITCH_COOLDOWN_MS` (`g_cmds.c:1153`) counted on the client's own clock,
## which cannot read the match clock; the server still decides and answers `too_soon`.
const TEAM_SWITCH_WAIT_MS: int = 5000
## A selection the server never answers (a dropped connection) is not kept: the oldest goes.
const PENDING_SELECTIONS_LIMIT: int = 16

const ASK_OTHER: int = 0
const ASK_TEAM: int = 1
const ASK_PURCHASE: int = 2

## The answer only said whether the ask took, which the owner state and snapshot show anyway.
const OUTCOME_NOTHING: int = 0
## `outcome_record` is what was asked plus `reason`.
const OUTCOME_SELECTION_REFUSED: int = 1
## The wait has started.
const OUTCOME_TEAM_ACCEPTED: int = 2
## `outcome_ask` is the side that was asked for.
const OUTCOME_TEAM_REFUSED: int = 3
## Accepted or not; `outcome_record` is its transaction.
const OUTCOME_PURCHASE: int = 4

## `intents_sent` is the sender's.
const COUNTERS: Dictionary = {"intent_results": 0, "intents_refused": 0, "selections_refused": 0}

var counters: Dictionary = {}
## Never reset: an answer to an ask of the match before must not find an ask of this one.
var request: int = 0
## Its own counter; nothing of an admin command is kept.
var admin_request: int = 0
var pending_selections: Dictionary = {}
## request number -> the token a `team` intent asked for.
var pending_team_asks: Dictionary = {}
## For tests and logs.
var last_result: Dictionary = {}
## Client clock, milliseconds.
var team_switch_ready_msec: int = 0
## A new record each `resolve`; empty unless a selection was refused or a purchase answered.
var outcome_record: Dictionary = {}
## "" unless the last `resolve` answered `OUTCOME_TEAM_REFUSED` and found the ask.
var outcome_ask: String = ""

var _token_limit: int = 0


## `ledger` is written, not copied; a key of `COUNTERS` it lacks is added.
func _init(ledger: Dictionary, token_limit: int) -> void:
	counters = ledger
	for key: String in COUNTERS:
		if not counters.has(key):
			counters[key] = COUNTERS[key]
	_token_limit = token_limit


func tokens_fit(tokens: Array) -> bool:
	for token: Variant in tokens:
		if str(token).is_empty() or str(token).length() > _token_limit:
			return false
	return true


func next_request() -> int:
	request += 1
	return request


func next_admin_request() -> int:
	admin_request += 1
	return admin_request


func await_selection(sent_request: int, selection: Dictionary) -> void:
	pending_selections[sent_request] = selection
	while pending_selections.size() > PENDING_SELECTIONS_LIMIT:
		pending_selections.erase(pending_selections.keys()[0])


func await_team(sent_request: int, token: String) -> void:
	pending_team_asks[sent_request] = token


## A selection waiting under the answer's number decides first, whatever kind `ask` says.
## A purchase's answer becomes the transaction with `accepted`, `reason`, `request` and
## `item_id` beside it.
func resolve(event: Dictionary, ask: int, now_msec: int) -> int:
	outcome_record = {}
	outcome_ask = ""
	counters.intent_results += 1
	last_result = event
	if not bool(event.get("accepted", false)):
		counters.intents_refused += 1
	var selection: Variant = pending_selections.get(int(event.get("request", -1)))
	pending_selections.erase(int(event.get("request", -1)))
	if selection is Dictionary:
		if not bool(event.get("accepted", false)):
			counters.selections_refused += 1
			var refused: Dictionary = (selection as Dictionary).duplicate()
			refused["reason"] = str(event.get("reason", ""))
			outcome_record = refused
			return OUTCOME_SELECTION_REFUSED
		return OUTCOME_NOTHING
	if ask == ASK_TEAM:
		var asked: String = str(pending_team_asks.get(int(event.get("request", -1)), ""))
		pending_team_asks.erase(int(event.get("request", -1)))
		if bool(event.get("accepted", false)):
			team_switch_ready_msec = now_msec + TEAM_SWITCH_WAIT_MS
			return OUTCOME_TEAM_ACCEPTED
		outcome_ask = asked
		return OUTCOME_TEAM_REFUSED
	if ask != ASK_PURCHASE:
		return OUTCOME_NOTHING
	var answered: int = int(event.get("request", -1))
	var carried: Variant = event.get("transaction", {})
	var transaction: Dictionary = (carried as Dictionary).duplicate(true) if carried is Dictionary else {}
	transaction["accepted"] = bool(event.get("accepted", false))
	transaction["reason"] = str(event.get("reason", transaction.get("reason", "")))
	transaction["request"] = answered
	transaction["item_id"] = str(event.get("item_id", ""))
	outcome_record = transaction
	return OUTCOME_PURCHASE


func team_wait_ms(now_msec: int) -> int:
	return maxi(0, team_switch_ready_msec - now_msec)


## For a new match. The request numbers are kept, so a late answer from before finds nothing.
func forget() -> void:
	pending_selections.clear()
	pending_team_asks.clear()
	last_result = {}
	team_switch_ready_msec = 0
	outcome_record = {}
	outcome_ask = ""
