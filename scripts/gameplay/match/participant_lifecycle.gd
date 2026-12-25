# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Tracks occupancy, death, spectating, respawn and the body left behind.
## Other components keep references to the tables, so change them in place.
extends RefCounted

const LifecycleEffects = preload("res://scripts/gameplay/match/lifecycle_effects.gd")
const MatchModeRuntime = preload("res://scripts/gameplay/match/match_mode_runtime.gd")
const Match = preload("res://scripts/domain/match/match_state.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const DuelIntro = preload("res://scripts/domain/modes/duel_intro.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
const SpawnSelection = preload("res://scripts/domain/maps/spawn_selection.gd")
const SpawnTelefrag = preload("res://scripts/domain/maps/spawn_telefrag.gd")
const SpawnGhosts = preload("res://scripts/gameplay/match/spawn_ghosts.gd")
const SpawnPicker = preload("res://scripts/gameplay/match/spawn_picker.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")
const FalloffProbe = preload("res://scripts/adapters/combat/falloff_probe.gd")

var _effects: LifecycleEffects
var _mode: MatchModeRuntime
var match_state: Match
var _ids: Array[String]
var participants: Dictionary
var actors: Dictionary
var combat_event: Signal
var participant_respawned: Signal

## Never spawns and takes no turn; leaving vacates a slot without touching the roster.
var vacant: Dictionary = {}
## A subset of `vacant`, with no 1.1 counterpart (`bot_minplayers` kicks bots, `g_bot.c:422-536`).
## A dormant bot keeps everything and is exactly an empty seat to whatever reads `vacant`.
var dormant: Dictionary = {}
## Who the match put behind a camera in a round mode; never a real spectator (`team s`).
var round_spectators: Dictionary = {}
## 0 at a restart, one more at every spawn, emptied seat and removal without a death.
var life_generations: Dictionary = {}
var death_records: Dictionary = {}
## The body `_leave_side_if_due` already queued (`g_cmds.c:808-817`), so the respawn admits no
## second. Compared by identity, so a stale entry never hides a later death's body.
var _promoted_bodies: Dictionary = {}
## The upright body a medalled Duel winner left when they pressed out; compared by identity.
var _standing_bodies: Dictionary = {}
## Absent, or `ghosted` false, is the ordinary life.
var telefrag: Dictionary = {}
var initial_waiting: Dictionary = {}
## The next placement is a `ClientBegin`, where `PERS_TEAM` reads `TEAM_FREE` as `ignoreTeam`
## (`g_client.c:1789`, `:366-367`). A plain respawn keeps the player's last side.
var _begins_afresh: Dictionary = {}
## Match time at which the host returns a human to play without a click.
var _human_auto_at: Dictionary = {}
## A bot's side decided by the balance rule and not yet made; it counts the bot on it meanwhile.
var _pending_side: Dictionary = {}
## `client->switchTeamTime` (`g_local.h:477`).
var _team_switch_ready_ms: Dictionary = {}
## A Team Deathmatch side change owes `ClientBegin`'s hard `STAT_MONEY = g_startingMoney`
## (`g_client.c:1823`, after `ClientSpawn`, so no respawn floor lifts it).
var _owes_starting_money: Dictionary = {}

# The mode objects are the runtime's, read at every use because an installation replaces them.
var _team_state: TeamState:
	get:
		return _mode.team_state
var _round_rules: RefCounted:
	get:
		return _mode.round_rules
var duel_parts: RefCounted:
	get:
		return _mode.duel_parts
var duel_schedule: RefCounted:
	get:
		return _mode.duel_schedule
var spectators: RefCounted:
	get:
		return _mode.spectators
var _duel_actor_index: Dictionary:
	get:
		return _mode.duel_actor_index
var _duel_death_ms: Dictionary:
	get:
		return _mode.duel_death_ms
var _saved_money: Dictionary:
	get:
		return _mode.saved_money

var bodies: RefCounted:
	get:
		return _effects.bodies_now()
var corpses: Variant:
	get:
		return _effects.corpses_now()
var arena: Arena:
	get:
		return _effects.arena_now()
var economy: RefCounted:
	get:
		return _effects.economy_now()
var world_items: RefCounted:
	get:
		return _effects.world_items_now()
var human_id: String:
	get:
		return _effects.human_id()
var paused: bool:
	get:
		return _effects.is_paused()
var initialized: bool:
	get:
		return _effects.is_initialized()
var seed: int:
	get:
		return _effects.match_seed()
## Read only for which seats have a brain.
var brains: Dictionary:
	get:
		return _effects.brains_now()

var telefrag_ghosts: int = 0
var telefrag_releases: int = 0
var telefrag_expiries: int = 0


func _init(effects: LifecycleEffects, state: Match, ids: Array[String],
		participants_table: Dictionary, actors_table: Dictionary,
		combat_event_signal: Signal, participant_respawned_signal: Signal) -> void:
	_effects = effects
	match_state = state
	_ids = ids
	participants = participants_table
	actors = actors_table
	combat_event = combat_event_signal
	participant_respawned = participant_respawned_signal


## Called once, after construction, because the runtime is built with this object's tables.
func bind_mode(mode: MatchModeRuntime) -> void:
	_mode = mode


func bind_match_state(state: Match) -> void:
	match_state = state


func bind_ids(ids: Array[String]) -> void:
	_ids = ids


## The joiner spawns on the next tick through the initial path, as a roster member does at match start.
func occupy_slot(id: String) -> bool:
	# Only `wake_bot` wakes a dormant slot, because this path would skip the bot's side, brain and economy.
	if not initialized or not vacant.has(id) or dormant.has(id):
		return false
	vacant.erase(id)
	_effects.erase_reserved_seat(id)
	_effects.joiner_is_seated(id)
	match_state.set_ranked(id, true)
	participants[id].reset(seed)
	match_state.scores[id] = 0
	match_state.deaths[id] = 0
	if economy != null:
		# Known defect, kept: a Duel with no economy does not clear a joiner's kill tally.
		_mode.forget_kill_tally_of(id)
		economy.reset_account(id)
	initial_waiting[id] = true
	_human_auto_at.erase(id)
	_team_switch_ready_ms.erase(id)
	_mode.forget_jar(id)
	# Team Deathmatch has no team spectators, so a seat left without a side is dealt one.
	var team_index: int = _ids.find(id)
	if _team_state != null and _round_rules == null and team_index >= 0 \
			and not TeamState.is_side(_team_state.team_of(team_index)):
		_team_state.set_team(team_index, _team_state.pick_team(team_index))
	# A team spectator until the next round (`g_cmds.c:1119-1128`, `g_main.c:2285-2288`).
	if _round_rules != null and _team_state != null and team_index >= 0:
		var seat_team: int = _team_state.team_of(team_index)
		if TeamState.is_side(seat_team):
			_team_state.set_team(team_index, TeamState.spectator_of(seat_team))
		elif not TeamState.is_team_spectator(seat_team):
			_team_state.set_team(team_index, TeamState.spectator_of(_team_state.pick_team(team_index)))
		wait_behind_a_camera(id, team_index)
	_mode.refresh_team_membership()
	if duel_schedule != null:
		# The joiner is `pers.connected` and no longer `client->realspec`, so is picked for the next wave, not this one.
		var index: int = int(_duel_actor_index.get(id, -1))
		duel_schedule.set_real_spectator(index, false)
		duel_schedule.set_connected(index, true)
	combat_event.emit({"kind": "join", "actor_id": id, "time_ms": match_state.elapsed_ms})
	_effects.after_seat_change()
	return true


## Scores no death; the slot stays in the roster for the next joiner.
func vacate_slot(id: String) -> bool:
	if not initialized or not _effects.is_human(id) or vacant.has(id):
		return false
	# While the leaver's command source is still theirs.
	_effects.hand_bot_back(id)
	_empty_the_seat(id)
	_effects.after_seat_change()
	return true


## The callers have checked the seat and handled what is theirs first.
func _empty_the_seat(id: String) -> void:
	var was_alive: bool = bool(match_state.alive.get(id, false))
	match_state.alive[id] = false
	initial_waiting.erase(id)
	_human_auto_at.erase(id)
	vacant[id] = true
	# Keeps its score but competes for no lead (`g_main.c:1866-1881`, `:1998-2014`).
	match_state.set_ranked(id, false)
	round_spectators.erase(id)
	_mode.forget_jar(id)
	_begins_afresh.erase(id)
	_mode.refresh_team_membership()
	# A slot left marked a spectator would refuse to spawn its next player.
	if spectators != null:
		var spectator_index: int = _ids.find(id)
		if spectator_index >= 0:
			spectators.stop_spectating(spectator_index)
			spectators.clear_wallet(spectator_index)
	if duel_schedule != null:
		# Once not `CON_CONNECTED`, they count as dead in their part, and that decides their session (`g_main.c:3328-3331`).
		var index: int = int(_duel_actor_index.get(id, -1))
		duel_schedule.set_connected(index, false)
		duel_schedule.set_real_spectator(index, true)
		_mode.forget_duel_death(id)
	bodies.reset(id)
	_effects.gunner_left_by_death(id)
	_effects.forget_seat_handling(id)
	participants[id].pending_command = null
	_effects.forget_seat(id)
	_effects.clear_command_source(id)
	var actor: CharacterBody3D = actors[id]
	actor.velocity = Vector3.ZERO
	actor.collision_layer = 0
	actor.collision_mask = 0
	actor.visible = false
	actor.set_controls_enabled(false)
	if is_instance_valid(arena.interactions):
		arena.interactions.clear_actor(id)
	# Sight answers and target memories are keyed by life, so a new number makes them all stale.
	life_generations[id] = int(life_generations.get(id, 0)) + 1
	_effects.invalidate_selector(id, life_generations[id])
	combat_event.emit({"kind": "leave", "actor_id": id, "was_alive": was_alive, "time_ms": match_state.elapsed_ms})


## No 1.1 counterpart. Works while paused.
func sleep_bot(id: String) -> bool:
	if not initialized or not brains.has(id) or vacant.has(id) or not participants.has(id):
		return false
	_effects.end_takeover(id, "removed")
	_pending_side.erase(id)
	_owes_starting_money.erase(id)
	# Asleep the bot would keep the bag for good, so it drops the bag as at a death, scoring nothing.
	if world_items != null and economy != null and bool(match_state.alive.get(id, false)) and economy.carries_moneybag(id):
		world_items.on_death(id)
	# Before the seat is emptied, so what hears `leave` finds the slot asleep.
	dormant[id] = true
	_empty_the_seat(id)
	return true


## No 1.1 counterpart; `side` is ignored in a mode without sides. Works while paused.
func wake_bot(id: String, side: int) -> bool:
	if not initialized or not dormant.has(id) or not brains.has(id):
		return false
	var index: int = _ids.find(id)
	if _team_state != null and (index < 0 or not TeamState.is_side(side)):
		return false
	dormant.erase(id)
	if _team_state != null:
		_team_state.set_team(index, side)
	_effects.reset_brain(id)
	return occupy_slot(id)


func awake_bot_count() -> int:
	var total: int = 0
	for id: String in brains:
		if not vacant.has(id):
			total += 1
	return total


## No `spectate` event: this player was never in the round.
func wait_behind_a_camera(id: String, index: int) -> void:
	if spectators == null or not _effects.is_human(id) or vacant.has(id) or spectators.is_spectating(index):
		return
	spectators.begin_spectating(index)
	round_spectators[id] = true


## `ClientThink_real`'s dead-body branch (`g_active.c:1776-1824`). Moving a corpse to the
## spectators is the only elimination, because `CheckRound` counts team membership, not health (`g_main.c:2531`,
## `g_client.c:937`).
func tick_team_exits() -> void:
	if _round_rules == null or _team_state == null:
		return
	for index: int in _ids.size():
		var id: String = _ids[index]
		if match_state.alive[id] or vacant.has(id):
			continue
		_leave_side_if_due(id, index, bool(participants[id].is_bot))


## `SetTeam(ent, "redspec"/"bluespec")`; `pressed` is the attack/use arm. No death record means
## stay, because `restart_match` marks everyone down with no death filed. A human who goes flies free
## (`g_cmds.c:638-639`; `g_active.c:583-585`).
func _leave_side_if_due(id: String, index: int, pressed: bool) -> bool:
	if not death_records.has(id):
		return false
	# A wave variant player waiting for their wave keeps their side. Asked as "sent back", not "not held
	# out", so a death filed without a disposition behaves as a standard one.
	if match_state.death_disposition_of(id) == MatchRules.DEATH_RESPAWN:
		return false
	var side: int = _team_state.team_of(index)
	if not TeamState.is_side(side):
		return false
	# A spectator never reaches the dead-body branch (`g_active.c:1392-1402` returns first).
	if spectators != null and spectators.is_spectating(index):
		return false
	var since_death: int = match_state.elapsed_ms - int((death_records[id] as RefCounted).time_ms)
	if not _team_exit_due(since_death, pressed):
		return false
	if not _team_state.set_team(index, TeamState.spectator_of(side)):
		return false
	_mode.save_wallet_for_round(id)
	_leave_body_behind(id)
	_begin_team_spectating(id, index)
	return true


## `CopyToBodyQue` (`g_cmds.c:812-817`), made now (`g_client.c:759`), stamped with its round
## (`:880`). `promoted` tells the presentation the player is not about to stand up.
func _leave_body_behind(id: String) -> void:
	if not is_instance_valid(corpses):
		return
	var left: RefCounted = death_records.get(id)
	if left == null or _promoted_bodies.get(id) == left:
		return
	_promoted_bodies[id] = left
	corpses.admit(left, match_state.elapsed_ms, _mode.body_round())
	combat_event.emit({"kind": "body", "promoted": true}.merged(body_event(left, 0)))


## No score is stashed (`g_cmds.c:686-696`). A bot is not started, because nothing reads its spectator
## state, and it would add a second gate on its respawn.
func _begin_team_spectating(id: String, index: int) -> void:
	if spectators == null or not _effects.is_human(id) or vacant.has(id):
		return
	spectators.begin_spectating(index)
	round_spectators[id] = true
	combat_event.emit({"kind": "spectate", "actor_id": id, "was_alive": false, "team_exit": true,
			"time_ms": match_state.elapsed_ms})


## `SetTeam(ent, "red"/"blue")`; a real spectator keeps their camera across a round.
func release_round_spectators() -> void:
	if round_spectators.is_empty():
		return
	for id: String in round_spectators.keys():
		var index: int = _ids.find(id)
		if index >= 0 and spectators != null:
			spectators.stop_spectating(index)
			var team: int = _team_state.team_of(index) if _team_state != null else TeamState.TEAM_NONE
			if TeamState.is_team_spectator(team) and not vacant.has(id):
				_mode.promote_to_side(id, index, team)
	round_spectators.clear()


## `g_active.c:1779-1817`, after death + 3000 (`g_combat.c:944`). A bot presses at once: `trap_EA_Respawn`
## (`ai_dmnet.c:1845`) is `BUTTON_ATTACK` (`ai_main.c:860`). This repeats `DuelIntro.spectate_due`'s
## arithmetic in the round's constants, so no round mode reads Duel.
static func _team_exit_due(elapsed_since_death_ms: int, pressed: bool) -> bool:
	if elapsed_since_death_ms <= RoundState.DEATH_RESPAWN_DELAY_MS:
		return false
	if elapsed_since_death_ms > RoundState.TEAM_EXIT_AFTER_DEATH_MS:
		return true
	return pressed


## `team s`: `SetTeam`'s spectator branch precedes any `g_gametype` test (`g_cmds.c:656`), so no
## mode may refuse it. The wallet is saved before the death tears the loadout down.
func request_spectate(id: String) -> bool:
	if not initialized or spectators == null or not participants.has(id) or vacant.has(id):
		return false
	var index: int = _ids.find(id)
	if index < 0:
		return false
	_effects.hand_bot_back(id)
	if spectators.is_spectating(index):
		if not round_spectators.has(id):
			return false
		# A team spectator's `oldTeam` is not `TEAM_SPECTATOR`: a first entry for the wallet guard.
		spectators.stop_spectating(index)
		round_spectators.erase(id)
	spectators.save_wallet(index, _spectator_money(id), _mode.spectator_wins(index), int(match_state.scores.get(id, 0)))
	var was_alive: bool = bool(match_state.alive.get(id, false))
	if was_alive:
		_die_for_team_change(id)
	if duel_schedule != null:
		# `Cmd_Team_f`: `realspec` is never picked for a wave (`g_cmds.c:1157-1168`).
		duel_schedule.set_real_spectator(index, true)
		duel_leave_session(id)
	take_out_of_world(id, true)
	if _team_state != null:
		# After the death, which ran on the spectator's side (`g_cmds.c:825-833`, then `:844`). Counted by no
		# round or `PickTeam` (`g_main.c:2506`, `g_client.c:937-964`, `g_main.c:1284-1292`).
		_team_state.set_team(index, TeamState.TEAM_SPECTATOR)
		_mode.refresh_team_membership()
	spectators.begin_spectating(index)
	# Sorted last and skipped by the limit loop (`g_main.c:1176-1206`, `:2003`).
	match_state.set_ranked(id, false)
	combat_event.emit({"kind": "spectate", "actor_id": id, "was_alive": was_alive, "time_ms": match_state.elapsed_ms})
	if was_alive:
		_effects.finish_if_needed()
	_effects.after_seat_change()
	return true


## `team free`/`team join`. The joiner is not placed here. `ClientBegin` leaves that to the spawn path
## (`g_cmds.c:914`; Duel only, `:909-912`), and a round mode places them as their side's team spectator
## (`g_cmds.c:697-708`). A team spectator is refused, because they are already waiting for the round.
func request_join_play(id: String) -> bool:
	if not initialized or spectators == null or not participants.has(id) or vacant.has(id):
		return false
	var index: int = _ids.find(id)
	if index < 0 or not spectators.is_spectating(index) or round_spectators.has(id):
		return false
	var side: int = TeamState.TEAM_NONE
	if _team_state != null:
		side = _team_state.pick_team(index)
	join_play(id, index, side)
	combat_event.emit({"kind": "join_play", "actor_id": id, "time_ms": match_state.elapsed_ms})
	return true


## The callers validate and say the event.
func join_play(id: String, index: int, side: int) -> void:
	if spectators.saves_wins():
		# `g_cmds.c:769-770`; `duel_schedule` kept `STAT_WINS` while the joiner watched.
		if economy != null:
			economy.set_money(id, spectators.saved_money(index))
	else:
		# `:915-917`. The non-Duel branch saves no money (`:664`), so the joiner keeps what they hold.
		match_state.scores[id] = spectators.saved_score(index)
	spectators.stop_spectating(index)
	match_state.set_ranked(id, true)
	spectators.clear_wallet(index)
	if duel_schedule != null:
		duel_schedule.set_real_spectator(index, false)
	if _round_rules != null and _team_state != null:
		_team_state.set_team(index, TeamState.spectator_of(side))
		spectators.begin_spectating(index)
		round_spectators[id] = true
		# Deviation: `SetTeam` from `TEAM_SPECTATOR` writes `savedMoney = 0` (`g_cmds.c:685-687`);
		# the port keeps the joiner's wallet, so they have no jar and promotion leaves it alone.
		_mode.forget_jar(id)
	elif _team_state != null and TeamState.is_side(side):
		# Placed by the spawn path as a `ClientBegin` (`g_cmds.c:914-919`).
		_team_state.set_team(index, side)
		_begins_afresh[id] = true
	_mode.refresh_team_membership()


func team_switch_wait_ms(id: String) -> int:
	return maxi(0, int(_team_switch_ready_ms.get(id, 0)) - match_state.elapsed_ms)


func stamp_team_switch(id: String, wait_ms: int) -> void:
	_team_switch_ready_ms[id] = match_state.elapsed_ms + wait_ms


func has_pending_side(id: String) -> bool:
	return _pending_side.has(id)


func pending_side_of(id: String) -> int:
	return int(_pending_side.get(id, TeamState.TEAM_NONE))


## Returns a copy, so changing it changes nothing here.
func pending_sides() -> Dictionary:
	return _pending_side.duplicate()


func file_pending_side(id: String, side: int) -> void:
	_pending_side[id] = side


func cancel_pending_side(id: String) -> bool:
	return _pending_side.erase(id)


func is_ghosted(id: String) -> bool:
	return SpawnGhosts.is_ghosted(telefrag, id)


func forget_auto_respawn(id: String) -> void:
	_human_auto_at.erase(id)


func owe_first_placement(id: String) -> void:
	initial_waiting[id] = true


func waive_first_placement(id: String) -> void:
	initial_waiting.erase(id)


## The match clock restarts at 0, so a kept switch stamp would refuse the player for good.
func clear_for_restart() -> void:
	initial_waiting.clear()
	telefrag.clear()
	telefrag_ghosts = 0
	telefrag_releases = 0
	telefrag_expiries = 0
	_human_auto_at.clear()
	_team_switch_ready_ms.clear()
	_pending_side.clear()
	_owes_starting_money.clear()
	death_records.clear()
	_promoted_bodies.clear()
	_standing_bodies.clear()


static func side_of_team(team: int) -> int:
	if TeamState.is_side(team):
		return team
	if TeamState.is_team_spectator(team):
		return TeamState.side_of_spectator(team)
	return TeamState.TEAM_NONE


## A real spectator only; a team spectator is waiting for a round.
func is_watching(id: String, index: int) -> bool:
	return spectators != null and spectators.is_spectating(index) and not round_spectators.has(id)


## `g_cmds.c:826-831` gives the +1 first, then the death. The order is safe because `refund_own_death` runs no end check.
func _die_for_team_change(id: String) -> void:
	match_state.refund_own_death(id)
	participants[id].target.apply_raw_damage(participants[id].target.health)
	settle_death(id, id, {"cause": DeathRecord.CAUSE_SUICIDE})


## `SetTeam(ent, "red"/"blue")` outside freeze time; the caller decides whether the player may.
func move_to_side(id: String, index: int, to_side: int) -> void:
	var team: int = _team_state.team_of(index)
	var was_alive: bool = bool(match_state.alive.get(id, false))
	if was_alive:
		_die_for_team_change(id)
	if _round_rules != null:
		var on_a_side: bool = TeamState.is_side(team)
		if on_a_side:
			if was_alive:
				# No body for a player who was alive (`g_cmds.c:811-818`).
				take_out_of_world(id, true)
			else:
				_leave_body_behind(id)
		_team_state.set_team(index, TeamState.spectator_of(to_side))
		# `oldTeam != TEAM_SPECTATOR` on every path here (`g_cmds.c:683-696`).
		_mode.save_wallet_for_round(id)
		if on_a_side:
			_begin_team_spectating(id, index)
	else:
		_team_state.set_team(index, to_side)
		begin_again_on_the_spot(id)
	_effects.finish_if_needed()


## There is no respawn clock; a failed placement is retried next tick. `keeps_score`: a real spectator's
## return, whose stashed score `join_play` has put back.
func begin_again_on_the_spot(id: String, keeps_score: bool = false) -> void:
	if not match_state.respawn_now(id):
		return
	_human_auto_at.erase(id)
	_client_begins_afresh(id, keeps_score)
	try_spawn(id, false)


## `ClientBegin` zeroes `PERS_SCORE` (`g_client.c:1788-1790`) unless a spectator's stash is put
## back (`g_cmds.c:916-918`), and sets `STAT_MONEY` (`:1823`).
func _client_begins_afresh(id: String, keeps_score: bool) -> void:
	_begins_afresh[id] = true
	_owes_starting_money[id] = true
	if not keeps_score:
		match_state.scores[id] = 0


## A Duel human not in a session waits with `realspec` clear (`g_client.c:2053-2057`,
## `g_cmds.c:909-912`), told from a real spectator by `round_spectators` (`g_main.c:1284-1292`). The wave
## that seats them ends the watch before the respawn service, which reads it as a refusal.
func sync_duel_waiting() -> void:
	if duel_schedule == null or spectators == null:
		return
	for index: int in _ids.size():
		var id: String = _ids[index]
		if not _effects.is_human(id) or vacant.has(id):
			continue
		if duel_schedule.is_in_play(int(_duel_actor_index.get(id, -1))):
			if round_spectators.has(id) and spectators.is_spectating(index):
				spectators.stop_spectating(index)
			round_spectators.erase(id)
		else:
			wait_behind_a_camera(id, index)


func switches_at_once(id: String, index: int) -> bool:
	return _mode.in_freeze_time() and bool(match_state.alive.get(id, false)) and not match_state.is_held_out(id) \
			and TeamState.is_side(_team_state.team_of(index)) \
			and (spectators == null or not spectators.is_spectating(index))


## Placed as a round's survivor (`g_main.c:2289-2296`). Their wallet is put back, because the respawn
## floor is not idempotent and this round's was paid seconds ago.
func switch_at_once(id: String, index: int, to_side: int) -> void:
	var money: int = economy.money_of(id) if economy != null else 0
	_team_state.set_team(index, to_side)
	try_spawn(id, false, true)
	if economy != null:
		economy.set_money(id, money)


func apply_pending_sides() -> void:
	for id: String in _pending_side.keys():
		_apply_pending_side(id)


## In Team Deathmatch it runs at the bot's respawn, before the point is chosen.
func _apply_pending_side(id: String) -> void:
	var to_side: int = int(_pending_side[id])
	_pending_side.erase(id)
	var index: int = _ids.find(id)
	if index < 0 or _team_state == null:
		return
	var team: int = _team_state.team_of(index)
	var from_side: int = side_of_team(team)
	if from_side == TeamState.TEAM_NONE or from_side == to_side:
		return
	if _round_rules != null:
		_team_state.set_team(index, to_side if TeamState.is_side(team) else TeamState.spectator_of(to_side))
	else:
		_team_state.set_team(index, to_side)
		_mode.refresh_team_membership()
		_client_begins_afresh(id, false)
	emit_team_switch(id, from_side, to_side)


## `from` is `TEAM_SPECTATOR` for a player who was watching from outside.
func emit_team_switch(id: String, from_side: int, to_side: int) -> void:
	combat_event.emit({"kind": "team_switch", "actor_id": id, "from": from_side, "to": to_side,
			"time_ms": match_state.elapsed_ms})


func _spectator_money(id: String) -> int:
	if economy == null:
		return 0
	return int(economy.money_of(id))


## `SetTeam(ent, "s")`. Public because a dead duellist's and a medalled winner's presses
## (`g_active.c:1809-1821`, `g_active.c:1833-1845`) are buttons a domain clock cannot know about.
func request_duel_spectate(id: String) -> bool:
	if duel_schedule == null or not _duel_actor_index.has(id):
		return false
	var index: int = int(_duel_actor_index[id])
	if not duel_schedule.is_in_play(index):
		return false
	# A corpse past its lockout (`g_active.c:1779`, `g_combat.c:944`), or a winner whose `SF_DU_WON`
	# follows `wontime + MEDAL_TIME` (`g_main.c:3170-3173`).
	# `spectate_due` keeps the press and `_tick_duel`'s timer in step.
	var medalled_press: bool = false
	if _duel_death_ms.has(id):
		if not DuelIntro.spectate_due(match_state.elapsed_ms - int(_duel_death_ms[id]), true):
			return false
	elif not duel_schedule.has_medal(index):
		return false
	else:
		medalled_press = true
	if medalled_press:
		# Done before `notify_out_of_play` clears the medal. The body stands, because a living player is copied too.
		_leave_standing_body(id)
	duel_leave_session(id)
	return true


## A dead player's body is stamped with `g_session` (`g_cmds.c:816-818`, `g_client.c:878-879`), so it
## lies until the next wave.
func duel_leave_session(id: String) -> void:
	_mode.forget_duel_death(id)
	duel_schedule.notify_out_of_play(int(_duel_actor_index.get(id, -1)))
	if death_records.has(id):
		_leave_body_behind(id)


## `CopyToBodyQue` of a medalled winner where they stand (`g_cmds.c:810-813`), upright because `specwatch`
## skips the death clip (`g_client.c:793-794`). The copy has `LEGS_IDLE`, with `EF_DEAD` set (`:836-838`, `:736`).
## No death, no score (`g_cmds.c:827`); the winner keeps their kit.
func _leave_standing_body(id: String) -> void:
	if not bool(match_state.alive.get(id, false)) or not actors.has(id):
		return
	var actor: CharacterBody3D = actors[id]
	if is_instance_valid(corpses):
		var record: RefCounted = DeathRecord.new()
		record.victim_id = id
		record.time_ms = match_state.elapsed_ms
		record.position = actor.global_position
		record.yaw = actor.get_aim().x
		# The queue gives a living player's copy its own box (`g_client.c:843-846`).
		record.standing = true
		_standing_bodies[id] = record
		corpses.admit(record, match_state.elapsed_ms, _mode.body_round())
		combat_event.emit({"kind": "body", "promoted": true, "standing": true}.merged(body_event(record, 0)))
	take_out_of_world(id)


## Scores nothing. A body already down is left, keeping its `DeathRecord` for the queue.
## `even_if_down`: a caller that has just killed the player; `bodies.reset` is skipped to keep the pose
## (`g_cmds.c:810-816`).
func take_out_of_world(id: String, even_if_down: bool = false) -> void:
	var down: bool = not bool(match_state.alive.get(id, false))
	if down and not even_if_down:
		return
	match_state.alive[id] = false
	initial_waiting.erase(id)
	_human_auto_at.erase(id)
	if not down:
		bodies.reset(id)
	_effects.gunner_left_by_death(id)
	_effects.forget_seat_handling(id)
	participants[id].pending_command = null
	_effects.forget_seat(id)
	var actor: CharacterBody3D = actors[id]
	actor.velocity = Vector3.ZERO
	actor.collision_layer = 0
	actor.collision_mask = 0
	actor.visible = false
	actor.set_controls_enabled(false)
	if is_instance_valid(arena.interactions):
		arena.interactions.clear_actor(id)
	life_generations[id] = int(life_generations.get(id, 0)) + 1
	_effects.invalidate_selector(id, life_generations[id])


func request_suicide(id: String) -> bool:
	if not initialized or match_state.phase != "playing" or not participants.has(id) or not match_state.alive[id]:
		return false
	participants[id].target.apply_raw_damage(participants[id].target.health)
	settle_death(id, id, {"cause": DeathRecord.CAUSE_SUICIDE})
	_effects.finish_if_needed()
	return true


## `how`: "cause" (DeathRecord.CAUSE_*), and for a weapon death "weapon_id", "location", "direction".
func settle_death(id: String, killer: String, how: Dictionary = {}) -> void:
	if not match_state.record_death(id, killer):
		return
	# First, so nothing below sees a driven body as a player's seat.
	_effects.end_takeover(id, "death")
	# The fall-off probe ignores the still-solid body, as player_die does.
	var record: RefCounted = _build_death_record(id, killer, how)
	death_records[id] = record
	bodies.died(id, int(record.death_anim))
	_effects.gunner_left_by_death(id)
	# TossClientItems, before the loadout is torn down; Duel never reaches it.
	if world_items != null and duel_schedule == null:
		world_items.on_death(id)
	if duel_schedule != null:
		_mode.note_duel_death(id, match_state.elapsed_ms)
	if participants[id].loadout != null:
		participants[id].loadout.on_death()
	_effects.forget_seat_handling(id)
	if economy != null:
		economy.actor_died(id, killer, _mode.kill_kind(id, killer))
	if not killer.is_empty() and killer != id:
		_effects.count_kill()
	actors[id].velocity = Vector3.ZERO
	actors[id].collision_layer = 0
	actors[id].collision_mask = 0
	actors[id].set_controls_enabled(false)
	participants[id].pending_command = null
	_effects.forget_seat(id)
	if _effects.is_human(id):
		_human_auto_at[id] = match_state.elapsed_ms + 7000
	_effects.invalidate_selector(id, life_generations[id])
	_effects.reset_brain(id)
	# `OnSameTeam` for two different players (`g_combat.c:736-737`).
	combat_event.emit({"kind": "death", "actor_id": killer,
		"team_kill": _mode.kill_kind(id, killer) == "teamkill"}.merged(record.to_wire()))


## player_die's decisions: the fall-off check, then the clip (fall-off's, else lasthurt_anim).
func _build_death_record(id: String, killer: String, how: Dictionary) -> RefCounted:
	var actor: CharacterBody3D = actors[id]
	var record := DeathRecord.new()
	record.victim_id = id
	record.killer_id = killer
	record.cause = int(how.get("cause", DeathRecord.CAUSE_WORLD))
	record.weapon_id = str(how.get("weapon_id", ""))
	record.hit_location = int(how.get("location", -1))
	record.direction = int(how.get("direction", DeathRecord.DIRECTION_NONE))
	record.time_ms = match_state.elapsed_ms
	record.position = actor.global_position
	# The killing hit's knockback (g_combat.c:1846-1888); presentation-only.
	record.velocity = actor.velocity
	var aim: Vector2 = actor.get_aim()
	record.yaw = aim.x
	var exclude: Array[RID] = [actor.get_rid()]
	var probe := FalloffProbe.new(actor.get_world_3d().direct_space_state, exclude)
	var falloff: Dictionary = DeathAnimRule.decide_falloff(SourceSpace.actor_origin(actor.global_position), SourceSpace.yaw(aim.x), actor.is_on_floor(), probe.as_callable())
	record.falloff = int(falloff.falloff)
	if record.has_falloff():
		record.falloff_target = SourceSpace.feet_of_origin(falloff.target)
	record.death_anim = DeathAnimRule.choose_death_anim(bodies.last_hurt_anim(id), int(falloff.anim))
	return record


func death_record(id: String) -> RefCounted:
	return death_records.get(id)


func body_event(record: RefCounted, age_ms: int) -> Dictionary:
	return {"kind": "body", "age_ms": maxi(age_ms, 0)}.merged(record.to_wire())


## Oldest first, so the joiner's queue evicts the same body as the server's.
func body_events() -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if not is_instance_valid(corpses):
		return events
	for row: Dictionary in corpses.records(match_state.elapsed_ms):
		var record: RefCounted = row["record"] as RefCounted
		var event: Dictionary = body_event(record, int(row["age_ms"]))
		# A promoted body is the victim's only one, so the joiner must not also lay them down where they fell.
		if _promoted_bodies.get(str(record.victim_id)) == record:
			event["promoted"] = true
		if _standing_bodies.get(str(record.victim_id)) == record:
			event["promoted"] = true
			event["standing"] = true
		events.append(event)
	return events


func service_respawns() -> void:
	for index: int in _ids.size():
		var id: String = _ids[index]
		if match_state.alive[id] or vacant.has(id):
			continue
		if spectators != null and spectators.is_spectating(index):
			continue
		# Only `Setup_NewRound` puts a team spectator on a side again (`g_main.c:2285-2288`).
		if _round_rules != null and _team_state != null and TeamState.is_team_spectator(_team_state.team_of(index)):
			continue
		if duel_schedule != null and not duel_schedule.is_in_play(int(_duel_actor_index.get(id, -1))):
			continue
		# Only the wave variant (a port invention) has a player waiting here for a cancelled wave.
		if _round_rules != null and _mode.holds_respawns_for_verdict():
			continue
		var initial: bool = initial_waiting.has(id)
		if not initial and not match_state.can_respawn(id):
			continue
		# The host's 7 s automatic return; respawn modes only.
		if not initial and _round_rules == null and _effects.is_human(id) and match_state.time_until_respawn_ms(id) == 0:
			if match_state.elapsed_ms < int(_human_auto_at.get(id, -1)):
				continue
		try_spawn(id, initial)


func request_human_respawn() -> bool:
	return request_respawn(human_id)


## At the source's 3 s rather than the host's 7 s; in a round mode and in Duel the press is not a
## respawn (`g_active.c:1809-1817`, `:1809-1821`). A player waiting for their first spawn is refused,
## because the respawn path would leave them `spawned` false in every replica for that life.
func request_respawn(id: String) -> bool:
	if duel_schedule != null:
		return not paused and id != "" and _effects.is_human(id) and not vacant.has(id) and request_duel_spectate(id)
	if _round_rules != null and _team_state != null and not paused and _effects.is_human(id) \
			and not vacant.has(id) and match_state.is_held_out(id):
		var press_index: int = _ids.find(id)
		return press_index >= 0 and (spectators == null or not spectators.is_spectating(press_index)) \
				and _leave_side_if_due(id, press_index, true)
	if paused or id.is_empty() or not _effects.is_human(id) or vacant.has(id) or initial_waiting.has(id) or not match_state.can_respawn(id):
		return false
	if _round_rules != null and _mode.holds_respawns_for_verdict():
		return false
	if spectators != null and spectators.is_spectating(_ids.find(id)):
		# A watcher also counts as "not alive", so the HUD's respawn bindings are live for the watcher.
		return false
	return try_spawn(id, false)


## `SpotWouldTelefrag` (g_utils.c:545-547). Ghosts and linked corpses count (`g_utils.c:556`), so
## three bodies on one point cannot take turns being solid inside each other.
func spawn_box_occupied(id: String, feet: Vector3) -> bool:
	var occupants: Array = _telefrag_occupants(id)
	if occupants.is_empty():
		return false
	return SpawnSelection.would_telefrag(feet, occupants, _telefrag_hull())


func _telefrag_occupants(id: String) -> Array:
	var occupants: Array = []
	for other: String in _ids:
		if other == id or not (match_state.alive[other] or _has_corpse_in_world(other)):
			continue
		var body: CharacterBody3D = actors[other]
		if not is_instance_valid(body):
			continue
		occupants.append({"position": body.global_position})
	return occupants


func _telefrag_hull() -> Vector3:
	return MovementSettingsLoader.profile().standing_box_size()


## The source's health test is commented out (`g_client.c:131-133`, `g_active.c:1728-1731`).
## `SetTeam` and `ClientBegin` unlink the entity (`g_client.c:1766-1768`), so a vacant, waiting or
## spectating player has none.
func _has_corpse_in_world(id: String) -> bool:
	if duel_schedule != null or match_state.alive.get(id, false) or vacant.has(id) \
			or initial_waiting.has(id) or not death_records.has(id):
		return false
	return spectators == null or not spectators.is_spectating(_ids.find(id))


## Stamps `living` (`g_utils.c:722`) and `team` (`ignoreTeam`, `g_client.c:366-367`) here, so they
## cannot go stale. Corpses go only to a chooser that reads `living`, because fixture arenas would
## count them as living.
func _bodies_for_spawn(id: String, initial: bool, with_corpses: bool) -> Array[CharacterBody3D]:
	var found: Array[CharacterBody3D] = []
	var team_game: bool = _team_state != null and match_state.gametype() == Gametype.GT_TEAM
	var offers_corpses: bool = with_corpses and arena.has_method(&"choose_team_spawn")
	for index: int in _ids.size():
		var other: String = _ids[index]
		var body: CharacterBody3D = actors[other]
		if not is_instance_valid(body):
			continue
		var side: String = ""
		if team_game:
			var team: int = _team_state.team_of(index)
			if TeamState.is_side(team) and not (other == id and (initial or _begins_afresh.has(id))):
				side = str(team)
		body.set_meta(&"team", side)
		if other == id:
			continue
		if match_state.alive[other]:
			body.set_meta(&"living", true)
			found.append(body)
		elif offers_corpses and _has_corpse_in_world(other):
			body.set_meta(&"living", false)
			found.append(body)
	return found


## `SelectInitialSpawnPoint` (`g_client.c:562-596`), only for a local client's first spawn
## (`:1245-1248`). `Vector3.INF` sends the caller to the ordinary pick.
func _initial_start_point(id: String) -> Vector3:
	if id.is_empty() or id != human_id:
		return Vector3.INF
	var pool: Array = arena.usable_records(false)
	if pool.is_empty():
		return Vector3.INF
	var chosen: int = SpawnSelection.initial_index(pool, {
		"occupants": _telefrag_occupants(id),
		"hull": _telefrag_hull(),
		"is_bot": false,
	})
	if chosen < 0:
		return Vector3.INF
	return (pool[chosen] as Dictionary)["feet"] as Vector3


## g_active.c:1706-1745.
func tick_telefrag(elapsed_ms: int) -> void:
	var counted: Vector2i = SpawnGhosts.tick(telefrag, _ids, match_state, actors, elapsed_ms, spawn_box_occupied)
	telefrag_releases += counted.x
	telefrag_expiries += counted.y


## `survivor`: a player still standing at `Setup_NewRound` (`g_main.c:2289-2296`), placed and healed,
## kit kept, bag lost, with no respawn and no body.
func try_spawn(id: String, initial: bool, survivor: bool = false) -> bool:
	if not initial and not survivor and _round_rules == null and _pending_side.has(id):
		_apply_pending_side(id)
	var choice: SpawnPicker.Choice = SpawnPicker.pick(id, initial, _mode, actors[id], func() -> Arena: return arena,
			_bodies_for_spawn, _initial_start_point)
	if choice == null:
		_effects.count_spawn_retry()
		return false # Keep dead/waiting; retry in roster order on the next simulation tick.
	if initial:
		match_state.alive[id] = true
		initial_waiting.erase(id)
	elif not survivor and not match_state.respawn(id):
		return false
	# `player_died` (`g_client.c:2028-2030`, `g_main.c:3252-3256`) and `newround` (`g_main.c:3214`).
	var after_death: bool = death_records.has(id)
	var round_reset: bool = duel_schedule != null and bool(duel_schedule.wave_resets_loadout())
	var economy_transaction: Dictionary = {}
	if not initial and economy != null:
		# A survivor's wallet floor is not idempotent (`g_main.c:2283-2299`, `g_client.c:2228-2249`),
		# so it is not applied again.
		economy_transaction = economy.prepare_round_survivor(id) if survivor else economy.prepare_respawn(id, after_death, round_reset)
	if survivor:
		# `Check_Gatling` at the top of `Setup_NewRound`'s loop (`g_main.c:2283`).
		_effects.gunner_left_by_death(id)
		_effects.forget_seat_handling(id)
	# A life reset at the initial spawn would replace the economy's inventory with the sandbox one.
	participants[id].reset_life(not initial)
	if not initial and economy != null:
		economy.respawn_actor(id, economy_transaction)
	# `ClientBegin` sets `STAT_MONEY` after `ClientSpawn` (`g_client.c:1823`).
	if _owes_starting_money.erase(id) and not initial and economy != null:
		economy.set_money(id, int(economy.rules.starting_money))
	_mode.give_robber_dynamite(id)
	_mode.note_round_spawn(id)
	_human_auto_at.erase(id)
	life_generations[id] += 1
	_effects.forget_seat(id)
	_effects.start_aim_life(id, int(life_generations[id]))
	var actor: CharacterBody3D = actors[id]
	# CopyToBodyQue (g_client.c:915-921): the body joins the queue as the player stands up, not when they died;
	# until then it is `r.contents = 0` (g_combat.c:869).
	if not initial and is_instance_valid(corpses):
		var left: RefCounted = death_records.get(id)
		if left != null and _promoted_bodies.get(id) != left:
			corpses.admit(left, match_state.elapsed_ms, _mode.body_round())
			combat_event.emit({"kind": "body"}.merged(body_event(left, 0)))
	_promoted_bodies.erase(id)
	_standing_bodies.erase(id)
	actor.reset_player(choice.feet)
	var spawn_aim: Vector2 = SpawnPicker.aim(choice, _mode, func() -> Arena: return arena)
	actor.apply_aim(spawn_aim.x, spawn_aim.y)
	_effects.apply_admin_model(id)
	bodies.spawn(id, actor)
	# ClientSpawn hands the gun over with `weaponstate` READY and no `weaponTime`.
	_effects.stand_up_armed(id)
	death_records.erase(id)
	_begins_afresh.erase(id)
	if is_instance_valid(arena.interactions):
		arena.interactions.clear_actor(id)
	# `G_KillBox` (g_client.c:2296-2315): a ghost until its box clears, so a one-start map seats a roster.
	if SpawnGhosts.on_spawn(telefrag, id, actor, spawn_box_occupied(id, choice.feet)):
		telefrag_ghosts += 1
	actor.visible = true
	actor.set_controls_enabled(_effects.is_keyboard_seat(id) and not paused)
	_effects.reset_brain(id)
	if not initial and not survivor:
		_effects.count_respawn()
	participant_respawned.emit(id)
	return true
