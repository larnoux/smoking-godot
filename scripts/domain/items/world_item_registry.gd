# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item lifecycle: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/game/g_items.c G_RunItem
# (1310-1378), LaunchItem (737-843) and its 30-second FL_DROPPED_ITEM think
# (g_items.c:816-820), g_main.c ClearItems (2088-2110).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Only thrown items use MASK_SHOT and fall again when a supporting body disappears.
## Other items pass through players and corpses. Hide collected map items for reuse.

const Catalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const ItemFlight = preload("res://scripts/domain/items/item_flight.gd")
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

## Port choice: the source is bounded only by its entity pool. Map items never count.
const DEFAULT_CAP: int = 64
## g_items.c:816-820.
const DROPPED_LIFETIME_MS: int = 30000
## The Bank Robbery bag and map items.
const NEVER_EXPIRES: int = -1
const NO_RESPAWN: int = -1

const PHASE_FLYING: String = "flying"
const PHASE_RESTING: String = "resting"

const ORIGIN_DROPPED: String = "dropped"
const ORIGIN_TOSSED: String = "tossed"
const ORIGIN_MAP: String = "map"

const CHANGE_FALLING: String = "falling"
const REASON_UNSUPPORTED: String = "unsupported"
## Legacy units past rest lift plus box depth: the snapped rest point can sit up to half a
## unit above where lift plus depth reaches.
const SUPPORT_SLACK: float = 1.0

var cap: int = DEFAULT_CAP
## Item ids are unique within a generation; a client discards events from an old one.
var generation: int = 0
## Port choice: below this legacy-unit height an item is removed as `fell`.
var kill_height: float = -INF
## DEFAULT_GRAVITY in legacy units/s², handed in by the owning service; read at spawn.
var trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY

var _items: Dictionary = {}
var _flights: Dictionary = {}
var _order: Array[int] = []
var _next_id: int = 1
var _events: Array[Dictionary] = []
## item id -> bounce factor, for every record whose `rest_on_body` is true.
var _on_bodies: Dictionary = {}


## `launch` is an `ItemFlight` launch; a zero velocity spawns at rest. {} for an unknown
## class, which can arrive from the wire.
func spawn(item: Dictionary, launch: Dictionary, now_ms: int, origin_kind: String = ORIGIN_DROPPED, dropper_id: String = "", thrown: bool = false) -> Dictionary:
	var item_class := str(item.get("class", ""))
	if not Catalogue.has_class(item_class):
		return {}
	if origin_kind != ORIGIN_MAP:
		_enforce_cap(now_ms)
	var origin: Vector3 = launch.get("origin", Vector3.ZERO)
	var velocity: Vector3 = launch.get("velocity", Vector3.ZERO)
	var item_id := _next_id
	_next_id += 1
	var record := {
		"item_id": item_id,
		"item_class": item_class,
		"class_index": Catalogue.wire_index(item_class),
		"count": int(item.get("count", 0)),
		"origin": origin,
		"velocity": velocity,
		"phase": PHASE_RESTING if velocity.is_zero_approx() else PHASE_FLYING,
		"spawn_ms": now_ms,
		"expire_ms": _expiry_for(item_class, origin_kind, now_ms),
		"origin_kind": origin_kind,
		"dropper_id": dropper_id,
		"hidden": false,
		"respawn_ms": NO_RESPAWN,
		"thrown": thrown,
		"rest_on_body": false,
	}
	_items[item_id] = record
	_order.append(item_id)
	if str(record.phase) == PHASE_FLYING:
		var flight := ItemFlight.new(trajectory_gravity)
		flight.load_launch(launch)
		# Rests on its G_SetItemBox box, not its origin, or a gun lies half sunk.
		flight.rest_height = Catalogue.rest_height(item_class)
		_flights[item_id] = flight
	_emit("spawned", record, "")
	return record


