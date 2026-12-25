# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Stores declared settings and signals changes. Validate on every write so readers
## can trust the stored value without checking its bounds again.

const SettingsRegistry = preload("res://scripts/domain/settings/settings_registry.gd")

## The renderer listens, which is how a `visible_when` row appears the moment its
## condition becomes true.
signal changed(id: String, value: Variant)

var _by_id: Dictionary = {}
var _values: Dictionary = {}
## Refused or replaced since the last load, in the registry's wording.
var rejected: Array[String] = []


## `settings_by_id` is `settings_registry.parse()`'s `by_id`.
func configure(settings_by_id: Dictionary) -> void:
	_by_id = settings_by_id
	_values = SettingsRegistry.defaults(settings_by_id)
	rejected.clear()


## Anything unusable is replaced by its default and named in `rejected`; a missing key is
## not an error. Emits no signal: a bulk loader re-reads instead.
func load_values(raw: Dictionary) -> void:
	var read := SettingsRegistry.read_values(_by_id, raw)
	_values = read["values"]
	rejected = read["rejected"]


func value(id: String) -> Variant:
	return _values.get(id, null)


func has(id: String) -> bool:
	return _by_id.has(id)


func entry(id: String) -> SettingsRegistry.Entry:
	return _by_id.get(id, null)


## A copy: the store stays the only writer.
func values() -> Dictionary:
	return _values.duplicate()


## "" when stored, else the registry's error token; an unknown id is refused. A control
## writes its own value back every frame, which must not re-render every row.
func set_value(id: String, candidate: Variant) -> String:
	if not _by_id.has(id):
		return "unknown_setting_" + id
	var declared: SettingsRegistry.Entry = _by_id[id]
	var problem := declared.value_error(candidate)
	if not problem.is_empty():
		return problem
	var held: Variant = declared.coerce(candidate)
	if _values.has(id) and _values[id] == held:
		return ""
	_values[id] = held
	changed.emit(id, held)
	return ""


## For a slider dragged past a bound: the nearest usable value, not the default.
func clamp_into(id: String, candidate: Variant) -> String:
	if not _by_id.has(id):
		return "unknown_setting_" + id
	return set_value(id, (_by_id[id] as SettingsRegistry.Entry).clamp_value(candidate))


func reset_to_defaults() -> void:
	for id: Variant in _by_id:
		set_value(str(id), (_by_id[id] as SettingsRegistry.Entry).default_value)
