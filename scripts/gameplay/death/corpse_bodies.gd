# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived orchestration: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_client.c:710-885 (CopyToBodyQue: the box, contents,
# takedamage and the sink think), :670-699 (BodySink), code/game/g_combat.c:869
# and :884 (player_die empties the dying player's contents and flattens their box),
# code/game/bg_public.h:1339-1347 (MASK_PLAYERSOLID without CONTENTS_CORPSE,
# MASK_SHOT with it), code/qcommon/surfaceflags.h:63 (CONTENTS_CORPSE).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## Admit corpses at respawn in the same roster order as CorpsePool. Bodies block bullets
## but take no damage, allow passage and bypass hit models (g_weapon.c:679-735).

const BodyQueue = preload("res://scripts/domain/death/body_queue.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const ShotBox = preload("res://scripts/domain/combat/shot_box.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const UNITS_PER_METRE: float = SourceSpace.UNITS_PER_METRE
const CORPSE_LAYER: int = CollisionLayers.CORPSE_LAYER
## A medalled Duel winner's standing copy keeps the living hit box (g_client.c:843-846), source
## units from the feet. Standing only: the port does not carry the stance.
const STANDING_TOP_UNITS: float = 62.0

var queue: BodyQueue
var admitted: int = 0
## By a ninth body.
var evicted: int = 0
var expired: int = 0
var last_advance_us: int = 0

var _roots: Array[StaticBody3D] = []
## Where each body lies before it sinks.
var _bases: PackedVector3Array = PackedVector3Array()
var _yaws: PackedFloat32Array = PackedFloat32Array()
var _records: Array = []
## Source units.
var _placed_sink: PackedFloat32Array = PackedFloat32Array()
## Instance id -> slot. Its size is how many bodies stand, which lets a tick with none cost
## nothing.
var _by_instance: Dictionary = {}


func _init(duel_no_sink: bool = false) -> void:
	queue = BodyQueue.new(duel_no_sink)
	_roots.resize(BodyQueue.BODY_QUEUE_SIZE)
	_bases.resize(BodyQueue.BODY_QUEUE_SIZE)
	_yaws.resize(BodyQueue.BODY_QUEUE_SIZE)
	_records.resize(BodyQueue.BODY_QUEUE_SIZE)
	_placed_sink.resize(BodyQueue.BODY_QUEUE_SIZE)


## CopyToBodyQue: called when `record`'s player respawns, not at their death. Returns the slot.
func admit(record: RefCounted, now_ms: int, round_id: int = 0) -> int:
	var death: RefCounted = record if record != null else DeathRecord.new()
	var result: Dictionary = queue.admit(death, now_ms, round_id)
	var slot: int = int(result["slot"])
	if result["evicted"] != null:
		evicted += 1
	_free_slot(slot)
	var at: Vector3 = death.position
	_roots[slot] = _make_body(slot, at, float(death.yaw), bool(death.get("standing")))
	_bases[slot] = at
	_yaws[slot] = float(death.yaw)
	_records[slot] = death
	_placed_sink[slot] = 0.0
	admitted += 1
	return slot


## BodySink for every body. Once a tick, with the match clock.
func advance(now_ms: int) -> void:
	if _by_instance.is_empty():
		return
	var began: int = Time.get_ticks_usec()
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		var root: StaticBody3D = _roots[slot]
		if root == null:
			continue
		if not queue.is_present(slot, now_ms):
			expired += 1
			_free_slot(slot)
			continue
		var sink: float = queue.sink_offset(slot, now_ms)
		if sink != _placed_sink[slot]:
			_placed_sink[slot] = sink
			root.global_position = _bases[slot] - Vector3.UP * (sink / UNITS_PER_METRE)
	queue.expire(now_ms)
	last_advance_us = Time.get_ticks_usec() - began


## Every body from an earlier round goes, as BodySink's round check does at its next think.
func begin_round(round_id: int) -> void:
	queue.begin_round(round_id)
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		if _roots[slot] != null and queue.record_at(slot) == null:
			_free_slot(slot)


## InitBodyQue: a restart or a map change.
func clear() -> void:
	queue.clear()
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		_free_slot(slot)


## A shot that meets a corpse stops there and does nothing else: no damage, no hit location.
func is_corpse(collider: Variant) -> bool:
	return collider is Object and _by_instance.has((collider as Object).get_instance_id())


func slot_of(collider: Variant) -> int:
	if not collider is Object:
		return -1
	return int(_by_instance.get((collider as Object).get_instance_id(), -1))


func present_count() -> int:
	return _by_instance.size()


func body_at(slot: int) -> StaticBody3D:
	if slot < 0 or slot >= _roots.size():
		return null
	return _roots[slot]


## Oldest first, what a joining client is sent: admitting them in this order gives it the
## same queue order, so the next body evicts the same one on both ends.
func records(now_ms: int) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		if _roots[slot] == null or not queue.is_present(slot, now_ms):
			continue
		rows.append({
			"record": _records[slot] as RefCounted,
			"age_ms": maxi(now_ms - queue.admitted_ms(slot), 0),
		})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.age_ms) > int(b.age_ms))
	return rows


func get_diagnostics() -> Dictionary:
	return {"present": present_count(), "admitted": admitted, "evicted": evicted,
		"expired": expired, "last_advance_us": last_advance_us}


func _make_body(slot: int, at: Vector3, yaw: float, standing: bool = false) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = "CorpseBody%d" % slot
	# Never meets a player, a floor probe or a missile's own clip. Mask 0: the original's
	# body falls through CONTENTS_SOLID|CONTENTS_PLAYERCLIP, and the port's does not fall.
	body.collision_layer = CORPSE_LAYER
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	var top: float = STANDING_TOP_UNITS if standing else ShotBox.CORPSE_TOP_UNITS
	box.size = Vector3(ShotBox.CORPSE_WIDTH_UNITS, top, ShotBox.CORPSE_WIDTH_UNITS) / UNITS_PER_METRE
	shape.shape = box
	shape.position = Vector3.UP * (top * 0.5 / UNITS_PER_METRE)
	body.add_child(shape)
	add_child(body)
	body.global_position = at
	body.rotation.y = yaw
	_by_instance[body.get_instance_id()] = slot
	return body


func _free_slot(slot: int) -> void:
	var root: StaticBody3D = _roots[slot]
	_roots[slot] = null
	_records[slot] = null
	_placed_sink[slot] = 0.0
	if is_instance_valid(root):
		_by_instance.erase(root.get_instance_id())
		remove_child(root)
		root.queue_free()
