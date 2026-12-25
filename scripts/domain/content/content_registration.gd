# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Match Python records.validate error order, depth first in schema order before semantics.
## The store checks the registration hash. This reader cannot verify generation_id,
## Unicode NFC or the distinction between JSON spellings 1 and 1.0.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

const FIELDS: Array[String] = [
	"schema", "generation_id", "content_abi", "native_format", "source", "profile",
	"capabilities", "builds", "files", "assets", "unavailable",
]
const NATIVE_FORMAT_FIELDS: Array[String] = ["version", "hash", "physics", "platform", "arch"]
const SOURCE_FIELDS: Array[String] = ["profile_id", "profile_version", "source_digest"]
const BUILD_FIELDS: Array[String] = ["module_id", "node_id", "build_key"]
const FILE_FIELDS: Array[String] = ["path", "kind", "size", "sha256"]
const ASSET_FIELDS: Array[String] = ["id", "kind", "capabilities", "outputs", "depends_on"]
const UNAVAILABLE_FIELDS: Array[String] = ["id", "reason"]


## Anything but a Dictionary is `wrong_type` at the document.
static func from_variant(data: Variant) -> Dictionary:
	if typeof(data) != TYPE_DICTIONARY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "")
	return from_dictionary(data)


static func from_dictionary(data: Dictionary) -> Dictionary:
	var shape := ContentAbi.check_object(data, ContentAbi.REGISTRATION_SCHEMA, FIELDS, [], "")
	if not shape["ok"]:
		return shape

	var generation_id := ContentAbi.hex_field(data, "generation_id", "")
	if not generation_id["ok"]:
		return generation_id
	var abi := ContentAbi.int_field(data, "content_abi", "", 1, ContentAbi.MAX_INT)
	if not abi["ok"]:
		return abi
	var native_format := _native_format(data["native_format"], "/native_format")
	if not native_format["ok"]:
		return native_format
	var source := _source(data["source"], "/source")
	if not source["ok"]:
		return source
	var profile := ContentAbi.text_field(data, "profile", "")
	if not profile["ok"]:
		return profile
	if not ContentAbi.CAPABILITIES.has(profile["value"]):
		return ContentAbi.fail(ContentAbi.OUT_OF_RANGE, "/profile")
	var capabilities := ContentAbi.capability_list(data["capabilities"], "/capabilities", 1)
	if not capabilities["ok"]:
		return capabilities
	var builds := _object_list(data["builds"], "/builds", BUILD_FIELDS, _build)
	if not builds["ok"]:
		return builds
	var files := _object_list(data["files"], "/files", FILE_FIELDS, _file)
	if not files["ok"]:
		return files
	var assets := _object_list(data["assets"], "/assets", ASSET_FIELDS, _asset)
	if not assets["ok"]:
		return assets
	var unavailable := _object_list(data["unavailable"], "/unavailable", UNAVAILABLE_FIELDS,
		_unavailable_entry)
	if not unavailable["ok"]:
		return unavailable

	var ordered := _semantic(capabilities["value"], builds["value"], files["value"],
		assets["value"], unavailable["value"])
	if not ordered["ok"]:
		return ordered

	return ContentAbi.ok({
		"schema": ContentAbi.REGISTRATION_SCHEMA,
		"generation_id": generation_id["value"],
		"content_abi": abi["value"],
		"native_format": native_format["value"],
		"source": source["value"],
		"profile": profile["value"],
		"capabilities": capabilities["value"],
		"builds": builds["value"],
		"files": files["value"],
		"assets": assets["value"],
		"unavailable": unavailable["value"],
	})


## Null when no build produced engine-native files.
static func _native_format(value: Variant, path: String) -> Dictionary:
	if typeof(value) == TYPE_NIL:
		return ContentAbi.ok(null)
	if typeof(value) != TYPE_DICTIONARY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, path)
	var data: Dictionary = value
	var shape := ContentAbi.check_object(data, "", NATIVE_FORMAT_FIELDS, [], path)
	if not shape["ok"]:
		return shape
	var out := {}
	for key in NATIVE_FORMAT_FIELDS:
		var text := ContentAbi.text_field(data, key, path)
		if not text["ok"]:
			return text
		out[key] = text["value"]
	return ContentAbi.ok(out)


