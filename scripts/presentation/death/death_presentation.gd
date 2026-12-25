# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_event.c:1885-1898, cg_players.c:3644-3835,
# code/game/g_client.c:660-884.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## Everybody's view of a death, built from the `death` event, the respawn and the clock
## alone, so every client runs its own and they agree: clip and hold, voice, fall-off,
## mid-air drop, optional ragdoll, and the body left at the respawn.

const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const DeathAudio = preload("res://scripts/presentation/death/death_audio.gd")
const FalloffMotion = preload("res://scripts/presentation/death/falloff_motion.gd")
const CorpsePool = preload("res://scripts/presentation/death/corpse_pool.gd")
const TagRagdoll = preload("res://scripts/presentation/death/tag_ragdoll.gd")
const CharacterProfile = preload("res://scripts/presentation/characters/character_animation_profile.gd")
const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")

## Long enough for any landing clip to have run: `show_landing` this far in puts
## a view straight into BOTH_DEAD_LAND.
const SETTLED_LANDING_MS := 600000

class Body extends RefCounted:
	var id: String = ""
	var record: RefCounted = null
	var view: Node3D = null
	var anchor_at: Transform3D = Transform3D.IDENTITY
	var died_clock_ms: int = 0
	var time_ms: int = -1
	var from_event: bool = false
	var motion: RefCounted = null
	var ragdoll: Node3D = null
	var ragdoll_asked: bool = false
	var ragdoll_frozen: bool = false
	var settled: bool = false


var clock_ms: int = 0
var audio: DeathAudio = null
var corpses: CorpsePool = null
var floor_probe: Callable = Callable()
var round_id: int = 0
## The original has no ragdolls, so off is the faithful setting.
var ragdoll_corpses: bool = false

var ragdoll_layout: int = TagRagdoll.LAYOUT_THREE

var ragdoll_seconds: float = TagRagdoll.MAX_SECONDS

var ragdoll_wakes: bool = false

var counters: Dictionary = {"deaths": 0, "corpses_shown": 0, "landings": 0, "admitted": 0, "bodies_rebuilt": 0, "standing": 0, "ragdolls": 0, "ragdolls_refused": 0}

var _bodies: Dictionary = {}


func _init() -> void:
	audio = DeathAudio.new()
	audio.name = "DeathAudio"
	add_child(audio)
	corpses = CorpsePool.new()
	corpses.name = "Corpses"
	add_child(corpses)


func configure(probe: Callable) -> void:
	floor_probe = probe


func present_death(id: String, view: Node3D, anchor: Node3D, event: Dictionary, own_death: bool) -> RefCounted:
	var record: RefCounted = record_from_event(id, event)
	var existing: Body = _bodies.get(id) as Body
	if existing != null and existing.time_ms >= 0 and existing.time_ms == int(record.time_ms):
		# The same death already shown: keep the clip where it is; only the voice is new.
		if not existing.from_event:
			existing.from_event = true
			existing.record = record
			existing.anchor_at = _anchor_transform(anchor, view, existing.anchor_at)
			if existing.motion == null and int(record.falloff) != DeathRecord.FALLOFF_NONE:
				_start_motion(existing)
				_step(existing)
			_play_voice(existing, own_death)
		return existing.record
	if existing != null and is_instance_valid(view):
		view.call("reset_view")
	var body := _begin(id, view, anchor, record, 0)
	body.from_event = true
	counters.deaths = int(counters.deaths) + 1
	_play_voice(body, own_death)
	return record


## `time_ms` stops a later `death` event for the same death restarting it.
func show_corpse(id: String, view: Node3D, anchor: Node3D, death_anim: int, elapsed_ms: int, time_ms: int = -1, record: RefCounted = null) -> void:
	var existing: Body = _bodies.get(id) as Body
	if existing != null and time_ms >= 0 and existing.time_ms == time_ms:
		return
	if existing != null and is_instance_valid(view):
		view.call("reset_view")
	var death: RefCounted = record
	if death == null:
		death = DeathRecord.new()
		death.victim_id = id
		death.death_anim = death_anim
		death.time_ms = time_ms
		# Only the clip is known: a fall clip gives the direction, as cg_players.c reads it.
		death.falloff = falloff_of_anim(death_anim)
	_begin(id, view, anchor, death, maxi(elapsed_ms, 0))
	counters.corpses_shown = int(counters.corpses_shown) + 1


