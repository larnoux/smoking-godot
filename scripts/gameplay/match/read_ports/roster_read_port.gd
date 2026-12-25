# SPDX-License-Identifier: GPL-2.0-or-later
## The read model's `roster_read` port (contract in `match_read_model.gd`). The array is held
## by reference, so an in-place change is seen at once; an owner that replaces it must call
## [method bind_ids] right after, or this port answers for the roster that was.
extends RefCounted

var _ids: Array[String] = []


func _init(ids: Array[String]) -> void:
	_ids = ids


func bind_ids(ids: Array[String]) -> void:
	_ids = ids


## In slot order; a copy the caller may keep.
func ids() -> Array[String]:
	return _ids.duplicate()


func slot_of(id: String) -> int:
	return _ids.find(id)
