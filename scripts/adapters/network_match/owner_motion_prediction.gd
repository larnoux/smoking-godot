# SPDX-License-Identifier: GPL-2.0-or-later
## Replay unanswered movement commands from the server's corrected position.
## Keep weapons outside replay so a correction cannot fire a shot twice.
extends RefCounted

const Movement = preload("res://scripts/domain/movement/movement_command.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const GatlingMount = preload("res://scripts/domain/weapons/gatling_mount_rules.gd")
const StrideStep = preload("res://scripts/gameplay/movement/stride_step.gd")
const LandingTier = preload("res://scripts/gameplay/movement/landing_tier.gd")

## Below this the local body is left alone; Godot's solver is not bit-identical run to run.
const CORRECTION_TOLERANCE: float = 0.02
const HISTORY_LIMIT: int = 128
## Written into the client's own `counters` ledger, never a copy: its report, the prediction
## view and the suites read that dictionary whole.
const COUNTERS: Dictionary = {
	"corrections": 0, "max_correction": 0.0, "replayed": 0, "correction_sum": 0.0,
	"corrections_near_player": 0, "water_events_dropped": 0, "water_events_predicted": 0,
	"strides_predicted": 0, "landings_predicted": 0, "landings_dropped": 0,
}
const NO_EVENTS: Array = []
const NO_LANDINGS: PackedStringArray = []


## `predict` hands back the same object every time, rewritten: read it before the next step.
## A replayed step and a gunner's held step produce nothing.
class Cues extends RefCounted:
	## Oldest first, already taken off the controller's queue.
	var water_events: Array = []
	var strode: bool = false
	## `land` tiers (`landing_tier.gd`), oldest first; only the original's rules raise any.
	var landings: PackedStringArray = PackedStringArray()


## Not owned: the client builds and frees it, and says so with `bind` and `unbind`.
var actor: CharacterBody3D = null
var tick_rate: int = 60
## Unsettled commands, oldest first. `loaded`, `reserve` and `reloading` belong to the client's
## weapon glue, which may rewrite them but never adds or removes an entry.
var history: Array[Dictionary] = []
var counters: Dictionary = {}
## For the last acknowledged command, measured on every snapshot whether or not it exceeds
## `CORRECTION_TOLERANCE`. Negative before the first reconciliation of a life.
var prediction_error_m: float = -1.0
## Whether the first eight corrections are printed.
var log_corrections: bool = false

## Run on the predicted body so the owner's own step sounds when they take it; the presenter drops the
## server's `stride` event for them.
var _stride_step := StrideStep.new()
var _mounted_gun: Callable
var _near_other_player: Callable
var _cues := Cues.new()


## `ledger` is written, not copied. `mounted_gun` returns the gun the owner works or an empty
## record, once per step. `near_other_player(point)` is asked only on a correction.
func _init(ledger: Dictionary, mounted_gun: Callable, near_other_player: Callable) -> void:
	counters = ledger
	for key: String in COUNTERS:
		if not counters.has(key):
			counters[key] = COUNTERS[key]
	_mounted_gun = mounted_gun
	_near_other_player = near_other_player


func bind(body: CharacterBody3D, ticks_per_second: int) -> void:
	actor = body
	tick_rate = ticks_per_second


## Forgets nothing that was predicted; that is `reset`.
func unbind() -> void:
	actor = null


## The caller predicts, stamps and lets the owner's gun fill its three fields before `remember`.
func open_entry(sequence: int, command: RefCounted) -> Dictionary:
	return {"seq": sequence, "command": command, "position": Vector3.ZERO, "velocity": Vector3.ZERO, "loaded": -1, "reserve": -1, "reloading": false}


## `ladders` is the map's interactions, possibly null or freed (a map without any); untyped so a
## freed one can still be handed in.
func predict(command: RefCounted, reload_active: bool, ladders: Variant) -> Cues:
	return _step(command, reload_active, ladders, false)


## Moves the body and nothing else: what it raised is dropped.
func replay(command: RefCounted, reload_active: bool, ladders: Variant) -> void:
	_step(command, reload_active, ladders, true)


func stamp(entry: Dictionary) -> void:
	entry.position = actor.global_position
	entry.velocity = actor.velocity
	if actor.has_method(&"iron_sight_motion_snapshot"):
		entry["iron_sight_motion"] = actor.call(&"iron_sight_motion_snapshot")


func remember(entry: Dictionary) -> void:
	history.append(entry)
	while history.size() > HISTORY_LIMIT:
		history.pop_front()


func index_of(sequence: int) -> int:
	for index: int in history.size():
		if int(history[index].seq) == sequence:
			return index
	return -1


## Returns whether the body was corrected.
func reconcile(replica: ParticipantReplica, acknowledged_seq: int, reload_active: bool, ladders: Variant) -> bool:
	var corrected: bool = false
	var acknowledged: int = index_of(acknowledged_seq)
	if acknowledged >= 0:
		var error: float = (history[acknowledged].position as Vector3).distance_to(replica.position)
		prediction_error_m = error
		if error > CORRECTION_TOLERANCE:
			corrected = true
			counters.corrections += 1
			counters.correction_sum += error
			if log_corrections and int(counters.corrections) <= 8:
				print("[client] correction seq=%d predicted=%s server=%s pv=%s sv=%s error=%.3f history=%d" % [acknowledged_seq, str(history[acknowledged].position), str(replica.position), str(history[acknowledged].velocity), str(replica.velocity), error, history.size()])
			counters.max_correction = maxf(float(counters.max_correction), error)
			if bool(_near_other_player.call(replica.position)):
				counters.corrections_near_player += 1
			var aim: Vector2 = actor.get_aim()
			# The replay leaves the view's landing dip and roll alone: the original's prediction never
			# touches `cg.landTime` and fires a re-predicted event only when new or changed
			# (cg_playerstate.c:279-294, cg_predict.c:1417; cg_predict.c:1380 is commented out in SG).
			var guards_view: bool = actor.has_method(&"set_view_replaying")
			if guards_view:
				actor.call(&"set_view_replaying", true)
			actor.set_authoritative_state(replica.position, replica.velocity, replica.crouched)
			if actor.has_method(&"restore_iron_sight_motion"):
				actor.call(&"restore_iron_sight_motion", history[acknowledged].get("iron_sight_motion", {}))
			for index: int in range(acknowledged + 1, history.size()):
				var entry: Dictionary = history[index]
				replay(entry.command, reload_active, ladders)
				entry.position = actor.global_position
				entry.velocity = actor.velocity
				if actor.has_method(&"iron_sight_motion_snapshot"):
					entry["iron_sight_motion"] = actor.call(&"iron_sight_motion_snapshot")
				counters.replayed += 1
			if guards_view:
				actor.call(&"set_view_replaying", false)
			actor.apply_aim(aim.x, aim.y)
	# Everything at or before the acknowledged command is settled.
	while not history.is_empty() and int(history[0].seq) <= acknowledged_seq:
		history.pop_front()
	return corrected


## For a new life, a world taken down or a new match. The counters are a whole run's and stay.
func reset() -> void:
	_stride_step.reset()
	history.clear()
	prediction_error_m = -1.0


## What a `restart` event clears: the stride and the last error stay until the next life's `reset`.
func forget_commands() -> void:
	history.clear()


func diagnostics() -> Dictionary:
	var report: Dictionary = {"history": history.size(), "prediction_error_m": prediction_error_m}
	for key: String in COUNTERS:
		report[key] = counters[key]
	return report


func _movement_from(command: RefCounted, reload_active: bool) -> RefCounted:
	var movement := Movement.new()
	movement.move = command.move
	movement.jump_held = command.jump_held
	movement.crouch_held = command.crouch_held
	movement.walk_held = command.walk_held
	movement.lean = command.lean
	movement.reload_active = reload_active
	movement.sequence = command.sequence
	return movement


## A replay's events are still taken off the controller's queue, or they would pile up for the
## whole match, and then dropped; its stride is not advanced, or the metres would count twice.
func _step(command: RefCounted, reload_active: bool, ladders: Variant, replaying: bool) -> Cues:
	_cues.water_events = NO_EVENTS
	_cues.strode = false
	_cues.landings = NO_LANDINGS
	actor.apply_aim(command.aim_yaw, command.aim_pitch)
	var gun: Dictionary = _mounted_gun.call()
	if not gun.is_empty():
		# As `gatling_runtime._anchor_gunner` and `_run_participant_step` do, in the same order,
		# so a working gunner is not corrected on every snapshot.
		actor.apply_aim(command.aim_yaw, GatlingMount.clamp_pitch(command.aim_pitch))
		actor.global_position = GatlingMount.gunner_position(gun.origin as Vector3, command.aim_yaw, actor.global_position.y)
		actor.velocity = Vector3.ZERO
		return _cues
	if is_instance_valid(ladders):
		ladders.player = actor
		actor.set_ladder_observation(ladders.ladder_observation())
	var before: Vector3 = actor.global_position
	actor.advance_command(_movement_from(command, reload_active), 1.0 / float(tick_rate))
	var events: Array = actor.consume_water_events()
	# EV_FALL_*: the original's cgame plays the predicted playerstate's events (cg_event.c:820-927).
	var landings: PackedStringArray = LandingTier.of_events(actor.last_source_events()) \
			if actor.has_method("last_source_events") else NO_LANDINGS
	if replaying:
		counters.water_events_dropped += events.size()
		counters.landings_dropped += landings.size()
		return _cues
	var displacement: Vector3 = actor.global_position - before
	var strode: bool = _stride_step.advance("own", actor, Vector2(displacement.x, displacement.z).length())
	counters.water_events_predicted += events.size()
	if strode:
		counters.strides_predicted += 1
	counters.landings_predicted += landings.size()
	_cues.water_events = events
	_cues.strode = strode
	_cues.landings = landings
	return _cues
