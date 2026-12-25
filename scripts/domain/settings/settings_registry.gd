# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The one list of player settings: identity, type, default and bounds. Declaration only:
## no file access and no current values.

const PATH := "res://scripts/domain/settings/data/settings.json"
const SCHEMA_VERSION := 1

## A `bind` is a key name as `OS.find_keycode_from_string` spells it, checked by a validator
## the adapter hands to `parse`.
const TYPES: Array[String] = ["bool", "int", "float", "enum", "string", "bind"]
## `user` is saved when the player changes it; `session` is seeded from a config file and
## dropped on quit.
const SCOPES: Array[String] = ["user", "session"]
const BOUNDED_TYPES: Array[String] = ["int", "float"]


## The loader refuses a partial row rather than inventing a bound.
class Entry:
	extends RefCounted
	## Manifests and consumers name it: never rename one without migrating them.
	var id: String = ""
	var type: String = ""
	var default_value: Variant = null
	var label: String = ""
	var help: String = ""
	## For compact controls; full help stays available.
	var short_help: String = ""
	var scope: String = "session"
	## `int`/`float` only.
	var minimum: float = 0.0
	var maximum: float = 0.0
	## The increment a slider and a keyboard nudge must agree on; 0.0 lets the presentation choose.
	var step: float = 0.0
	## `enum` only: `[{"value", "label"}, ...]`, in the order of the original's
	## `cvarStrList` / `cvarFloatList`.
	var options: Array[Dictionary] = []
	## `enum` only: the `options_from` list name, or "" for options listed in place.
	var options_from: String = ""
	## `bind` only. Without one, every non-empty bind is refused, so a forgotten validator
	## fails loudly.
	var key_validator: Callable = Callable()

	func option_values() -> Array:
		var values: Array = []
		for option: Dictionary in options:
			values.append(option["value"])
		return values

	## "" when `value` is usable as-is, else a stable `invalid_*` or `out_of_range_*` token.
	func value_error(value: Variant) -> String:
		match type:
			"bool":
				return "" if value is bool else "invalid_" + id
			"int":
				if not _is_number(value) or not is_finite(float(value)):
					return "invalid_" + id
				# A float that is not whole is a different value, not this one.
				if float(value) != floorf(float(value)):
					return "invalid_" + id
				return "" if _within(float(value)) else "out_of_range_" + id
			"float":
				if not _is_number(value) or not is_finite(float(value)):
					return "invalid_" + id
				return "" if _within(float(value)) else "out_of_range_" + id
			"enum":
				return "" if option_index(value) >= 0 else "invalid_" + id
			"string":
				return "" if value is String else "invalid_" + id
			"bind":
				if not (value is String):
					return "invalid_" + id
				# An empty bind is a deliberate "nothing bound", not a typo.
				if (value as String).is_empty():
					return ""
				if not key_validator.is_valid():
					return "invalid_" + id
				return "" if bool(key_validator.call(value as String)) else "invalid_" + id
		return "unknown_type_" + id

	## -1 for none. Numbers compare numerically, not as `Array.has` does: JSON parses an
	## enum's numbers as floats, and an `int` 3 would miss the 3.0 and fall to the default.
	func option_index(value: Variant) -> int:
		var values := option_values()
		for index: int in values.size():
			var declared: Variant = values[index]
			if _is_number(declared):
				# Only the two number types are one: "3" is not 3, and `true` is not option 1.
				if _is_number(value) and is_equal_approx(float(declared), float(value)):
					return index
			elif typeof(declared) == typeof(value) and declared == value:
				# Compared only within a type: GDScript raises on `float == String`.
				return index
		return -1

	## The declared default when `value` is unusable; `value_error` says why.
	func coerce(value: Variant) -> Variant:
		if not value_error(value).is_empty():
			return default_value
		if type == "int":
			return int(value)
		if type == "float":
			return float(value)
		if type == "enum":
			# The declared option, so two spellings of one choice cannot both be stored.
			return option_values()[option_index(value)]
		return value

	## A non-finite number has no nearest bound, so it becomes the default.
	func clamp_value(value: Variant) -> Variant:
		if not BOUNDED_TYPES.has(type):
			return coerce(value)
		if not _is_number(value) or not is_finite(float(value)):
			return default_value
		var held := clampf(float(value), minimum, maximum)
		return int(round(held)) if type == "int" else held

	func _within(value: float) -> bool:
		return value >= minimum and value <= maximum

	func _is_number(value: Variant) -> bool:
		# `is bool` is checked first: in GDScript a bool answers to `is int`.
		return not (value is bool) and (value is int or value is float)


