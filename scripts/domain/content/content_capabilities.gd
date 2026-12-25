# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a map or asset needs from the process that loads it: `client` and/or `server`,
## sorted, without repeats, immutable once created.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

var _values: Array[String] = []


## A failure's path names the offending element ("/0", "/1", ...): anything but `client` or
## `server` is `out_of_range`, a non-string `wrong_type`.
static func create(values: Array) -> Dictionary:
	var checked := ContentAbi.capability_list(values, "", 0)
	if not checked["ok"]:
		return checked
	var made := new()
	for capability: String in checked["value"]:
		if not made._values.has(capability):
			made._values.append(capability)
	made._values.sort()
	return ContentAbi.ok(made)


static func from_dictionary(data: Dictionary) -> Dictionary:
	var shape := ContentAbi.check_object(data, "", ["capabilities"], [], "")
	if not shape["ok"]:
		return shape
	if typeof(data["capabilities"]) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/capabilities")
	var made := create(data["capabilities"])
	if not made["ok"]:
		return ContentAbi.fail(made["reason"], "/capabilities" + String(made["path"]))
	return made


func has(capability: String) -> bool:
	return _values.has(capability)


## `other` is an Array of strings or another capabilities object; anything else is not
## included.
func includes_all(other: Variant) -> bool:
	var needed: Array = []
	if typeof(other) == TYPE_ARRAY:
		needed = other
	elif typeof(other) == TYPE_OBJECT and other != null and other.has_method("values"):
		needed = other.values()
	else:
		return false
	for capability: Variant in needed:
		if typeof(capability) != TYPE_STRING or not _values.has(capability):
			return false
	return true


func is_empty() -> bool:
	return _values.is_empty()


func values() -> Array[String]:
	return _values.duplicate()
