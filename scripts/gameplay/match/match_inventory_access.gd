# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/gameplay/contracts/inventory_access.gd"
## Lends the economy reusable facts. Bind the four seat tables once and mutate in place.
## Read bookkeeping on every call because it replaces its own roster, rules, scores and
## alive table even though the bookkeeping object survives.

var _participants: Dictionary
## Human slots nobody currently occupies.
var _vacant: Dictionary
## Bot slots asleep.
var _dormant: Dictionary
## A round mode's corpses, still on their sides.
var _round_spectators: Dictionary
var _match: RefCounted
var _events: Signal
var _owner_id: Callable
var _is_paused: Callable
## Answers the spectator state, or null; the mode's installation creates it after the economy.
var _spectators_now: Callable

var _actor: Dictionary = {
	"id": "", "slot": -1, "alive": false, "vacant": false, "dormant": false,
	"spectating": false, "team_spectator": false,
}
var _mode: Dictionary = {
	"phase": "", "paused": false, "gametype": 0, "default_id": "", "participant_ids": null,
	"score": 0,
}
## The answer for an id outside the roster. Read-only, so a caller that writes into it is
## stopped there instead of changing every later answer.
var _none: Dictionary = {}


func _init(
		participant_table: Dictionary, vacant_seats: Dictionary, dormant_seats: Dictionary,
		round_spectators: Dictionary, match_bookkeeping: RefCounted, event_signal: Signal,
		owner_id: Callable, is_paused: Callable, spectators_now: Callable) -> void:
	_participants = participant_table
	_vacant = vacant_seats
	_dormant = dormant_seats
	_round_spectators = round_spectators
	_match = match_bookkeeping
	_events = event_signal
	_owner_id = owner_id
	_is_paused = is_paused
	_spectators_now = spectators_now
	_none.make_read_only()


func actor_facts(id: String) -> Dictionary:
	if not _participants.has(id):
		return _none
	var slot: int = (_match.participant_ids as Array).find(id)
	var spectators: RefCounted = _spectators_now.call()
	_actor["id"] = id
	_actor["slot"] = slot
	_actor["alive"] = bool(_match.alive.get(id, false))
	_actor["vacant"] = _vacant.has(id)
	_actor["dormant"] = _dormant.has(id)
	_actor["spectating"] = spectators != null and bool(spectators.is_spectating(slot))
	_actor["team_spectator"] = _round_spectators.has(id)
	return _actor


func loadout_for(id: String) -> RefCounted:
	if not _participants.has(id):
		return null
	return _participants[id].loadout


func mode_facts(id: String) -> Dictionary:
	_mode["phase"] = _match.phase
	_mode["paused"] = bool(_is_paused.call())
	_mode["gametype"] = int(_match.gametype())
	_mode["default_id"] = str(_owner_id.call())
	_mode["participant_ids"] = _match.participant_ids
	_mode["score"] = int(_match.scores.get(id, 0))
	return _mode


## Duel's kill tally. A rules object keeps one when it answers `apply_frag_for_death`, the same
## test the bookkeeping uses; the tally counts by roster index.
func kill_tally_of(id: String) -> int:
	var rules: Variant = _match.get("rules")
	if rules == null or not (rules as Object).has_method("apply_frag_for_death"):
		return 0
	var slot: int = (_match.participant_ids as Array).find(id)
	if slot < 0:
		return 0
	return int((rules as Object).call("frags_of", slot))


func publish(event: Dictionary) -> void:
	_events.emit(event)