## `{"ok", "entries", "by_id", "errors"}`; `ok` is false only when no row was usable.
## `key_validator` is `func(key_name: String) -> bool`. `option_sources` is
## `{name: [{"value", "label"}, ...]}` for an enum's `"options_from": name`.
static func parse(text: String, source: String = PATH, key_validator: Callable = Callable(),
		option_sources: Dictionary = {}) -> Dictionary:
	var errors: Array[String] = []
	var entries: Array[Entry] = []
	var by_id: Dictionary = {}
	var result: Dictionary = {"ok": false, "entries": entries, "by_id": by_id, "errors": errors}

	# Not `JSON.parse_string`, which pushes an engine error of its own on malformed input.
	var json := JSON.new()
	if json.parse(text) != OK:
		errors.append("settings registry is not JSON: %s line %d: %s"
			% [source, json.get_error_line(), json.get_error_message()])
		return result
	if not (json.data is Dictionary):
		errors.append("settings registry is not a JSON object: " + source)
		return result
	var document: Dictionary = json.data as Dictionary
	if document.get("schema_version", null) != SCHEMA_VERSION:
		errors.append("unsupported settings registry schema in %s: expected %d, found %s"
			% [source, SCHEMA_VERSION, str(document.get("schema_version", "nothing"))])
		return result
	if not (document.get("settings", null) is Array):
		errors.append("settings registry has no `settings` array: " + source)
		return result

	var index := -1
	for raw: Variant in document["settings"] as Array:
		index += 1
		var where := "%s settings[%d]" % [source, index]
		if not (raw is Dictionary):
			errors.append(where + " is not an object")
			continue
		var entry := _entry_from(raw as Dictionary, where, errors, key_validator, option_sources)
		if entry == null:
			continue
		if by_id.has(entry.id):
			errors.append("%s repeats the id `%s`" % [where, entry.id])
			continue
		entries.append(entry)
		by_id[entry.id] = entry

	result["ok"] = not entries.is_empty()
	return result


## `{"values": {id: Variant}, "rejected": Array[String]}`: every declared setting, the unusable
## at their defaults. Unknown keys are rejected too: a typo must not look like a dead setting.
static func read_values(by_id: Dictionary, raw: Dictionary) -> Dictionary:
	var values: Dictionary = {}
	var rejected: Array[String] = []
	for id: Variant in by_id:
		var entry: Entry = by_id[id]
		if not raw.has(id):
			values[id] = entry.default_value
			continue
		var supplied: Variant = raw[id]
		var problem := entry.value_error(supplied)
		if problem.is_empty():
			values[id] = entry.coerce(supplied)
			continue
		rejected.append("%s: %s, using %s" % [str(id), problem, str(entry.default_value)])
		values[id] = entry.default_value
	for id: Variant in raw:
		if not by_id.has(id):
			rejected.append("unknown setting `%s`" % str(id))
	return {"values": values, "rejected": rejected}


static func defaults(by_id: Dictionary) -> Dictionary:
	var values: Dictionary = {}
	for id: Variant in by_id:
		values[id] = (by_id[id] as Entry).default_value
	return values