## `trace(from, to) -> {fraction, position, normal}` in legacy units; fraction >= 1 is clear.
## `thrown_trace` has the same shape, for `thrown` records (g_items.c:1334-1335).
## `support(origin, reach, world_only) -> bool`: whether something within `reach` below holds
## the item. Left invalid, every item stays where it rests, as in the original.
func step(now_ms: int, elapsed_ms: int, trace: Callable, thrown_trace: Callable = Callable(), support: Callable = Callable()) -> void:
	for item_id: int in _order.duplicate():
		if not _items.has(item_id):
			continue
		_step_flight(item_id, elapsed_ms, trace, thrown_trace, support)
	if not _on_bodies.is_empty() and support.is_valid():
		_check_supports(support)
	_expire(now_ms)
	_respawn(now_ms)


func _step_flight(item_id: int, elapsed_ms: int, trace: Callable, thrown_trace: Callable, support: Callable) -> void:
	if not _flights.has(item_id):
		return
	var record: Dictionary = _items[item_id]
	var flight: RefCounted = _flights[item_id]
	var from: Vector3 = record.origin
	var to: Vector3 = flight.advance(elapsed_ms)
	var rested := false
	if bool(record.thrown) and thrown_trace.is_valid():
		trace = thrown_trace
	if trace.is_valid():
		var hit: Dictionary = trace.call(from, to)
		var fraction := float(hit.get("fraction", 1.0))
		if fraction < 1.0:
			var position: Vector3 = hit.get("position", to)
			var normal: Vector3 = hit.get("normal", Vector3.UP)
			rested = flight.on_impact(position, normal, elapsed_ms, fraction)
	record.origin = flight.position
	record.velocity = flight.velocity
	if record.origin.z < kill_height:
		remove(item_id, "fell")
		return
	if not rested:
		return
	record.phase = PHASE_RESTING
	_flights.erase(item_id)
	# Only a thrown flight meets bodies; if the world does not hold it, a body does.
	if bool(record.thrown) and support.is_valid() and not bool(support.call(record.origin, _support_reach(record), true)):
		record.rest_on_body = true
		_on_bodies[item_id] = flight.bounce_factor
	_emit("rested", record, "")


## G_KnifeThink for items resting on a body (g_missile.c:30-50, reset at :43): a clear ray
## is `groundEntityNum = -1`.
func _check_supports(support: Callable) -> void:
	for item_id: int in _on_bodies.keys():
		var record: Dictionary = _items[item_id]
		if bool(support.call(record.origin, _support_reach(record), false)):
			continue
		_start_falling(item_id)


## G_RunItem on `groundEntityNum == -1` (g_items.c:1316-1322): from rest, as G_SetOrigin
## cleared `trDelta` (g_utils.c:655-663), with the bounce it always had.
func _start_falling(item_id: int) -> void:
	var record: Dictionary = _items[item_id]
	var flight := ItemFlight.new(trajectory_gravity)
	flight.load_launch({"origin": record.origin, "velocity": Vector3.ZERO, "bounce": float(_on_bodies[item_id])})
	flight.rest_height = Catalogue.rest_height(str(record.item_class))
	_on_bodies.erase(item_id)
	_flights[item_id] = flight
	record.rest_on_body = false
	record.velocity = Vector3.ZERO
	record.phase = PHASE_FLYING
	_emit(CHANGE_FALLING, record, REASON_UNSUPPORTED)


func _support_reach(record: Dictionary) -> float:
	return ItemFlight.ITEM_REST_LIFT + Catalogue.rest_height(str(record.item_class)) + SUPPORT_SLACK


## `reason` is `picked`, `expired`, `evicted`, `popped` (a mover swept it) or `fell`.
func remove(item_id: int, reason: String) -> bool:
	if not _items.has(item_id):
		return false
	var record: Dictionary = _items[item_id]
	_items.erase(item_id)
	_flights.erase(item_id)
	_on_bodies.erase(item_id)
	_order.erase(item_id)
	_emit("removed", record, reason)
	return true


