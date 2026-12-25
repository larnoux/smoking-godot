# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The map packages the web page holds (`window.smoking.maps`). Only for a run inside a page.

const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

## The page calls these later, so they must outlive the call that hands them over.
var _done: JavaScriptObject
var _heard: JavaScriptObject


func offered() -> PackedStringArray:
	return str(JavaScriptBridge.eval("(%s.maps?.offered ?? []).join(',')" % BrowserPage.API, true)).split(",", false)


## `done` gets "" or what to tell the player; `progress` gets the megabytes received and wanted.
func begin(map_id: String, done: Callable, progress: Callable) -> void:
	_done = JavaScriptBridge.create_callback(func(given: Array) -> void: done.call(str(given[0])))
	_heard = JavaScriptBridge.create_callback(func(given: Array) -> void: progress.call(float(given[0]), float(given[1])))
	JavaScriptBridge.get_interface("smoking").maps.fetch(map_id, _done, _heard)


## A map played before is mounted again from a new file, so the new entries must replace the old.
func mount(map_id: String) -> bool:
	return ProjectSettings.load_resource_pack(_file(map_id), true)


## The file is held in memory, and a map that is no longer mounted is not read again.
func forget(map_id: String) -> void:
	DirAccess.remove_absolute(_file(map_id))


func _file(map_id: String) -> String:
	return OS.get_executable_path().get_base_dir().path_join("maps/%s.pck" % map_id)
