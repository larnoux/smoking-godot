# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_match_interactions.gd"
## Clients apply entity_changed records and animate movers between messages using local
## level time. Only predict_press lets a local Activate start a door early.

## Carries `entity_record(id)`; the session emits it as a `map_entity` combat event.
signal entity_changed(record: Dictionary)

## Everything else in the state is fixed by the map file or only the server's business.
const REPLICATED_FIELDS: Array[String] = [
	"status", "offset_source", "angles_source", "open_offset_source", "open_angles_source",
	"travel_elapsed_ms", "wait_remaining_ms", "motion_delay_ms", "moving_to_initial",
	"at_initial_position", "opened_once", "broken", "health",
]
## The periodic movers replicate as the original's client has them: a trajectory the
## copy evaluates at its own time, with a record only when a block changes it.
const REPLICATED_KINDS: Array[String] = [
	"func_door", "func_door_rotating", "func_breakable", "func_button",
	"func_rotating", "func_bobbing", "func_pendulum",
]
## Duration and initial time come from the server's mover gravity, not this machine's,
## as the entity state's trDuration does.
const MOVER_REPLICATED_FIELDS: Array[String] = [
	"mover_time_ms", "mover_duration_ms", "mover_held", "mover_initial_time_ms",
]
const MOVING_KINDS: Array[String] = ["func_door", "func_door_rotating", "func_button"]
## Not `damaged`: a breakable's remaining health changes nothing a copy can see or touch.
const PUBLISHED_EVENTS: Array[String] = ["opening", "closing", "opened", "closed", "broken", "respawned", "mover_changed"]

var replicated: bool = false
var records_applied: int = 0
var _replica_milliseconds: float = 0.0
## -1 before the first pose.
var _replica_level_ms: int = -1

## Starting a door on the press is a deliberate deviation: the original predicts mover
## motion only (cg_predict.c:801-816) and the press waits for the server.
var predict_press: bool = false
## Unanswered guesses: `entity id -> {status, open_angles_source, ticks_left, changed}`.
## `changed` maps every entity the press moved (a whole door team) to its old status.
var _predicted: Dictionary = {}
var predictions_made: int = 0
var predictions_confirmed: int = 0
var predictions_rolled_back: int = 0
var predictions_refused: int = 0
var last_refusal: String = ""

func _physics_process(delta: float) -> void:
	if not replicated:
		return
	_replica_milliseconds += delta * 1000.0
	var milliseconds: int = int(_replica_milliseconds)
	_replica_milliseconds -= milliseconds
	advance_replica(milliseconds)
	_age_predictions()

func reset() -> void:
	super.reset()
	_replica_milliseconds = 0.0
	_replica_level_ms = -1
	# A guess outstanding across a restart must not roll a reset door back later.
	_predicted.clear()


## One `entity_changed` per entity, with its state after the whole batch.
func announce(events: Array[Dictionary]) -> Array[Dictionary]:
	super.announce(events)
	var changed: Array[String] = []
	for event: Dictionary in events:
		var id: String = str(event.get("entity_id", ""))
		if str(event.get("kind", "")) in PUBLISHED_EVENTS and not changed.has(id) and _replicates(id):
			changed.append(id)
	for id: String in changed:
		entity_changed.emit(entity_record(id))
	return events


func replicated_entity_ids() -> Array[String]:
	var ids: Array[String] = []
	for id: String in bodies:
		if _replicates(id):
			ids.append(id)
	return ids


## Plain values only. A breakable's material and bounds are for the debris presenter;
## a copy applies nothing from them.
func entity_record(id: String) -> Dictionary:
	var state: RefCounted = world.states.get(id)
	var fields: Dictionary = {}
	if state != null:
		for field: String in REPLICATED_FIELDS:
			fields[field] = state.get(field)
		if str(state.get("kind")) == "func_breakable":
			var bounds: AABB = state.get("bounds_source")
			fields["material"] = str(state.get("material_hint"))
			fields["mins_source"] = bounds.position
			fields["maxs_source"] = bounds.end
		elif str(state.get("status")) == world.rules.STATUS_PERIODIC:
			for field: String in MOVER_REPLICATED_FIELDS:
				fields[field] = state.get(field)
	return {"entity_id": id, "state": fields}


