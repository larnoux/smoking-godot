# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Keeps the settings store's choices in a file between runs: those the declarations give the
## player ("user" scope), except the ones another file already keeps. A value at its declared
## default is left out, so a new default reaches everyone who chose nothing else.

const SettingsStore = preload("res://scripts/gameplay/settings/settings_store.gd")

const CONFIG_PATH := "user://settings.cfg"
const SECTION := "settings"
const SCOPE := "user"
## `graphics_settings.gd` and `join_memory.gd` keep these.
const KEPT_ELSEWHERE: Array[String] = ["graphics.", "network.join_address"]

var _store: SettingsStore
var _path: String
var _save_waits := false
var _save_failed := false
var _decided: Array[String]
## What the file holds for the ids in `_decided`: written back as it was.
var _set_aside: Dictionary = {}


## Puts the kept values in the store, which refuses any that no longer fit, then follows it.
## The run settles the ids in `decided`: those are neither read nor kept until the player changes them.
func _init(store: SettingsStore, path: String = CONFIG_PATH, decided: Array[String] = []) -> void:
	_store = store
	_path = path
	_decided = decided.duplicate()
	var file := ConfigFile.new()
	if FileAccess.file_exists(path) and file.load(path) == OK and file.has_section(SECTION):
		for id: String in file.get_section_keys(SECTION):
			if not keeps(id):
				continue
			var held: Variant = file.get_value(SECTION, id)
			if not _decided.has(id):
				_store.set_value(id, held)
			elif not is_same(held, _store.entry(id).default_value):
				_set_aside[id] = held
	_store.changed.connect(_on_changed)


func keeps(id: String) -> bool:
	return _store.has(id) and _store.entry(id).scope == SCOPE \
		and not KEPT_ELSEWHERE.any(func(prefix: String) -> bool: return id.begins_with(prefix))


func save() -> Error:
	_save_waits = false
	var file := ConfigFile.new()
	var values := _store.values()
	for id: String in values:
		if _set_aside.has(id):
			file.set_value(SECTION, id, _set_aside[id])
		elif keeps(id) and not _decided.has(id) and values[id] != _store.entry(id).default_value:
			file.set_value(SECTION, id, values[id])
	var error := file.save(_path)
	if error != OK and not _save_failed:
		push_warning("Could not save the settings in %s: %s" % [_path, error_string(error)])
	_save_failed = error != OK
	return error


## One write for all that changes in a frame.
func _on_changed(id: String, _value: Variant) -> void:
	if not keeps(id):
		return
	_decided.erase(id)
	_set_aside.erase(id)
	if not _save_waits:
		_save_waits = true
		save.call_deferred()
