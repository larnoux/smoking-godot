# SPDX-License-Identifier: GPL-2.0-or-later
## Supplies seat facts and bot transitions through callbacks bound after construction.
## Use the match's sleep_bot and wake_bot so pending thinks finish before the lifecycle
## changes a slot.
extends RefCounted

var is_initialized_call: Callable
var human_id_call: Callable
var human_ids_now_call: Callable
var brains_now_call: Callable
var is_human_call: Callable

var sleep_bot_call: Callable
var wake_bot_call: Callable


## Before initialisation no seat rule runs.
func is_initialized() -> bool:
	return bool(is_initialized_call.call())


## "" in a solo match, which has no seats to open, close or fill.
func human_id() -> String:
	return str(human_id_call.call())


## Never kept: its owner replaces the list when a roster is configured.
func human_ids_now() -> Array[String]:
	return human_ids_now_call.call()


## Seat id -> brain, read only for which seats have one. Never kept.
func brains_now() -> Dictionary:
	return brains_now_call.call()


func is_human(id: String) -> bool:
	return bool(is_human_call.call(id))


## False when `id` is not an awake bot of this match.
func sleep_bot(id: String) -> bool:
	return bool(sleep_bot_call.call(id))


## False when `id` is not a sleeping bot slot, or `side` is one this mode has not.
func wake_bot(id: String, side: int) -> bool:
	return bool(wake_bot_call.call(id, side))
