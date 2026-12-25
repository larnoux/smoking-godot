# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## A client's side of match voting: the vote the server last described, this player's answer to it
## and the package they are drafting. No nodes and no link: `send(bytes)` is the caller's.

signal changed()
signal refused(text: String)

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const MatchVote = preload("res://scripts/domain/vote/match_vote.gd")
const VoteCodec = preload("res://scripts/adapters/network_match/vote_codec.gd")
const VoteDraft = preload("res://scripts/gameplay/vote/vote_draft.gd")
const VoteWords = preload("res://scripts/domain/vote/vote_words.gd")

const NO_ANSWER := -1

var draft: VoteDraft = VoteDraft.new()

var _send: Callable
var _base_state: Callable
var _is_host: Callable
var _state: Dictionary = _idle(false)
var _last_request: int = 0
var _call_request: int = 0
var _cast_request: int = 0
## A call was accepted and its vote has not been seen open yet.
var _expects_own_vote: bool = false
var _answered_vote: int = 0
var _answer: int = NO_ANSWER


## `base_state` answers the match as an admin state, {} while there is none to vote on.
func _init(send: Callable, base_state: Callable, is_the_host: Callable) -> void:
	_send = send
	_base_state = base_state
	_is_host = is_the_host


func receive(packet: PackedByteArray) -> void:
	var state_heard: Dictionary = VoteCodec.decode_state(packet)
	if not state_heard.is_empty():
		_state = state_heard
		_claim_own_vote()
		changed.emit()
		return
	var result: Dictionary = VoteCodec.decode_result(packet)
	if not result.is_empty():
		_settle(result)


## Emits `changed` when a new second begins.
func advance(elapsed_ms: int) -> void:
	var before: int = _state["remaining_ms"]
	var left: int = maxi(0, before - maxi(0, elapsed_ms))
	_state["remaining_ms"] = left
	if floori(left / 1000.0) != floori(before / 1000.0):
		changed.emit()


## A new match. Whether voting is on belongs to the server, not to the match.
func forget() -> void:
	draft.clear()
	_state = _idle(is_enabled())
	_call_request = 0
	_cast_request = 0
	_expects_own_vote = false
	_answered_vote = 0
	changed.emit()


func state() -> Dictionary:
	return _state


func base_state() -> Dictionary:
	return _base_state.call()


func is_host() -> bool:
	return bool(_is_host.call())


func is_enabled() -> bool:
	return bool(_state["enabled"])


func is_running() -> bool:
	return _state["phase"] == MatchVote.PHASE_OPEN or _state["phase"] == MatchVote.PHASE_PASSED


func is_calling() -> bool:
	return _call_request != 0


func can_call() -> bool:
	return not is_host() and call_refusal().is_empty()


## Why nobody can call a vote now, as a `VoteWords` reason.
func call_refusal() -> String:
	if not is_enabled():
		return "voting_off"
	if is_running():
		return "vote_running"
	return "not_playing" if base_state().is_empty() else ""


func can_answer() -> bool:
	return _state["phase"] == MatchVote.PHASE_OPEN and my_answer() == NO_ANSWER and not _is_watching()


func my_answer() -> int:
	return _answer if _answered_vote != 0 and _answered_vote == _state["vote"] else NO_ANSWER


## Whether the call went out; the server's verdict comes later.
func call_vote() -> bool:
	if is_calling() or not can_call():
		return false
	var package: Dictionary = draft.view(base_state())
	if not str(package["reason"]).is_empty():
		refused.emit(VoteWords.refusal_text(package["reason"], 0))
		return false
	_call_request = _next_request()
	_send.call(VoteCodec.encode_call(_call_request, package["changes"]))
	changed.emit()
	return true


## `vote` is the one the player was asked about; 0 is whichever is running.
func answer(yes: bool, vote: int = 0) -> void:
	if not can_answer() or not _is_this_vote(vote):
		return
	_answered_vote = _state["vote"]
	_answer = int(yes)
	_cast_request = _next_request()
	_send.call(VoteCodec.encode_cast(_cast_request, _answered_vote, yes))
	changed.emit()


func cancel(vote: int = 0) -> void:
	if is_running() and _is_this_vote(vote):
		_order("cancel")


func set_enabled(on: bool) -> void:
	_order("enable" if on else "disable")


func _order(op: String) -> void:
	if is_host():
		_send.call(VoteCodec.encode_host(_next_request(), op))


func _settle(result: Dictionary) -> void:
	var request: int = result["request"]
	var accepted: bool = result["accepted"]
	if request == _call_request:
		_call_request = 0
		if accepted:
			draft.clear()
			_expects_own_vote = true
			_claim_own_vote()
	elif request == _cast_request and not accepted and result["reason"] != "already_voted":
		_answered_vote = 0
	if not accepted:
		refused.emit(VoteWords.refusal_text(result["reason"], result["wait_seconds"]))
	changed.emit()


## The server counts a caller's own vote as a yes. Its verdict and the vote may come in either order.
func _claim_own_vote() -> void:
	if _expects_own_vote and _state["phase"] == MatchVote.PHASE_OPEN:
		_expects_own_vote = false
		_answered_vote = _state["vote"]
		_answer = int(true)


func _is_this_vote(vote: int) -> bool:
	return vote == 0 or vote == _state["vote"]


func _is_watching() -> bool:
	var match_now: Dictionary = base_state()
	return AdminCommand.seat_for(match_now, int(match_now.get("viewer_slot", -1))).get("side") == "spectator"


func _next_request() -> int:
	_last_request += 1
	return _last_request


static func _idle(enabled: bool) -> Dictionary:
	return VoteCodec.decode_state(VoteCodec.encode_state({"enabled": enabled}))