## Call before the view is reset for the new life. -1 when the player was not dead here.
func respawned(id: String, admitted_ms: int = -1) -> int:
	var body: Body = _bodies.get(id) as Body
	if body == null:
		return -1
	_bodies.erase(id)
	var corpse: Node3D = _take_ragdoll(body)
	if corpse != null:
		var rested: Transform3D = corpse.global_transform
		var ragdoll_slot: int = corpses.admit(corpse, rested, body.record,
			admitted_ms if admitted_ms >= 0 else clock_ms, round_id)
		remove_child(corpse)
		corpse.queue_free()
		counters.admitted = int(counters.admitted) + 1
		return ragdoll_slot
	if not is_instance_valid(body.view):
		return -1
	_step(body)
	# CopyToBodyQue gives every fall clip BOTH_DEAD_LAND. A no-op unless still falling.
	if body.view.has_method("show_landing"):
		body.view.call("show_landing", SETTLED_LANDING_MS)
	var at: Transform3D = body.anchor_at * body.view.transform
	var slot: int = corpses.admit(body.view, at, body.record, admitted_ms if admitted_ms >= 0 else clock_ms, round_id)
	counters.admitted = int(counters.admitted) + 1
	return slot


## Built settled as if the death had been seen. `view` is borrowed and given back.
## A `standing` record is a Duel winner's upright copy (`g_client.c:793`, `:836-838`).
func show_queued_body(id: String, view: Node3D, record: RefCounted, age_ms: int) -> int:
	if not is_instance_valid(view) or record == null:
		return -1
	if bool(record.get("standing")):
		return _show_standing_body(view, record, age_ms)
	var standing: Body = _bodies.get(id) as Body
	view.call("reset_view")
	var body := Body.new()
	body.id = id
	body.record = record
	body.view = view
	body.time_ms = int(record.time_ms)
	body.died_clock_ms = clock_ms - SETTLED_LANDING_MS
	body.anchor_at = Transform3D(Basis(Vector3.UP, float(record.yaw)), record.position as Vector3)
	_show_death(view, record, SETTLED_LANDING_MS)
	_start_motion(body)
	_step(body)
	if view.has_method("show_landing"):
		view.call("show_landing", SETTLED_LANDING_MS)
	var at: Transform3D = body.anchor_at * view.transform
	var slot: int = corpses.admit(view, at, record, clock_ms - maxi(age_ms, 0), round_id)
	counters.admitted = int(counters.admitted) + 1
	counters.bodies_rebuilt = int(counters.bodies_rebuilt) + 1
	if standing != null and is_instance_valid(standing.view):
		_show_death(standing.view, standing.record, clock_ms - standing.died_clock_ms)
		_step(standing)
	else:
		view.call("reset_view")
	return slot


## The gun stays drawn (`CG_AddPlayerWeapon` has no `EF_DEAD` test).
func _show_standing_body(view: Node3D, record: RefCounted, age_ms: int) -> int:
	view.call("reset_view")
	var at := Transform3D(Basis(Vector3.UP, float(record.yaw)), record.position as Vector3)
	var slot: int = corpses.admit(view, at, record, clock_ms - maxi(age_ms, 0), round_id)
	counters.admitted = int(counters.admitted) + 1
	counters.bodies_rebuilt = int(counters.bodies_rebuilt) + 1
	counters.standing = int(counters.standing) + 1
	return slot


func view_loaded(id: String) -> void:
	var body: Body = _bodies.get(id) as Body
	if body == null or not is_instance_valid(body.view):
		return
	var since_death: int = clock_ms - body.died_clock_ms
	_show_death(body.view, body.record, since_death)
	var motion: FalloffMotion = body.motion as FalloffMotion
	if motion == null:
		return
	body.view.position = body.anchor_at.basis.inverse() * motion.offset
	if motion.landing and body.view.has_method("show_landing"):
		body.view.call("show_landing", maxi(since_death - motion.landed_at_ms, 0))
	elif body.settled:
		body.settled = false
		_settle_fall(body)


func is_dead(id: String) -> bool:
	return _bodies.has(id)


func record_of(id: String) -> RefCounted:
	var body: Body = _bodies.get(id) as Body
	return body.record if body != null else null


func motion_of(id: String) -> RefCounted:
	var body: Body = _bodies.get(id) as Body
	return body.motion if body != null else null


func advance(elapsed_ms: int) -> void:
	clock_ms += maxi(elapsed_ms, 0)
	for body: Body in _bodies.values():
		if body.motion != null and (body.motion as FalloffMotion).is_moving():
			_step(body)
		_ragdoll_step(body)
	corpses.advance(clock_ms)