## For a joiner.
func entity_records() -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	for id: String in replicated_entity_ids():
		records.append(entity_record(id))
	return records


## A field of the wrong type is refused rather than coerced. `catch_up_ms` runs the
## motion on by the time the message spent travelling. False for an unknown entity.
func apply_entity_record(record: Dictionary, catch_up_ms: int = 0) -> bool:
	var id: String = str(record.get("entity_id", ""))
	var carried: Variant = record.get("state", {})
	if not _replicates(id) or not carried is Dictionary:
		return false
	var state: RefCounted = world.states[id]
	# Read before the server's word is written over it.
	var guess: Dictionary = _guess_pose(id)
	var fields: Dictionary = carried
	for field: String in REPLICATED_FIELDS:
		if fields.has(field) and typeof(fields[field]) == typeof(state.get(field)):
			state.set(field, fields[field])
	if str(state.status) == world.rules.STATUS_PERIODIC:
		_adopt_mover_record(state, fields)
	elif catch_up_ms > 0:
		world.rules.advance(state, catch_up_ms, false, true)
	if not guess.is_empty():
		_settle_prediction(id, state, guess)
	(bodies[id] as Node3D).apply_state(state)
	records_applied += 1
	return true


## The server's rules with no blocking (only the server knows who is in a doorway), and
## `motion_only`: no automatic return, whose wait the server re-arms by touches this copy
## never sees, so a replica clock would shut a door the server holds open.
func advance_replica(milliseconds: int) -> void:
	if milliseconds <= 0:
		return
	for id: String in bodies:
		var state: RefCounted = world.states[id]
		if not (str(state.kind) in MOVING_KINDS):
			continue
		if state.status in ["opening", "closing"] or state.wait_remaining_ms >= 0:
			world.rules.advance(state, milliseconds, false, true)
			(bodies[id] as Node3D).apply_state(state)


## `CG_CalcEntityLerpPositions` at `cg.time`: a pure function of the level time, so a
## nudged clock lands on the server's pose for that moment. A held mover keeps its pose
## (the `G_MoverTeam` shift). Negative (no snapshot yet) does nothing.
func set_replica_level_time(level_ms: int) -> void:
	if level_ms < 0 or world.periodic_ids.is_empty():
		return
	var delta: int = level_ms - _replica_level_ms if _replica_level_ms >= 0 else 0
	_replica_level_ms = level_ms
	for id: String in world.periodic_ids:
		var state: RefCounted = world.states[id]
		world.rules.advance_periodic(state, level_ms, delta, state.mover_held)
		if bodies.has(id):
			(bodies[id] as Node3D).apply_state(state)


## The record's pose is the server's a moment ago; it is replaced by this copy's at its
## own level time.
func _adopt_mover_record(state: RefCounted, fields: Dictionary) -> void:
	for field: String in MOVER_REPLICATED_FIELDS:
		if fields.has(field) and typeof(fields[field]) == typeof(state.get(field)):
			state.set(field, fields[field])
	world.rules.sync_mover_trajectory(state)
	if _replica_level_ms >= 0:
		world.rules.advance_periodic(state, _replica_level_ms, 0, state.mover_held)


func _replicates(id: String) -> bool:
	return bodies.has(id) and world.states.has(id) and str(world.states[id].kind) in REPLICATED_KINDS


