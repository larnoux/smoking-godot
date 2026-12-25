# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The one reader of the model catalogue (the GLB index, its GLBs and the manifest), through
## the selected resolver, so the model loaders read the developer lane and an installed store
## alike. Main thread only: a call from another thread is refused loudly. Every cache belongs
## to the resolver current when it was filled, and another resolver drops them all.

const ContentAliases := preload("res://scripts/domain/content/content_aliases.gd")
const ContentResolver := preload("res://scripts/adapters/content/content_resolver.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")

const INDEX_PATH := "res://assets/_restricted_derivatives/asset_catalogue/glb/glb-index.json"
const MANIFEST_PATH := "res://assets/_restricted_derivatives/asset_catalogue/manifest.json"
const GLB_LANE := "res://assets/_restricted_derivatives/asset_catalogue/glb/"

const INDEX_OK := "ok"
const INDEX_ABSENT := "index_absent"
const INDEX_INVALID := "index_invalid"
const ENTRIES_INVALID := "entries_invalid"

const KIND_INDEX := ContentAliases.KIND_MODEL_INDEX
const KIND_MANIFEST := ContentAliases.KIND_MODEL_MANIFEST
const KIND_GLB := ContentAliases.KIND_MODEL_GLB

## A weak reference, so a cache never keeps a resolver and its generation lease alive.
static var _owner: WeakRef = null
static var _epoch: int = 0
## Index path as the caller wrote it -> `{"entries", "by_source", "file", "modified"}`.
static var _indexes: Dictionary = {}
static var _manifest: Dictionary = {}
## Asset ids already reported as missing from an installed store.
static var _reported: Dictionary = {}


## Moves on with every new resolver, so a cache layered above knows to drop its own.
static func epoch() -> int:
	if not _main_thread("epoch"):
		return -1
	_current()
	return _epoch


## "" in development and before any selection.
static func generation() -> String:
	if not _main_thread("generation"):
		return ""
	return _current().selected_generation()


## `INDEX_INVALID` is not JSON or not schema 1.
static func index_state(index_path: String = INDEX_PATH) -> String:
	var loaded := _load_index(index_path)
	return String(loaded["state"])


## True when an index file exists, valid or not.
static func index_present(index_path: String = INDEX_PATH) -> bool:
	return index_state(index_path) != INDEX_ABSENT


## The entry list, or the state string when it cannot be read. The list is the cached one:
## callers must not edit it.
static func index_entries(index_path: String = INDEX_PATH) -> Variant:
	var loaded := _load_index(index_path)
	if loaded["state"] != INDEX_OK:
		return loaded["state"]
	return loaded["entries"]


## The first entry with that source id, as the loaders scan it.
static func record_for(source_id: String, index_path: String = INDEX_PATH) -> Dictionary:
	var loaded := _load_index(index_path)
	if loaded["state"] != INDEX_OK:
		return {}
	var by_source: Dictionary = loaded["by_source"]
	return by_source.get(source_id, {})


## `{"path", "asset_id"}`, or `{}` unless the entry is `exported` with a path inside the GLB
## lane that the resolver gives. `path` is one the glTF reader opens as it stands.
static func glb_for_record(record: Dictionary) -> Dictionary:
	if not _main_thread("glb_for_record"):
		return {}
	var resolver := _current()
	var path := str(record.get("path", ""))
	if record.get("status") != "exported" or not path.begins_with(GLB_LANE) or path.contains(".."):
		return {}
	var alias := ContentAliases.asset_id_for_legacy_path(path)
	if not alias["ok"]:
		return {}
	var asset_id: String = alias["value"]
	var location := resolver.resolve_asset(asset_id, KIND_GLB)
	var file := resolver.file_path(location) if location != null else ""
	if file.is_empty():
		_report_missing(resolver, asset_id, KIND_GLB)
		return {}
	return {"path": file, "asset_id": asset_id}


static func glb_for_source(source_id: String, index_path: String = INDEX_PATH) -> Dictionary:
	var record := record_for(source_id, index_path)
	if record.is_empty():
		return {}
	return glb_for_record(record)


