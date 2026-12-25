# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Decides who may open the picker, buy, select or drop.
## Change shared tables in place. Fetch the economy and item service on every
## read because the match replaces both.
extends RefCounted

var participants: Dictionary
## Human slots nobody currently occupies.
var vacant: Dictionary
var brains: Dictionary
## bot id -> the human id driving it.
var driven: Dictionary
## Participant id -> the id of the gun they are working.
var _gunner_gun: Dictionary
## Human id -> true while their picker or buy menu is open; their commands are refused meanwhile.
## Its owner also empties it at a death, a pause and a seat given up.
var _inventory_open_ids: Dictionary
var combat_event: Signal

## The device-driven human, or "".
var _owner_id: Callable
var _is_initialized: Callable
var _is_paused: Callable
## "playing" while a match runs.
var _match_phase: Callable
var _is_alive: Callable
## Whether the mode lets that seat buy where and when it is.
var _may_buy: Callable
## A human's seat, or a driven bot.
var _acts_as_human: Callable
var _is_keyboard_seat: Callable
var _has_command_source: Callable
var _hold_local_buttons: Callable
var _set_controls_enabled: Callable
## `(id, from_weapon, from_instance)`: the change of gun a selection costs.
var _begin_weapon_switch: Callable
var _economy_now: Callable
var _world_items_now: Callable

var human_id: String:
	get:
		return _owner_id.call()
var initialized: bool:
	get:
		return _is_initialized.call()
var paused: bool:
	get:
		return _is_paused.call()
## Null under the sandbox profile.
var economy: RefCounted:
	get:
		return _economy_now.call()
## Null without the economy profile.
var world_items: RefCounted:
	get:
		return _world_items_now.call()


func _init(
		participant_table: Dictionary, vacant_seats: Dictionary, brain_table: Dictionary,
		driven_bots: Dictionary, gunner_guns: Dictionary, inventory_open_ids: Dictionary,
		event_signal: Signal,
		owner_id: Callable, is_initialized: Callable, is_paused: Callable,
		match_phase: Callable, is_alive: Callable, may_buy: Callable,
		acts_as_human: Callable, is_keyboard_seat: Callable,
		has_command_source: Callable, hold_local_buttons: Callable,
		set_controls_enabled: Callable, begin_weapon_switch: Callable,
		economy_now: Callable, world_items_now: Callable) -> void:
	participants = participant_table
	vacant = vacant_seats
	brains = brain_table
	driven = driven_bots
	_gunner_gun = gunner_guns
	_inventory_open_ids = inventory_open_ids
	combat_event = event_signal
	_owner_id = owner_id
	_is_initialized = is_initialized
	_is_paused = is_paused
	_match_phase = match_phase
	_is_alive = is_alive
	_may_buy = may_buy
	_acts_as_human = acts_as_human
	_is_keyboard_seat = is_keyboard_seat
	_has_command_source = has_command_source
	_hold_local_buttons = hold_local_buttons
	_set_controls_enabled = set_controls_enabled
	_begin_weapon_switch = begin_weapon_switch
	_economy_now = economy_now
	_world_items_now = world_items_now


## The `dropweapon` request. Nothing is printed for a refusal, as in the source.
func request_drop(id: String) -> Dictionary:
	if world_items == null:
		return {"accepted": false, "reason": "sandbox", "item_id": 0}
	return world_items.drop_selected(id)


func get_player_inventory_snapshot() -> Dictionary:
	if human_id.is_empty() or not participants.has(human_id) or participants[human_id].loadout == null:
		return {}
	return participants[human_id].loadout.snapshot()


# The local host's single-human calls, applied to `human_id`; a dedicated server refuses them.

func select_player_weapon(weapon: String) -> bool:
	return select_weapon(human_id, weapon)


func select_player_instance(instance_id: String) -> bool:
	return select_instance(human_id, instance_id)


func select_player_pistol_pair(left_instance_id: String, right_instance_id: String) -> bool:
	return select_pistol_pair(human_id, left_instance_id, right_instance_id)


## Named apart from `set_inventory_open(id, open)` because GDScript cannot overload by arity.
func set_human_inventory_open(value: bool) -> void:
	set_inventory_open(human_id, value)


