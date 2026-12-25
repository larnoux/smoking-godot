# SPDX-License-Identifier: GPL-2.0-or-later
## A slot asleep for `quiet_after_ticks` is sent only every `QUIET_RECORD_EVERY`th snapshot; a
## client keeps the last record of a slot a snapshot omits, as it does for a lost one.
extends RefCounted

const QUIET_RECORD_EVERY: int = 10

var quiet_after_ticks: int
## id -> the tick the slot was first seen asleep.
var _asleep_since: Dictionary = {}
var _snapshots_built: int = 0


func _init(after_ticks: int) -> void:
	quiet_after_ticks = after_ticks


## Counts a snapshot; answers whether it carries every slot, quiet ones included.
func next_snapshot_in_full() -> bool:
	var in_full: bool = _snapshots_built % QUIET_RECORD_EVERY == 0
	_snapshots_built += 1
	return in_full


## A slot that is awake is forgotten here, so its next sleep starts the count again.
func is_quiet(id: String, asleep: bool, tick: int, in_full: bool) -> bool:
	if not asleep:
		if not _asleep_since.is_empty():
			_asleep_since.erase(id)
		return false
	if not _asleep_since.has(id):
		_asleep_since[id] = tick
	return not in_full and tick - int(_asleep_since[id]) >= quiet_after_ticks


func clear() -> void:
	_asleep_since.clear()
	_snapshots_built = 0
