# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## The port lets a dead player drive a living teammate bot for the rest of a round.
## Only the command source and displayed name change. The bot keeps its seat state.

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const ParticipantLifecycle = preload("res://scripts/gameplay/match/participant_lifecycle.gd")
const CommandRouter = preload("res://scripts/gameplay/match/participant_command_router.gd")

const TAKE_OVER_OK := "ok"
const TAKE_OVER_NOT_ROUND_MODE := "not_round_mode"
const TAKE_OVER_PAUSED := "paused"
const TAKE_OVER_NOT_HUMAN := "not_human"
## The player is not held out of this round. They are on their feet, a real spectator (`TEAM_SPECTATOR`),
## or nothing has killed them in this round yet (the lead-in's team spectators).
const TAKE_OVER_NOT_DEAD_THIS_ROUND := "not_dead_this_round"
const TAKE_OVER_NOT_A_BOT := "not_a_bot"
const TAKE_OVER_TARGET_DEAD := "target_dead"
const TAKE_OVER_OTHER_SIDE := "other_side"
const TAKE_OVER_ALREADY_DRIVEN := "already_driven"
const TAKE_OVER_ALREADY_DRIVING := "already_driving"
## The round is not in play: the lead-in, or a verdict is out and the next round not yet set up.
const TAKE_OVER_ROUND_OVER := "round_over"

## bot id -> the human id driving it.
var driven: Dictionary
var participants: Dictionary
var actors: Dictionary
var brains: Dictionary
## The lifecycle's own table of human slots nobody currently occupies.
var vacant: Dictionary
var _display_names: Dictionary
## Human id -> true while their weapon picker or buy menu is open.
var _inventory_open_ids: Dictionary
var _command_router: CommandRouter
## bot id -> its name before the takeover (absent when it had none).
var _driven_names: Dictionary = {}
## bot id -> true when its command source is the player's own provider object, aliased onto it.
## The router puts back what the bot's seat had before.
var _driven_aliased: Dictionary = {}

var _ids_now: Callable
var _match_state_now: Callable
var _human_id_now: Callable
var _paused_now: Callable
var _initialized_now: Callable
var _round_rules_now: Callable
var _team_state_now: Callable
var _is_human: Callable
var _death_record_of: Callable
var _verdict_event_now: Callable
var _display_name: Callable
var _has_command_provider: Callable
var _reset_brain: Callable
var _submit_command: Callable
var _join_think_batch: Callable
var _emit_take_over: Callable
var _emit_take_over_end: Callable

## `configure` replaces the roster and the bookkeeping, so both are asked at each read.
var _ids: Array[String]:
	get:
		return _ids_now.call() as Array[String]
var match_state: RefCounted:
	get:
		return _match_state_now.call() as RefCounted
## "" on a session with no local player.
var human_id: String:
	get:
		return str(_human_id_now.call())
var paused: bool:
	get:
		return bool(_paused_now.call())
var initialized: bool:
	get:
		return bool(_initialized_now.call())
## Null outside a round mode, like the team state.
var _round_rules: RefCounted:
	get:
		return _round_rules_now.call() as RefCounted
var _team_state: TeamState:
	get:
		return _team_state_now.call() as TeamState


## The events: `emit_take_over(human, bot, time_ms)` and
## `emit_take_over_end(human, bot, reason, time_ms)`.
func _init(
		driven_table_ref: Dictionary, participant_table_ref: Dictionary, actor_table_ref: Dictionary,
		brain_table_ref: Dictionary, vacant_table_ref: Dictionary, display_name_table_ref: Dictionary,
		inventory_open_table_ref: Dictionary, command_router: CommandRouter,
		ids_now: Callable, match_state_now: Callable, human_id_now: Callable, paused_now: Callable,
		initialized_now: Callable, round_rules_now: Callable, team_state_now: Callable,
		is_human: Callable, death_record_of: Callable, verdict_event_now: Callable,
		display_name: Callable, has_command_provider: Callable,
		reset_brain: Callable, submit_command: Callable, join_think_batch: Callable,
		emit_take_over: Callable, emit_take_over_end: Callable) -> void:
	driven = driven_table_ref
	participants = participant_table_ref
	actors = actor_table_ref
	brains = brain_table_ref
	vacant = vacant_table_ref
	_display_names = display_name_table_ref
	_inventory_open_ids = inventory_open_table_ref
	_command_router = command_router
	_ids_now = ids_now
	_match_state_now = match_state_now
	_human_id_now = human_id_now
	_paused_now = paused_now
	_initialized_now = initialized_now
	_round_rules_now = round_rules_now
	_team_state_now = team_state_now
	_is_human = is_human
	_death_record_of = death_record_of
	_verdict_event_now = verdict_event_now
	_display_name = display_name
	_has_command_provider = has_command_provider
	_reset_brain = reset_brain
	_submit_command = submit_command
	_join_think_batch = join_think_batch
	_emit_take_over = emit_take_over
	_emit_take_over_end = emit_take_over_end


