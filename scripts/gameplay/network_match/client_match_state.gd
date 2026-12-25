# SPDX-License-Identifier: GPL-2.0-or-later
## What a game client has been told, and the one place it is written; each reset point is one call here.
## It decides, predicts and decodes nothing, and the interpolators and stores it holds stay their owners'.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const MovementMatchRules = preload("res://scripts/adapters/movement/movement_match_rules.gd")
const ModeStateCodec = preload("res://scripts/adapters/network_match/mode_state_codec.gd")
const ModeViewFill = preload("res://scripts/domain/participants/mode_view_fill.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")

const SNAPSHOT_STALE: int = 0
const SNAPSHOT_PART: int = 1
const SNAPSHOT_NEW: int = 2

## The body this client's commands drive: only `MSG_OWNER_CHANGED` moves it, never a snapshot.
var slot: int = -1
## The player's own seat, which no takeover moves: who this client is (`owner_id`).
var home_slot: int = -1
var roster: PackedStringArray = PackedStringArray()
var human_ids: PackedStringArray = PackedStringArray()
## The last `MSG_NAMES`, in roster order.
var participant_names: PackedStringArray = PackedStringArray()
## The welcome's tables, never this build's own, or a server built against another would rename every character.
var weapon_table: PackedStringArray = PackedStringArray()
var character_table: PackedStringArray = PackedStringArray()
var fixture: String = "covered"
var tick_rate: int = 60
var snapshot_interval: int = 2
var match_generation: int = 0
var frag_limit: int = 0
var time_limit_ms: int = 0
var gametype: int = 0
## Part 1 at index 0; empty outside Duel.
var duel_part_names: PackedStringArray = PackedStringArray()
const VELOCITY_STEP_UNSAID: int = MovementMatchRules.VELOCITY_STEP_UNSAID
const MODEL_UNSAID: String = MovementMatchRules.MODEL_UNSAID
## Given to the predicted body (`MovementMatchRules.apply_said`); the UNSAID values leave the body as built.
var movement_model: String = MODEL_UNSAID
var velocity_step_msec: int = VELOCITY_STEP_UNSAID

var latest_server_tick: int = -1
## One bit per applied packet of `latest_server_tick`'s snapshot; only the first reads the header.
var parts_applied: int = 0
var latest_elapsed_ms: int = 0
var latest_phase: String = "idle"
var latest_overtime: bool = false
## Arrives in the match_flags byte like `latest_overtime`, but is predicted against.
var latest_round_freeze: bool = false
var paused: bool = false
var finished_match: MatchReplica = null
## The last `MSG_DUEL_STATE`, replaced whole: the server sends every slot.
var duel_state: Dictionary = {}
## The last `MSG_ROUND_STATE`; empty without teams.
var round_state: Dictionary = {}

var own_replica: ParticipantReplica = null
var own_alive: bool = false
var own_life: int = -1
var own_health: int = 0
var own_ammo: int = 0
var own_reserve: int = 0
var own_reloading: bool = false
var own_reload_progress: float = 0.0
## Sent reliably and only on change, so it is written back onto every snapshot's record.
var owner_state: Dictionary = {}

## slot -> [tick, replica], beside the interpolator so placing the box leaves its health counters alone.
var newest_records: Dictionary = {}
var proxy_replicas: Dictionary = {}
var interpolators: Dictionary = {}
## The presenter reads it by this name, as a session's, and loads no model until somebody holds the slot.
var vacant: Dictionary = {}

var items: RefCounted = null
var gatlings: RefCounted = null


func _init(item_store: RefCounted, gatling_store: RefCounted) -> void:
	items = item_store
	gatlings = gatling_store


func adopt_welcome(welcome: Dictionary) -> void:
	slot = int(welcome.slot)
	home_slot = slot
	roster = welcome.participant_ids
	human_ids = welcome.human_ids
	fixture = str(welcome.fixture)
	tick_rate = int(welcome.tick_rate)
	snapshot_interval = int(welcome.snapshot_interval)
	match_generation = int(welcome.match_generation)
	weapon_table = welcome.weapon_ids
	character_table = welcome.character_ids
	frag_limit = int(welcome.frag_limit)
	time_limit_ms = int(welcome.time_limit_ms)
	gametype = int(welcome.gametype)
	duel_part_names = welcome.duel_part_names
	movement_model = str(welcome.get("movement_model", MODEL_UNSAID))
	velocity_step_msec = int(welcome.get("velocity_step_msec", VELOCITY_STEP_UNSAID))


