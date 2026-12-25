extends RefCounted
## These ticket and wave constants belong to the port's Bank Robbery variant.
## Smokin' Guns 1.1 never respawns anyone during a GT_BR round.

## `br_respawns`: the original's one life a round.
const RESPAWNS_NONE := "none"
const RESPAWNS_WAVES := "waves"
## In dropdown order.
const RESPAWN_CHOICES: Array[String] = [RESPAWNS_NONE, RESPAWNS_WAVES]

## `br_tickets`: each side's pool, refilled at every round's setup.
const DEFAULT_TICKETS := 6
## No pool: every death returns at the next wave; only a robbery or the clock ends the
## round.
const UNLIMITED_TICKETS := 0
const MIN_TICKETS := 0
const MAX_TICKETS := 30

## `br_wave_seconds`, counted from the round's open.
const DEFAULT_WAVE_SECONDS := 20
const MIN_WAVE_SECONDS := 5
const MAX_WAVE_SECONDS := 120


static func is_respawns_choice(value: Variant) -> bool:
	return value is String and RESPAWN_CHOICES.has(value)


## A bool or a float is refused, not coerced.
static func is_tickets_value(value: Variant) -> bool:
	return typeof(value) == TYPE_INT and int(value) >= MIN_TICKETS and int(value) <= MAX_TICKETS


static func is_wave_seconds_value(value: Variant) -> bool:
	return typeof(value) == TYPE_INT and int(value) >= MIN_WAVE_SECONDS and int(value) <= MAX_WAVE_SECONDS


# Sides are `team_t`'s 1 and 2, as literals so the file needs no preload; any other value
# is refused.

const TICKETS_UNLIMITED_ANSWER := -1
## No wave is scheduled: before the first [method begin_round], and after [method stop].
const NO_WAVE := -1

const _SIDE_RED := 1
const _SIDE_BLUE := 2

var _interval_ms: int = DEFAULT_WAVE_SECONDS * 1000
var _pool_size: int = DEFAULT_TICKETS
## Indexed by side; slot 0 unused.
var _left := PackedInt32Array([0, 0, 0])
var _spent := PackedInt32Array([0, 0, 0])
## On the match clock; waves fall at `round_start + k * interval`.
var _round_start_ms: int = 0
var _stopped: bool = true


## Applies from the next [method begin_round]. Clamped rather than refused, so a caller
## that skipped the validators still cannot get a zero interval.
func configure(wave_seconds: int, tickets: int) -> void:
	_interval_ms = clampi(wave_seconds, MIN_WAVE_SECONDS, MAX_WAVE_SECONDS) * 1000
	_pool_size = clampi(tickets, MIN_TICKETS, MAX_TICKETS)


## Refills both pools and arms the schedule from `round_start_ms`.
func begin_round(round_start_ms: int) -> void:
	_round_start_ms = round_start_ms
	_left[_SIDE_RED] = _pool_size
	_left[_SIDE_BLUE] = _pool_size
	_spent[_SIDE_RED] = 0
	_spent[_SIDE_BLUE] = 0
	_stopped = false


## The round's verdict. The pools stay readable until the next [method begin_round].
func stop() -> void:
	_stopped = true


func is_stopped() -> bool:
	return _stopped


func is_unlimited() -> bool:
	return _pool_size == UNLIMITED_TICKETS


func interval_ms() -> int:
	return _interval_ms


## [constant TICKETS_UNLIMITED_ANSWER] for an unlimited pool, 0 for a non-side.
func tickets_of(side: int) -> int:
	if not _is_side(side):
		return 0
	if is_unlimited():
		return TICKETS_UNLIMITED_ANSWER
	return _left[side]


## Counted for unlimited pools too.
func tickets_spent_of(side: int) -> int:
	return _spent[side] if _is_side(side) else 0


## False, spending nothing, for an empty pool or a non-side. Ignores the schedule: whether
## a death may spend at all is the rules object's question.
func spend_ticket(side: int) -> bool:
	if not _is_side(side):
		return false
	if is_unlimited():
		_spent[side] += 1
		return true
	if _left[side] <= 0:
		return false
	_left[side] -= 1
	_spent[side] += 1
	return true


## The first wave, k >= 1 (the round's open is not one), at or after both `now_ms` and
## `earliest_ms`. A dead player passes their death plus the 3 s lockout, so a death 1.5 s
## before a wave waits for the next.
func next_wave_ms(now_ms: int, earliest_ms: int) -> int:
	if _stopped:
		return NO_WAVE
	var target: int = maxi(now_ms, earliest_ms)
	var since: int = target - _round_start_ms
	var waves: int = maxi(1, (since + _interval_ms - 1) / _interval_ms) if since > 0 else 1
	return _round_start_ms + waves * _interval_ms


static func _is_side(side: int) -> bool:
	return side == _SIDE_RED or side == _SIDE_BLUE
