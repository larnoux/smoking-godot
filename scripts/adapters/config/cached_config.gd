# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Caches the same object for all readers, including defaults. Reload on drop, a path
## change or a changed positive modification time. A missing or packed file reports zero,
## so deleting a file leaves the cached value live.

## `func(path: String) -> Variant`.
var _read: Callable
var _loaded: bool = false
var _value: Variant = null
var _path: String = ""
var _stamp: int = -1


func _init(read: Callable) -> void:
	_read = read


func value(path: String) -> Variant:
	var stamp := int(FileAccess.get_modified_time(path))
	if not _loaded or path != _path or (stamp > 0 and stamp != _stamp):
		_value = _read.call(path)
		_loaded = true
		_path = path
		_stamp = stamp
	return _value


## Reads nothing; null before the first read and after `drop`.
func peek() -> Variant:
	return _value


func drop() -> void:
	_loaded = false
	_value = null
	_path = ""
	_stamp = -1
