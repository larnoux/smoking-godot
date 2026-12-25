# SPDX-License-Identifier: GPL-2.0-or-later
## Routes mode requests through individually replaceable callbacks.
## Bind the first three during construction and assign the rest afterwards.
extends RefCounted

var _rebind_mode_reads: Callable
var _match_seed: Callable
var _economy_now: Callable

var corpses_now_call: Callable
var world_items_now_call: Callable

var end_all_takeovers_call: Callable
var forget_auto_respawn_call: Callable
var release_round_spectators_call: Callable
var apply_pending_sides_call: Callable
var try_spawn_call: Callable
var service_respawns_call: Callable
var wait_behind_a_camera_call: Callable
var duel_leave_session_call: Callable
var sync_duel_waiting_call: Callable
var take_out_of_world_call: Callable
var clear_gatlings_call: Callable


func _init(rebind_mode_reads_call: Callable = Callable(), match_seed_call: Callable = Callable(),
		economy_now_call: Callable = Callable()) -> void:
	_rebind_mode_reads = rebind_mode_reads_call
	_match_seed = match_seed_call
	_economy_now = economy_now_call


## One of the five mode objects was assigned (`spectators`, the team table, the round rules,
## Duel's parts, Duel's schedule): whoever reads them through a port takes all five as they
## now stand. Called on the line after each assignment, eight in an installation.
func rebind_mode_reads() -> void:
	_rebind_mode_reads.call()


## Never kept: a host may give a match another seed between rematches, and the Duel schedule is
## seeded again at every one.
func match_seed() -> int:
	return int(_match_seed.call())


## Null in a match with no economy (the sandbox profile). Never kept: its owner replaces it when
## a match is initialised.
func economy_now() -> RefCounted:
	return _economy_now.call()


## Null before a match is initialised. Never kept. Untyped, so that a body queue its owner has
## freed still reaches the `is_instance_valid` every use is guarded with.
func corpses_now() -> Variant:
	return corpses_now_call.call()


## Null in a match with no economy. Never kept.
func world_items_now() -> RefCounted:
	return world_items_now_call.call()


## The bots dead players drove go back to their brains. `reason` is what the hand-back says of
## itself (`"round"` at a verdict and at a round's setup).
func end_all_takeovers(reason: String) -> void:
	end_all_takeovers_call.call(reason)


## The host's "bring them back anyway" for a human who died is forgotten: the hold it was
## counted against has been released.
func forget_auto_respawn(id: String) -> void:
	forget_auto_respawn_call.call(id)


## The team spectators the match put behind a camera go back to their side.
func release_round_spectators() -> void:
	release_round_spectators_call.call()


## The balance rule's bots change side, before a round's setup puts anybody on one.
func apply_pending_sides() -> void:
	apply_pending_sides_call.call()


## `survivor` is a round's setup placing a player who is still standing. Returns whether they were
## placed.
func try_spawn(id: String, initial: bool, survivor: bool) -> bool:
	return bool(try_spawn_call.call(id, initial, survivor))


## Everybody whose return is due and allowed is put down.
func service_respawns() -> void:
	service_respawns_call.call()


## A human seat waiting for a round is given a free camera, with no event said.
func wait_behind_a_camera(id: String, index: int) -> void:
	wait_behind_a_camera_call.call(id, index)


## `SetTeam(ent, "s")`, and the player's body goes to the queue.
func duel_leave_session(id: String) -> void:
	duel_leave_session_call.call(id)


## Marks and unmarks Duel's waiting spectators against what the schedule now says.
func sync_duel_waiting() -> void:
	sync_duel_waiting_call.call()


## Scores nothing against anyone.
func take_out_of_world(id: String) -> void:
	take_out_of_world_call.call(id)


## `ClearItems`' turret clause (`g_main.c:2130-2132`): every Gatling is freed and the peers are
## told. Unbound is a no-op rather than an invalid call.
func clear_gatlings() -> void:
	if clear_gatlings_call.is_valid():
		clear_gatlings_call.call()
