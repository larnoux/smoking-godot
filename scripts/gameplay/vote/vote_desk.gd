# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The server's whole vote: who may call one, how it stands, when it lands. It knows no network and
## no match; `port` answers for both, and the methods it must have are those of `Port` in
## `vote_server_link.gd`.

const MatchVote = preload("res://scripts/domain/vote/match_vote.gd")
const VoteLimits = preload("res://scripts/domain/vote/vote_limits.gd")
const VotePackage = preload("res://scripts/domain/vote/vote_package.gd")
const ServerConsoleLines = preload("res://scripts/domain/network_match/server_console_lines.gd")
const VoteCodec = preload("res://scripts/adapters/network_match/vote_codec.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MAX_REQUESTS_PER_SECOND := 10
const RESEND_MS := 1000

var enabled: bool = true

var _port: Object
var _vote: MatchVote = MatchVote.new()
var _limits: VoteLimits = VoteLimits.new()
var _last_id: int = 0
var _request_stamps: Dictionary[int, Array] = {}
## The last state everybody was sent, without its clock.
var _shown: Array = []
var _unsent_ms: int = 0
## The rematch gave way to the passed package, which must land before the tick is over.
var _lands_now: bool = false


func _init(port: Object) -> void:
	_port = port
	_shown = _tally()


## False for a packet that is no vote request.
func receive(peer: int, packet: PackedByteArray) -> bool:
	var asked: Dictionary = {}
	var act: Callable
	match WireCommon.message_id(packet):
		VoteCodec.MSG_VOTE_CALL:
			asked = VoteCodec.decode_call(packet)
			act = _call_vote
		VoteCodec.MSG_VOTE_CAST:
			asked = VoteCodec.decode_cast(packet)
			act = _cast
		VoteCodec.MSG_VOTE_HOST:
			asked = VoteCodec.decode_host(packet)
			act = _obey_host
	if asked.is_empty():
		return false
	var verdict: Dictionary = _verdict("too_fast") if _is_too_fast(peer) else act.call(peer, asked)
	var reason: String = verdict["reason"]
	_port.send(peer, VoteCodec.encode_result(asked["request"], reason.is_empty(), reason, verdict["wait_seconds"]))
	return true


func tick(elapsed_ms: int) -> void:
	if _vote.phase() != MatchVote.PHASE_IDLE:
		_advance(elapsed_ms)
	if _tally() != _shown or _unsent_ms >= RESEND_MS:
		_broadcast(_state())


func joined(peer: int) -> void:
	_port.send(peer, VoteCodec.encode_state(_state()))


func left(peer: int) -> void:
	_limits.forget(peer)
	_request_stamps.erase(peer)


## A passed package survives it: it is checked again against the new match when it lands.
func match_began() -> void:
	_limits.match_began(_port.now_ms())
	if _vote.phase() == MatchVote.PHASE_OPEN:
		_end("cancelled", "match_changed")


## True when a passed package lands this tick in place of the rematch. One that cannot leaves the
## rematch to happen, or the results would stay up for ever.
func match_ending() -> bool:
	_lands_now = _vote.phase() == MatchVote.PHASE_PASSED and not _awaits_a_match() and not _port.host_is_applying() \
			and str(_checked(_vote.package()["changes"], _vote.package()["bots"])["reason"]).is_empty()
	return _lands_now


func _call_vote(peer: int, asked: Dictionary) -> Dictionary:
	var verdict: Dictionary = _call_refusal(peer)
	if not str(verdict["reason"]).is_empty():
		return verdict
	var package: Dictionary = _checked(asked["changes"])
	if not str(package["reason"]).is_empty():
		return _verdict(package["reason"])
	_last_id += 1
	_limits.called(peer, _port.now_ms())
	_vote.open(_last_id, peer, _port.name_of(peer), package, _port.voters())
	print(ServerConsoleLines.vote_called(_last_id, _vote.by(), package["lines"]))
	return verdict


func _call_refusal(peer: int) -> Dictionary:
	if not enabled:
		return _verdict("voting_off")
	if not _port.is_playing():
		return _verdict("not_playing")
	if not (_port.voters() as Array[int]).has(peer):
		return _verdict("not_a_voter")
	if _vote.phase() != MatchVote.PHASE_IDLE:
		return _verdict("vote_running")
	if _port.host_is_applying():
		return _verdict("change_coming")
	return _limits.refusal(peer, _port.now_ms())


func _cast(peer: int, asked: Dictionary) -> Dictionary:
	return _verdict(_vote.cast(peer, asked["vote"], asked["yes"]))


func _obey_host(peer: int, asked: Dictionary) -> Dictionary:
	if not _port.is_host(peer):
		return _verdict("not_host")
	var is_running: bool = _vote.phase() != MatchVote.PHASE_IDLE
	match asked["op"]:
		"cancel":
			if not is_running:
				return _verdict("no_vote")
			_end("cancelled", "host")
		"enable":
			enabled = true
		"disable":
			enabled = false
			if is_running:
				_end("cancelled", "voting_off")
	return _verdict("")


func _advance(elapsed_ms: int) -> void:
	if _port.host_is_applying():
		_end("cancelled", "change_coming")
		return
	_vote.set_voters(_port.voters())
	_unsent_ms += elapsed_ms
	match _vote.advance(_clock_step(elapsed_ms)):
		"passed":
			print(ServerConsoleLines.vote_went(_vote.id(), "passed", ""))
		"failed":
			_end("failed", "")
		"land":
			var reason: String = _land()
			_end("landed" if reason.is_empty() else "refused", reason)


func _clock_step(elapsed_ms: int) -> int:
	if _lands_now:
		return _vote.remaining_ms()
	return 0 if _awaits_a_match() else elapsed_ms


## Limits and seats belong to a match being played, so over the results they wait for the next one.
func _awaits_a_match() -> bool:
	return _vote.phase() == MatchVote.PHASE_PASSED and not _port.is_playing() \
			and VotePackage.live_changes(_vote.package()["changes"]).any(
				func(change: Dictionary) -> bool: return change["op"] != "restart_match")


func _land() -> String:
	var package: Dictionary = _checked(_vote.package()["changes"], _vote.package()["bots"])
	if not str(package["reason"]).is_empty():
		return package["reason"]
	var changes: Array[Dictionary] = package["changes"]
	return _port.land(VotePackage.live_changes(changes), VotePackage.reconfigure_change(changes), _vote.by())


## `VotePackage.check` against the match as it stands, and then what only the match itself knows.
func _checked(changes: Array, bots: Dictionary = {}) -> Dictionary:
	var package: Dictionary = VotePackage.check(changes, _port.admin_state(), bots)
	if str(package["reason"]).is_empty() and not VotePackage.bots_fit(package["changes"], _port.bots_to_wake()):
		package["reason"] = "no_bot_slot"
	if str(package["reason"]).is_empty():
		package["reason"] = _port.rebuild_refusal(VotePackage.reconfigure_change(package["changes"]))
	return package


## The ended state goes out once, so what is shown from here on is already the idle one.
func _end(outcome: String, reason: String) -> void:
	print(ServerConsoleLines.vote_went(_vote.id(), outcome, reason))
	_broadcast(_state().merged({"phase": VoteCodec.PHASE_ENDED, "outcome": outcome, "reason": reason}, true))
	_vote.clear()
	_lands_now = false
	_shown = _tally()


func _broadcast(state: Dictionary) -> void:
	_port.broadcast(VoteCodec.encode_state(state))
	_shown = _tally()
	_unsent_ms = 0


func _tally() -> Array:
	return [enabled, _vote.id(), _vote.phase(), _vote.yes(), _vote.no(), _vote.voter_count()]


func _state() -> Dictionary:
	return {
		"enabled": enabled, "vote": _vote.id(), "phase": _vote.phase(), "by": _vote.by(),
		"lines": _vote.package().get("lines", []), "yes": _vote.yes(), "no": _vote.no(),
		"voters": _vote.voter_count(), "remaining_ms": _vote.remaining_ms(),
	}


func _is_too_fast(peer: int) -> bool:
	var now_ms: int = _port.now_ms()
	var recent: Array = _request_stamps.get(peer, []).filter(func(stamp: int) -> bool: return now_ms - stamp < 1000)
	_request_stamps[peer] = recent
	if recent.size() >= MAX_REQUESTS_PER_SECOND:
		return true
	recent.append(now_ms)
	return false


static func _verdict(reason: String) -> Dictionary:
	return {"reason": reason, "wait_seconds": 0}