func is_human_inventory_open() -> bool:
	return is_inventory_open(human_id)


## {} when this match has no economy.
func economy_snapshot(id: String) -> Dictionary:
	if economy == null or id.is_empty() or not participants.has(id):
		return {}
	return economy.snapshot(id)


## The economy's transaction record. A bot buys through `bot_purchase`.
func purchase(id: String, item: String) -> Dictionary:
	if economy == null:
		return {"accepted": false, "reason": "economy_profile_disabled", "before": {}, "after": {}, "effects": {}}
	if id.is_empty() or not _acts_as_human.call(id) or vacant.has(id):
		return {"accepted": false, "reason": "unknown_participant", "before": {}, "after": {}, "effects": {}}
	if _gunner_gun.has(id):
		# Port choice: the inventory is not rearranged under a gun being worked.
		return {"accepted": false, "reason": "gatling_mounted", "before": {}, "after": {}, "effects": {}}
	# Asked here so the economy never knows what a gametype is. The source's gate is also
	# positional (`SF_CANBUY` near the side's start points, `G_TouchStartpoint`,
	# `g_active.c:443-523`). Here `_sweep_round_zones` writes that flag each tick and `may_buy`
	# reads it. `buying_closed` is `cg_consolecmds.c:148` and its server twin `g_cmds.c:2548`.
	if not _may_buy.call(id):
		return {"accepted": false, "reason": "buying_closed", "before": {}, "after": {}, "effects": {}}
	var transaction: Dictionary = economy.purchase(item, id)
	if bool(transaction.accepted):
		_purchase_accepted(id, transaction)
	return transaction


func select_weapon(id: String, weapon: String) -> bool:
	if not _can_select(id):
		return false
	var held: Array[String] = _held_selection(id)
	if not participants[id].loadout.select_weapon(weapon):
		return false
	_selection_accepted(id, "weapon", {"weapon_id": weapon}, held)
	return true


func select_instance(id: String, instance_id: String) -> bool:
	if not _can_select(id):
		return false
	var held: Array[String] = _held_selection(id)
	if not participants[id].loadout.select_instance(instance_id):
		return false
	_selection_accepted(id, "instance", {"instance_id": instance_id}, held)
	return true


func select_pistol_pair(id: String, left_instance_id: String, right_instance_id: String) -> bool:
	if not _can_select(id):
		return false
	var held: Array[String] = _held_selection(id)
	if not participants[id].loadout.equip_pistols(left_instance_id, right_instance_id):
		return false
	_selection_accepted(id, "pistol_pair", {"left_instance_id": left_instance_id, "right_instance_id": right_instance_id}, held)
	return true


## Opens only for a living human in a running match. Either way, their queued command and held
## trigger latches are dropped, and the local human's controls follow it.
func set_inventory_open(id: String, open: bool) -> void:
	if id.is_empty() or not _acts_as_human.call(id):
		return
	var was_open: bool = _inventory_open_ids.has(id)
	var accepted: bool = open and initialized and not paused and not vacant.has(id) and _match_phase.call() == "playing" and bool(_is_alive.call(id))
	if accepted:
		_inventory_open_ids[id] = true
	else:
		_inventory_open_ids.erase(id)
	if was_open and not accepted and _is_keyboard_seat.call(id) and not _has_command_source.call(id):
		# The confirming click closes the picker inside the HUD's event handling, with no
		# tick in between. Spend the press here, or the first tick after reads the button
		# still down and fires the gun the click just chose.
		_hold_local_buttons.call()
	if not participants.has(id):
		return
	participants[id].pending_command = null
	participants[id].weapon.clear_input_latches()
	if _is_keyboard_seat.call(id):
		_set_controls_enabled.call(id, not accepted and not paused and bool(_is_alive.call(id)))


func is_inventory_open(id: String) -> bool:
	return _inventory_open_ids.has(id)


# Host seams for BotLoadout. They are the bot-side twins of the paths above, under the same rules.

func bot_economy_snapshot(actor_id: String) -> Dictionary:
	if economy == null or not _can_act_as_bot(actor_id):
		return {}
	return economy.snapshot(actor_id)


