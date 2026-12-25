# SPDX-License-Identifier: GPL-2.0-or-later
## Routes seat transitions to the components that own each reset or admission.
## Bind callbacks after construction. Group resets only when every caller needs them
## at the same point and preserve the erase order.
extends RefCounted

var bodies_now_call: Callable
var corpses_now_call: Callable
var arena_now_call: Callable
var economy_now_call: Callable
var world_items_now_call: Callable

var human_id_call: Callable
var is_paused_call: Callable
var is_initialized_call: Callable
var is_human_call: Callable
var is_keyboard_seat_call: Callable

var gunner_left_by_death_call: Callable
var forget_seat_handling_call: Callable
var forget_seat_call: Callable
var invalidate_selector_call: Callable

var count_spawn_retry_call: Callable
var count_respawn_call: Callable
var start_aim_life_call: Callable
var apply_admin_model_call: Callable
var stand_up_armed_call: Callable
var reset_brain_call: Callable

var end_takeover_call: Callable
var count_kill_call: Callable
var finish_if_needed_call: Callable

var hand_bot_back_call: Callable
var after_seat_change_call: Callable

var brains_now_call: Callable
var match_seed_call: Callable
var erase_reserved_seat_call: Callable
var joiner_is_seated_call: Callable
var clear_command_source_call: Callable


## The animation clock, hit pose and death clip of every body; null before initialisation.
## Never kept: tools and suites replace it on a live match.
func bodies_now() -> RefCounted:
	return bodies_now_call.call()


## Null before initialisation. Never kept. Untyped, so that a body queue its owner has freed
## still reaches the `is_instance_valid` every use is guarded with.
func corpses_now() -> Variant:
	return corpses_now_call.call()


## Never kept: a host may supply another.
func arena_now() -> RefCounted:
	return arena_now_call.call()


## Null in a match with no economy. Never kept.
func economy_now() -> RefCounted:
	return economy_now_call.call()


## Null in a match with no world items. Never kept.
func world_items_now() -> RefCounted:
	return world_items_now_call.call()


## "" in a server's match or a match of bots. Never kept.
func human_id() -> String:
	return str(human_id_call.call())


func is_paused() -> bool:
	return bool(is_paused_call.call())


func is_initialized() -> bool:
	return bool(is_initialized_call.call())


## Local or remote.
func is_human(id: String) -> bool:
	return bool(is_human_call.call(id))


## The one local human's seat, or the bot they have taken over.
func is_keyboard_seat(id: String) -> bool:
	return bool(is_keyboard_seat_call.call(id))


## A gun the player was building is lost, one they were packing is left standing, one they were on is let go.
func gunner_left_by_death(id: String) -> void:
	gunner_left_by_death_call.call(id)


## Erases the player's Gatling placement, then closes their picker or buy menu. Apart from `forget_seat`
## because a death asks this before the economy hears of it and `forget_seat` after, and a
## spawn asks it of a round's survivor only: a player who opened the buy menu while dead keeps it.
func forget_seat_handling(id: String) -> void:
	forget_seat_handling_call.call(id)


## Forgets, in order, the player's last accepted intent, their reused movement input and their aim table
## entries. Asked at every way out of the world and at every spawn.
func forget_seat(id: String) -> void:
	forget_seat_call.call(id)


## A bot that had the player as its target stops following them.
func invalidate_selector(id: String, generation: int) -> void:
	invalidate_selector_call.call(id, generation)


## A spawn that found no point, or no free one of a Duel part.
func count_spawn_retry() -> void:
	count_spawn_retry_call.call()


func count_respawn() -> void:
	count_respawn_call.call()


## Starts the player on a new aim life with no weapon instance of the last. Asked at a spawn only: a
## death leaves the instances to age.
func start_aim_life(id: String, generation: int) -> void:
	start_aim_life_call.call(id, generation)


## The model an admin gave the player while they were down, if one is waiting.
func apply_admin_model(id: String) -> void:
	apply_admin_model_call.call(id)


## Notes the weapon instance the player stands up holding; they are in the middle of no change of gun.
func stand_up_armed(id: String) -> void:
	stand_up_armed_call.call(id)


func reset_brain(id: String) -> void:
	reset_brain_call.call(id)


## Nothing when nobody drives it.
func end_takeover(id: String, reason: String) -> void:
	end_takeover_call.call(id, reason)


func count_kill() -> void:
	count_kill_call.call()


## Only if the death just settled finished the match and it has not said so yet.
func finish_if_needed() -> void:
	finish_if_needed_call.call()


## Nothing when the player drives no bot.
func hand_bot_back(id: String) -> void:
	hand_bot_back_call.call(id)


## The bot who slept for a player who left wakes, and an open seat due a filler gets one.
func after_seat_change() -> void:
	after_seat_change_call.call()


## Seat id -> brain, read only for which seats have one. Never kept.
func brains_now() -> Dictionary:
	return brains_now_call.call()


func match_seed() -> int:
	return int(match_seed_call.call())


## A seat a host holds for a peer that is still loading.
func erase_reserved_seat(id: String) -> void:
	erase_reserved_seat_call.call(id)


## What a join that made room for the joiner owes is owed from now on to a player who sits there.
func joiner_is_seated(id: String) -> void:
	joiner_is_seated_call.call(id)


func clear_command_source(id: String) -> void:
	clear_command_source_call.call(id)
