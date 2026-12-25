# SPDX-License-Identifier: GPL-2.0-or-later
## The dedicated server's view clock: the render time each remote shooter's command batches carried.
## Unlagged stamps every usercmd with its serverTime (g_unlagged.c attackTime); the port's batches carry one
## time, for the newest command, so an older one is dated a tick earlier per place until its own batch arrives.
extends "res://scripts/gameplay/contracts/view_clock.gd"

## More than a command queue can hold (remote_command_provider MAX_QUEUE).
const VIEW_RING: int = 128

## shooter id -> the object whose `last_consumed_seq` names the command being run.
var _sources: Dictionary = {}
## shooter id -> [PackedInt64Array sequences, PackedFloat64Array render times].
var _views: Dictionary = {}


func track_shooter(id: String, source: RefCounted) -> void:
	_sources[id] = source
	var sequences := PackedInt64Array()
	sequences.resize(VIEW_RING)
	sequences.fill(-1)
	var times := PackedFloat64Array()
	times.resize(VIEW_RING)
	_views[id] = [sequences, times]


func forget_shooter(id: String) -> void:
	_sources.erase(id)
	_views.erase(id)


func is_tracked(id: String) -> bool:
	return _sources.has(id)


## One decoded batch from `id`: its newest sequence, how many commands it held, and the render time
## the newest was produced at.
func note_commands(id: String, newest_seq: int, count: int, render_time: float) -> void:
	var view: Variant = _views.get(id)
	if view == null or not is_finite(render_time):
		return
	# The wire cannot say less than tick 0; nor may anyone else.
	render_time = maxf(0.0, render_time)
	var sequences: PackedInt64Array = view[0]
	var times: PackedFloat64Array = view[1]
	for back: int in range(count - 1, -1, -1):
		var seq: int = newest_seq - back
		if seq < 0:
			continue
		var index: int = seq % VIEW_RING
		if back == 0 or sequences[index] != seq:
			sequences[index] = seq
			times[index] = render_time - float(back)
	# Packed arrays are values: write them back.
	view[0] = sequences
	view[1] = times


func view_time(id: String) -> float:
	var source: RefCounted = _sources.get(id)
	var view: Variant = _views.get(id)
	if source == null or view == null:
		return -1.0
	var seq: int = int(source.get("last_consumed_seq"))
	if seq < 0:
		return -1.0
	var sequences: PackedInt64Array = view[0]
	var index: int = seq % VIEW_RING
	if sequences[index] != seq:
		return -1.0
	return float((view[1] as PackedFloat64Array)[index])