## A bot is a client and its `buy` goes through `Cmd_Buy_f`, whose round-mode refusals (no
## `SF_CANBUY`, past `BUY_TIME`) are `g_cmds.c:2548-2557`. So it meets the same `may_buy` gate as a human.
func bot_purchase(actor_id: String, item_id: String) -> bool:
	if economy == null or not _can_act_as_bot(actor_id):
		return false
	if not _may_buy.call(actor_id):
		return false
	var transaction: Dictionary = economy.purchase(item_id, actor_id)
	var accepted: bool = bool(transaction.get("accepted", false))
	if accepted:
		_purchase_accepted(actor_id, transaction)
	return accepted


## Runs after the economy has committed the purchase. The economy's `purchase` does the transaction and nothing more.
func _purchase_accepted(id: String, transaction: Dictionary) -> void:
	# The gun a purchase replaced is thrown, not deleted.
	if world_items != null:
		world_items.on_purchase_replaced(id, transaction)
	combat_event.emit({"kind": "selection", "actor_id": id})


func bot_inventory_snapshot(actor_id: String) -> Dictionary:
	if not _can_act_as_bot(actor_id) or participants[actor_id].loadout == null:
		return {}
	return participants[actor_id].loadout.snapshot()


## The slice of `bot_inventory_snapshot` the weapon choice reads on every think.
func bot_choice_view(actor_id: String) -> Dictionary:
	if not _can_act_as_bot(actor_id) or participants[actor_id].loadout == null:
		return {}
	return participants[actor_id].loadout.choice_view()


func bot_select_instance(actor_id: String, instance_id: String) -> bool:
	if not _can_act_as_bot(actor_id) or participants[actor_id].loadout == null:
		return false
	var held: Array[String] = _held_selection(actor_id)
	if not participants[actor_id].loadout.select_instance(instance_id):
		return false
	_bot_selection_accepted(actor_id, {"selection_kind": "instance", "instance_id": instance_id}, held)
	return true


func bot_equip_pistols(actor_id: String, left_instance_id: String, right_instance_id: String) -> bool:
	if not _can_act_as_bot(actor_id) or participants[actor_id].loadout == null:
		return false
	var held: Array[String] = _held_selection(actor_id)
	if not participants[actor_id].loadout.equip_pistols(left_instance_id, right_instance_id):
		return false
	_bot_selection_accepted(actor_id, {"selection_kind": "pistol_pair", "left_instance_id": left_instance_id, "right_instance_id": right_instance_id}, held)
	return true


func _can_act_as_bot(actor_id: String) -> bool:
	return initialized and not paused and _match_phase.call() == "playing" and brains.has(actor_id) and not driven.has(actor_id) and bool(_is_alive.call(actor_id))


func _bot_selection_accepted(actor_id: String, fields: Dictionary, held: Array[String] = []) -> void:
	# A held trigger latch must clear as for a human, or the new weapon inherits the edge.
	participants[actor_id].pending_command = null
	participants[actor_id].weapon.clear_input_latches()
	# A bot runs the same pmove, so it gets the same drop and raise as a player (`bg_pmove.c:3311`).
	if held.size() == 2:
		_begin_weapon_switch.call(actor_id, held[0], held[1])
	var event := {"kind": "selection", "actor_id": actor_id}
	event.merge(fields)
	combat_event.emit(event)


func _can_select(id: String) -> bool:
	return not id.is_empty() and _acts_as_human.call(id) and not vacant.has(id) and participants.has(id) and participants[id].loadout != null and not paused and _match_phase.call() == "playing" and bool(_is_alive.call(id))


## Returns what is held now, so the change of gun can be charged the drop of the gun being put away.
func _held_selection(id: String) -> Array[String]:
	if not participants.has(id) or participants[id].loadout == null:
		return []
	return [str(participants[id].loadout.selected_weapon), str(participants[id].loadout.selected_instance_id)]


func _selection_accepted(id: String, selection_kind: String, fields: Dictionary, held: Array[String] = []) -> void:
	participants[id].pending_command = null
	participants[id].weapon.clear_input_latches()
	if held.size() == 2:
		_begin_weapon_switch.call(id, held[0], held[1])
	set_inventory_open(id, false)
	var event := {"kind": "selection", "actor_id": id, "selection_kind": selection_kind}
	event.merge(fields)
	combat_event.emit(event)
