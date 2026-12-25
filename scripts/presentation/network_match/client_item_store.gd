## Simulate ItemFlight between launch or falling and the server's rested correction.
## A newer generation clears the store before IDs repeat. Discard older generations
## so a late event cannot overwrite a new item.
extends RefCounted

const ItemFlight = preload("res://scripts/domain/items/item_flight.gd")
const Catalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")

const CHANGE_SPAWNED: String = "spawned"
const CHANGE_RESTED: String = "rested"
const CHANGE_FALLING: String = "falling"
const CHANGE_REMOVED: String = "removed"

const PHASE_FLYING: String = "flying"
const PHASE_RESTING: String = "resting"

## -1 until the first event, so an empty store accepts whatever generation is running.
var generation: int = -1
var counters: Dictionary = {"applied": 0, "spawned": 0, "removed": 0, "stale": 0, "unknown_class": 0}

var _items: Dictionary = {}
var _order: Array[int] = []
var _flights: Dictionary = {}


## False for an older generation and for an unknown class, as the server's registry refuses.
func apply(event: Dictionary) -> bool:
	var event_generation := int(event.get("generation", 0))
	if generation >= 0 and event_generation < generation:
		counters.stale += 1
		return false
	if event_generation > generation:
		clear()
		generation = event_generation
	var item_id := int(event.get("item_id", 0))
	if item_id <= 0:
		return false
	match str(event.get("change", "")):
		CHANGE_SPAWNED:
			return _spawn(item_id, event)
		CHANGE_RESTED:
			return _rest(item_id, event)
		CHANGE_FALLING:
			return _fall(item_id, event)
		CHANGE_REMOVED:
			return _remove(item_id)
	return false


## In the registry's order, as the session's `item_list()` gives it locally.
func list() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for item_id: int in _order:
		result.append(_items[item_id])
	return result


func size() -> int:
	return _order.size()


## `trace` is `(from, to) -> {fraction, position, normal}` in legacy units, as
## `world_item_service` supplies on the server; an invalid one flies items straight.
## Free while nothing is in the air.
func step(elapsed_ms: int, trace: Callable) -> void:
	if _flights.is_empty() or elapsed_ms <= 0:
		return
	for item_id: int in _flights.keys():
		var record: Dictionary = _items[item_id]
		var flight: RefCounted = _flights[item_id]
		var from: Vector3 = record.origin
		var to: Vector3 = flight.advance(elapsed_ms)
		var rested := false
		if trace.is_valid():
			var hit: Dictionary = trace.call(from, to)
			var fraction := float(hit.get("fraction", 1.0))
			if fraction < 1.0:
				rested = flight.on_impact(hit.get("position", to), hit.get("normal", Vector3.UP), elapsed_ms, fraction)
		record.origin = flight.position
		record.velocity = flight.velocity
		if not rested:
			continue
		# Drawn at rest but still `flying`: only the server's word settles where.
		_flights.erase(item_id)


## The generation goes back to "none yet" too: a restart on an empty world sends no
## item event, so the next change is the only one that can say which match it is.
func clear() -> void:
	_items.clear()
	_order.clear()
	_flights.clear()
	generation = -1


func _spawn(item_id: int, event: Dictionary) -> bool:
	var item_class := str(event.get("item_class", ""))
	if not Catalogue.has_class(item_class):
		# Refused, so the counter says an item is missing and no view asks for its model.
		counters.unknown_class += 1
		return false
	var record := {
		"item_id": item_id,
		"item_class": item_class,
		"count": int(event.get("count", 0)),
		"origin": event.get("origin", Vector3.ZERO) as Vector3,
		"velocity": event.get("velocity", Vector3.ZERO) as Vector3,
		"phase": str(event.get("phase", PHASE_RESTING)),
	}
	if not _items.has(item_id):
		_order.append(item_id)
	_items[item_id] = record
	_flights.erase(item_id)
	if str(record.phase) == PHASE_FLYING and not bool(event.get("catch_up", false)):
		_flights[item_id] = _flight_for(record)
	counters.applied += 1
	counters.spawned += 1
	return true


## Both ends must hold the same `[world] trajectory_gravity`, and nothing compares them;
## a client that differs draws another arc and is snapped to the server's rest.
func _flight_for(record: Dictionary) -> RefCounted:
	var flight := ItemFlight.new(MovementSettingsLoader.trajectory_gravity())
	flight.load_launch({"origin": record.origin, "velocity": record.velocity})
	flight.rest_height = Catalogue.rest_height(str(record.item_class))
	return flight


## The body under a resting item went. Like `rested`, it can place an unseen item.
func _fall(item_id: int, event: Dictionary) -> bool:
	if not _items.has(item_id):
		return _spawn(item_id, event)
	var record: Dictionary = _items[item_id]
	record.origin = event.get("origin", record.origin) as Vector3
	record.velocity = event.get("velocity", Vector3.ZERO) as Vector3
	record.phase = PHASE_FLYING
	_flights[item_id] = _flight_for(record)
	counters.applied += 1
	return true


## Places an item this client never saw spawn: the spawn was lost or came before the welcome.
func _rest(item_id: int, event: Dictionary) -> bool:
	if not _items.has(item_id):
		return _spawn(item_id, event)
	var record: Dictionary = _items[item_id]
	record.origin = event.get("origin", record.origin) as Vector3
	record.velocity = Vector3.ZERO
	record.phase = PHASE_RESTING
	_flights.erase(item_id)
	counters.applied += 1
	return true


func _remove(item_id: int) -> bool:
	if not _items.has(item_id):
		return false
	_items.erase(item_id)
	_flights.erase(item_id)
	_order.erase(item_id)
	counters.applied += 1
	counters.removed += 1
	return true