## The corpse steps itself on the physics tick, so a death plays alike at any frame rate.
func _ragdoll_step(body: Body) -> void:
	if body.ragdoll != null:
		if not ragdoll_wakes and not body.ragdoll_frozen and bool(body.ragdoll.call("is_settled")):
			body.ragdoll.call("freeze")
			body.ragdoll_frozen = true
		return
	if not ragdoll_corpses or body.ragdoll_asked:
		return
	# A fall-off is FalloffMotion's: the source authored that slide and landing.
	if int(body.record.falloff) != DeathRecord.FALLOFF_NONE:
		return
	var motion: FalloffMotion = body.motion as FalloffMotion
	if motion != null and motion.is_moving():
		return
	if not is_instance_valid(body.view):
		return
	if not _thrown(body) and not _clip_finished(body.view):
		return
	_hand_to_ragdoll(body)


static func _thrown(body: Body) -> bool:
	return (body.record.velocity as Vector3).length() >= TagRagdoll.SHOT_THROWS


## PHASE_HELD only: PHASE_FALLING is mid-clip, and a fall clip may arrive with no
## fall-off recorded.
static func _clip_finished(view: Node3D) -> bool:
	var profile: Object = view.get("profile")
	if profile == null:
		return false
	return str(profile.get("dead_phase")) == CharacterProfile.PHASE_HELD


func _hand_to_ragdoll(body: Body) -> void:
	body.ragdoll_asked = true
	var ragdoll: Node3D = TagRagdoll.new()
	ragdoll.name = "Ragdoll_%s" % body.id
	ragdoll.layout = ragdoll_layout
	ragdoll.max_seconds = ragdoll_seconds
	ragdoll.sleeps_when_settled = ragdoll_wakes
	add_child(ragdoll)
	var push := Vector3.ZERO
	if _thrown(body):
		push = TagRagdoll.impulse_for(body.record.velocity)
	if not bool(ragdoll.call("begin", body.view, body.view.global_transform, push,
			_hit_piece(body.record))):
		remove_child(ragdoll)
		ragdoll.queue_free()
		counters.ragdolls_refused = int(counters.ragdolls_refused) + 1
		return
	body.ragdoll = ragdoll
	body.view.visible = false
	counters.ragdolls = int(counters.ragdolls) + 1


## `G_LocationDamage`'s PART_HEAD, PART_UPPER and PART_LOWER; unlocated pushes the torso.
static func _hit_piece(record: RefCounted) -> String:
	match HitLocations.part_of(int(record.hit_location)):
		HitLocations.PART_HEAD:
			return "head"
		HitLocations.PART_LOWER:
			return "lower"
	return "upper"


## Usually false: with `ragdoll_wakes` off a settled corpse is frozen.
func shove_corpse(id: String, impulse: Vector3, part: String = "upper") -> bool:
	var body: Body = _bodies.get(id) as Body
	if body == null or not is_instance_valid(body.ragdoll):
		return false
	return bool(body.ragdoll.call("nudge", impulse, part))


func _take_ragdoll(body: Body) -> Node3D:
	var ragdoll: Node3D = body.ragdoll
	body.ragdoll = null
	if not is_instance_valid(ragdoll):
		return null
	# Only a view this hid is shown again (not the owner's own first-person body).
	if is_instance_valid(body.view):
		body.view.visible = true
	ragdoll.call("freeze")
	var at: Transform3D = ragdoll.call("resting_transform")
	var frozen: Node3D = ragdoll.call("take_frozen")
	remove_child(ragdoll)
	ragdoll.queue_free()
	if frozen == null:
		return null
	# The pool copies meshes by world transform, so it must be in the tree and placed.
	add_child(frozen)
	frozen.global_transform = at
	return frozen


func _drop_ragdoll(body: Body) -> void:
	if not is_instance_valid(body.ragdoll):
		body.ragdoll = null
		return
	remove_child(body.ragdoll)
	body.ragdoll.queue_free()
	body.ragdoll = null
	if is_instance_valid(body.view):
		body.view.visible = true


func clear() -> void:
	for body: Body in _bodies.values():
		_drop_ragdoll(body)
	_bodies.clear()
	corpses.clear()
	audio.reset_audio()


## Duel bodies never sink or expire (`BodySink`, `g_client.c:681-698`).
func set_duel(is_duel: bool) -> void:
	corpses.queue.no_sink = is_duel


func begin_round(new_round_id: int) -> void:
	round_id = new_round_id
	corpses.begin_round(new_round_id)


