# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What the content setup flow reads out of a chosen path, an importer event or report, and a
## run id, from its arguments alone: the flow keeps the visit's state.


## A drive root keeps its slash.
static func clean_path(path: String) -> String:
	var cleaned := path.strip_edges().replace("\\", "/")
	while cleaned.length() > 1 and cleaned.ends_with("/") and not cleaned.ends_with(":/"):
		cleaned = cleaned.substr(0, cleaned.length() - 1)
	return cleaned


## -1 for anything but a whole number >= 0.
static func whole_number(value: Variant) -> int:
	if typeof(value) == TYPE_INT:
		return maxi(-1, int(value))
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		if is_finite(number) and number >= 0.0 and number == floorf(number) \
				and number < 9007199254740992.0:
			return int(number)
	return -1


## `RUN_ID` of `tools/content_importer/coordinator/store.py`.
static func valid_run_id(token: String) -> bool:
	if token.is_empty() or token.length() > 64:
		return false
	for position in token.length():
		var code := token.unicode_at(position)
		var letter := (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
		var digit := code >= 48 and code <= 57
		if not (letter or digit or (position > 0 and (code == 95 or code == 45))):
			return false
	return true


static func new_unit(row: Dictionary) -> Dictionary:
	return {"kind": text_field(row, "kind"), "map": text_field(row, "map"),
		"weight": maxf(non_negative(row.get("weight")), 0.0), "state": ""}


static func text_field(row: Dictionary, key: String) -> String:
	return String(row[key]) if typeof(row.get(key)) == TYPE_STRING else ""


## -1.0 for anything but a finite number >= 0, null included.
static func non_negative(value: Variant) -> float:
	if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
		return -1.0
	var number := float(value)
	if not is_finite(number) or number < 0.0:
		return -1.0
	return number


## `{}` when `plan.nodes` holds nothing that can be read.
static func summarise_plan(report: Dictionary) -> Dictionary:
	var section: Variant = report.get("plan")
	if not section is Dictionary:
		return {}
	var nodes: Variant = (section as Dictionary).get("nodes")
	if not nodes is Array:
		return {}
	var build := 0
	var reuse := 0
	var other := 0
	var build_modules: Array[String] = []
	var reuse_modules: Array[String] = []
	var build_reasons := {}
	for node: Variant in nodes:
		if not node is Dictionary or typeof((node as Dictionary).get("action")) != TYPE_STRING:
			return {}
		var item: Dictionary = node
		var action := String(item["action"])
		var module := String(item.get("ref", "")).get_slice("/", 0)
		if action == "build":
			build += 1
			if not module.is_empty() and not build_modules.has(module):
				build_modules.append(module)
			var why := String(item.get("reason", ""))
			build_reasons[why] = int(build_reasons.get(why, 0)) + 1
		elif action == "reuse":
			reuse += 1
			if not module.is_empty() and not reuse_modules.has(module):
				reuse_modules.append(module)
		else:
			other += 1
	return {"nodes": (nodes as Array).size(), "build": build, "reuse": reuse, "other": other,
		"nothing_to_build": build == 0, "build_modules": build_modules,
		"reuse_modules": reuse_modules, "build_reasons": build_reasons}