## Taken before a re-welcome's build: names arrive right behind it and are read against its size.
func adopt_roster(next_roster: PackedStringArray) -> void:
	roster = next_roster


## An empty table is one the decoder refused, and leaves the last.
func adopt_names(names: PackedStringArray) -> void:
	if not names.is_empty():
		participant_names = names


func adopt_round_state(fields: Dictionary) -> void:
	if not fields.is_empty():
		round_state = fields


func adopt_duel_state(fields: Dictionary) -> void:
	if not fields.is_empty():
		duel_state = fields


func adopt_frag_limit(limit: int) -> void:
	frag_limit = limit


func adopt_time_limit_ms(limit_ms: int) -> void:
	time_limit_ms = limit_ms


func owner_id() -> String:
	return roster[home_slot] if home_slot >= 0 and home_slot < roster.size() else ""


## Whose eyes this client looks through: the bot they drive, or else their own seat.
func body_id() -> String:
	return roster[slot] if slot >= 0 and slot < roster.size() else ""


func is_driving() -> bool:
	return slot >= 0 and home_slot >= 0 and slot != home_slot


func id_of(index: int) -> String:
	return roster[index] if index >= 0 and index < roster.size() else ""


func slot_of(actor_id: String) -> int:
	if actor_id.is_empty():
		return -1
	return roster.find(actor_id)


## "" for an unknown id or a name not yet heard. Never "You": the original has none.
func display_name(id: String) -> String:
	var index: int = roster.find(id)
	return participant_names[index] if index >= 0 and index < participant_names.size() else ""


func participant_ids() -> Array[String]:
	var ids: Array[String] = []
	for id: String in roster:
		ids.append(id)
	return ids


func is_stale_generation(generation: int) -> bool:
	return generation < match_generation


## True when newer: the last match's result is over and the caller resets what it draws.
func adopt_generation(generation: int) -> bool:
	if generation <= match_generation:
		return false
	match_generation = generation
	finished_match = null
	return true


## The tick becomes the newest only at `adopt_tick`, after the header, as the caller's loss arithmetic needs.
func admit_snapshot(server_tick: int, part: int) -> int:
	if server_tick < latest_server_tick:
		return SNAPSHOT_STALE
	if server_tick == latest_server_tick and latest_server_tick >= 0:
		# A part that arrives twice, or a snapshot repeated whole, changes nothing.
		if (parts_applied & (1 << part)) != 0:
			return SNAPSHOT_STALE
		parts_applied |= 1 << part
		return SNAPSHOT_PART
	parts_applied = 1 << part
	return SNAPSHOT_NEW


func adopt_header(elapsed_ms: int, phase: String, overtime: bool, round_freeze: bool) -> void:
	latest_elapsed_ms = elapsed_ms
	latest_phase = phase
	latest_overtime = overtime
	latest_round_freeze = round_freeze


func adopt_tick(server_tick: int) -> void:
	latest_server_tick = server_tick


## A func_rotating is posed by it, so two machines at the same tick agree without being told where it stands.
func level_time_at(at_tick: float) -> int:
	if latest_server_tick < 0:
		return -1
	return maxi(0, latest_elapsed_ms - roundi((float(latest_server_tick) - at_tick) * 1000.0 / float(tick_rate)))


func add_remote(index: int, interpolator: RefCounted) -> void:
	interpolators[index] = interpolator


func store_remote(index: int, server_tick: int, replica: ParticipantReplica) -> void:
	if not interpolators.has(index):
		return
	(interpolators[index] as RefCounted).push(server_tick, replica)
	newest_records[index] = [server_tick, replica]
	if replica.vacant:
		vacant[replica.id] = true
	elif not vacant.is_empty():
		vacant.erase(replica.id)


