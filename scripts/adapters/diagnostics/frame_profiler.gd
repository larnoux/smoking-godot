class_name FrameProfiler
extends RefCounted
## Wall time per "group/leaf" section between begin() and end(), published by mark_frame(): a
## physics section sums every tick between two rendered frames, which is what a frame pays.
## Not a GPU or sampling profiler; unbracketed work is left for `engine_frame_metrics.gd`.
## Disabled, every entry point is one bool test and a return. Main thread only: the table and
## stack are static and unlocked, and scopes entered from a worker thread tore the table, so
## there the recording calls return without recording anything.

const MAX_DEPTH: int = 32

# Live accumulators for the frame in progress.
const F_TOTAL: int = 0
const F_SELF: int = 1
const F_CALLS: int = 2
# Values published by the most recent mark_frame().
const F_LAST_TOTAL: int = 3
const F_LAST_SELF: int = 4
const F_LAST_CALLS: int = 5
# Rolling statistics since the last reset_window().
const F_EMA_SELF: int = 6
const F_PEAK_SELF: int = 7
const F_SUM_SELF: int = 8
const F_SUM_TOTAL: int = 9
const F_SUM_CALLS: int = 10
const F_FRAMES: int = 11
const F_DEPTH: int = 12
const F_PARENT: int = 13
const F_FIELDS: int = 14

const EMA_ALPHA: float = 0.12

static var enabled: bool = false

static var _sections: Dictionary = {}
static var _order: Array[StringName] = []
static var _counters: Dictionary = {}
static var _last_counters: Dictionary = {}
static var _counter_order: Array[StringName] = []
## A counter absent from a frame is not a zero: its mean is over the frames it was recorded in.
static var _counter_sum: Dictionary = {}
static var _counter_peak: Dictionary = {}
static var _counter_frames: Dictionary = {}

static var _depth: int = 0
static var _stack_names: Array[StringName] = []
static var _stack_start: PackedInt64Array = PackedInt64Array()
static var _stack_children: PackedInt64Array = PackedInt64Array()

static var _frames_captured: int = 0
static var _unbalanced: int = 0
static var _overflow: int = 0
static var _physics_ticks: int = 0
static var _last_physics_ticks: int = 0
static var _window_physics_ticks: int = 0
static var _window_started_usec: int = 0


static func set_enabled(value: bool) -> void:
	if value == enabled:
		return
	enabled = value
	_depth = 0
	if value:
		_ensure_stack()
		reset_window()


static func _ensure_stack() -> void:
	if _stack_start.size() == MAX_DEPTH:
		return
	_stack_names.resize(MAX_DEPTH)
	_stack_start.resize(MAX_DEPTH)
	_stack_children.resize(MAX_DEPTH)


## Needs a matching end() in the same frame; an early return that skips one is unwound by
## the next end() or by mark_frame().
static func begin(section: StringName) -> void:
	if not enabled:
		return
	if not Thread.is_main_thread():
		return
	if _depth >= MAX_DEPTH:
		_overflow += 1
		return
	_stack_names[_depth] = section
	_stack_start[_depth] = Time.get_ticks_usec()
	_stack_children[_depth] = 0
	_depth += 1


## Closes any section left open inside it first, so a skipped end() cannot corrupt later frames.
static func end(section: StringName) -> void:
	if not enabled:
		return
	if not Thread.is_main_thread():
		return
	if _depth <= 0:
		_unbalanced += 1
		return
	var target: int = -1
	for index: int in range(_depth - 1, -1, -1):
		if _stack_names[index] == section:
			target = index
			break
	if target < 0:
		_unbalanced += 1
		return
	var now: int = Time.get_ticks_usec()
	while _depth > target:
		_depth -= 1
		if _depth > target:
			_unbalanced += 1
		_close(_depth, now)


static func _close(index: int, now: int) -> void:
	var total: int = now - _stack_start[index]
	if total < 0:
		total = 0
	var self_time: int = total - _stack_children[index]
	if self_time < 0:
		self_time = 0
	var entry: Array = _entry(_stack_names[index], index, _stack_names[index - 1] if index > 0 else &"")
	entry[F_TOTAL] += total
	entry[F_SELF] += self_time
	entry[F_CALLS] += 1
	if index > 0:
		_stack_children[index - 1] += total


## Depth and parent are the first seen; they order the display only, never the timings.
static func _entry(section: StringName, depth: int, parent: StringName) -> Array:
	var existing: Variant = _sections.get(section)
	if existing != null:
		return existing
	var created: Array = []
	created.resize(F_FIELDS)
	created.fill(0)
	created[F_EMA_SELF] = 0.0
	created[F_DEPTH] = depth
	created[F_PARENT] = parent
	_sections[section] = created
	_order.append(section)
	return created


static func count(name: StringName, amount: int = 1) -> void:
	if not enabled:
		return
	if not Thread.is_main_thread():
		return
	if not _counters.has(name):
		_counters[name] = 0
		if not _counter_order.has(name):
			_counter_order.append(name)
	_counters[name] = int(_counters[name]) + amount


## The latest value counts, not the sum.
static func gauge(name: StringName, value: float) -> void:
	if not enabled:
		return
	if not Thread.is_main_thread():
		return
	if not _counter_order.has(name):
		_counter_order.append(name)
	_counters[name] = value


static func mark_physics_tick() -> void:
	if not enabled:
		return
	if not Thread.is_main_thread():
		return
	_physics_ticks += 1
	_window_physics_ticks += 1


