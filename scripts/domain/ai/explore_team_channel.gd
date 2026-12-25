extends RefCounted
## Queue team reports in match-clock order. Delivery stops at the first future entry.
## Keep the original observation time so delays and duplicates cannot make a cell
## appear older or fresher than it is.

const ExploreMemory = preload("res://scripts/domain/ai/explore_memory.gd")

const DEFAULT_DELAY_MS: int = 2000

## 0 delivers at once.
var delay_ms: int = DEFAULT_DELAY_MS

## Parallel arrays: when a member learnt it, and a Vector2i for a visit or an Array of Vector2i
## for a sighting.
var _times: PackedInt64Array = PackedInt64Array()
var _payloads: Array = []
## The first undelivered report.
var _head: int = 0


func _init(delay: int = DEFAULT_DELAY_MS) -> void:
	delay_ms = maxi(0, delay)


func report_visit(cell: Vector2i, time_ms: int) -> void:
	_times.append(time_ms)
	_payloads.append(cell)


## The array is copied, so a caller can reuse its own.
func report_seen(cells: Array, time_ms: int) -> void:
	_times.append(time_ms)
	_payloads.append(cells.duplicate())


## Applies every report with `time_ms + delay_ms <= now_ms` to `memory` at its original time
## and returns how many were delivered.
func deliver(now_ms: int, memory: ExploreMemory) -> int:
	var delivered: int = 0
	var count: int = _times.size()
	while _head < count and _times[_head] + delay_ms <= now_ms:
		var payload: Variant = _payloads[_head]
		if payload is Vector2i:
			memory.mark_visit(payload as Vector2i, int(_times[_head]))
		else:
			memory.mark_seen(payload as Array, int(_times[_head]))
		_payloads[_head] = null
		_head += 1
		delivered += 1
	# Compact once the dead prefix is as long as the live part, so the cost stays amortised
	# and the queue never holds more than twice what is pending.
	if _head > 0 and _head * 2 >= count:
		_times = _times.slice(_head)
		_payloads = _payloads.slice(_head)
		_head = 0
	return delivered


func pending() -> int:
	return _times.size() - _head


func clear() -> void:
	_times = PackedInt64Array()
	_payloads = []
	_head = 0