static func _source(value: Variant, path: String) -> Dictionary:
	if typeof(value) != TYPE_DICTIONARY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, path)
	var data: Dictionary = value
	var shape := ContentAbi.check_object(data, "", SOURCE_FIELDS, [], path)
	if not shape["ok"]:
		return shape
	var profile_id := ContentAbi.text_field(data, "profile_id", path, ContentAbi.is_lower_id)
	if not profile_id["ok"]:
		return profile_id
	var version := ContentAbi.int_field(data, "profile_version", path, 1, ContentAbi.MAX_INT)
	if not version["ok"]:
		return version
	var digest := ContentAbi.hex_field(data, "source_digest", path)
	if not digest["ok"]:
		return digest
	return ContentAbi.ok({
		"profile_id": profile_id["value"],
		"profile_version": version["value"],
		"source_digest": digest["value"],
	})


## `item` takes `(data: Dictionary, path: String)`. Order is not checked here.
static func _object_list(value: Variant, path: String, fields: Array[String],
		item: Callable) -> Dictionary:
	if typeof(value) != TYPE_ARRAY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, path)
	var items: Array = value
	var out: Array[Dictionary] = []
	for i in items.size():
		var at := ContentAbi.join(path, i)
		if typeof(items[i]) != TYPE_DICTIONARY:
			return ContentAbi.fail(ContentAbi.WRONG_TYPE, at)
		var data: Dictionary = items[i]
		var shape := ContentAbi.check_object(data, "", fields, [], at)
		if not shape["ok"]:
			return shape
		var checked: Dictionary = item.call(data, at)
		if not checked["ok"]:
			return checked
		out.append(checked["value"])
	return ContentAbi.ok(out)


static func _build(data: Dictionary, path: String) -> Dictionary:
	var module_id := ContentAbi.text_field(data, "module_id", path, ContentAbi.is_module_id)
	if not module_id["ok"]:
		return module_id
	var node_id := ContentAbi.text_field(data, "node_id", path, ContentAbi.is_module_id)
	if not node_id["ok"]:
		return node_id
	var build_key := ContentAbi.hex_field(data, "build_key", path)
	if not build_key["ok"]:
		return build_key
	return ContentAbi.ok({
		"module_id": module_id["value"],
		"node_id": node_id["value"],
		"build_key": build_key["value"],
	})


static func _file(data: Dictionary, path: String) -> Dictionary:
	var file_path := ContentAbi.text_field(data, "path", path, _is_installed_path)
	if not file_path["ok"]:
		return file_path
	var kind := ContentAbi.text_field(data, "kind", path, ContentAbi.is_lower_id)
	if not kind["ok"]:
		return kind
	var size := ContentAbi.int_field(data, "size", path, 0, ContentAbi.MAX_INT)
	if not size["ok"]:
		return size
	var sha256 := ContentAbi.hex_field(data, "sha256", path)
	if not sha256["ok"]:
		return sha256
	return ContentAbi.ok({
		"path": file_path["value"],
		"kind": kind["value"],
		"size": size["value"],
		"sha256": sha256["value"],
	})


## `files/` is the only place a generation keeps payload.
static func _is_installed_path(value: Variant) -> bool:
	if not ContentAbi.is_rel_path(value):
		return false
	var text: String = value
	return text.begins_with(ContentAbi.FILES_PREFIX) and text.length() > ContentAbi.FILES_PREFIX.length()