## "" when nobody is.
func driver_of(bot_id: String) -> String:
	return str(driven.get(bot_id, ""))


## "" when they are driving none.
func driven_bot_of(human_id: String) -> String:
	for bot_id: String in driven:
		if str(driven[bot_id]) == human_id:
			return bot_id
	return ""


## `{"accepted", "reason"}`, `reason` being `TAKE_OVER_OK` or the first refusal in the order
## `_take_over_refusal` tests them. Freeze time counts as play. Nothing moves on a refusal.
func request_take_over(id: String, target_id: String) -> Dictionary:
	_join_think_batch.call()
	var refusal: String = _take_over_refusal(id, target_id)
	if not refusal.is_empty():
		return {"accepted": false, "reason": refusal}
	_driven_names.erase(target_id)
	if _display_names.has(target_id):
		_driven_names[target_id] = str(_display_names[target_id])
	var human_name: String = _display_name.call(id)
	_display_names[target_id] = "%s (%s)" % [_display_name.call(target_id), human_name if not human_name.is_empty() else id]
	if _command_router.alias(id, target_id):
		_driven_aliased[target_id] = true
	driven[target_id] = id
	# Drop what the brain had in hand, a queued command or a held trigger; it is not the player's.
	participants[target_id].pending_command = null
	participants[target_id].weapon.clear_input_latches()
	# Before the event, so a host that answers it finds the camera and the controls already moved.
	move_keyboard_seat(id, id, target_id)
	_emit_take_over.call(id, target_id, match_state.elapsed_ms)
	return {"accepted": true, "reason": TAKE_OVER_OK}


## The local player's own seat, or the bot they are driving. False for everybody on a session with no
## local human. Use this, not `id == human_id`.
func is_keyboard_seat(id: String) -> bool:
	if human_id.is_empty() or id.is_empty():
		return false
	if driven.is_empty():
		return id == human_id
	var bot_id: String = driven_bot_of(human_id)
	return id == (bot_id if not bot_id.is_empty() else human_id)


## Whose eyes the local person looks through: the bot they drive, else `human_id`. `owner_id`
## stays the player.
func view_owner_id() -> String:
	if human_id.is_empty():
		return ""
	var bot_id: String = driven_bot_of(human_id)
	return bot_id if not bot_id.is_empty() else human_id


## The prompt a host draws asks this, so the offer and the answer cannot disagree.
func can_take_over(id: String, target_id: String) -> bool:
	return _take_over_refusal(id, target_id).is_empty()


## Only for the local player with no provider of their own. The new seat's camera is made current
## first, so the viewport is never left with none.
func move_keyboard_seat(man: String, from_id: String, to_id: String) -> void:
	if man.is_empty() or man != human_id or _has_command_provider.call(man) or not actors.has(from_id) or not actors.has(to_id):
		return
	var to_actor: CharacterBody3D = actors[to_id]
	var from_actor: CharacterBody3D = actors[from_id]
	to_actor.set_looked_through(true)
	to_actor.set_view_smoothing_enabled(true)
	to_actor.set_controls_enabled(not paused and not _inventory_open_ids.has(to_id) and bool(match_state.alive.get(to_id, false)))
	from_actor.set_controls_enabled(false)
	from_actor.set_view_smoothing_enabled(false)
	from_actor.set_looked_through(false)