## Once per rendered frame, after every other _process() callback.
static func mark_frame() -> void:
	if not enabled:
		return
	if _depth > 0:
		var now: int = Time.get_ticks_usec()
		while _depth > 0:
			_depth -= 1
			_unbalanced += 1
			_close(_depth, now)
	_frames_captured += 1
	for section: StringName in _order:
		var entry: Array = _sections[section]
		entry[F_LAST_TOTAL] = entry[F_TOTAL]
		entry[F_LAST_SELF] = entry[F_SELF]
		entry[F_LAST_CALLS] = entry[F_CALLS]
		entry[F_EMA_SELF] = lerpf(float(entry[F_EMA_SELF]), float(entry[F_SELF]), EMA_ALPHA)
		if int(entry[F_CALLS]) > 0:
			entry[F_SUM_SELF] += entry[F_SELF]
			entry[F_SUM_TOTAL] += entry[F_TOTAL]
			entry[F_SUM_CALLS] += entry[F_CALLS]
			entry[F_FRAMES] += 1
			if int(entry[F_SELF]) > int(entry[F_PEAK_SELF]):
				entry[F_PEAK_SELF] = entry[F_SELF]
		entry[F_TOTAL] = 0
		entry[F_SELF] = 0
		entry[F_CALLS] = 0
	for counter_name: StringName in _counters:
		var value: float = float(_counters[counter_name])
		_counter_sum[counter_name] = float(_counter_sum.get(counter_name, 0.0)) + value
		_counter_frames[counter_name] = int(_counter_frames.get(counter_name, 0)) + 1
		if value > float(_counter_peak.get(counter_name, -INF)):
			_counter_peak[counter_name] = value
	_last_counters = _counters.duplicate()
	_counters.clear()
	_last_physics_ticks = _physics_ticks
	_physics_ticks = 0


## Keeps the section names already seen.
static func reset_window() -> void:
	for section: StringName in _order:
		var entry: Array = _sections[section]
		entry[F_EMA_SELF] = 0.0
		entry[F_PEAK_SELF] = 0
		entry[F_SUM_SELF] = 0
		entry[F_SUM_TOTAL] = 0
		entry[F_SUM_CALLS] = 0
		entry[F_FRAMES] = 0
	_frames_captured = 0
	_unbalanced = 0
	_overflow = 0
	_counter_sum.clear()
	_counter_peak.clear()
	_counter_frames.clear()
	_window_physics_ticks = 0
	_window_started_usec = Time.get_ticks_usec()


static func clear() -> void:
	_sections.clear()
	_order.clear()
	_counters.clear()
	_last_counters.clear()
	_counter_order.clear()
	_depth = 0
	_physics_ticks = 0
	_last_physics_ticks = 0
	reset_window()


static func frames_captured() -> int:
	return _frames_captured


static func physics_ticks_last_frame() -> int:
	return _last_physics_ticks


## Counted, not Engine.physics_ticks_per_second, which is only the target.
static func physics_ticks_in_window() -> int:
	return _window_physics_ticks


static func physics_hz_in_window() -> float:
	var seconds: float = float(Time.get_ticks_usec() - _window_started_usec) / 1_000_000.0
	if seconds <= 0.0:
		return 0.0
	return float(_window_physics_ticks) / seconds


## Scopes the profiler closed itself; non-zero means a frame's split is approximate.
static func unbalanced_scopes() -> int:
	return _unbalanced + _overflow


## First-seen order, parent before child. Milliseconds; "self" excludes nested sections.
static func sections() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for section: StringName in _order:
		var entry: Array = _sections[section]
		var frames: int = int(entry[F_FRAMES])
		rows.append({
			"name": section,
			"parent": entry[F_PARENT] as StringName,
			"depth": int(entry[F_DEPTH]),
			"self_ms": float(entry[F_LAST_SELF]) / 1000.0,
			"total_ms": float(entry[F_LAST_TOTAL]) / 1000.0,
			"calls": int(entry[F_LAST_CALLS]),
			"avg_self_ms": float(entry[F_EMA_SELF]) / 1000.0,
			"peak_self_ms": float(entry[F_PEAK_SELF]) / 1000.0,
			"window_self_ms": (float(entry[F_SUM_SELF]) / 1000.0 / float(frames)) if frames > 0 else 0.0,
			"window_total_ms": (float(entry[F_SUM_TOTAL]) / 1000.0 / float(frames)) if frames > 0 else 0.0,
			"window_calls": (float(entry[F_SUM_CALLS]) / float(frames)) if frames > 0 else 0.0,
			"window_frames": frames,
		})
	return rows


static func counters() -> Dictionary:
	return _last_counters.duplicate()


static func counter_names() -> Array[StringName]:
	return _counter_order.duplicate()


## Keyed by name; `counter_names()` gives the first-seen order.
static func counter_window() -> Dictionary:
	var rows: Dictionary = {}
	for counter_name: StringName in _counter_order:
		var frames: int = int(_counter_frames.get(counter_name, 0))
		if frames <= 0:
			continue
		rows[counter_name] = {
			"mean": float(_counter_sum[counter_name]) / float(frames),
			"peak": float(_counter_peak.get(counter_name, 0.0)),
			"frames": frames,
		}
	return rows


## Milliseconds, the published frame.
static func attributed_ms() -> float:
	var total: int = 0
	for section: StringName in _order:
		total += int(_sections[section][F_LAST_SELF])
	return float(total) / 1000.0
