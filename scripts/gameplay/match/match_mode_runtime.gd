# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Runs the installed rules and periodic mode checks between ticks.
## Route match changes through mode_effects.
extends RefCounted

const ModeEffects = preload("res://scripts/gameplay/match/mode_effects.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Match = preload("res://scripts/domain/match/match_state.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")
const SpawnSelection = preload("res://scripts/domain/maps/spawn_selection.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const DuelRules = preload("res://scripts/domain/modes/duel_rules.gd")
const DuelParts = preload("res://scripts/domain/modes/duel_parts.gd")
const DuelPartInputs = preload("res://scripts/domain/modes/duel_part_inputs.gd")
const DuelSchedule = preload("res://scripts/domain/modes/duel_schedule.gd")
const DuelIntro = preload("res://scripts/domain/modes/duel_intro.gd")
const TeamDeathmatchRules = preload("res://scripts/domain/modes/team_deathmatch_rules.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const RoundRules = preload("res://scripts/domain/modes/round_rules.gd")
const BankRobberyRules = preload("res://scripts/domain/modes/bank_robbery_rules.gd")
## A port invention, installed only when a host asks for `br_respawns` "waves".
const BankRobberyWavesRules = preload("res://scripts/domain/modes/bank_robbery_waves_rules.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const ModeViewSource = preload("res://scripts/gameplay/match/read_ports/mode_view_source.gd")
const EscapeZones = preload("res://scripts/domain/maps/escape_zones.gd")
const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
const RoundSettlement = preload("res://scripts/domain/modes/round_settlement.gd")
const RobberyState = preload("res://scripts/domain/modes/robbery_state.gd")
const MapModeCensus = preload("res://scripts/domain/maps/map_mode_census.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")

## Match time: the mode checks run from `G_RunFrame` at `sv_fps` 20 (`g_main.c:4107-4125`).
const MODE_CADENCE_MS: int = 50

var _effects: ModeEffects
var match_state: Match
var _ids: Array[String]
var vacant: Dictionary
var dormant: Dictionary
var _round_spectators: Dictionary
var actors: Dictionary
var _telefrag: Dictionary
var participants: Dictionary
var economy: RefCounted:
	get:
		return _effects.economy_now()
## Untyped: every use guards with `is_instance_valid`, which a freed queue must still reach.
var corpses: Variant:
	get:
		return _effects.corpses_now()
var world_items: RefCounted:
	get:
		return _effects.world_items_now()

var arena: Arena
var requested_gametype: int = Gametype.GT_FFA
## `g_main.c:254`: which team robs.
var br_teamrole: int = 0
var br_respawns: String = WaveRespawns.RESPAWNS_NONE
var br_tickets: int = WaveRespawns.DEFAULT_TICKETS
var br_wave_seconds: int = WaveRespawns.DEFAULT_WAVE_SECONDS
var _time_limit_was_asked_for: bool = false
var _frag_limit_was_asked_for: bool = false
## -1 when the match was given none.
var _score_limit: int = -1
var _duel_limit: int = -1
var seed: int:
	get:
		return _effects.match_seed()

var _mode_due_ms: int = 0
## Its null check is the gametype gate of `OnSameTeam` (`g_team.c:202-204`, `ai_dmq3.c:3003`).
var team_state: TeamState = null
var round_rules: RefCounted = null
## Latched here, because the rules object forgets it on the next `on_tick` and a client is told for the whole gap.
var verdict_event: int = MatchReplica.VERDICT_NONE
var verdict_side: int = 0
var verdict_timeout: bool = false
var verdict_ms: int = -1
var _in_round_setup: bool = false
## id -> `pers.savedMoney` of a player moved to a team spectator side (`g_cmds.c:683-696`, `:674-682`).
var saved_money: Dictionary = {}
## `duel_schedule != null` is the single test for a Duel match.
var duel_parts: RefCounted = null
var duel_schedule: RefCounted = null
## Set in every mode, because `SetTeam`'s spectator branch precedes any gametype test (`g_cmds.c:656-670`).
var spectators: RefCounted = null
## `g_maxmapparts` (`g_main.c:844-860`).
var _duel_part_count: int = 0
## Godot space, indexed as `claim_spawn` answers; `duel_parts` keeps source-space origins.
var duel_spawn_feet := PackedVector3Array()
var duel_spawn_yaw := PackedFloat32Array()
var duel_spawn_pitch := PackedFloat32Array()
var duel_actor_index: Dictionary = {}
## A dead duellist stays `TEAM_FREE` and their part's survivor until they leave their session; wiring
## the scheduler to the death would settle every session 7 s early.
var duel_death_ms: Dictionary = {}
## `g_session` as `BodySink` reads it (`g_client.c:674-679`). Monotonic, unlike the source's,
## because `CorpseBodies.begin_round` purges the bodies stamped below it.
var duel_epoch: int = 0
var _duel_events: int = 0
var duel_prints: Dictionary = {}


func _init(effects: ModeEffects, state: Match, ids: Array[String], vacant_table: Dictionary, dormant_table: Dictionary,
		round_spectators: Dictionary, actors_table: Dictionary, telefrag_table: Dictionary, participants_table: Dictionary) -> void:
	_effects = effects
	match_state = state
	_ids = ids
	vacant = vacant_table
	dormant = dormant_table
	_round_spectators = round_spectators
	actors = actors_table
	_telefrag = telefrag_table
	participants = participants_table


func bind_match_state(state: Match) -> void:
	match_state = state


func bind_ids(ids: Array[String]) -> void:
	_ids = ids


func configure(arena_supplied: Arena, gametype_requested: int, teamrole: int, time_limit_was_asked_for: bool,
		frag_limit_was_asked_for: bool, score_limit: int, duel_limit: int,
		respawns: String = WaveRespawns.RESPAWNS_NONE, tickets: int = WaveRespawns.DEFAULT_TICKETS,
		wave_seconds: int = WaveRespawns.DEFAULT_WAVE_SECONDS) -> void:
	arena = arena_supplied
	requested_gametype = gametype_requested
	br_teamrole = teamrole
	br_respawns = respawns
	br_tickets = tickets
	br_wave_seconds = wave_seconds
	_time_limit_was_asked_for = time_limit_was_asked_for
	_frag_limit_was_asked_for = frag_limit_was_asked_for
	_score_limit = score_limit
	_duel_limit = duel_limit


## After `match_state.start()`, which leaves `level.teamScores` alone (`G_InitGame` clears it).
func reset_match() -> void:
	if team_state != null:
		team_state.reset_scores()
	_mode_due_ms = 0


## `ClientBegin` starts a seat taken afresh at Duel `PERS_SCORE` 0.
func forget_kill_tally_of(id: String) -> void:
	var rules: Object = match_state.rules
	if rules != null and rules.has_method("apply_frag_for_death"):
		rules.call("clear_frags_of", match_state.participant_ids.find(id))


func tick() -> void:
	if match_state.elapsed_ms >= _mode_due_ms:
		_mode_due_ms = match_state.elapsed_ms + MODE_CADENCE_MS
		# `CheckDuel` before `CheckExitRules`, as `G_RunFrame` orders them.
		if duel_schedule != null:
			_tick_duel(match_state.elapsed_ms)
		var alive_count: int = 0
		for id: String in _ids:
			if match_state.alive[id]:
				alive_count += 1
		var outcome: int = match_state.tick_mode(alive_count)
		_latch_round_verdict()
		if outcome == MatchRules.END_ROUND:
			if round_rules == null:
				push_error("mode asked for a round end; no round state is installed")
			else:
				settle_round()
		# The new round is set up a tick after the win, as in the source (`g_main.c:2524-2525`, `:2650-2653`).
		if round_rules != null and (round_rules.last_events & RoundState.EV_ROUND_SETUP) != 0:
			setup_new_round()


## Applies the floor, the award and the cap (`g_main.c:2592-2615`), and pays the dead too. A tie's
## wider test (`:2635`) also pays a `TEAM_FREE` seat.
func settle_round() -> void:
	if round_rules == null or team_state == null or economy == null:
		return
	# After a robbery the winner is `SIDE_NONE` and nobody tied, so the general path would pay nobody.
	if round_rules.has_method(&"robbery_paid_side") \
			and (int(round_rules.last_events) & RoundState.EV_BANK_ROBBED) != 0:
		_settle_robbery()
		return
	var tied: bool = bool(round_rules.was_tied())
	var winner: int = int(round_rules.winner_side())
	var loser: int = TeamState.opposing_side(winner) if TeamState.is_side(winner) else TeamState.TEAM_FREE
	for index: int in _ids.size():
		var id: String = _ids[index]
		if vacant.has(id):
			continue
		var team: int = team_state.team_of(index)
		var before: int = int(economy.money_of(id))
		var after: int = RoundSettlement.settled_money_on_tie(
			before, team, RoundSettlement.MIN_MONEY,
			RoundSettlement.DEFAULT_MAX_MONEY, RoundSettlement.ROUND_LOSE_MONEY) if tied else RoundSettlement.settled_money(
			before, team, winner, loser, RoundSettlement.MIN_MONEY,
			RoundSettlement.DEFAULT_MAX_MONEY, RoundSettlement.ROUND_WIN_MONEY, RoundSettlement.ROUND_LOSE_MONEY)
		if after != before:
			economy.set_money(id, after)
		# The jar is paid and capped on its own line, with no floor (`:2602`, `:2608`, `:2614-2615`; `:2638`, `:2643-2644`).
		if saved_money.has(id):
			saved_money[id] = RoundSettlement.settled_saved_money_on_tie(
				int(saved_money[id]), team, RoundSettlement.DEFAULT_MAX_MONEY,
				RoundSettlement.ROUND_LOSE_MONEY) if tied else RoundSettlement.settled_saved_money(
				int(saved_money[id]), team, winner, loser, RoundSettlement.DEFAULT_MAX_MONEY,
				RoundSettlement.ROUND_WIN_MONEY, RoundSettlement.ROUND_LOSE_MONEY)


## `BankRobbed` (`g_main.c:2360-2384`). Not `robber_side()`, which the rotation has already flipped.
func _settle_robbery() -> void:
	var robbers: int = int(round_rules.robbery_paid_side())
	var defenders: int = RobberyState.defender_for_robber(robbers)
	var win_award: int = int(round_rules.robbery_win_award(RoundSettlement.ROUND_WIN_MONEY))
	for index: int in _ids.size():
		var id: String = _ids[index]
		if vacant.has(id):
			continue
		var before: int = int(economy.money_of(id))
		var after: int = RoundSettlement.settled_money(
			before, team_state.team_of(index), robbers, defenders, RoundSettlement.MIN_MONEY,
			RoundSettlement.DEFAULT_MAX_MONEY, win_award, RoundSettlement.ROUND_LOSE_MONEY)
		if after != before:
			economy.set_money(id, after)
		if saved_money.has(id):
			saved_money[id] = RoundSettlement.settled_saved_money(
				int(saved_money[id]), team_state.team_of(index), robbers, defenders,
				RoundSettlement.DEFAULT_MAX_MONEY, win_award, RoundSettlement.ROUND_LOSE_MONEY)


## "Waiting for players" (`g_main.c:2506-2514`): every seat, vacant too, spectates its side (`g_cmds.c:1119-1128`).
func open_round_lead_in() -> void:
	if round_rules == null or team_state == null:
		return
	clear_round_verdict()
	round_rules.open_lead_in()
	for index: int in _ids.size():
		var team: int = team_state.team_of(index)
		if TeamState.is_side(team):
			team_state.set_team(index, TeamState.spectator_of(team))
		_effects.wait_behind_a_camera(_ids[index], index)
	round_rules.refresh_playing_client_count()


## `SetTeam(ent, "redspec"/"bluespec")` (`g_cmds.c:683-696`).
func save_wallet_for_round(id: String) -> void:
	if economy == null or round_rules == null:
		return
	saved_money[id] = int(economy.money_of(id))


## Unfloored (`g_cmds.c:674-682`); the spawn that follows applies the floor (`g_client.c:2289-2290`).
func _restore_wallet_for_round(id: String) -> void:
	if economy == null or not saved_money.has(id):
		return
	economy.set_money(id, int(saved_money[id]))


func empty_every_jar() -> void:
	saved_money.clear()


func forget_jar(id: String) -> void:
	saved_money.erase(id)


## `SetTeam` writes the jar back before `ClientSpawn` runs (`g_main.c:2285-2288`).
func promote_to_side(id: String, index: int, team: int) -> void:
	_restore_wallet_for_round(id)
	team_state.set_team(index, TeamState.side_of_spectator(team))


## `Setup_NewRound` (`g_main.c:2262-2330`); survivors are placed again with their guns (`:2289-2296`).
func setup_new_round() -> void:
	if round_rules == null or team_state == null:
		return
	_in_round_setup = true
	_effects.end_all_takeovers("round")
	for id: String in match_state.held_out_ids():
		if match_state.release_held_out(id):
			_effects.forget_auto_respawn(id)
	# `SPECTATOR_NOT` (`g_cmds.c:639`) before the respawns, which place nobody still watching.
	_effects.release_round_spectators()
	# Before the loops below, so a survivor is placed on their new side's class.
	_effects.apply_pending_sides()
	# `TeamCount` skips a client not connected (`g_client.c:937-964`).
	for index: int in _ids.size():
		var team: int = team_state.team_of(index)
		var seat: String = _ids[index]
		if TeamState.is_team_spectator(team) and not vacant.has(seat):
			promote_to_side(seat, index, team)
	for index: int in _ids.size():
		var id: String = _ids[index]
		if vacant.has(id) or not match_state.alive.get(id, false):
			continue
		if not TeamState.is_side(team_state.team_of(index)):
			continue
		_effects.try_spawn(id, false, true)
	# Only the wave variant leaves a corpse not held out.
	for index: int in _ids.size():
		var id: String = _ids[index]
		if vacant.has(id) or match_state.alive.get(id, true) or match_state.is_held_out(id):
			continue
		if TeamState.is_side(team_state.team_of(index)):
			match_state.respawn_now(id)
	_effects.service_respawns()
	_in_round_setup = false
	# `g_round++` follows every `ClientSpawn` (`g_main.c:2313`), so `BodySink` (`g_client.c:665-672`)
	# sinks this setup's bodies with the last round's.
	if is_instance_valid(corpses):
		corpses.begin_round(round_rules.round_index())
	clear_items()
	# `SF_CANBUY` is re-earned by standing in a zone (`g_active.c:497`).
	round_rules.clear_buy_zones()


## `ClearItems` (`g_main.c:2089-2163`). Sends no `restart` event: each change is announced.
func clear_items() -> void:
	clear_world()
	if world_items != null and world_items.has_method(&"round_reset"):
		world_items.call(&"round_reset")


func clear_world() -> void:
	_effects.clear_gatlings()
	if is_instance_valid(arena) and is_instance_valid(arena.interactions):
		var interactions: Object = arena.interactions
		interactions.world.round_reset()
		var said: Variant = interactions.world.get(&"last_round_reset_events")
		if said is Array and not (said as Array).is_empty() and interactions.has_method(&"announce"):
			interactions.call(&"announce", said)
		interactions.apply_states()


## `timeout` is the tie branch's "Time Out" (`g_main.c:2620`); a Bank Robbery clock running out
## with both sides standing is a defender win (`:2546-2551`), never a timeout.
func _latch_round_verdict() -> void:
	if round_rules == null:
		return
	var events: int = int(round_rules.last_events)
	if (events & RoundState.EV_ROUND_SETUP) != 0:
		clear_round_verdict()
	elif (events & RoundState.EV_BANK_ROBBED) != 0 and round_rules.has_method(&"robbery_paid_side"):
		verdict_event = MatchReplica.VERDICT_ROBBED
		verdict_side = int(round_rules.robbery_paid_side())
		verdict_timeout = false
		verdict_ms = match_state.elapsed_ms
		_effects.end_all_takeovers("round")
	elif (events & RoundState.EV_ROUND_WON) != 0:
		var winner: int = int(round_rules.winner_side())
		var tied: bool = not TeamState.is_side(winner)
		var end_ms: int = int(round_rules.round_end_ms())
		verdict_event = MatchReplica.VERDICT_DECIDED
		verdict_side = 0 if tied else winner
		verdict_timeout = tied and end_ms > 0 and match_state.elapsed_ms >= end_ms
		verdict_ms = match_state.elapsed_ms
		_effects.end_all_takeovers("round")


func clear_round_verdict() -> void:
	verdict_event = MatchReplica.VERDICT_NONE
	verdict_side = 0
	verdict_timeout = false
	verdict_ms = -1


## `g_round` (`g_client.c:880`), raised only after the setup respawns everyone (`g_main.c:2313`).
func body_round() -> int:
	if duel_schedule != null:
		return duel_epoch
	if round_rules == null:
		return 0
	return int(round_rules.round_index()) - (1 if _in_round_setup else 0)


## `G_TouchStartpoint` and `G_TouchTriggers`' escape half (`g_active.c:1750-1754`); `SF_CANBUY` is granted afresh each tick (`:497`).
func sweep_round_zones() -> void:
	if round_rules == null or team_state == null:
		return
	var records: Array = arena.team_spawns()
	var zones: RefCounted = arena.escape_volumes()
	var robbery: bool = round_rules.has_method(&"record_escape")
	for index: int in _ids.size():
		var id: String = _ids[index]
		if not match_state.alive.get(id, false):
			continue
		var side: int = team_state.team_of(index)
		# The source's `>= TEAM_SPECTATOR` test (`g_active.c:302-304`, `:459-461`), from the other end.
		if not TeamState.is_side(side):
			continue
		var origin_source: Vector3 = MapEntityBody.to_source(actors[id].global_position)
		if not records.is_empty():
			round_rules.set_in_buy_zone(index,
				SpawnSelection.in_buy_zone(records, origin_source,
					str(round_rules.spawn_class_for_side(side))))
		if not robbery or zones == null or bool(zones.call(&"is_empty")):
			continue
		# `Touch_Escape` returns without `PW_GOLD` (`g_trigger.c:119-120`).
		if economy == null or not economy.carries_moneybag(id):
			continue
		if int(zones.call(&"touched_by_origin", side, origin_source)) == EscapeZones.NO_ZONE:
			continue
		# The round ends on `CheckRound`'s next pass (`g_main.c:2519`). -1 means a repeat touch.
		var reward: int = int(round_rules.record_escape(index, true))
		if reward < 0:
			continue
		# `AddScore` (`g_trigger.c:136`).
		match_state.credit_score(id, reward)


## Spawns from the free-for-all pool (`g_client.c:2085`). `PickTeam` (`g_client.c:1027-1050`) ends
## on a bare `return TEAM_BLUE` (`:1049`), so the first player dealt is blue.
func _install_team_deathmatch(map_id: String) -> void:
	var rules := TeamDeathmatchRules.new()
	# Read before `configure_rules`, which drops the standing limit on a mode change.
	var standing_limit: int = match_state.frag_limit
	var rules_error: String = match_state.configure_rules(rules)
	if not rules_error.is_empty():
		push_error("Team Deathmatch rules refused for '%s': %s" % [map_id, rules_error])
		return
	# `fraglimit` (`g_main.c:243`).
	match_state.frag_limit = _limit_for_mode(standing_limit, TeamDeathmatchRules.DEFAULT_SCORE_LIMIT)
	# `g_timelimit` registers as 0 (`g_main.c:244`) and applies to `GT_TEAM`. An unasked limit is that, not the port's 180 s.
	if not _time_limit_was_asked_for:
		var schema: Dictionary = rules.config_schema()
		var clock: Dictionary = schema.get("time_limit_seconds", {}) as Dictionary
		match_state.time_limit_ms = int(clock.get("default", 0)) * 1000
	var teams: TeamState = rules.team_state
	teams.resize(_ids.size())
	for index: int in _ids.size():
		if dormant.has(_ids[index]):
			continue
		teams.set_team(index, teams.pick_team(index))
	rules.refresh_playing_client_count()
	team_state = teams
	_effects.rebind_mode_reads()
	refresh_team_membership()


func _limit_for_mode(standing_limit: int, mode_default: int) -> int:
	return standing_limit if _frag_limit_was_asked_for else mode_default


## `sg_rtppoints` (`g_main.c:874-886`). Keep the clamp in `derive_rtp_points`, because
## `SetSpawnPos` spins forever at one point.
func _rtp_points_for(map_id: String) -> int:
	var counts: Dictionary = {
		RoundState.SPAWN_CLASS_NAMES[RoundState.SPAWN_CLASS_RED_PLAYER]: MapModeCensus.team_red_player(map_id),
		RoundState.SPAWN_CLASS_NAMES[RoundState.SPAWN_CLASS_BLUE_PLAYER]: MapModeCensus.team_blue_player(map_id),
		RoundState.SPAWN_CLASS_NAMES[RoundState.SPAWN_CLASS_RED_SPAWN]: MapModeCensus.team_red_spawn(map_id),
		RoundState.SPAWN_CLASS_NAMES[RoundState.SPAWN_CLASS_BLUE_SPAWN]: MapModeCensus.team_blue_spawn(map_id),
	}
	return RoundState.derive_rtp_points(counts)


## Refuses a map with no `redplayer`/`blueplayer` pair, where the original divides by zero
## (`g_team.c:1181-1192`). It starts no round, because only `CheckRound` calls `Setup_NewRound` (`g_main.c:2525`).
func _install_round_teamplay(map_id: String) -> void:
	# Not `not mode_available_for_map`, because a map the census never measured must not be refused.
	if MapCatalogue.mode_refused_by_map(map_id, MapCatalogue.GAMETYPE_ROUND):
		push_error("Round Teamplay asked for on '%s', which authors no team spawn pair" % map_id)
		return
	var rules := RoundRules.new()
	var rules_error: String = match_state.configure_rules(rules)
	if not rules_error.is_empty():
		push_error("Round Teamplay rules refused for '%s': %s" % [map_id, rules_error])
		return
	# `scorelimit` (`g_main.c:2033`, default `:248`): rounds won, never `frag_limit`.
	match_state.frag_limit = _score_limit if _score_limit >= 0 else RoundRules.DEFAULT_SCORE_LIMIT
	if not _time_limit_was_asked_for:
		var schema: Dictionary = rules.config_schema()
		var clock: Dictionary = schema.get("time_limit_seconds", {}) as Dictionary
		match_state.time_limit_ms = int(clock.get("default", 0)) * 1000
	rules.configure_round(_rtp_points_for(map_id))
	rules.resize_roster(_ids.size())
	var teams: TeamState = rules.team_state
	for index: int in _ids.size():
		if dormant.has(_ids[index]):
			continue
		teams.set_team(index, teams.pick_team(index))
	rules.refresh_playing_client_count()
	team_state = teams
	round_rules = rules
	_effects.rebind_mode_reads()
	refresh_team_membership()


## Refuses a map without a team pair, a bag and a `trigger_escape`, where nobody could win a round.
## The role coin is seeded (`g_main.c:2209`).
func _install_bank_robbery(map_id: String) -> void:
	if MapCatalogue.mode_refused_by_map(map_id, MapCatalogue.GAMETYPE_BANK_ROBBERY):
		push_error("Bank Robbery asked for on '%s', which authors no team pair, bag or escape" % map_id)
		return
	var rules: BankRobberyRules = _bank_robbery_rules_for_options()
	var rules_error: String = match_state.configure_rules(rules)
	if not rules_error.is_empty():
		push_error("Bank Robbery rules refused for '%s': %s" % [map_id, rules_error])
		return
	# `scorelimit` (`g_main.c:2033`); an unasked limit keeps the rules' own registration default.
	if _score_limit >= 0:
		match_state.frag_limit = _score_limit
	if not _time_limit_was_asked_for:
		var schema: Dictionary = rules.config_schema()
		var clock: Dictionary = schema.get("time_limit_seconds", {}) as Dictionary
		match_state.time_limit_ms = int(clock.get("default", 0)) * 1000
	rules.configure_round(_rtp_points_for(map_id))
	rules.set_robbery_seed(seed)
	rules.configure_robbery(br_teamrole)
	rules.resize_roster(_ids.size())
	var teams: TeamState = rules.team_state
	for index: int in _ids.size():
		if dormant.has(_ids[index]):
			continue
		teams.set_team(index, teams.pick_team(index))
	rules.refresh_playing_client_count()
	# The source deals in `Setup_NewRound` (`g_main.c:2270`, `:2193-2212`); nothing observes
	# `g_robteam` earlier.
	rules.robbery_state.assign_initial_roles()
	rules.round_state.set_roles(rules.robbery_state.robber_side(), rules.robbery_state.defender_side())
	team_state = teams
	round_rules = rules
	_effects.rebind_mode_reads()
	refresh_team_membership()


## An invalid wave option installs the standard rules; the match is never refused for it.
func _bank_robbery_rules_for_options() -> BankRobberyRules:
	if br_respawns.is_empty() or br_respawns == WaveRespawns.RESPAWNS_NONE:
		return BankRobberyRules.new()
	if br_respawns != WaveRespawns.RESPAWNS_WAVES or not WaveRespawns.is_tickets_value(br_tickets) \
			or not WaveRespawns.is_wave_seconds_value(br_wave_seconds):
		push_error("Bank Robbery variant refused (br_respawns '%s', br_tickets %d, br_wave_seconds %d): the standard rules are installed"
				% [br_respawns, br_tickets, br_wave_seconds])
		return BankRobberyRules.new()
	var waves := BankRobberyWavesRules.new()
	waves.configure_waves(br_wave_seconds, br_tickets)
	return waves


## `CalculateRanks`' team half (`g_main.c:1266`, `:1284-1292`): a vacant slot counts for no side.
func refresh_team_membership() -> void:
	if team_state == null:
		return
	for index: int in _ids.size():
		team_state.set_eligible(index, not vacant.has(_ids[index]))
	var rules: Object = match_state.rules
	if rules.has_method(&"refresh_playing_client_count"):
		rules.call(&"refresh_playing_client_count")


## `BG_MapPrefix`'s mode. Each install sets its limit after `configure_rules`, which drops a standing one.
func install_mode_rules() -> void:
	team_state = null
	round_rules = null
	_effects.rebind_mode_reads()
	_round_spectators.clear()
	clear_round_verdict()
	duel_parts = null
	duel_schedule = null
	_effects.rebind_mode_reads()
	_duel_part_count = 0
	duel_actor_index.clear()
	duel_spawn_feet = PackedVector3Array()
	duel_spawn_yaw = PackedFloat32Array()
	duel_spawn_pitch = PackedFloat32Array()
	var map_id: String = arena.map_name()
	var gametype: int = Gametype.gametype_for_map(map_id, requested_gametype)
	spectators = SpectatorState.new()
	_effects.rebind_mode_reads()
	spectators.configure(_ids.size())
	spectators.configure_policy({
		# Duel saves money and stars (`g_cmds.c:659-668`, `:769-770`); others the score (`:915-917`).
		"saves_wins": gametype == Gametype.GT_DUEL,
		"saves_score": gametype != Gametype.GT_DUEL,
	})
	if gametype == Gametype.GT_TEAM:
		_install_team_deathmatch(map_id)
		return
	if gametype == Gametype.GT_RTP:
		_install_round_teamplay(map_id)
		return
	if gametype == Gametype.GT_BR:
		_install_bank_robbery(map_id)
		return
	if gametype != Gametype.GT_DUEL:
		return
	var records: Array[Dictionary] = _duel_spawn_records()
	if records.is_empty():
		push_error("Duel asked for on '%s', whose arena carries no part spawn point" % map_id)
		return
	var rules_error: String = match_state.configure_rules(DuelRules.new())
	if not rules_error.is_empty():
		push_error("Duel rules refused for '%s': %s" % [map_id, rules_error])
		return
	# `duellimit` (`g_main.c:249`), tested against `sess.losses`, which are round wins (`:1959-1978`).
	match_state.frag_limit = _duel_limit if _duel_limit >= 0 else DuelRules.DEFAULT_DUEL_LIMIT
	# `g_timelimit` applies to Duel too (`g_main.c:1923-1940`).
	if not _time_limit_was_asked_for:
		var schema: Dictionary = DuelRules.new().config_schema()
		var clock: Dictionary = schema.get("time_limit_seconds", {}) as Dictionary
		match_state.time_limit_ms = int(clock.get("default", 0)) * 1000

	var parts := DuelParts.new()
	var spawns: Array = DuelPartInputs.part_spawns(records)
	var intermissions: Array = DuelPartInputs.intermission_points(arena.intermission_spots())
	var targets: Dictionary = arena.target_points()
	parts.build(intermissions, spawns, targets)
	for index: int in records.size():
		duel_spawn_feet.append(records[index]["feet"] as Vector3)
		duel_spawn_yaw.append(DuelPartInputs.view_yaw(parts.spawn_look_angles(index).y))
		duel_spawn_pitch.append(DuelPartInputs.view_pitch(parts.spawn_look_angles(index).x, Command.MAX_AIM_PITCH))
	duel_parts = parts
	_effects.rebind_mode_reads()
	_duel_part_count = parts.part_count()
	if not parts.has_authored_parts():
		# "Warning: No Map Parts Defined!" (`g_main.c:855-858`); played as one part.
		push_warning("Duel on '%s': no info_player_intermission carries a part; played as one part"
			% map_id)
	duel_schedule = DuelSchedule.new()
	_effects.rebind_mode_reads()
	for index: int in _ids.size():
		duel_actor_index[_ids[index]] = index
	# `ScoreIsTied`'s sort (`g_main.c:1208-1239`), bound here so a session with no economy ranks too.
	match_state.rules.call(&"bind_standings", Callable(self, "_duel_plays"), Callable(self, "_duel_stars"))


func _duel_spawn_records() -> Array[Dictionary]:
	return DuelPartInputs.part_spawn_records(arena.authored_spawns())


func reset_duel_session() -> void:
	duel_death_ms.clear()
	_duel_events = 0
	duel_prints.clear()
	duel_epoch = 0
	if duel_schedule == null:
		return
	duel_parts.release_all_claims()
	duel_schedule.configure(_ids.size(), _duel_part_count, DuelRules.DEFAULT_DU_ENABLETRIO, DuelRules.DEFAULT_DU_FORCETRIO)
	duel_schedule.set_seed(seed)
	for id: String in _ids:
		var index: int = int(duel_actor_index.get(id, -1))
		var seated: bool = not vacant.has(id)
		duel_schedule.set_connected(index, seated)
		# `client->realspec`: a slot nobody occupies is never picked and never counted.
		duel_schedule.set_real_spectator(index, not seated)


func note_duel_death(id: String, at_ms: int) -> void:
	duel_death_ms[id] = at_ms


func forget_duel_death(id: String) -> void:
	duel_death_ms.erase(id)


## `CheckDuel`. It is the only driver of the exit from a session, because the part's survivor count
## reads `TEAM_SPECTATOR`, not death (`g_active.c:1793-1825`, `g_main.c:3327-3334`).
func _tick_duel(now_ms: int) -> void:
	for id: Variant in duel_death_ms.keys():
		# A bot presses once its respawn time passes (`ai_dmnet.c:1832`, `ai_main.c:860`); `spectate_due` adds that
		# 3000 ms itself (`g_combat.c:944`).
		var bot_pressed: bool = participants.has(id) and bool(participants[id].is_bot)
		if DuelIntro.spectate_due(now_ms - int(duel_death_ms[id]), bot_pressed):
			_effects.duel_leave_session(str(id))
	var events: int = duel_schedule.tick(now_ms)
	_duel_events = events
	_latch_duel_prints(events, now_ms)
	_effects.sync_duel_waiting()
	if events & (DuelSchedule.EV_WAVE_START | DuelSchedule.EV_ROUND_WON | DuelSchedule.EV_ROUND_TIED) != 0:
		# `g_session` changes here (`g_main.c:3223`, `:3415`), so `BodySink` clears the bodies first.
		duel_epoch += 1
		if is_instance_valid(corpses):
			corpses.begin_round(duel_epoch)
	if events & DuelSchedule.EV_WAVE_START != 0:
		# `ClearItems()` (`g_main.c:3225`, `:2158-2161`); its item half is a known gap from the source.
		clear_world()
		duel_parts.release_all_claims()
		for actor: int in duel_schedule.wave_spawn_actors():
			var id: String = _ids[actor]
			_effects.take_out_of_world(id)
			duel_death_ms.erase(id)
			match_state.release_held_out(id)
			_effects.forget_auto_respawn(id)
		for actor: int in duel_schedule.wave_spectate_actors():
			var id: String = _ids[actor]
			_effects.take_out_of_world(id)
			duel_death_ms.erase(id)
			match_state.release_held_out(id)
	if events & DuelSchedule.EV_ROUND_WON != 0:
		var winner: int = duel_schedule.round_winner()
		if winner >= 0 and winner < _ids.size():
			match_state.credit_score(_ids[winner], 1)


## Latches the parts first, to their own players (`g_main.c:3347-3386`), then the round to everybody
## (`:3419-3428`). The last writer wins a slot, as a later `cp` does. An outright-less round prints nothing (`:3409`).
func _latch_duel_prints(events: int, now_ms: int) -> void:
	if events & DuelSchedule.EV_SESSION_END != 0:
		for part: int in duel_schedule.settled_parts():
			var survivor: int = duel_schedule.part_survivor(part)
			var kind: int = MatchReplica.DUEL_PRINT_SESSION_WON if survivor >= 0 else MatchReplica.DUEL_PRINT_SESSION_TIED
			for player: int in duel_schedule.part_players(part):
				duel_prints[player] = {"kind": kind, "winner": survivor, "ms": now_ms}
	var round_kind: int = MatchReplica.DUEL_PRINT_NONE
	var round_winner: int = -1
	if events & DuelSchedule.EV_ROUND_WON != 0:
		round_kind = MatchReplica.DUEL_PRINT_ROUND_WON
		round_winner = duel_schedule.round_winner()
	elif events & DuelSchedule.EV_ROUND_TIED != 0:
		round_kind = MatchReplica.DUEL_PRINT_ROUND_TIED
	if round_kind == MatchReplica.DUEL_PRINT_NONE:
		return
	for index: int in _ids.size():
		duel_prints[index] = {"kind": round_kind, "winner": round_winner, "ms": now_ms}


func duel_print_of(index: int) -> Dictionary:
	return duel_prints.get(index, {})


## The first `g_roundNoMoveTime` of a round being played; `is_frozen` alone would also count the
## lead-in, "waiting for players" and the gap after a verdict.
func in_freeze_time() -> bool:
	if round_rules == null or team_state == null:
		return false
	if int(round_rules.round_index()) < 1 or bool(round_rules.is_waiting_for_players()) \
			or int(round_rules.next_round_start_ms()) != RoundState.NO_NEXT_ROUND:
		return false
	return bool(round_rules.is_frozen(match_state.elapsed_ms, true))


## `STAT_WINS`.
func spectator_wins(index: int) -> int:
	return int(duel_schedule.wins(index)) if duel_schedule != null else 0


## `sg_nomovetime` (`g_active.c:1597-1604`). Keeps the weapon and the view, unlike the Duel
## freeze. The holster at the call site is Duel-only.
func round_frozen(id: String) -> bool:
	if round_rules == null or team_state == null:
		return false
	var index: int = _ids.find(id)
	if index < 0:
		return false
	var playing: bool = TeamState.is_side(team_state.team_of(index)) and not match_state.is_held_out(id)
	# `!(client->dontTelefrag)` (`g_active.c:1594`); client prediction has no such exemption.
	var dont_telefrag: bool = bool((_telefrag.get(id, {}) as Dictionary).get("ghosted", false))
	return bool(round_rules.is_frozen(match_state.elapsed_ms, playing, dont_telefrag))


## Moves and buttons deleted before Pmove during a wave's intro (`g_active.c:1576-1591`). The view
## is not frozen here; the camera lock is the client's `SF_DU_INTRO` flag.
func duel_intro_frozen(id: String) -> bool:
	if duel_schedule == null:
		return false
	if not duel_schedule.is_in_play(int(duel_actor_index.get(id, -1))):
		return false
	var due: int = duel_schedule.next_wave_start_ms()
	if due != 0 and due > match_state.elapsed_ms:
		return false
	return not DuelIntro.may_shoot(duel_schedule.round_elapsed_ms(match_state.elapsed_ms))


## `SF_DU_WON` (`g_active.c:1615-1617`).
func attack_stripped(id: String) -> bool:
	return duel_schedule != null and duel_schedule.has_medal(int(duel_actor_index.get(id, -1)))


## Connected and not `realspec` (`g_main.c:1284-1292`); a waiting spectator still counts.
func _duel_plays(index: int) -> bool:
	if index < 0 or index >= _ids.size() or vacant.has(_ids[index]):
		return false
	return spectators == null or not spectators.is_spectating(index) or _round_spectators.has(_ids[index])


## `sess.wins` (`g_main.c:1220-1227`).
func _duel_stars(index: int) -> int:
	return int(duel_schedule.wins(index)) if duel_schedule != null else 0


## `OnSameTeam` (`g_team.c:197-211`) is the whole test.
func kill_kind(victim: String, killer: String) -> String:
	if team_state == null or killer.is_empty() or killer == victim:
		return "enemy"
	if team_state.same_session_team(_ids.find(killer), _ids.find(victim)):
		return "teamkill"
	return "enemy"


## "" for a player with no side, who would otherwise get the red class from the `== TEAM_BLUE` test.
func round_spawn_class(id: String) -> String:
	if round_rules == null or team_state == null:
		return ""
	var index: int = _ids.find(id)
	if index < 0:
		return ""
	var side: int = team_state.team_of(index)
	if not TeamState.is_side(side):
		return ""
	return str(round_rules.blue_spawn_class() if side == TeamState.TEAM_BLUE else round_rules.red_spawn_class())


## Raises dynamite to two, never lowers it (`g_client.c:2251-2254`). Runs before the player is announced, so a replica sees it.
func give_robber_dynamite(id: String) -> void:
	if economy == null or round_rules == null or not round_rules.has_method(&"dynamite_after_spawn"):
		return
	var before: Dictionary = economy.snapshot(id)
	if before.is_empty():
		return
	var held: int = int((before.consumables as Dictionary).get("dynamite", 0))
	var wanted: int = int(round_rules.dynamite_after_spawn(_ids.find(id), held))
	if wanted == held:
		return
	var after: Dictionary = before.duplicate(true)
	(after.consumables as Dictionary)["dynamite"] = wanted
	economy.apply_inventory(id, before, after)


## The wave variant's personal buy window (a port invention).
func note_round_spawn(id: String) -> void:
	if round_rules == null or not round_rules.has_method(&"note_spawn"):
		return
	round_rules.call(&"note_spawn", _ids.find(id), match_state.elapsed_ms)


func holds_respawns_for_verdict() -> bool:
	return round_rules != null and verdict_event != MatchReplica.VERDICT_NONE and not _in_round_setup


## Anyone off the roster (a hazard, a departed body) is nobody's teammate. Self-damage is never
## friendly fire (`targ != attacker`).
func friendly_fire_lands(victim_id: String, shooter_id: String) -> bool:
	if shooter_id.is_empty() or shooter_id == victim_id:
		return true
	var rules: RefCounted = match_state.rules
	if rules == null or rules.damages_teammates():
		return true
	var victim_index: int = _ids.find(victim_id)
	var shooter_index: int = _ids.find(shooter_id)
	if victim_index < 0 or shooter_index < 0:
		return true
	return bool(rules.damage_lands(victim_index, shooter_index))


func gametype() -> int:
	return match_state.gametype()


## Separate from `match_replica`, which deep-duplicates four dictionaries, because the server asks every tick.
func round_state_view() -> Dictionary:
	return ModeViewSource.round_view_of(team_state, round_rules, _ids.size(), match_state, round_waiting, published_robber_side,
			bag_carrier_slot, _verdict)


func _verdict() -> Array:
	return [verdict_event, verdict_side, verdict_timeout, verdict_ms]


## `level.warmupTime == -1` (`g_main.c:2508-2509`).
func round_waiting() -> bool:
	return round_rules != null and round_rules.has_method(&"is_waiting_for_players") \
			and bool(round_rules.is_waiting_for_players())


## `STAT_FLAGS & SF_CANBUY`, from the table `may_buy` reads, so a greyed menu never disagrees with a purchase.
func in_buy_zone_for(id: String) -> bool:
	if round_rules == null or id.is_empty():
		return false
	return bool(round_rules.is_in_buy_zone(_ids.find(id)))


## `PERS_ROBBER` (`cg_newdraw.c:691-706`), not `g_robteam`, which the verdict rotates at once.
func published_robber_side() -> int:
	if round_rules.has_method(&"round_robber_side"):
		return int(round_rules.round_robber_side())
	return int(round_rules.robber_side())


## Searched on every call and never cached, because the bag moves by paths the session does not all see.
func bag_carrier_slot() -> int:
	if economy == null:
		return -1
	for index: int in _ids.size():
		if economy.carries_moneybag(_ids[index]):
			return index
	return -1
