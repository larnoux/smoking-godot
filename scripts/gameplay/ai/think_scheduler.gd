# SPDX-License-Identifier: GPL-2.0-or-later
## Where the bots' owed thinks are made: the mode, the mirror of the physics space the off-tick modes
## read, and each frame's batch. World values come per call, as a RefCounted has no tree: a null
## signal means off the tree. Hands, counters and actors are read at call time: the match replaces them.
extends RefCounted

const ThinkMirror = preload("res://scripts/gameplay/ai/think_mirror.gd")
const Driver = preload("res://scripts/gameplay/ai/match_bot_driver.gd")

## -1: the mode the match's `bot_think_offthread` names.
var wanted: int = -1
## Null in THINK_IN_TICK. Made anew at every restart, freed on leaving the tree.
var mirror: RefCounted = null
var _batch: RefCounted
var _hands_now: Callable
var _transients: Callable
var _counters_now: Callable
var _actors_now: Callable
var _frame: Callable


func _init(batch: RefCounted, hands_now: Callable, transients: Callable, counters_now: Callable, actors_now: Callable, frame: Callable) -> void:
	_batch = batch
	_hands_now = hands_now
	_transients = transients
	_counters_now = counters_now
	_actors_now = actors_now
	_frame = frame


## "" when `mode` is one of `Driver.THINK_*`, kept for every later `apply`; else why it is refused.
func want(mode: int) -> String:
	if mode < Driver.THINK_IN_TICK or mode > Driver.THINK_NEXT_TICK_WORKER:
		return "unknown think mode %d" % mode
	wanted = mode
	return ""


## Outside THINK_IN_TICK builds a mirror of `root` with `skip`'s subtree left out: its actors and
## transients are synced instead. The thinks stay in the tick when it cannot be built.
func apply(offthread: bool, world: World3D, root: Node, skip: Node, frame_signal: Signal) -> String:
	var mode: int = wanted
	if mode < 0:
		mode = Driver.THINK_NEXT_TICK_WORKER if offthread else Driver.THINK_IN_TICK
	_batch.reset()
	var hands: Object = _hands_now.call()
	hands.drop_deferred_hands()
	release(frame_signal)
	if mode == Driver.THINK_IN_TICK:
		return ""
	if root == null or frame_signal.is_null():
		return "the session is not in a tree"
	var listed: Array = _actors_now.call()
	var built: RefCounted = ThinkMirror.new()
	var error: String = str(built.call("build", world, {
		"root": root, "skip": [skip], "actors": listed, "transients": _transients,
	}))
	if not error.is_empty():
		built.call("release")
		return error
	mirror = built
	_batch.mirror = built
	_batch.driver.think_mode = mode
	hands = _hands_now.call()
	hands.defer_hands = true
	# A think on the worker must only write keys that exist: an insert could grow the table a HUD reads.
	var counters: Dictionary = _counters_now.call()
	if not counters.has("cover_rays"):
		counters["cover_rays"] = 0
	if not frame_signal.is_connected(_frame):
		frame_signal.connect(_frame)
	return ""


func release(frame_signal: Signal) -> void:
	_batch.driver.think_mode = Driver.THINK_IN_TICK
	_batch.mirror = null
	var hands: Object = _hands_now.call()
	hands.defer_hands = false
	if mirror != null:
		mirror.call("release")
		mirror = null
	if not frame_signal.is_null() and frame_signal.is_connected(_frame):
		frame_signal.disconnect(_frame)


## Main thread, after this frame's physics ticks and before any `_process`: where the owed thinks start.
func on_frame(ids: Array[String], actors: Dictionary) -> void:
	if mirror == null:
		return
	if _batch.driver.think_mode == Driver.THINK_NEXT_TICK_WORKER and not _batch.in_flight():
		# Global transform caches are cleaned here, so a worker think never writes one a main-thread reader reads.
		for id: String in ids:
			var actor: CharacterBody3D = actors[id]
			var _pose: Transform3D = actor.global_transform
			for child: Node in actor.get_children():
				if child is CollisionShape3D:
					_pose = (child as CollisionShape3D).global_transform
	_batch.on_frame_between_ticks()