static func _asset(data: Dictionary, path: String) -> Dictionary:
	var id := ContentAbi.text_field(data, "id", path, ContentAbi.is_asset_id)
	if not id["ok"]:
		return id
	var kind := ContentAbi.text_field(data, "kind", path, ContentAbi.is_lower_id)
	if not kind["ok"]:
		return kind
	var capabilities := ContentAbi.capability_list(data["capabilities"],
		ContentAbi.join(path, "capabilities"), 1)
	if not capabilities["ok"]:
		return capabilities
	var outputs := ContentAbi.string_array(data["outputs"], ContentAbi.join(path, "outputs"),
		ContentAbi.is_rel_path)
	if not outputs["ok"]:
		return outputs
	var depends_on := ContentAbi.string_array(data["depends_on"],
		ContentAbi.join(path, "depends_on"), ContentAbi.is_asset_id)
	if not depends_on["ok"]:
		return depends_on
	return ContentAbi.ok({
		"id": id["value"],
		"kind": kind["value"],
		"capabilities": capabilities["value"],
		"outputs": outputs["value"],
		"depends_on": depends_on["value"],
	})


static func _unavailable_entry(data: Dictionary, path: String) -> Dictionary:
	var id := ContentAbi.text_field(data, "id", path, ContentAbi.is_asset_id)
	if not id["ok"]:
		return id
	var reason := ContentAbi.text_field(data, "reason", path, ContentAbi.is_lower_id)
	if not reason["ok"]:
		return reason
	return ContentAbi.ok({"id": id["value"], "reason": reason["value"]})


## In the Python order: the five orderings, an unavailable id that is also provided, per
## asset its capability order and outputs, then every `depends_on`.
static func _semantic(capabilities: Array[String], builds: Array[Dictionary],
		files: Array[Dictionary], assets: Array[Dictionary],
		unavailable: Array[Dictionary]) -> Dictionary:
	var ordering := ContentAbi.check_ascending(capabilities, _same, "/capabilities")
	if not ordering["ok"]:
		return ordering
	ordering = ContentAbi.check_ascending(builds, _build_order, "/builds")
	if not ordering["ok"]:
		return ordering
	ordering = ContentAbi.check_ascending(files, _file_order, "/files")
	if not ordering["ok"]:
		return ordering
	ordering = ContentAbi.check_ascending(assets, _asset_order, "/assets")
	if not ordering["ok"]:
		return ordering
	ordering = ContentAbi.check_ascending(unavailable, _asset_order, "/unavailable")
	if not ordering["ok"]:
		return ordering

	var provided := {}
	for asset in assets:
		provided[asset["id"]] = true
	for i in unavailable.size():
		if provided.has(unavailable[i]["id"]):
			return ContentAbi.fail(ContentAbi.DUPLICATE_ENTRY, ContentAbi.join("/unavailable", i))

	var listed := {}
	for file in files:
		listed[file["path"]] = true
	for i in assets.size():
		var base := ContentAbi.join("/assets", i)
		ordering = ContentAbi.check_ascending(assets[i]["capabilities"], _same,
			ContentAbi.join(base, "capabilities"))
		if not ordering["ok"]:
			return ordering
		var outputs: Array = assets[i]["outputs"]
		for j in outputs.size():
			if not listed.has(outputs[j]):
				return ContentAbi.fail(ContentAbi.DANGLING_REFERENCE,
					ContentAbi.join(ContentAbi.join(base, "outputs"), j))
	var known := {}
	for asset in assets:
		known[asset["id"]] = true
	for i in assets.size():
		var depends_on: Array = assets[i]["depends_on"]
		for j in depends_on.size():
			if not known.has(depends_on[j]):
				return ContentAbi.fail(ContentAbi.DANGLING_REFERENCE, ContentAbi.join(
					ContentAbi.join(ContentAbi.join("/assets", i), "depends_on"), j))
	return ContentAbi.ok(null)


static func _same(item: Variant) -> Variant:
	return item


## Arrays compare element by element.
static func _build_order(build: Dictionary) -> Array:
	return [build["module_id"], build["node_id"]]


static func _file_order(file: Dictionary) -> String:
	return file["path"]


static func _asset_order(entry: Dictionary) -> String:
	return entry["id"]
