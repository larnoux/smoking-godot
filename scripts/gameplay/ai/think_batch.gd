extends RefCounted
## Sync the bot mirror between ticks. Join the worker at the start of the next tick,
## where the inline mode runs the same decisions on the main thread.

const ThinkMirror = preload("res://scripts/gameplay/ai/think_mirror.gd")
const ThinkSpace = preload("res://scripts/gameplay/ai/think_space.gd")
const Driver = preload("res://scripts/gameplay/ai/match_bot_driver.gd")

var driver: Driver = null
## Null in THINK_IN_TICK.
var mirror: ThinkMirror = null
## Read after `join`; with the driver's `think_stats` they make the session's `think_batch_stats`.
var stats: Dictionary = {
	"batches": 0, "inline_batches": 0, "inline_thinks": 0, "inline_fallback_thinks": 0, "joins": 0,
	"joins_waited": 0, "join_wait_us": 0, "join_us": 0, "worker_us": 0, "syncs": 0, "sync_us": 0,
	"unprimed_starts": 0, "window_shape_edits": 0, "batches_on_main": 0,
}
var _batch: Array = []
var _task: int = -1
## Synced for the thinks owed now, at the frame between ticks.
var _synced: bool = false
var _worker_us: int = 0


func _init(bots: Driver) -> void:
	driver = bots


## A reader of the brains, followers or counters skips this frame. A finished, unjoined batch reads
## as done: the task's completion is a lock, so its writes are visible.
func in_flight() -> bool:
	return _task >= 0 and not WorkerThreadPool.is_task_completed(_task)


## At the tree's process_frame, on the main thread.
func on_frame_between_ticks() -> void:
	if driver.think_mode == Driver.THINK_IN_TICK or mirror == null or not driver.has_owed() or _task >= 0 or _synced:
		return
	_sync_mirror()
	if driver.think_mode != Driver.THINK_NEXT_TICK_WORKER:
		return
	if not mirror.primed():
		# A worker is never the first to query after a write; the thinks wait for the tick.
		stats.unprimed_starts += 1
		return
	_batch = driver.take_owed()
	_hand_over(true)
	mirror.in_flight = true
	stats.batches += 1
	_task = WorkerThreadPool.add_task(_run_on_worker, true, "bot thinks")


## At the top of a tick before anything moves, and wherever the main thread touches what a think
## touches between ticks. Joining early changes nothing: the batch had the world it was synced with.
func join() -> void:
	# Off the main thread the caller IS the batch, and waiting for itself would never return.
	if _task < 0 or OS.get_thread_caller_id() != OS.get_main_thread_id():
		return
	var began: int = Time.get_ticks_usec()
	var waited: bool = not WorkerThreadPool.is_task_completed(_task)
	WorkerThreadPool.wait_for_task_completion(_task)
	var spent: int = Time.get_ticks_usec() - began
	stats.joins += 1
	stats.join_us += spent
	if waited:
		stats.joins_waited += 1
		stats.join_wait_us += spent
	stats.worker_us += _worker_us
	_task = -1
	_batch = []
	stats.window_shape_edits += mirror.verify_window()
	mirror.in_flight = false
	_take_back()


## After `join`, before the clock moves: the thinks no worker took, on the main thread against the
## mirror, synced now if no frame between ticks synced it.
func settle() -> void:
	if not driver.has_owed():
		_synced = false
		return
	if not _synced:
		_sync_mirror()
	_synced = false
	var owed: Array = driver.take_owed()
	_hand_over(false)
	var made: int = driver.run_owed(owed, false)
	_take_back()
	stats.inline_batches += 1
	if driver.think_mode == Driver.THINK_NEXT_TICK_WORKER:
		stats.inline_fallback_thinks += made
	else:
		stats.inline_thinks += made


## A restart, a mode change or leaving the tree.
func reset() -> void:
	join()
	_batch = []
	_synced = false
	driver.forget_owed()


func _sync_mirror() -> void:
	mirror.sync()
	# The actors' places and aims as the mirror has them, for every think of this batch.
	driver.snapshot_poses()
	_synced = true
	stats.syncs += 1
	stats.sync_us += mirror.last_sync_us


## With `worker`, only a thread other than the main one sees what is handed over.
func _hand_over(worker: bool) -> void:
	ThinkSpace.worker_only = worker
	ThinkSpace.rid_map = mirror.rid_map
	ThinkSpace.stand_in = true
	ThinkSpace.shot_world = mirror.shot_world()
	ThinkSpace.state = mirror.state()


func _take_back() -> void:
	ThinkSpace.state = null
	ThinkSpace.stand_in = false
	ThinkSpace.rid_map = {}
	ThinkSpace.shot_world = {}
	ThinkSpace.worker_only = false


func _run_on_worker() -> void:
	# A think reads the actors' nodes, refused off the main thread unless vouched for. Nothing it reads
	# moves while the batch runs: the tick that moves it waits for the join.
	Thread.set_thread_safety_checks_enabled(false)
	var began: int = Time.get_ticks_usec()
	# A pool may run the task on the main thread blocked in the join; the handed-over space must apply
	# there too, or the thinks would ask the live world.
	var on_main: bool = OS.get_thread_caller_id() == OS.get_main_thread_id()
	if on_main:
		ThinkSpace.worker_only = false
		stats.batches_on_main += 1
	driver.run_owed(_batch, not on_main)
	_worker_us = Time.get_ticks_usec() - began
	# The pool's thread goes back to the next task with the checks on, as the pool made it.
	Thread.set_thread_safety_checks_enabled(true)
