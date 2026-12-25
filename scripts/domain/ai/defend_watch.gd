extends RefCounted
## Reconstruct watch order from the start time and seed on each think. Never start a
## shuffle with the last point of the previous cycle. Patience changes dwell time only.

const DWELL_MS_MIN: int = 2500
const DWELL_MS_MAX: int = 6000
## The dwell is scaled by `PATIENCE_BASE + PATIENCE_SPAN * patience`.
const PATIENCE_BASE: float = 0.75
const PATIENCE_SPAN: float = 0.5
## A hold longer than this stops turning (the walk over the slots is bounded, about 1000 of them).
const MAX_HOLD_MS: int = 3600000


## `{index: int, yaw: float, next_ms: int}`: the watch point to face at `now_ms`, the yaw that faces
## it from `post` (`atan2(-dx, -dz)`) and the time to turn to the next one. `started_ms` is when the
## bot took its post; a `now_ms` before it is the first slot. `{}` for an empty list.
static func schedule(watch: Array[Vector3], post: Vector3, now_ms: int, started_ms: int, patience: float, seed_value: int) -> Dictionary:
	if watch.is_empty():
		return {}
	var count: int = watch.size()
	now_ms = mini(now_ms, started_ms + MAX_HOLD_MS)
	var scale: float = PATIENCE_BASE + PATIENCE_SPAN * clampf(patience, 0.0, 1.0)
	var index: int = 0
	var slot_start: int = started_ms
	var slot_end: int = started_ms
	var slot: int = 0
	var cycle: int = 0
	var order: Array[int] = []
	var previous: int = -1
	while true:
		if count == 1:
			order = [0]
		else:
			order = _cycle(count, seed_value, cycle, previous)
		for position: int in order:
			index = position
			slot_end = slot_start + _dwell_ms(seed_value, slot, scale)
			if now_ms < slot_end:
				return _answer(watch, post, index, slot_end)
			slot_start = slot_end
			slot += 1
			previous = position
		cycle += 1
	# Not reached: the loop returns once a slot ends after `now_ms`.
	return _answer(watch, post, index, slot_end)


static func _answer(watch: Array[Vector3], post: Vector3, index: int, next_ms: int) -> Dictionary:
	var toward: Vector3 = watch[index] - post
	return {"index": index, "yaw": atan2(-toward.x, -toward.z), "next_ms": next_ms}


static func _dwell_ms(seed_value: int, slot: int, scale: float) -> int:
	var base: float = lerpf(float(DWELL_MS_MIN), float(DWELL_MS_MAX), _unit(seed_value, 1, slot, 0))
	return int(round(base * scale))


## A shuffle of 0..count-1 for `cycle`, never starting on `previous`.
static func _cycle(count: int, seed_value: int, cycle: int, previous: int) -> Array[int]:
	var order: Array[int] = []
	for i: int in count:
		order.append(i)
	for i: int in range(count - 1, 0, -1):
		var j: int = int(_unit(seed_value, 2, cycle, i) * float(i + 1))
		var held: int = order[i]
		order[i] = order[j]
		order[j] = held
	if order[0] == previous:
		var swap: int = order[1]
		order[1] = order[0]
		order[0] = swap
	return order


## A number in [0, 1) that depends only on its four arguments.
static func _unit(seed_value: int, stream: int, a: int, b: int) -> float:
	var x: int = seed_value * 0x2545F4914F6CDD1D + stream * 0x1B873593 + a * 0x27D4EB2F165667C5 + b * 0x165667B19E3779F9
	x = (x ^ ((x >> 29) & 0x7FFFFFFFF)) * 0x3243F6A8885A308D
	x = x ^ ((x >> 32) & 0xFFFFFFFF)
	x = x * 0x1B873593 + 0x5851F42D4C957F2D
	x = x ^ ((x >> 27) & 0x1FFFFFFFFF)
	return float(x & 0xFFFFFF) / 16777216.0