## Returns the door it started, or "" with `last_refusal` set. `wait_ticks` is how
## long the server has to answer before the guess is taken back. Refuses unless the
## server will surely agree: a door that starts and swings back is worse than one
## that waits.
func predict_activate(actor: CharacterBody3D, wait_ticks: int) -> String:
	last_refusal = ""
	if not replicated or not predict_press:
		return _refuse("not_predicting")
	if not is_instance_valid(actor) or bodies.is_empty():
		return _refuse("no_actor")
	if not _predicted.is_empty():
		return _refuse("guess_outstanding")
	player = actor
	var id: String = _hit_entity_id(activate_trace(actor))
	if not world.states.has(id):
		return _refuse("nothing_in_reach")
	var state: RefCounted = world.states[id]
	if not (str(state.kind) in ["func_door", "func_door_rotating"]):
		return _refuse("not_a_door")
	# g_active.c:400-402: a player's Activate uses only a door at rest.
	if not (str(state.status) in ["closed", "open"]):
		return _refuse("door_moving")
	if bool(state.trigger_only):
		return _refuse("trigger_only")
	# Its wait runs on the server's clock; a guess would race it.
	if bool(state.automatic_return):
		return _refuse("automatic_return")
	var before: Dictionary = {}
	for other: String in world.states:
		before[other] = str(world.states[other].status)
	activate_entity(id, Body.to_source(actor.global_position))
	var changed: Dictionary = {}
	for other: String in before:
		if str(world.states[other].status) != before[other]:
			changed[other] = before[other]
	if changed.is_empty():
		return _refuse("nothing_moved")
	_predicted[id] = {
		"status": str(state.status),
		"open_angles_source": state.open_angles_source as Vector3,
		"ticks_left": maxi(1, wait_ticks),
		"changed": changed,
	}
	predictions_made += 1
	return id


## The server's Activate trace: from the simulated camera, not the smoothed rendered
## view, 45 units with mask 7, so a player in the doorway stops it on both sides.
func activate_trace(actor: CharacterBody3D) -> Dictionary:
	var eye: Transform3D = actor.eye_global_transform()
	var origin: Vector3 = actor.simulated_camera_position()
	FrameProfiler.count(&"space queries")
	return actor.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(origin, origin - eye.basis.z * (45.0 / 32.0), 7, [actor.get_rid()]))


func predicting(id: String = "") -> bool:
	return not _predicted.is_empty() if id.is_empty() else _predicted.has(id)


func _refuse(reason: String) -> String:
	last_refusal = reason
	predictions_refused += 1
	return ""


func _age_predictions() -> void:
	for id: String in _predicted.keys():
		var guess: Dictionary = _predicted[id]
		guess.ticks_left = int(guess.ticks_left) - 1
		if int(guess.ticks_left) <= 0:
			roll_back_prediction(id)


## Reverses the door where it stands, never snaps it: the same look as a trigger
## reversal.
func roll_back_prediction(id: String) -> void:
	var guess: Dictionary = _predicted.get(id, {})
	if guess.is_empty():
		return
	_predicted.erase(id)
	predictions_rolled_back += 1
	for other: String in (guess.changed as Dictionary):
		if not world.states.has(other):
			continue
		var state: RefCounted = world.states[other]
		# `triggered`: g_active.c:400-402 restricts a player's press, never a trigger's.
		world.rules.activate(state, Vector3.ZERO, true)
		(bodies[other] as Node3D).apply_state(state)


func _guess_pose(id: String) -> Dictionary:
	if not _predicted.has(id):
		return {}
	var state: RefCounted = world.states[id]
	var guess: Dictionary = (_predicted[id] as Dictionary).duplicate()
	guess["travel_elapsed_ms"] = int(state.travel_elapsed_ms)
	guess["motion_delay_ms"] = int(state.motion_delay_ms)
	guess["offset_source"] = state.offset_source as Vector3
	guess["angles_source"] = state.angles_source as Vector3
	return guess


## On agreement the copy's door is an uplink ahead; the further along of the two
## stands so the door never rewinds on screen. On disagreement the record stands.
func _settle_prediction(id: String, state: RefCounted, guess: Dictionary) -> void:
	_predicted.erase(id)
	if str(state.status) != str(guess.status) or not (state.open_angles_source as Vector3).is_equal_approx(guess.open_angles_source as Vector3):
		predictions_rolled_back += 1
		return
	predictions_confirmed += 1
	if int(guess.travel_elapsed_ms) <= int(state.travel_elapsed_ms):
		return
	state.travel_elapsed_ms = int(guess.travel_elapsed_ms)
	state.motion_delay_ms = mini(int(state.motion_delay_ms), int(guess.motion_delay_ms))
	state.offset_source = guess.offset_source
	state.angles_source = guess.angles_source


func prediction_counters() -> Dictionary:
	return {
		"enabled": predict_press,
		"made": predictions_made,
		"confirmed": predictions_confirmed,
		"rolled_back": predictions_rolled_back,
		"refused": predictions_refused,
		"outstanding": _predicted.size(),
		"last_refusal": last_refusal,
	}
