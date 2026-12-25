# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Defines bindable actions, defaults and reserved keys for InputMap and Controls.
## Use the physical name from OS.get_keycode_string for key bindings. Mouse buttons
## and wheel directions have separate prefixes.

const PATH := "res://scripts/domain/input/data/controls.json"
const SCHEMA_VERSION := 1
## As the original's menu shows two keys a command.
const SLOTS := 2
const GROUPS: Array[Dictionary] = [
	{"id": "move", "label": "Move"},
	{"id": "look", "label": "Look"},
	{"id": "combat", "label": "Combat"},
	{"id": "weapons", "label": "Weapons"},
	{"id": "interface", "label": "Interface"},
]
## Groups of options only, shown after `GROUPS`; an option may name a group of either list.
const OPTION_GROUPS: Array[Dictionary] = [
	{"id": "mouse", "label": "Mouse"},
]
const MOUSE_NAMES: Array[String] = ["left", "right", "middle", "x1", "x2"]
const WHEEL_NAMES: Array[String] = ["up", "down", "left", "right"]
const OPTION_TYPES: Array[String] = ["bool", "float"]
## One `%d`, `%f` or `%.<digit>f` for the value; a literal percent sign is `%%`.
const FORMAT_PATTERN: String = "^(?:[^%]|%%)*%(?:\\.[0-9])?[df](?:[^%]|%%)*$"


## `ok` is true only when nothing was refused; a refused row is left out and named in
## `errors`, so a caller that must go on keeps the good rows. A float option's `zero_label`
## is what its readout says at 0 instead of the number ("" for none).
## `key_exists` is `func(key_name: String) -> bool`; without one every `key:` binding is refused.
static func parse(text: String, source: String, key_exists: Callable) -> Dictionary:
	var errors: Array[String] = []
	var actions: Array[Dictionary] = []
	var options: Array[Dictionary] = []
	var reserved: Array[Dictionary] = []
	var fixed: Array[Dictionary] = []
	var result: Dictionary = {"ok": false, "actions": actions, "options": options,
		"reserved": reserved, "fixed": fixed, "errors": errors}

	# An instance rather than `JSON.parse_string`, which pushes an engine error of its own.
	var json := JSON.new()
	if json.parse(text) != OK:
		errors.append("controls catalogue is not JSON: %s line %d: %s"
			% [source, json.get_error_line(), json.get_error_message()])
		return result
	if not (json.data is Dictionary):
		errors.append("controls catalogue is not a JSON object: " + source)
		return result
	var document: Dictionary = json.data as Dictionary
	var version: Variant = document.get("schema_version", null)
	if not _is_number(version) or int(version) != SCHEMA_VERSION:
		errors.append("unsupported controls catalogue schema in %s: expected %d, found %s"
			% [source, SCHEMA_VERSION, str(version)])
		return result
	for section: String in ["actions", "options", "reserved", "fixed"]:
		if not (document.get(section, null) is Array):
			errors.append("controls catalogue has no `%s` array: %s" % [section, source])
			return result

	# Reserved first: a default is checked against them.
	var reserved_bindings: Dictionary = {}
	var index := -1
	for raw: Variant in document["reserved"] as Array:
		index += 1
		var where := "%s reserved[%d]" % [source, index]
		if not (raw is Dictionary):
			errors.append(where + " is not an object")
			continue
		var row: Dictionary = raw as Dictionary
		var binding := str(row.get("binding", ""))
		var problem := binding_error(binding, key_exists)
		if not problem.is_empty():
			errors.append("%s: %s" % [where, problem])
			continue
		var reason := str(row.get("reason", ""))
		if reason.is_empty():
			errors.append("%s (`%s`) gives no reason" % [where, binding])
			continue
		if reserved_bindings.has(binding):
			errors.append("%s repeats the reserved binding `%s`" % [where, binding])
			continue
		reserved_bindings[binding] = reason
		reserved.append({"binding": binding, "reason": reason})

	var group_ids: Array[String] = []
	for group: Dictionary in GROUPS:
		group_ids.append(str(group["id"]))
	var action_ids: Dictionary = {}
	var default_owner: Dictionary = {}
	index = -1
	for raw: Variant in document["actions"] as Array:
		index += 1
		var where := "%s actions[%d]" % [source, index]
		var action := _action_from(raw, where, errors, group_ids, key_exists, reserved_bindings)
		if action.is_empty():
			continue
		var id := str(action["id"])
		if action_ids.has(id):
			errors.append("%s repeats the id `%s`" % [where, id])
			continue
		var clash := ""
		for binding: String in action["defaults"] as Array[String]:
			if default_owner.has(binding):
				clash = binding
				break
		if not clash.is_empty():
			errors.append("%s (`%s`) has the default `%s`, which is already `%s`'s"
				% [where, id, clash, str(default_owner[clash])])
			continue
		for binding: String in action["defaults"] as Array[String]:
			default_owner[binding] = id
		action_ids[id] = true
		actions.append(action)

	var option_group_ids: Array[String] = group_ids.duplicate()
	for group: Dictionary in OPTION_GROUPS:
		option_group_ids.append(str(group["id"]))
	var option_ids: Dictionary = {}
	index = -1
	for raw: Variant in document["options"] as Array:
		index += 1
		var where := "%s options[%d]" % [source, index]
		var option := _option_from(raw, where, errors, option_group_ids)
		if option.is_empty():
			continue
		if option_ids.has(option["id"]):
			errors.append("%s repeats the id `%s`" % [where, str(option["id"])])
			continue
		option_ids[option["id"]] = true
		options.append(option)

	index = -1
	for raw: Variant in document["fixed"] as Array:
		index += 1
		var where := "%s fixed[%d]" % [source, index]
		if not (raw is Dictionary):
			errors.append(where + " is not an object")
			continue
		var row: Dictionary = raw as Dictionary
		var keys := str(row.get("keys", ""))
		var label := str(row.get("label", ""))
		if keys.is_empty() or label.is_empty():
			errors.append(where + " needs both `keys` and `label`")
			continue
		fixed.append({"keys": keys, "label": label})

	result["ok"] = errors.is_empty() and not actions.is_empty()
	return result


