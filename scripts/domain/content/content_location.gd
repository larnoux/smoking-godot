# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Where one logical asset lives inside one installed generation, or in a developer checkout.
## A validated name, not permission to open arbitrary paths: `file_path` is a normalized
## relative path under the generation's `files/` directory. Immutable once created.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

const FIELDS: Array[String] = ["logical_id", "kind", "generation_id", "file_path"]
const OPTIONAL_FIELDS: Array[String] = ["resource_path"]

var logical_id: String = ""
var kind: String = ""
var generation_id: String = ""
var file_path: String = ""
## Empty when the asset is read as bytes from `file_path` rather than loaded as a resource.
var resource_path: String = ""


static func from_dictionary(data: Dictionary) -> Dictionary:
	var shape := ContentAbi.check_object(data, "", FIELDS, OPTIONAL_FIELDS, "")
	if not shape["ok"]:
		return shape
	if typeof(data["logical_id"]) != TYPE_STRING:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/logical_id")
	if not ContentAbi.is_asset_id(data["logical_id"]):
		return ContentAbi.fail(ContentAbi.PATTERN_MISMATCH, "/logical_id")
	var kind_text := ContentAbi.text_field(data, "kind", "", ContentAbi.is_lower_id)
	if not kind_text["ok"]:
		return kind_text
	var generation := ContentAbi.hex_field(data, "generation_id", "")
	if not generation["ok"]:
		return generation
	if typeof(data["file_path"]) != TYPE_STRING:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/file_path")
	var path: String = data["file_path"]
	if not ContentAbi.is_rel_path(path) or not path.begins_with(ContentAbi.FILES_PREFIX) \
			or path.length() == ContentAbi.FILES_PREFIX.length():
		return ContentAbi.fail(ContentAbi.PATTERN_MISMATCH, "/file_path")
	var resource := ""
	if data.has("resource_path"):
		if typeof(data["resource_path"]) != TYPE_STRING:
			return ContentAbi.fail(ContentAbi.WRONG_TYPE, "/resource_path")
		resource = data["resource_path"]
		if not resource.is_empty() and (not resource.begins_with("res://")
				or resource.length() == "res://".length()):
			return ContentAbi.fail(ContentAbi.PATTERN_MISMATCH, "/resource_path")
	var made := new()
	made.logical_id = data["logical_id"]
	made.kind = kind_text["value"]
	made.generation_id = generation["value"]
	made.file_path = path
	made.resource_path = resource
	return ContentAbi.ok(made)


## A checkout location: no generation and no `file_path`. `from_dictionary` refuses one (it
## requires a generation id), so a stored record cannot pass itself off as one.
static func for_development(logical_id: String, kind: String, resource_path_text: String) -> Dictionary:
	if not ContentAbi.is_asset_id(logical_id):
		return ContentAbi.fail(ContentAbi.PATTERN_MISMATCH, "/logical_id")
	if not ContentAbi.is_lower_id(kind):
		return ContentAbi.fail(ContentAbi.PATTERN_MISMATCH, "/kind")
	var rest := resource_path_text.trim_prefix("res://")
	if not resource_path_text.begins_with("res://") or rest.is_empty() \
			or resource_path_text.contains("\\") or resource_path_text.contains("/../") \
			or resource_path_text.ends_with("/.."):
		return ContentAbi.fail(ContentAbi.PATTERN_MISMATCH, "/resource_path")
	var made := new()
	made.logical_id = logical_id
	made.kind = kind
	made.resource_path = resource_path_text
	return ContentAbi.ok(made)


func is_development() -> bool:
	return generation_id.is_empty()


func has_resource_path() -> bool:
	return not resource_path.is_empty()


func to_dictionary() -> Dictionary:
	return {
		"logical_id": logical_id,
		"kind": kind,
		"generation_id": generation_id,
		"file_path": file_path,
		"resource_path": resource_path,
	}