## `RespawnItem` inverted (g_items.c:640-675). Refused for anything not
## map-placed. `NO_RESPAWN` keeps a map item gone for the round.
func hide(item_id: int, respawn_at_ms: int) -> bool:
	if not _items.has(item_id):
		return false
	var record: Dictionary = _items[item_id]
	if str(record.origin_kind) != ORIGIN_MAP or bool(record.hidden):
		return false
	record.hidden = true
	record.respawn_ms = respawn_at_ms
	_flights.erase(item_id)
	_on_bodies.erase(item_id)
	# The same tombstone a removal sends; the `spawned` after the wait puts it back.
	_emit("removed", record, "picked")
	return true


func is_hidden(item_id: int) -> bool:
	if not _items.has(item_id):
		return false
	var record: Dictionary = _items[item_id]
	return bool(record.hidden)


## `ClearItems` -> `RespawnItem` (g_main.c:2088-2163): back now whatever its wait said,
## a `NO_RESPAWN` bag included.
func respawn_now(item_id: int) -> bool:
	if not _items.has(item_id):
		return false
	var record: Dictionary = _items[item_id]
	if not bool(record.hidden):
		return false
	record.hidden = false
	record.respawn_ms = NO_RESPAWN
	_emit("spawned", record, "respawn")
	return true


## g_main.c ClearItems. No per-item tombstone: the new generation implies the clear.
func restart() -> void:
	_items.clear()
	_flights.clear()
	_on_bodies.clear()
	_order.clear()
	_events.clear()
	_next_id = 1
	generation += 1


## In spawn order, hidden map items left out: what is drawn and touched.
func list() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for item_id: int in _order:
		var record: Dictionary = _items[item_id]
		if bool(record.hidden):
			continue
		result.append(record)
	return result


## Hidden ones included; not for drawing.
func all() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for item_id: int in _order:
		var record: Dictionary = _items[item_id]
		result.append(record)
	return result


## True for a hidden map item too; `is_hidden` tells them apart.
func has(item_id: int) -> bool:
	return _items.has(item_id)


func find(item_id: int) -> Dictionary:
	if not _items.has(item_id):
		return {}
	var record: Dictionary = _items[item_id]
	return record


func size() -> int:
	return _order.size()


func take_events() -> Array[Dictionary]:
	var drained := _events
	_events = []
	return drained


## g_items.c:816-820.
func _expiry_for(item_class: String, origin_kind: String, now_ms: int) -> int:
	if origin_kind == ORIGIN_MAP:
		return NEVER_EXPIRES
	if item_class == "item_money":
		return NEVER_EXPIRES
	return now_ms + DROPPED_LIFETIME_MS


func _expire(now_ms: int) -> void:
	for item_id: int in _order.duplicate():
		var record: Dictionary = _items[item_id]
		var expire_ms := int(record.expire_ms)
		if expire_ms != NEVER_EXPIRES and now_ms >= expire_ms:
			remove(item_id, "expired")


## g_items.c:640-675: back where it was, with its id and count, touchable at once.
func _respawn(now_ms: int) -> void:
	for item_id: int in _order.duplicate():
		var record: Dictionary = _items[item_id]
		if not bool(record.hidden):
			continue
		var respawn_ms := int(record.respawn_ms)
		if respawn_ms == NO_RESPAWN or now_ms < respawn_ms:
			continue
		record.hidden = false
		record.respawn_ms = NO_RESPAWN
		_emit("spawned", record, "respawn")


## Evicts the oldest non-map items first.
func _enforce_cap(_now_ms: int) -> void:
	while _droppable_count() >= cap:
		var oldest := _oldest_droppable()
		if oldest < 0:
			return
		remove(oldest, "evicted")


func _droppable_count() -> int:
	var total := 0
	for item_id: int in _order:
		var record: Dictionary = _items[item_id]
		if str(record.origin_kind) != ORIGIN_MAP:
			total += 1
	return total


func _oldest_droppable() -> int:
	for item_id: int in _order:
		var record: Dictionary = _items[item_id]
		if str(record.origin_kind) != ORIGIN_MAP:
			return item_id
	return -1


func _emit(change: String, record: Dictionary, reason: String) -> void:
	_events.append({
		"change": change,
		"generation": generation,
		"reason": reason,
		"record": record.duplicate(true),
	})