## "" when well formed. "" is not a binding: an empty slot is the caller's business.
static func binding_error(binding: String, key_exists: Callable) -> String:
	var parts := split(binding)
	if parts.is_empty():
		return "`%s` is not a binding (key:<name>, mouse:<button> or wheel:<direction>)" % binding
	var kind: String = parts[0]
	var name: String = parts[1]
	match kind:
		"key":
			if name.is_empty() or name.contains("+"):
				return "`%s` does not name one key" % binding
			if not key_exists.is_valid() or not bool(key_exists.call(name)):
				return "`%s` is not a key the engine knows" % binding
			return ""
		"mouse":
			return "" if MOUSE_NAMES.has(name) else "`%s` is not a mouse button (%s)" % [binding, ", ".join(MOUSE_NAMES)]
		"wheel":
			return "" if WHEEL_NAMES.has(name) else "`%s` is not a wheel direction (%s)" % [binding, ", ".join(WHEEL_NAMES)]
	return "`%s` is not a binding (key:<name>, mouse:<button> or wheel:<direction>)" % binding


## `[kind, name]`, or [] with no kind before a colon.
static func split(binding: String) -> Array[String]:
	var colon := binding.find(":")
	if colon <= 0:
		return []
	var parts: Array[String] = [binding.substr(0, colon), binding.substr(colon + 1)]
	return parts


static func groups() -> Array[Dictionary]:
	var copy: Array[Dictionary] = []
	for group: Dictionary in GROUPS:
		copy.append(group.duplicate())
	return copy


static func option_groups() -> Array[Dictionary]:
	var copy: Array[Dictionary] = []
	for group: Dictionary in OPTION_GROUPS:
		copy.append(group.duplicate())
	return copy


static func format_option(option: Dictionary, value: float) -> String:
	var zero := str(option.get("zero_label", ""))
	if not zero.is_empty() and is_zero_approx(value):
		return zero
	return str(option["format"]) % value


