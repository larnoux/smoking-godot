extends RefCounted
## Age shared sightings from observation time. Reports queued before the observer dies
## still reach the team after the delay. With sharing disabled, retain and deliver
## nothing through this channel.

const ExploreTeamChannel = preload("res://scripts/domain/ai/explore_team_channel.gd")

const DEFAULT_DELAY_MS: int = ExploreTeamChannel.DEFAULT_DELAY_MS

## 0 delivers at once.
var delay_ms: int = DEFAULT_DELAY_MS
## Use `set_enabled`.
var enabled: bool = true

## Reports on their way, in the order filed; the first `_head` are delivered. In match-clock order what
## is due is a prefix; a report filed out of order clears `_sorted` until the queue empties, and
## `deliver` then scans every report.
var _pending: Array[Dictionary] = []
var _head: int = 0
var _sorted: bool = true
var _last_ms: int = 0
## enemy id -> the newest delivered report of that enemy.
var _known: Dictionary = {}
## The newest delivered report, and the newest from a different reporter: ranked once per delivery so
## `freshest` need not rank per question.
var _top: Dictionary = {}
var _top_other: Dictionary = {}
var _dead: Dictionary = {}


func _init(delay: int = DEFAULT_DELAY_MS, share: bool = true) -> void:
	delay_ms = maxi(0, delay)
	enabled = share


## Turns sharing on or off. Off, everything queued and known is dropped at once.
func set_enabled(value: bool) -> void:
	enabled = value
	if not value:
		clear()


## Files "`reporter_id` saw `enemy_id` at `position` at match time `time_ms`". False, and nothing kept,
## when sharing is off, the reporter is dead, or the position is not finite.
func report(reporter_id: String, enemy_id: String, position: Vector3, time_ms: int) -> bool:
	if not enabled or _dead.has(reporter_id) or enemy_id.is_empty() or not position.is_finite():
		return false
	if _head >= _pending.size():
		_pending.clear()
		_head = 0
		_sorted = true
	elif time_ms < _last_ms:
		_sorted = false
	_last_ms = time_ms
	_pending.append({"reporter": reporter_id, "enemy": enemy_id, "position": position, "time_ms": time_ms})
	return true


## Every report with `time_ms + delay_ms <= now_ms`, oldest first, each handed back once: what has
## just reached the team. Empty with sharing off.
func deliver(now_ms: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not enabled or _head >= _pending.size():
		return out
	if _sorted:
		while _head < _pending.size() and int((_pending[_head] as Dictionary).time_ms) + delay_ms <= now_ms:
			_arrive(_pending[_head], out)
			_head += 1
		if _head * 2 >= _pending.size():
			_pending = _pending.slice(_head)
			_head = 0
		if not out.is_empty():
			_rank()
		return out
	var waiting: Array[Dictionary] = []
	for index: int in range(_head, _pending.size()):
		var entry: Dictionary = _pending[index]
		if int(entry.time_ms) + delay_ms <= now_ms:
			_arrive(entry, out)
		else:
			waiting.append(entry)
	_pending = waiting
	_head = 0
	if not out.is_empty():
		_rank()
	return out


func _arrive(entry: Dictionary, out: Array[Dictionary]) -> void:
	out.append(entry)
	var known: Variant = _known.get(entry.enemy)
	if known == null or int((known as Dictionary).time_ms) <= int(entry.time_ms):
		_known[entry.enemy] = entry


## The newest delivered report no older than `max_age_ms` at `now_ms`, not counting those filed by
## `exclude_reporter` (a bot does not need its own sightings back). `{}` when there is none. Ties go to
## the lower enemy id, so the answer never depends on dictionary order.
func freshest(now_ms: int, max_age_ms: int, exclude_reporter: String = "") -> Dictionary:
	var best: Dictionary = _top
	if not best.is_empty() and str(best.reporter) == exclude_reporter:
		best = _top_other
	if best.is_empty() or now_ms - int(best.time_ms) > max_age_ms:
		return {}
	return best


## Ranks what is known: the newest report, ties to the lower enemy id, and the newest of the reports that
## did not come from the same reporter. The newest of any set that leaves a reporter out is one of the two.
func _rank() -> void:
	_top = {}
	_top_other = {}
	for enemy: Variant in _known:
		var entry: Dictionary = _known[enemy]
		if _top.is_empty() or _newer(entry, _top):
			_top = entry
	for enemy: Variant in _known:
		var entry: Dictionary = _known[enemy]
		if str(entry.reporter) != str(_top.reporter) and (_top_other.is_empty() or _newer(entry, _top_other)):
			_top_other = entry


static func _newer(entry: Dictionary, than: Dictionary) -> bool:
	return int(entry.time_ms) > int(than.time_ms) 			or (int(entry.time_ms) == int(than.time_ms) and str(entry.enemy) < str(than.enemy))


## A reporter that has died files nothing more. What it filed already still arrives.
func mark_dead(reporter_id: String) -> void:
	_dead[reporter_id] = true


## A reporter that lives again (a new life) may report.
func mark_alive(reporter_id: String) -> void:
	_dead.erase(reporter_id)


func is_dead(reporter_id: String) -> bool:
	return _dead.has(reporter_id)


func pending() -> int:
	return _pending.size() - _head


## How many enemies have a delivered report.
func known_count() -> int:
	return _known.size()


## Drops everything, as a round mode's reset does. Who is dead is kept: it is a fact about the bots,
## not about the round.
func clear() -> void:
	_pending.clear()
	_head = 0
	_sorted = true
	_known.clear()
	_top = {}
	_top_other = {}
