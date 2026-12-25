## Each server update replaces a whole Gatling and can introduce an unseen gun.
## Advance phase_ms locally between events and reset it on receipt because the
## server sends phase timing only on transitions.
extends RefCounted

const CHANGE_SPAWNED: String = "spawned"
const CHANGE_UPDATED: String = "updated"
const CHANGE_REMOVED: String = "removed"

const PHASE_BUILDING: String = "building"
const PHASE_READY: String = "ready"
const PHASE_PACKING: String = "packing"

var counters: Dictionary = {"applied": 0, "spawned": 0, "updated": 0, "removed": 0, "ignored": 0}

var _guns: Dictionary = {}
var _order: Array[String] = []


## The event's actor id is already put back from the wire's slot.
func apply(event: Dictionary) -> bool:
	var gun_id: String = str(event.get("gatling_id", ""))
	if gun_id.is_empty():
		counters.ignored += 1
		return false
	match str(event.get("change", "")):
		CHANGE_SPAWNED:
			return _put(gun_id, event, CHANGE_SPAWNED)
		CHANGE_UPDATED:
			return _put(gun_id, event, CHANGE_UPDATED)
		CHANGE_REMOVED:
			if not _guns.has(gun_id):
				counters.ignored += 1
				return false
			_guns.erase(gun_id)
			_order.erase(gun_id)
			counters.applied += 1
			counters.removed += 1
			return true
	counters.ignored += 1
	return false


## Every gun, in the order the server first named them.
func list() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for gun_id: String in _order:
		result.append(_guns[gun_id])
	return result


func size() -> int:
	return _order.size()


func has_gun(gun_id: String) -> bool:
	return _guns.has(gun_id)


func gun_of(gunner_id: String) -> Dictionary:
	if gunner_id.is_empty():
		return {}
	for gun_id: String in _order:
		var gun: Dictionary = _guns[gun_id]
		if str(gun.gunner_id) == gunner_id:
			return gun
	return {}


## Building and packing only, as `gatling_runtime.advance_gatling_mount` does.
func step(elapsed_ms: int) -> void:
	if elapsed_ms <= 0:
		return
	for gun_id: String in _order:
		var gun: Dictionary = _guns[gun_id]
		var phase: String = str(gun.phase)
		if phase == PHASE_BUILDING or phase == PHASE_PACKING:
			gun.phase_ms = int(gun.phase_ms) + elapsed_ms


func clear() -> void:
	_guns.clear()
	_order.clear()


func _put(gun_id: String, event: Dictionary, change: String) -> bool:
	var record: Dictionary = {
		"id": gun_id,
		"origin": event.get("origin", Vector3.ZERO) as Vector3,
		"drop": float(event.get("drop", 0.0)),
		"base_yaw": float(event.get("base_yaw", 0.0)),
		"yaw": float(event.get("yaw", 0.0)),
		"pitch": float(event.get("pitch", 0.0)),
		"phase": str(event.get("phase", PHASE_READY)),
		"phase_ms": int(event.get("phase_ms", 0)),
		"gunner_id": str(event.get("actor_id", "")),
	}
	if not _guns.has(gun_id):
		_order.append(gun_id)
	_guns[gun_id] = record
	counters.applied += 1
	if change == CHANGE_SPAWNED:
		counters.spawned += 1
	else:
		counters.updated += 1
	return true
