extends RefCounted
## Follow uses delayed position and facing reports. A teammate stays unknown until
## its first report arrives. File in match-clock order because delivery stops at the
## first entry that is not due.

const ExploreTeamChannel = preload("res://scripts/domain/ai/explore_team_channel.gd")

const DEFAULT_DELAY_MS: int = ExploreTeamChannel.DEFAULT_DELAY_MS

var delay_ms: int = DEFAULT_DELAY_MS

## The queue, in parallel arrays (who, where, which way, when), with the first undelivered at `_head`.
var _ids: PackedStringArray = PackedStringArray()
var _at: PackedVector3Array = PackedVector3Array()
var _yaws: PackedFloat64Array = PackedFloat64Array()
var _times: PackedInt64Array = PackedInt64Array()
var _head: int = 0
## What the team knows: bot id -> slot in the parallel arrays below, which hold the newest delivered report
## of each bot. A slot is reused once its bot is forgotten, and nothing is allocated per delivery.
var _slot: Dictionary = {}
var _known_at: PackedVector3Array = PackedVector3Array()
var _known_yaw: PackedFloat64Array = PackedFloat64Array()
var _known_ms: PackedInt64Array = PackedInt64Array()
var _free: Array[int] = []


func _init(delay: int = DEFAULT_DELAY_MS) -> void:
	delay_ms = maxi(0, delay)


## Files "`id` stood at `position`, facing `yaw`, at match time `time_ms`". False for a position or a
## yaw that is not finite.
func report(id: String, position: Vector3, yaw: float, time_ms: int) -> bool:
	if not position.is_finite() or not is_finite(yaw):
		return false
	_ids.append(id)
	_at.append(position)
	_yaws.append(yaw)
	_times.append(time_ms)
	return true


## Hands every report with `time_ms + delay_ms <= now_ms` to the team's knowledge (the newest of a bot
## wins) and returns how many arrived.
func deliver(now_ms: int) -> int:
	var delivered: int = 0
	var count: int = _times.size()
	while _head < count and _times[_head] + delay_ms <= now_ms:
		var id: String = _ids[_head]
		var slot: int = int(_slot.get(id, -1))
		if slot < 0:
			if _free.is_empty():
				slot = _known_ms.size()
				_known_at.append(_at[_head])
				_known_yaw.append(_yaws[_head])
				_known_ms.append(_times[_head])
			else:
				slot = _free.pop_back()
				_known_at[slot] = _at[_head]
				_known_yaw[slot] = _yaws[_head]
				_known_ms[slot] = _times[_head]
			_slot[id] = slot
		elif _known_ms[slot] <= _times[_head]:
			_known_at[slot] = _at[_head]
			_known_yaw[slot] = _yaws[_head]
			_known_ms[slot] = _times[_head]
		_head += 1
		delivered += 1
	if _head > 0 and _head * 2 >= count:
		_ids = _ids.slice(_head)
		_at = _at.slice(_head)
		_yaws = _yaws.slice(_head)
		_times = _times.slice(_head)
		_head = 0
	return delivered


## `{position, yaw, time_ms}` of bot `id` as the team last heard, or `{}` when it has not heard.
func latest(id: String) -> Dictionary:
	var slot: int = int(_slot.get(id, -1))
	if slot < 0:
		return {}
	return {"position": _known_at[slot], "yaw": _known_yaw[slot], "time_ms": int(_known_ms[slot])}


func has(id: String) -> bool:
	return _slot.has(id)


## A bot that has died is nowhere: what the team knew of it, and what of it is still on the way, goes.
func forget(id: String) -> void:
	var slot: int = int(_slot.get(id, -1))
	if slot >= 0:
		_slot.erase(id)
		_free.append(slot)
	var ids := PackedStringArray()
	var at := PackedVector3Array()
	var yaws := PackedFloat64Array()
	var times := PackedInt64Array()
	for index: int in range(_head, _times.size()):
		if _ids[index] != id:
			ids.append(_ids[index])
			at.append(_at[index])
			yaws.append(_yaws[index])
			times.append(_times[index])
	_ids = ids
	_at = at
	_yaws = yaws
	_times = times
	_head = 0


## How many reports are still on their way.
func pending() -> int:
	return _times.size() - _head


func clear() -> void:
	_ids = PackedStringArray()
	_at = PackedVector3Array()
	_yaws = PackedFloat64Array()
	_times = PackedInt64Array()
	_head = 0
	_slot.clear()
	_known_at = PackedVector3Array()
	_known_yaw = PackedFloat64Array()
	_known_ms = PackedInt64Array()
	_free.clear()