func _take_over_refusal(id: String, target_id: String) -> String:
	if not initialized or _round_rules == null or _team_state == null:
		return TAKE_OVER_NOT_ROUND_MODE
	if paused:
		return TAKE_OVER_PAUSED
	var index: int = _ids.find(id)
	if index < 0 or not _is_human.call(id) or vacant.has(id) or not participants.has(id):
		return TAKE_OVER_NOT_HUMAN
	# In a round mode a dead player is held out on their side or as a team spectator of it. Their death
	# record says they died this round, and the next round's respawn erases it.
	var team: int = _team_state.team_of(index)
	var side: int = ParticipantLifecycle.side_of_team(team)
	if bool(match_state.alive.get(id, false)) or _death_record_of.call(id) == null \
			or not (TeamState.is_side(team) or TeamState.is_team_spectator(team)):
		return TAKE_OVER_NOT_DEAD_THIS_ROUND
	var target_index: int = _ids.find(target_id)
	# A dormant bot is an empty seat, not a body to drive.
	if target_index < 0 or not brains.has(target_id) or vacant.has(target_id) or not participants.has(target_id):
		return TAKE_OVER_NOT_A_BOT
	if not bool(match_state.alive.get(target_id, false)):
		return TAKE_OVER_TARGET_DEAD
	if ParticipantLifecycle.side_of_team(_team_state.team_of(target_index)) != side or not TeamState.is_side(_team_state.team_of(target_index)):
		return TAKE_OVER_OTHER_SIDE
	if driven.has(target_id):
		return TAKE_OVER_ALREADY_DRIVEN
	if not driven_bot_of(id).is_empty():
		return TAKE_OVER_ALREADY_DRIVING
	if int(_verdict_event_now.call()) != MatchReplica.VERDICT_NONE or int(_round_rules.round_index()) < 1 \
			or bool(_round_rules.is_waiting_for_players()):
		return TAKE_OVER_ROUND_OVER
	return ""


## The one place a takeover ends. `reason`: "death", "round", "restart", "left", "admin". False
## for a bot nobody drives, so callers need no guard. The brain is reset as a respawn resets it,
## so a bot handed back in a buy zone may buy at its next think.
func end_takeover(bot_id: String, reason: String = "") -> bool:
	_join_think_batch.call()
	if not driven.has(bot_id):
		return false
	var human: String = str(driven[bot_id])
	if _driven_names.has(bot_id):
		_display_names[bot_id] = str(_driven_names[bot_id])
	else:
		_display_names.erase(bot_id)
	_driven_names.erase(bot_id)
	_command_router.restore(bot_id, _driven_aliased.has(bot_id))
	_driven_aliased.erase(bot_id)
	if participants.has(bot_id):
		participants[bot_id].pending_command = null
	# A picker the player left open would hold the bot still once its brain drives again.
	_inventory_open_ids.erase(bot_id)
	_reset_brain.call(bot_id)
	driven.erase(bot_id)
	# Before the event, so a host that answers it finds the player's camera current again.
	move_keyboard_seat(human, bot_id, human)
	_emit_take_over_end.call(human, bot_id, reason, match_state.elapsed_ms)
	return true


func end_all_takeovers(reason: String) -> void:
	for bot_id: String in driven.keys():
		end_takeover(bot_id, reason)


## A local host feeds the bot a player drives through this, and the command is refused as any seat's
## would be. False for a player who drives nothing, and for a bot whose source is their aliased provider.
func submit_driver_command(human_id: String, command: Variant) -> bool:
	var bot_id: String = driven_bot_of(human_id)
	if bot_id.is_empty() or _driven_aliased.has(bot_id):
		return false
	return _submit_command.call(bot_id, command)


## A driven bot's command on a tick nobody fed it: no movement, no buttons, the aim it has.
func driver_idle_command(id: String) -> RefCounted:
	var command := Command.new()
	var aim: Vector2 = actors[id].get_aim()
	command.aim_yaw = aim.x
	command.aim_pitch = aim.y
	return command