func set_paused(paused: bool) -> void:
	audio.set_paused(paused)


func get_diagnostics() -> Dictionary:
	var result: Dictionary = counters.duplicate()
	result["dead"] = _bodies.size()
	result["corpses"] = corpses.get_diagnostics()
	result["clock_ms"] = clock_ms
	return result


## cg_players.c `type = anim == BOTH_FALL ? 1 : -1`, for fall clips only.
static func falloff_of_anim(anim: int) -> int:
	match anim & ~AnimConfig.ANIM_TOGGLEBIT:
		AnimConfig.BOTH_FALL:
			return DeathRecord.FALLOFF_FORWARD
		AnimConfig.BOTH_FALL_BACK:
			return DeathRecord.FALLOFF_BACK
	return DeathRecord.FALLOFF_NONE


static func record_from_event(id: String, event: Dictionary) -> RefCounted:
	var record: RefCounted = DeathRecord.from_wire(event)
	if record != null:
		if str(record.victim_id).is_empty():
			record.victim_id = id
		return record
	record = DeathRecord.new()
	record.victim_id = id
	record.killer_id = str(event.get("actor_id", event.get("killer_id", "")))
	record.death_anim = AnimConfig.BOTH_DEATH_DEFAULT
	var time_value: Variant = event.get("time_ms")
	record.time_ms = int(time_value) if time_value is int else -1
	return record


func _begin(id: String, view: Node3D, anchor: Node3D, record: RefCounted, elapsed_ms: int) -> Body:
	var replaced: Body = _bodies.get(id) as Body
	if replaced != null:
		_drop_ragdoll(replaced)
	var body := Body.new()
	body.id = id
	body.record = record
	body.view = view
	body.time_ms = int(record.time_ms)
	body.died_clock_ms = clock_ms - elapsed_ms
	body.anchor_at = _anchor_transform(anchor, view, Transform3D.IDENTITY)
	_bodies[id] = body
	if is_instance_valid(view):
		_show_death(view, record, elapsed_ms)
	_start_motion(body)
	_step(body)
	return body


static func _anchor_transform(anchor: Node3D, view: Node3D, fallback: Transform3D) -> Transform3D:
	if is_instance_valid(anchor) and anchor.is_inside_tree():
		return anchor.global_transform
	if is_instance_valid(view) and view.is_inside_tree():
		return view.global_transform * view.transform.affine_inverse()
	return fallback


func _start_motion(body: Body) -> void:
	if not floor_probe.is_valid():
		return
	var motion := FalloffMotion.new()
	var origin: Vector3 = body.anchor_at.origin
	if int(body.record.falloff) != DeathRecord.FALLOFF_NONE:
		var facing: Vector3 = -body.anchor_at.basis.z
		motion.start_falloff(origin, facing, int(body.record.falloff), floor_probe)
	elif not motion.start_drop(origin, floor_probe):
		return
	body.motion = motion


func _step(body: Body) -> void:
	var motion: FalloffMotion = body.motion as FalloffMotion
	if motion == null or not is_instance_valid(body.view):
		return
	var since_death: int = clock_ms - body.died_clock_ms
	var event: int = motion.advance_to(since_death)
	body.view.position = body.anchor_at.basis.inverse() * motion.offset
	if event == FalloffMotion.EVENT_LANDED:
		counters.landings = int(counters.landings) + 1
		if body.view.has_method("show_landing"):
			body.view.call("show_landing", maxi(since_death - motion.landed_at_ms, 0))
		if body.from_event and since_death - motion.landed_at_ms < 500:
			audio.present_landing(body.id, motion.land_point)
	elif not motion.is_moving() and not motion.landing and motion.mode == FalloffMotion.MODE_FALLOFF and not body.settled:
		_settle_fall(body)


## BOTH_DEAD_LAND, which the source reaches at the body queue copy.
func _settle_fall(body: Body) -> void:
	body.settled = true
	if body.view.has_method("show_landing"):
		body.view.call("show_landing", SETTLED_LANDING_MS)


func _play_voice(body: Body, own_death: bool) -> void:
	var at: Vector3 = body.anchor_at.origin
	if is_instance_valid(body.view) and body.view.is_inside_tree():
		at = body.view.global_position
	audio.present_death(body.id, int(body.record.death_anim), at, own_death)


func _show_death(view: Node3D, record: RefCounted, elapsed_ms: int) -> void:
	view.call("show_death", int(record.death_anim), elapsed_ms, int(record.direction))