## A vacant slot's records come seldom, which the interpolation health counters would read as a starved link.
func rests_vacant(index: int) -> bool:
	if not vacant.is_empty() and vacant.has(roster[index]):
		var held: Variant = proxy_replicas.get(index)
		if held != null and (held as ParticipantReplica).vacant:
			return true
	return false


func keep_sample(index: int, replica: ParticipantReplica) -> void:
	proxy_replicas[index] = replica


func proxy_replica(index: int) -> ParticipantReplica:
	var stored: Variant = proxy_replicas.get(index)
	return stored as ParticipantReplica


func newest_record(index: int) -> ParticipantReplica:
	var record: Array = newest_records.get(index, [])
	return record[1] as ParticipantReplica if record.size() == 2 else null


## What the player's collision box is placed from; null once a restart cleared the interpolator past it.
func standing_record(index: int) -> ParticipantReplica:
	var interpolator: RefCounted = interpolators[index]
	var record: Array = newest_records.get(index, [])
	return record[1] as ParticipantReplica if record.size() == 2 and int(record[0]) == int(interpolator.latest_tick()) else null


func adopt_owner_state(fields: Dictionary) -> void:
	owner_state = fields


## The caller has already written the owner state onto `replica`.
func adopt_own_record(replica: ParticipantReplica) -> void:
	own_replica = replica
	own_health = replica.health
	own_ammo = replica.ammo
	own_reserve = replica.reserve
	own_reloading = replica.reloading
	own_reload_progress = replica.reload_progress


func publish_owner_load(loaded: int, reserve: int, reloading: bool, reload_progress: float, reload_phase: String) -> void:
	own_ammo = loaded
	own_reserve = reserve
	own_reloading = reloading
	own_reload_progress = reload_progress
	if own_replica == null:
		return
	own_replica.ammo = own_ammo
	own_replica.reserve = own_reserve
	own_replica.reloading = own_reloading
	own_replica.reload_progress = own_reload_progress
	own_replica.reload_phase = reload_phase


func is_new_life(life: int) -> bool:
	return not own_alive or life != own_life


func begin_life(life: int) -> void:
	own_alive = true
	own_life = life


func end_life() -> void:
	own_alive = false


## The left body becomes a remote player fed by `interpolator`, seeded with their last own record.
func switch_body(next_slot: int, interpolator: RefCounted) -> int:
	var previous: int = slot
	var left: ParticipantReplica = own_replica
	var taken: ParticipantReplica = newest_record(next_slot)
	interpolators.erase(next_slot)
	newest_records.erase(next_slot)
	proxy_replicas.erase(next_slot)
	vacant.erase(id_of(next_slot))
	if previous >= 0 and previous < roster.size():
		add_remote(previous, interpolator)
		if left != null and latest_server_tick >= 0:
			var record: ParticipantReplica = left.duplicate_replica() as ParticipantReplica
			record.clear_owner_fields()
			store_remote(previous, latest_server_tick, record)
	slot = next_slot
	own_replica = taken.duplicate_replica() as ParticipantReplica if taken != null else null
	own_alive = false
	own_life = -1
	own_health = own_replica.health if own_replica != null else 0
	own_ammo = 0
	own_reserve = 0
	own_reloading = false
	own_reload_progress = 0.0
	owner_state = {}
	return previous


func set_paused(value: bool) -> void:
	paused = value


func finish(replica: MatchReplica) -> void:
	finished_match = replica