static func _entry_from(raw: Dictionary, where: String, errors: Array[String], key_validator: Callable,
		option_sources: Dictionary) -> Entry:
	var entry := Entry.new()
	entry.key_validator = key_validator
	entry.id = str(raw.get("id", ""))
	if entry.id.is_empty():
		errors.append(where + " has no id")
		return null
	entry.type = str(raw.get("type", ""))
	if not TYPES.has(entry.type):
		errors.append("%s (`%s`) has unknown type `%s`" % [where, entry.id, entry.type])
		return null
	entry.label = str(raw.get("label", ""))
	if entry.label.is_empty():
		errors.append("%s (`%s`) has no label" % [where, entry.id])
		return null
	entry.help = str(raw.get("help", ""))
	if not raw.get("short_help", "") is String:
		errors.append("%s has non-text short_help" % where)
		return null
	entry.short_help = raw.get("short_help", "")
	entry.scope = str(raw.get("scope", "session"))
	if not SCOPES.has(entry.scope):
		errors.append("%s (`%s`) has unknown scope `%s`" % [where, entry.id, entry.scope])
		return null

	if entry.type == "enum":
		if not _read_options(raw, entry, where, errors, option_sources):
			return null
	if BOUNDED_TYPES.has(entry.type):
		if not _read_bounds(raw, entry, where, errors):
			return null

	if not raw.has("default"):
		errors.append("%s (`%s`) has no default" % [where, entry.id])
		return null
	# A declaration cannot state a default its own bounds or options reject.
	var supplied: Variant = raw["default"]
	var problem := entry.value_error(supplied)
	if not problem.is_empty():
		errors.append("%s (`%s`) default is rejected by its own declaration: %s"
			% [where, entry.id, problem])
		return null
	entry.default_value = entry.coerce(supplied)
	return entry


static func _read_options(raw: Dictionary, entry: Entry, where: String, errors: Array[String],
		option_sources: Dictionary) -> bool:
	var declared: Variant = raw.get("options", null)
	if raw.has("options_from"):
		entry.options_from = str(raw["options_from"])
		if raw.has("options"):
			errors.append("%s (`%s`) lists its options and takes them from `%s` too"
				% [where, entry.id, entry.options_from])
			return false
		if not option_sources.has(entry.options_from):
			errors.append("%s (`%s`) takes its options from `%s`, which nobody supplied"
				% [where, entry.id, entry.options_from])
			return false
		declared = option_sources[entry.options_from]
	if not (declared is Array) or (declared as Array).is_empty():
		errors.append("%s (`%s`) is an enum with no options" % [where, entry.id])
		return false
	var seen: Array = []
	var options: Array[Dictionary] = []
	for option: Variant in declared as Array:
		if not (option is Dictionary) or not (option as Dictionary).has("value"):
			errors.append("%s (`%s`) has an option without a value" % [where, entry.id])
			return false
		var record: Dictionary = option as Dictionary
		if seen.has(record["value"]):
			errors.append("%s (`%s`) repeats the option value `%s`"
				% [where, entry.id, str(record["value"])])
			return false
		seen.append(record["value"])
		options.append({"value": record["value"], "label": str(record.get("label", record["value"]))})
	entry.options = options
	return true


static func _read_bounds(raw: Dictionary, entry: Entry, where: String, errors: Array[String]) -> bool:
	if not raw.has("minimum") or not raw.has("maximum"):
		errors.append("%s (`%s`) is %s without bounds" % [where, entry.id, entry.type])
		return false
	var low: Variant = raw["minimum"]
	var high: Variant = raw["maximum"]
	if not _finite_number(low) or not _finite_number(high):
		errors.append("%s (`%s`) has non-numeric bounds" % [where, entry.id])
		return false
	entry.minimum = float(low)
	entry.maximum = float(high)
	if entry.minimum > entry.maximum:
		errors.append("%s (`%s`) has minimum above maximum" % [where, entry.id])
		return false
	if raw.has("step"):
		if not _finite_number(raw["step"]) or float(raw["step"]) < 0.0:
			errors.append("%s (`%s`) has an unusable step" % [where, entry.id])
			return false
		entry.step = float(raw["step"])
	return true


static func _finite_number(value: Variant) -> bool:
	if value is bool or not (value is int or value is float):
		return false
	return is_finite(float(value))
