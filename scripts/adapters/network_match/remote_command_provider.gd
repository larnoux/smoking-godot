## One remote human's intent as the server consumes it: everything that has arrived, in the
## client's order, as SV_UserMove runs every new usercmd of a packet. A command only waits when
## the client has lived `MAX_LEAD` ticks more than the clock has passed. With nothing arrived the
## actor waits, as ClientThink does not run without a usercmd; after `FREEZE_TICKS` it gets
## neutral intent, so a stalled client still falls and can be shot.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")

## 250 ms at 60 Hz.
const FREEZE_TICKS: int = 15
## 200 ms, as far ahead as g_active.c lets a usercmd's time run, so sending faster is not moving faster.
const MAX_LEAD: int = 12
## The lead a client is told to stay within. It costs no delay; it keeps clear of MAX_LEAD.
const LEAD_SLACK: int = 4
## Only a broken or hostile client reaches it.
const MAX_QUEUE: int = 64
const TICK_USEC: float = 1_000_000.0 / 60.0
## The second that g_active.c lets a usercmd lie behind level.time.
const MAX_LATE_TICKS: float = 60.0

var last_received_seq: int = -1
var last_consumed_seq: int = -1
## The last command was made up for a silent client; only a sent one has a number to take
## its milliseconds from (`command_clock.gd`).
var last_was_neutral: bool = false
var last_render_tick: int = 0
var counters: Dictionary = {"received": 0, "accepted": 0, "duplicates": 0, "stale": 0, "dropped_overflow": 0, "frozen": 0, "neutral": 0, "consumed": 0, "frozen_at_start": 0, "depth_sum": 0, "lead_max": 0, "outlived": 0}
var frozen_since_report: int = 0

var _queue: Dictionary = {}
var _held: RefCounted = null
var _freeze_remaining: int = FREEZE_TICKS
## Until the first command after a join or a clear: the client has not yet heard of the
## respawn, and no queue depth can cover that round trip.
var _awaiting_first: bool = true
## Commands run less ticks of time passed. Below 0 after a silence, whose ticks may still be run.
var _lead: float = 0.0
var _step_began_usec: int = -1
## The server's steps behind the clock. Never below 0: steps run faster than it count as time.
var _steps_behind: float = 0.0
var _fell_behind: float = 0.0
var _same_tick: bool = false
var _neutral_owed: int = 0
var _left_waiting: int = 0


func push_batch(newest_seq: int, commands: Array, render_tick: int) -> int:
	var accepted: int = 0
	var count: int = commands.size()
	for index: int in count:
		var seq: int = newest_seq - (count - 1 - index)
		counters.received += 1
		if seq <= last_consumed_seq:
			counters.stale += 1
			continue
		if _queue.has(seq):
			counters.duplicates += 1
			continue
		var command: Variant = commands[index]
		if not command is Command:
			continue
		_queue[seq] = (command as Command).duplicate_command()
		last_received_seq = maxi(last_received_seq, seq)
		accepted += 1
		counters.accepted += 1
	if newest_seq >= last_received_seq:
		last_render_tick = render_tick
	while _queue.size() > MAX_QUEUE:
		_queue.erase(_lowest_sequence())
		counters.dropped_overflow += 1
	return accepted


func begin_step(now_usec: int) -> void:
	if _step_began_usec >= 0:
		var behind: float = maxf(0.0, _steps_behind + float(now_usec - _step_began_usec) / TICK_USEC - 1.0)
		_fell_behind += behind - _steps_behind
		_steps_behind = behind
	_step_began_usec = now_usec


## Null means wait: the actor takes no step. The session's Callable(id, elapsed_ms) shape.
func next_command(_id: String = "", _elapsed_ms: int = 0) -> RefCounted:
	var starts_tick: bool = not _same_tick
	if starts_tick:
		# The wait for a life's first command is no silence to make up for.
		_lead = -1.0 - maxf(0.0, minf(_fell_behind, MAX_LATE_TICKS)) if _awaiting_first \
				else maxf(_lead - 1.0, -FREEZE_TICKS) - minf(_fell_behind, MAX_LATE_TICKS)
		_fell_behind = 0.0
		counters.depth_sum += _left_waiting
	_same_tick = false
	if _queue.is_empty():
		if _freeze_remaining > 0:
			_freeze_remaining -= 1
			counters.frozen += 1
			if _awaiting_first:
				counters.frozen_at_start += 1
			else:
				frozen_since_report += 1
			return null
		counters.neutral += 1
		_neutral_owed = mini(_neutral_owed + 1, MAX_QUEUE)
		_lead += 1.0
		last_was_neutral = true
		return _neutral_from(_held)
	if starts_tick:
		_drop_outlived()
	if not _may_run():
		_left_waiting = _queue.size()
		return null
	var seq: int = _lowest_sequence()
	var command: RefCounted = _queue[seq]
	_queue.erase(seq)
	last_consumed_seq = seq
	last_was_neutral = false
	_held = command
	_freeze_remaining = FREEZE_TICKS
	_lead += 1.0
	_awaiting_first = false
	_left_waiting = _queue.size()
	counters.consumed += 1
	counters.lead_max = maxi(counters.lead_max, ceili(_lead))
	return command.duplicate_command()


## True means the next `next_command` is one more step of this same tick.
func wants_catch_up() -> bool:
	_same_tick = not _queue.is_empty() and _may_run()
	return _same_tick


## A neutral step has lived the time of a command that was held up: what does not fit would only delay the rest.
func _drop_outlived() -> void:
	for index: int in mini(_neutral_owed, _queue.size() - floori(MAX_LEAD - _lead)):
		_queue.erase(_lowest_sequence())
		_neutral_owed -= 1
		counters.outlived += 1
	_neutral_owed = maxi(0, _neutral_owed - 1)


func _may_run() -> bool:
	return _lead + 1.0 <= MAX_LEAD


## On death or respawn: a trigger held while dying must not fire the next life's first shot.
func clear_pending() -> void:
	_queue.clear()
	_held = null
	_freeze_remaining = FREEZE_TICKS
	_awaiting_first = true
	_lead = 0.0
	_fell_behind = 0.0
	_same_tick = false
	_neutral_owed = 0
	_left_waiting = 0


func pending_count() -> int:
	return _queue.size()


## Ticks in a row since the client's last command ran, up to FREEZE_TICKS; neutral ones do not end it.
func starved_ticks() -> int:
	return 0 if _awaiting_first else FREEZE_TICKS - _freeze_remaining


## Resets the frozen count. The depth is how far the client runs ahead, waiting or already run.
func report() -> Dictionary:
	var result := {"queue_depth": _queue.size() + maxi(0, floori(_lead)), "queue_target": LEAD_SLACK, "frozen": frozen_since_report}
	frozen_since_report = 0
	return result


func _lowest_sequence() -> int:
	var lowest: int = -1
	for key: Variant in _queue:
		if lowest < 0 or int(key) < lowest:
			lowest = int(key)
	return lowest


static func _neutral_from(held: RefCounted) -> RefCounted:
	var neutral := Command.new()
	if held != null:
		neutral.aim_yaw = held.aim_yaw
		neutral.aim_pitch = held.aim_pitch
		neutral.aim_mode = held.aim_mode
		neutral.gun_lead = held.gun_lead
		neutral.stock = held.stock
		# A silent client releases sight and triggers; only aim direction and lead are kept.
	return neutral