## Only the owner's respawn countdown is known here.
func fill_match_replica(result: MatchReplica, spectators: SpectatorState) -> void:
	result.phase = latest_phase
	result.overtime = latest_overtime
	result.generation = match_generation
	result.elapsed_ms = latest_elapsed_ms
	result.paused = paused
	result.frag_limit = frag_limit
	result.time_limit_ms = time_limit_ms
	result.gametype = gametype
	for index: int in roster.size():
		var record: ParticipantReplica = own_replica if index == slot else newest_record(index)
		if record == null or record.vacant:
			continue
		result.scores[index] = record.score
		result.deaths[index] = record.deaths
	# Not gated on `own_alive`: the owner state naming the time goes out ahead of the snapshot saying they are dead.
	var ready_ms: int = int(owner_state.get("respawn_ready_ms", 0))
	if slot >= 0 and ready_ms > 0:
		result.respawn_remaining_ms[slot] = maxi(0, ready_ms - latest_elapsed_ms)
	# The body's slot: the owner state describes the body, a driven bot's included.
	var own_slot: int = slot
	# Their entry alone: the original's flag is in the one playerState a client receives.
	if own_slot >= 0 and bool(owner_state.get("in_buy_zone", false)):
		result.buy_zone[own_slot] = true
	var watching: int = int(owner_state.get("spectating", 0))
	if own_slot >= 0 and watching != SpectatorState.NOT:
		# The server sends `FREE`, never `FOLLOW`: whom they ride is their own camera's business.
		result.spectating[own_slot] = SpectatorState.FOLLOW if spectators.state_of(own_slot) == SpectatorState.FOLLOW else watching
	_fill_duel_replica(result)
	_fill_round_replica(result)


## The round clock is the match clock less the wave's scheduled start.
func _fill_duel_replica(result: MatchReplica) -> void:
	if duel_state.is_empty():
		return
	var start_ms: int = int(duel_state.wave_start_ms)
	var parts: PackedByteArray = duel_state.parts
	var orders: PackedByteArray = duel_state.orders
	var stars: PackedByteArray = duel_state.stars
	var medals: PackedByteArray = duel_state.medals
	var print_kinds: PackedByteArray = duel_state.print_kinds
	var print_winners: PackedByteArray = duel_state.print_winners
	var print_ms: PackedInt32Array = duel_state.print_ms
	var slots: Array[Dictionary] = []
	for index: int in parts.size():
		var kind: int = int(print_kinds[index])
		var winner: int = int(print_winners[index])
		var order: int = int(orders[index])
		slots.append({
			"placed": int(parts[index]) > 0, "part": int(parts[index]),
			"order": order if order != ModeStateCodec.NO_DUEL_ORDER else -1,
			"wins": int(stars[index]), "medal": int(medals[index]) != 0,
			"print": {} if kind == 0 else {
				"kind": kind, "winner": winner if winner != ModeStateCodec.NO_DUEL_PRINT_WINNER else -1, "ms": int(print_ms[index]),
			},
		})
	var view: Dictionary = {"wave_start_ms": start_ms, "epoch": int(duel_state.epoch), "slots": slots}
	ModeViewFill.fill_duel(view, duel_part_names, maxi(0, latest_elapsed_ms - start_ms) if start_ms >= 0 else -1,
			roster.size(), result)


func _fill_round_replica(result: MatchReplica) -> void:
	result.round_frozen = latest_round_freeze
	if round_state.is_empty():
		return
	var view: Dictionary = round_state
	if int(round_state.bag_slot) == ModeStateCodec.NO_BAG_SLOT:
		view = round_state.duplicate()
		view.bag_slot = -1
	ModeViewFill.fill_round(view, roster.size(), result)

## The same roster, map and connection: what the next snapshot replaces is kept.
func restart() -> void:
	for interpolator: RefCounted in interpolators.values():
		interpolator.clear()
	proxy_replicas.clear()
	own_alive = false
	finished_match = null
	paused = false
	latest_overtime = false
	latest_round_freeze = false


func forget_remotes() -> void:
	interpolators.clear()
	newest_records.clear()
	proxy_replicas.clear()
	vacant.clear()


## A takeover is forgotten; who this client is is not, as the welcome that follows replaces it.
func forget_match(next_roster: PackedStringArray) -> void:
	slot = home_slot
	own_replica = null
	own_alive = false
	own_life = -1
	own_health = 0
	own_ammo = 0
	own_reserve = 0
	own_reloading = false
	own_reload_progress = 0.0
	owner_state = {}
	latest_server_tick = -1
	parts_applied = 0
	latest_elapsed_ms = 0
	latest_phase = "idle"
	latest_overtime = false
	latest_round_freeze = false
	paused = false
	finished_match = null
	duel_state = {}
	round_state = {}
	if next_roster != roster:
		participant_names = PackedStringArray()