static func _action_from(raw: Variant, where: String, errors: Array[String], group_ids: Array[String],
		key_exists: Callable, reserved_bindings: Dictionary) -> Dictionary:
	if not (raw is Dictionary):
		errors.append(where + " is not an object")
		return {}
	var row: Dictionary = raw as Dictionary
	var id := str(row.get("id", ""))
	if id.is_empty():
		errors.append(where + " has no id")
		return {}
	var label := str(row.get("label", ""))
	if label.is_empty():
		errors.append("%s (`%s`) has no label" % [where, id])
		return {}
	var group := str(row.get("group", ""))
	if not group_ids.has(group):
		errors.append("%s (`%s`) has unknown group `%s`" % [where, id, group])
		return {}
	if not (row.get("defaults", null) is Array):
		errors.append("%s (`%s`) has no `defaults` array" % [where, id])
		return {}
	var raw_defaults: Array = row["defaults"] as Array
	if raw_defaults.size() > SLOTS:
		errors.append("%s (`%s`) has %d defaults; an action holds at most %d"
			% [where, id, raw_defaults.size(), SLOTS])
		return {}
	var defaults: Array[String] = []
	for value: Variant in raw_defaults:
		if not (value is String):
			errors.append("%s (`%s`) has a default that is not a string" % [where, id])
			return {}
		var binding: String = value as String
		var problem := binding_error(binding, key_exists)
		if not problem.is_empty():
			errors.append("%s (`%s`): %s" % [where, id, problem])
			return {}
		if reserved_bindings.has(binding):
			errors.append("%s (`%s`) has the default `%s`, which is reserved: it %s"
				% [where, id, binding, str(reserved_bindings[binding])])
			return {}
		if defaults.has(binding):
			errors.append("%s (`%s`) has the default `%s` twice" % [where, id, binding])
			return {}
		defaults.append(binding)
	return {"id": id, "label": label, "group": group, "defaults": defaults}


static func _option_from(raw: Variant, where: String, errors: Array[String], group_ids: Array[String]) -> Dictionary:
	if not (raw is Dictionary):
		errors.append(where + " is not an object")
		return {}
	var row: Dictionary = raw as Dictionary
	var id := str(row.get("id", ""))
	if id.is_empty():
		errors.append(where + " has no id")
		return {}
	var label := str(row.get("label", ""))
	if label.is_empty():
		errors.append("%s (`%s`) has no label" % [where, id])
		return {}
	var type := str(row.get("type", ""))
	if not OPTION_TYPES.has(type):
		errors.append("%s (`%s`) has unknown type `%s`" % [where, id, type])
		return {}
	var group := str(row.get("group", ""))
	if not group_ids.has(group):
		errors.append("%s (`%s`) has unknown group `%s`" % [where, id, group])
		return {}
	var default_value: Variant = row.get("default", null)
	if type == "bool":
		if not (default_value is bool):
			errors.append("%s (`%s`) has a default that is not a bool" % [where, id])
			return {}
		return {"id": id, "type": type, "group": group, "default": default_value, "label": label}
	var low: Variant = row.get("minimum", null)
	var high: Variant = row.get("maximum", null)
	if not _finite(low) or not _finite(high) or float(low) > float(high):
		errors.append("%s (`%s`) needs a finite minimum no greater than its maximum" % [where, id])
		return {}
	if not _finite(default_value) or float(default_value) < float(low) or float(default_value) > float(high):
		errors.append("%s (`%s`) has a default outside its range" % [where, id])
		return {}
	var step: Variant = row.get("step", null)
	if not _finite(step) or float(step) <= 0.0 or float(step) > float(high) - float(low):
		errors.append("%s (`%s`) needs a step above 0 and no wider than its range" % [where, id])
		return {}
	var format: Variant = row.get("format", null)
	var pattern := RegEx.create_from_string(FORMAT_PATTERN)
	if not (format is String) or pattern.search(format as String) == null:
		errors.append("%s (`%s`) needs a readout format with one %%d or %%f for the value" % [where, id])
		return {}
	var zero: Variant = row.get("zero_label", "")
	if not (zero is String) or (not (zero as String).is_empty() and (float(low) > 0.0 or float(high) < 0.0)):
		errors.append("%s (`%s`) has a zero_label that is not text, or a range without 0" % [where, id])
		return {}
	return {"id": id, "type": type, "group": group, "default": float(default_value), "label": label,
		"minimum": float(low), "maximum": float(high), "step": float(step), "format": format as String,
		"zero_label": zero as String}


static func _is_number(value: Variant) -> bool:
	# `is bool` first: a bool answers to `is int`.
	return not (value is bool) and (value is int or value is float)


static func _finite(value: Variant) -> bool:
	return _is_number(value) and is_finite(float(value))
