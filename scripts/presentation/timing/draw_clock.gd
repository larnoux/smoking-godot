## Share one draw time per frame across bodies, cameras and movers. Advance monotonically
## within DEPTH_TICKS of the last physics tick, never ahead of it.
extends RefCounted

const DEPTH_TICKS: int = 2
## The smallest delay that keeps `clamps_ahead` under 2% of frames in replayed captures.
const DEFAULT_DELAY_TICKS: float = 1.0
## How much of the gap to the engine's account each sample closes: about 20 frames' time constant.
const GAIN: float = 0.05
## A gap wider than this (a hitch, a pause, ticks the engine dropped) is closed at once.
const RESYNC_TICKS: float = 1.0
## Holds a WeakRef. An adapter, which may not import this file, reads the meta by this name.
const TREE_META: StringName = &"perf_pace_draw_clock"

## How far behind the engine's account of the moment the drawn time sits, past the one tick today's placement is
## behind: 0 to DEPTH_TICKS - 1.
var delay_ticks: float = DEFAULT_DELAY_TICKS:
	set(value):
		delay_ticks = clampf(value, 0.0, float(DEPTH_TICKS - 1))
## Counters, for a test or a capture: samples taken, those drawn on the last tick because the wall clock was
## ahead of the simulation, those held at the oldest stored tick, and the times the offset was set outright.
var samples: int = 0
var clamps_ahead: int = 0
var clamps_behind: int = 0
var resyncs: int = 0
## Asks answered with the answer an earlier ask in the same frame already took.
var shared_answers: int = 0
## The last answer, in ticks behind the last tick, and the drawn simulated time it names, in ticks.
var last_behind: float = 0.0
var last_drawn_ticks: float = -INF

## Wall time in ticks minus drawn time in ticks; unset until the first sample.
var _offset_ticks: float = 0.0
var _synced: bool = false
## When the current main-loop iteration's first hook fired: its first physics_frame when it ran a tick, else
## its process_frame. -1 before any.
var _iteration_start_us: int = -1
var _ticked: bool = false
var _tree: SceneTree = null
## The frame `last_behind` answers for (process frames, physics frames), or (-1, -1) when none.
var _frame_key: Vector2i = Vector2i(-1, -1)


static func current(tree: SceneTree) -> RefCounted:
	if tree == null or not tree.has_meta(TREE_META):
		return null
	var held: Variant = tree.get_meta(TREE_META)
	return (held as WeakRef).get_ref() as RefCounted if held is WeakRef else null


## A null `clock` removes whichever is there.
static func set_current(tree: SceneTree, clock: RefCounted) -> void:
	if tree == null:
		return
	if clock == null:
		if tree.has_meta(TREE_META):
			tree.remove_meta(TREE_META)
		return
	tree.set_meta(TREE_META, weakref(clock))


## Takes `clock` off `tree` if it is the one active there, and leaves another host's alone.
static func clear_current(tree: SceneTree, clock: RefCounted) -> void:
	if tree != null and current(tree) == clock:
		tree.remove_meta(TREE_META)


## Follows `tree`'s two hooks, so `behind_now` knows when each iteration began. Idempotent.
func follow(tree: SceneTree) -> void:
	if tree == _tree:
		return
	release()
	_tree = tree
	if _tree != null:
		_tree.physics_frame.connect(_on_physics_frame)
		_tree.process_frame.connect(_on_process_frame)


## Stops following, and forgets the offset: the next sample starts on the engine's account again.
func release() -> void:
	if _tree != null and is_instance_valid(_tree):
		if _tree.physics_frame.is_connected(_on_physics_frame):
			_tree.physics_frame.disconnect(_on_physics_frame)
		if _tree.process_frame.is_connected(_on_process_frame):
			_tree.process_frame.disconnect(_on_process_frame)
	_tree = null
	reset()


func reset() -> void:
	_synced = false
	last_drawn_ticks = -INF
	_iteration_start_us = -1
	_ticked = false
	_frame_key = Vector2i(-1, -1)


func _on_physics_frame() -> void:
	note_physics_frame(Time.get_ticks_usec())


func _on_process_frame() -> void:
	note_process_frame(Time.get_ticks_usec())


## A physics frame begins at `now_us`: the first of an iteration marks when the iteration began.
func note_physics_frame(now_us: int) -> void:
	if not _ticked:
		_iteration_start_us = now_us
		_ticked = true


## The process frame begins at `now_us`: it marks the iteration's start when no tick ran before it.
func note_process_frame(now_us: int) -> void:
	if not _ticked:
		_iteration_start_us = now_us
	_ticked = false


## For a placement now, in `_process`; follows `tree` first. The first ask of a rendered frame samples and later
## asks in that frame get the same answer; an ask from inside a physics frame is sampled fresh and sets nothing.
func behind_now(tree: SceneTree) -> float:
	follow(tree)
	var in_physics: bool = Engine.is_in_physics_frame()
	var key := Vector2i(Engine.get_process_frames(), Engine.get_physics_frames())
	if not in_physics and key == _frame_key:
		shared_answers += 1
		return last_behind
	var answer: float = behind(key.y, Engine.get_physics_interpolation_fraction(), Time.get_ticks_usec(),
		1_000_000.0 / float(maxi(1, Engine.physics_ticks_per_second)))
	if not in_physics:
		_frame_key = key
	return answer


## How far behind tick `last_tick` to draw at `now_us`, in ticks (0 to DEPTH_TICKS), given the engine's frame-start
## `fraction` and a tick's length in microseconds. Uses the iteration start the hooks noted, or `now_us` when none.
func behind(last_tick: int, fraction: float, now_us: int, tick_us: float) -> float:
	var start_us: int = _iteration_start_us if _iteration_start_us >= 0 and _iteration_start_us <= now_us else now_us
	var engine_ticks: float = float(last_tick) - 1.0 + fraction + float(now_us - start_us) / tick_us
	var target: float = engine_ticks - delay_ticks
	var wall: float = float(now_us) / tick_us
	samples += 1
	if not _synced or absf(wall - _offset_ticks - target) > RESYNC_TICKS:
		if _synced:
			resyncs += 1
		_offset_ticks = wall - target
		_synced = true
	var drawn: float = wall - _offset_ticks
	_offset_ticks += GAIN * (drawn - target)
	# Never backwards: after a resync that set the clock back, the bodies wait for it rather than walk back.
	drawn = maxf(drawn, last_drawn_ticks)
	var newest: float = float(last_tick)
	var oldest: float = newest - float(DEPTH_TICKS)
	if drawn > newest:
		clamps_ahead += 1
		drawn = newest
	elif drawn < oldest:
		clamps_behind += 1
		drawn = oldest
	last_drawn_ticks = drawn
	last_behind = newest - drawn
	return last_behind


func stats() -> Dictionary:
	return {
		"delay_ticks": delay_ticks, "samples": samples, "clamps_ahead": clamps_ahead, "clamps_behind": clamps_behind,
		"resyncs": resyncs, "gain": GAIN, "depth_ticks": DEPTH_TICKS, "shared_answers": shared_answers,
	}
