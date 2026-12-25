extends RefCounted
## Share only observed bags or carriers, in sighting order after the team delay.
## Queued reports survive the observer's death. Carrier death is public in this port.

const ExploreTeamChannel = preload("res://scripts/domain/ai/explore_team_channel.gd")

const HOME: String = "home"
const OURS: String = "ours"
const THEIRS: String = "theirs"
const DROPPED: String = "dropped"
const UNKNOWN: String = "unknown"

const DEFAULT_DELAY_MS: int = ExploreTeamChannel.DEFAULT_DELAY_MS

const KIND_PEDESTAL: String = "pedestal"
const KIND_CARRIER: String = "carrier"
const KIND_LOOSE: String = "loose"
const KIND_LOST: String = "lost"

## 0 delivers at once.
var delay_ms: int = DEFAULT_DELAY_MS
## Off, `report_*` refuse and nothing is known beyond a bot's own look.
var enabled: bool = true

var _pedestals: PackedVector3Array = PackedVector3Array()
## pedestal index -> 1 when the team has been told it is empty.
var _empty: PackedByteArray = PackedByteArray()
var _carrier: String = ""
var _carrier_at: Vector3 = Vector3.ZERO
var _carrier_own: bool = false
var _carrier_ms: int = -1
var _has_loose: bool = false
var _loose_at: Vector3 = Vector3.ZERO
var _loose_ms: int = -1
var _updated_ms: int = -1
## In the order filed.
var _pending: Array[Dictionary] = []
var _dead: Dictionary = {}
## A serial that moves whenever what the team believes changes: a bot looks again only when it has moved.
var changes: int = 0


func _init(delay: int = DEFAULT_DELAY_MS, share: bool = true) -> void:
	delay_ms = maxi(0, delay)
	enabled = share


## A new round: the bag is on its pedestals and nobody has seen otherwise. Who is dead is kept: it is a fact
## about the bots, not about the round.
func reset(pedestals: PackedVector3Array) -> void:
	_pedestals = pedestals
	_empty = PackedByteArray()
	_empty.resize(pedestals.size())
	_carrier = ""
	_carrier_at = Vector3.ZERO
	_carrier_own = false
	_carrier_ms = -1
	_has_loose = false
	_loose_at = Vector3.ZERO
	_loose_ms = -1
	_updated_ms = -1
	_pending.clear()
	changes += 1


func set_enabled(value: bool) -> void:
	enabled = value
	if not value:
		reset(_pedestals)


func pedestal_count() -> int:
	return _pedestals.size()


func report_pedestal(reporter: String, index: int, present: bool, time_ms: int) -> bool:
	if not _accepts(reporter) or index < 0 or index >= _pedestals.size():
		return false
	_file({"kind": KIND_PEDESTAL, "index": index, "flag": present, "time_ms": time_ms})
	return true


## `own`: the carrier is a teammate, as the carrier is in its own report of itself.
func report_carrier(reporter: String, carrier: String, position: Vector3, own: bool, time_ms: int) -> bool:
	if not _accepts(reporter) or carrier.is_empty() or not position.is_finite():
		return false
	_file({"kind": KIND_CARRIER, "id": carrier, "position": position, "own": own, "time_ms": time_ms})
	return true


func report_loose(reporter: String, position: Vector3, time_ms: int) -> bool:
	if not _accepts(reporter) or not position.is_finite():
		return false
	_file({"kind": KIND_LOOSE, "position": position, "time_ms": time_ms})
	return true


## The bag is on the floor near `position`, where the team last placed the dead carrier.
func report_lost(carrier: String, position: Vector3, time_ms: int) -> bool:
	if not enabled or not position.is_finite():
		return false
	_file({"kind": KIND_LOST, "id": carrier, "position": position, "time_ms": time_ms})
	return true


func _accepts(reporter: String) -> bool:
	return enabled and not _dead.has(reporter)


func _file(entry: Dictionary) -> void:
	_pending.append(entry)


## Applies every report with `time_ms + delay_ms <= now_ms`, oldest SEEN first (a tie keeps the order filed),
## and returns how many arrived.
func deliver(now_ms: int) -> int:
	if _pending.is_empty():
		return 0
	var due: Array[Dictionary] = []
	var waiting: Array[Dictionary] = []
	for entry: Dictionary in _pending:
		if int(entry.time_ms) + delay_ms <= now_ms:
			due.append(entry)
		else:
			waiting.append(entry)
	if due.is_empty():
		return 0
	_pending = waiting
	var order: Array = []
	for index: int in due.size():
		order.append([int((due[index] as Dictionary).time_ms), index])
	order.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]) or (int(a[0]) == int(b[0]) and int(a[1]) < int(b[1])))
	for pair: Array in order:
		_apply(due[int(pair[1])])
	changes += 1
	return due.size()


func _apply(entry: Dictionary) -> void:
	var time_ms: int = int(entry.time_ms)
	_updated_ms = maxi(_updated_ms, time_ms)
	match str(entry.kind):
		KIND_PEDESTAL:
			_empty[int(entry.index)] = 0 if bool(entry.flag) else 1
		KIND_CARRIER:
			_carrier = str(entry.id)
			_carrier_at = entry.position
			_carrier_own = bool(entry.own)
			_carrier_ms = time_ms
			_has_loose = false
		KIND_LOOSE:
			_carrier = ""
			_has_loose = true
			_loose_at = entry.position
			_loose_ms = time_ms
		KIND_LOST:
			if _carrier.is_empty() or _carrier == str(entry.id) or str(entry.id).is_empty():
				_carrier = ""
				_has_loose = true
				_loose_at = entry.position
				_loose_ms = time_ms


## A carrier known gives `ours` or `theirs`; else a loose bag `dropped`; else a pedestal not yet seen empty
## `home`, as the bag starts every round there, a public rule; else `unknown`.
func state() -> String:
	if not _carrier.is_empty():
		return OURS if _carrier_own else THEIRS
	if _has_loose:
		return DROPPED
	for index: int in _empty.size():
		if _empty[index] == 0:
			return HOME
	return UNKNOWN


## Where the team believes the bag is, for a bot standing at `from`: the carrier's last place, the loose bag's,
## or the nearest pedestal not seen empty. `Vector3.INF` when the team has no belief (`unknown`).
func believed_position(from: Vector3) -> Vector3:
	match state():
		OURS, THEIRS:
			return _carrier_at
		DROPPED:
			return _loose_at
		HOME:
			var best: Vector3 = Vector3.INF
			var best_gap: float = INF
			for index: int in _pedestals.size():
				if _empty[index] != 0:
					continue
				var gap: float = Vector2(_pedestals[index].x - from.x, _pedestals[index].z - from.z).length_squared()
				if gap < best_gap:
					best_gap = gap
					best = _pedestals[index]
			return best
	return Vector3.INF


func known_empty(index: int) -> bool:
	return index >= 0 and index < _empty.size() and _empty[index] != 0


func carrier_id() -> String:
	return _carrier


func carrier_position() -> Vector3:
	return _carrier_at if not _carrier.is_empty() else Vector3.INF


func carrier_seen_ms() -> int:
	return _carrier_ms


## The match time of the newest report applied, -1 before any.
func updated_ms() -> int:
	return _updated_ms


func pending() -> int:
	return _pending.size()


func mark_dead(reporter: String) -> void:
	_dead[reporter] = true


func mark_alive(reporter: String) -> void:
	_dead.erase(reporter)


func is_dead(reporter: String) -> bool:
	return _dead.has(reporter)