## `{}` when the resolver does not give it or it is not a JSON object. Read once per resolver.
static func manifest() -> Dictionary:
	if not _main_thread("manifest"):
		return {}
	var resolver := _current()
	if _manifest.has("loaded"):
		return _manifest["value"]
	var value: Dictionary = {}
	var location := resolver.resolve_legacy_path(MANIFEST_PATH, KIND_MANIFEST)
	var file := resolver.file_path(location) if location != null else ""
	if file.is_empty():
		var alias := ContentAliases.asset_id_for_legacy_path(MANIFEST_PATH)
		_report_missing(resolver, String(alias["value"]), KIND_MANIFEST)
	else:
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
		if parsed is Dictionary:
			value = parsed
	_manifest = {"loaded": true, "value": value}
	return value


## Development re-reads an index whose modification time changed; an installed generation
## cannot change, so it never does.
static func _load_index(index_path: String) -> Dictionary:
	var failed := {"state": INDEX_ABSENT, "entries": [], "by_source": {}}
	if not _main_thread("index"):
		return failed
	var resolver := _current()
	var file := _index_file(resolver, index_path)
	if file.is_empty() or not FileAccess.file_exists(file):
		return failed
	var installed := not resolver.selected_generation().is_empty()
	var modified := 0 if installed else FileAccess.get_modified_time(file)
	var cached: Variant = _indexes.get(index_path)
	if cached is Dictionary and (cached as Dictionary)["file"] == file and int((cached as Dictionary)["modified"]) == modified:
		return {"state": INDEX_OK, "entries": (cached as Dictionary)["entries"], "by_source": (cached as Dictionary)["by_source"]}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
	if not (parsed is Dictionary) or int((parsed as Dictionary).get("schema_version", 0)) != 1:
		return {"state": INDEX_INVALID, "entries": [], "by_source": {}}
	var entries: Variant = (parsed as Dictionary).get("entries", [])
	if not (entries is Array):
		return {"state": ENTRIES_INVALID, "entries": [], "by_source": {}}
	var by_source: Dictionary = {}
	for entry: Variant in entries as Array:
		if entry is Dictionary:
			var source_id := str((entry as Dictionary).get("source_id", ""))
			if not by_source.has(source_id):
				by_source[source_id] = entry
	_indexes[index_path] = {"entries": entries, "by_source": by_source, "file": file, "modified": modified}
	return {"state": INDEX_OK, "entries": entries, "by_source": by_source}


## A path outside the lane table is the caller's own file: read as it stands in development,
## not at all in an installed store, so neither mode falls back to the other.
static func _index_file(resolver: ContentResolver, index_path: String) -> String:
	var alias := ContentAliases.asset_id_for_legacy_path(index_path)
	if not alias["ok"]:
		return index_path if resolver.mode() == ContentResolver.MODE_DEVELOPMENT else ""
	var location := resolver.resolve_asset(String(alias["value"]), KIND_INDEX)
	var file := resolver.file_path(location) if location != null else ""
	if file.is_empty():
		_report_missing(resolver, String(alias["value"]), KIND_INDEX)
	return file


## Another resolver than the last one empties every table.
static func _current() -> ContentResolver:
	var resolver := ContentServices.resolver()
	var held: Variant = _owner.get_ref() if _owner != null else null
	if held != resolver:
		_owner = weakref(resolver)
		_indexes.clear()
		_manifest.clear()
		_reported.clear()
		_epoch += 1
	return resolver


## Installed store only: in development a missing lane is the ordinary state of a checkout.
static func _report_missing(resolver: ContentResolver, asset_id: String, kind: String) -> void:
	if resolver.mode() != ContentResolver.MODE_INSTALLED or _reported.has(asset_id):
		return
	_reported[asset_id] = true
	var reason := resolver.refusal_for(asset_id)
	push_error("CONTENT_CATALOGUE %s (%s) is not available from the installed store: %s" % [
		asset_id, kind, reason if not reason.is_empty() else "no reason kept"])


static func _main_thread(what: String) -> bool:
	if OS.get_thread_caller_id() == OS.get_main_thread_id():
		return true
	push_error("CONTENT_CATALOGUE %s was called off the main thread; resolve on the main thread and hand a worker the path" % what)
	return false
