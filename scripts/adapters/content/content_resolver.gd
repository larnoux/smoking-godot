# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The one object through which game code finds an asset; the base class knows none. A caller
## names an asset and gets a `ContentLocation` this resolver issued, then asks this resolver
## for its path or bytes: nothing here opens an arbitrary path. A refusal is never hidden
## behind another answer, and is recorded once in capped diagnostics. Every public operation
## holds one recursive mutex, so worker threads may call it.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")
const ContentAliases := preload("res://scripts/domain/content/content_aliases.gd")
const ContentCapabilities := preload("res://scripts/domain/content/content_capabilities.gd")
const ContentLocation := preload("res://scripts/domain/content/content_location.gd")

const MODE_INSTALLED := "installed"
const MODE_DEVELOPMENT := "development"

const MAX_DIAGNOSTICS := 64

const ASSET_MISSING := "asset_missing"
const KIND_MISMATCH := "kind_mismatch"

const NOT_IMPLEMENTED := "resolver_not_implemented"
const LOCATION_NOT_ISSUED := "location_not_issued"
const FILE_UNREADABLE := "file_unreadable"
const DIAGNOSTICS_TRUNCATED := "diagnostics_truncated"

## Guards every table, the subclasses' too; recursive, so a public operation may call another.
var _mutex := Mutex.new()
var _diagnostics: Array[Dictionary] = []
var _seen: Dictionary = {}
var _truncated := false
## By `"<kind>\n<id>"`, so asking twice gives the same object.
var _issued: Dictionary = {}
## By instance id: the identity `file_path` checks.
var _issued_by_instance: Dictionary = {}


func resolve_asset(id: String, kind: String) -> ContentLocation:
	_mutex.lock()
	var found := _resolve(id, kind, "")
	_mutex.unlock()
	return found


## A path the alias table refuses is recorded under the path itself. The caller's spelling is
## handed on to `_lookup`, so a development resolver reaches the file as it was written.
func resolve_legacy_path(path: String, kind: String) -> ContentLocation:
	var alias := ContentAliases.asset_id_for_legacy_path(path)
	if not alias["ok"]:
		_record(String(alias["reason"]), path, kind, "legacy path")
		return null
	_mutex.lock()
	var found := _resolve(String(alias["value"]), kind, path)
	_mutex.unlock()
	return found


## Exactly `resolve_asset(id, kind) != null` now, but records nothing and issues nothing: a
## probe (`.tga`, then `.jpg`) must not fill the capped diagnostics with ordinary refusals.
func has_asset(id: String, kind: String) -> bool:
	_mutex.lock()
	var answer := _has(id, kind, "")
	_mutex.unlock()
	return answer


## Exactly `resolve_legacy_path(path, kind) != null`, quietly.
func has_legacy_path(path: String, kind: String) -> bool:
	var alias := ContentAliases.asset_id_for_legacy_path(path)
	if not alias["ok"]:
		return false
	_mutex.lock()
	var answer := _has(String(alias["value"]), kind, path)
	_mutex.unlock()
	return answer


## Not subfolders. Quiet, as `has_asset` is. Every path listed is one `resolve_legacy_path`
## resolves now, spelled as the resolver spells it, in `_sort_listing` order.
func list_legacy_folder(folder: String, kind: String) -> PackedStringArray:
	_mutex.lock()
	var listed := _list_folder(folder, kind)
	_mutex.unlock()
	return listed


## The empty set means "no capability known"; a caller that needs one must also read
## `diagnostics()`.
func map_capabilities(map_id: String) -> ContentCapabilities:
	_record(NOT_IMPLEMENTED, map_id, "map", "this resolver does not know maps")
	return _empty_capabilities()


## Whether to mount a generation's map pack, asked once after the selection. Records nothing.
func map_set() -> Dictionary:
	return {"ok": true, "installed": false}


## "" for a resolver that serves a developer checkout.
func selected_generation() -> String:
	return ""


## Oldest first, as copies.
func diagnostics() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_mutex.lock()
	for entry in _diagnostics:
		out.append(entry.duplicate())
	_mutex.unlock()
	return out


## The latest refusal as "<reason>: <detail>"; "" also when it came after the list was full. A
## legacy path matches both its asset id's refusals and those recorded under the path itself.
func refusal_for(id_or_legacy_path: String) -> String:
	var alias := ContentAliases.asset_id_for_legacy_path(id_or_legacy_path)
	var wanted := String(alias["value"]) if bool(alias["ok"]) else id_or_legacy_path
	var found := ""
	_mutex.lock()
	for at in range(_diagnostics.size() - 1, -1, -1):
		var entry := _diagnostics[at]
		if entry["reason"] == DIAGNOSTICS_TRUNCATED:
			continue
		var id := String(entry["id"])
		if id == wanted or id == id_or_legacy_path:
			found = "%s: %s" % [entry["reason"], entry["detail"]]
			break
	_mutex.unlock()
	return found


## A path the engine's file, image and glTF readers accept as it stands; "" for any location
## this resolver did not issue. Computed here, never taken from the caller.
func file_path(location: ContentLocation) -> String:
	_mutex.lock()
	var path := ""
	if _owns(location):
		path = _path_of(location)
	else:
		_refuse_foreign(location)
	_mutex.unlock()
	return path


## A real file of zero length is also empty, so a caller that must tell it from a refusal
## reads `diagnostics()`.
func read_bytes(location: ContentLocation) -> PackedByteArray:
	var path := file_path(location)
	if path.is_empty():
		return PackedByteArray()
	if not FileAccess.file_exists(path):
		_record(FILE_UNREADABLE, location.logical_id, location.kind, "no file at %s" % path)
		return PackedByteArray()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		_record(FILE_UNREADABLE, location.logical_id, location.kind,
			"open error %d at %s" % [FileAccess.get_open_error(), path])
		return PackedByteArray()
	var bytes := file.get_buffer(file.get_length())
	file.close()
	return bytes


func mode() -> String:
	return ""


## Side-effect free; both the resolving path and the quiet query run it, so they cannot
## disagree. `spelling` is the legacy path the caller wrote, or "". Returns `{"ok": true,
## "location"}` plus any keys `_on_issued` wants, or `{"ok": false, "reason", "detail"}`.
func _lookup(_id: String, _kind: String, _spelling: String) -> Dictionary:
	return {"ok": false, "reason": NOT_IMPLEMENTED, "detail": "this resolver does not resolve assets"}


## Side-effect free, sorted by `_sort_listing`.
func _list_folder(_folder: String, _kind: String) -> PackedStringArray:
	return PackedStringArray()


## `found` is the lookup's result.
func _on_issued(_location: ContentLocation, _found: Dictionary) -> void:
	pass


## Called with the lock held.
func _resolve(id: String, kind: String, spelling: String) -> ContentLocation:
	var known := _issued_for(id, kind)
	if known != null:
		return known
	var found := _lookup(id, kind, spelling)
	if not found["ok"]:
		_record(String(found["reason"]), id, kind, String(found["detail"]))
		return null
	var location: ContentLocation = found["location"]
	_on_issued(_issue(location), found)
	return location


## Called with the lock held: what `_resolve` would answer.
func _has(id: String, kind: String, spelling: String) -> bool:
	return _issued_for(id, kind) != null or bool(_lookup(id, kind, spelling)["ok"])


func _path_of(_location: ContentLocation) -> String:
	return ""


func _record(reason: String, id: String, kind: String, detail: String = "") -> void:
	_mutex.lock()
	var key := "\n".join([reason, id, kind, detail])
	if _seen.has(key):
		_mutex.unlock()
		return
	if _diagnostics.size() >= MAX_DIAGNOSTICS:
		if not _truncated:
			_truncated = true
			_diagnostics.append({"reason": DIAGNOSTICS_TRUNCATED, "id": "", "kind": "",
				"detail": "more than %d distinct diagnostics; later ones are not kept" % MAX_DIAGNOSTICS})
		_mutex.unlock()
		return
	_seen[key] = true
	_diagnostics.append({"reason": reason, "id": id, "kind": kind, "detail": detail})
	_mutex.unlock()


func _issued_for(id: String, kind: String) -> ContentLocation:
	return _issued.get(_issue_key(id, kind))


func _issue(location: ContentLocation) -> ContentLocation:
	_issued[_issue_key(location.logical_id, location.kind)] = location
	_issued_by_instance[location.get_instance_id()] = location
	return location


func _owns(location: ContentLocation) -> bool:
	return location != null and _issued_by_instance.get(location.get_instance_id()) == location


func _refuse_foreign(location: ContentLocation) -> void:
	if location == null:
		_record(LOCATION_NOT_ISSUED, "", "", "no location")
		return
	var detail := "this resolver did not issue this location"
	if location.is_development() != (mode() == MODE_DEVELOPMENT):
		detail = "a %s location given to a %s resolver" % [
			MODE_DEVELOPMENT if location.is_development() else MODE_INSTALLED, mode()]
	elif location.generation_id != selected_generation():
		detail = "location of generation %s given to a resolver of generation %s" % [
			location.generation_id, selected_generation()]
	_record(LOCATION_NOT_ISSUED, location.logical_id, location.kind, detail)


func _empty_capabilities() -> ContentCapabilities:
	return ContentCapabilities.create([])["value"]


static func _issue_key(id: String, kind: String) -> String:
	return kind + "\n" + id


## ASCII-lowercased path, then the exact path, so the order is total and independent of the
## file system. Both resolvers use it.
static func _sort_listing(paths: PackedStringArray) -> PackedStringArray:
	var keyed: Array = []
	for path: String in paths:
		keyed.append([_listing_key(path), path])
	keyed.sort_custom(func(a: Array, b: Array) -> bool:
		if a[0] != b[0]:
			return a[0] < b[0]
		return a[1] < b[1])
	var out := PackedStringArray()
	for entry: Array in keyed:
		out.append(String(entry[1]))
	return out


## No Unicode case table.
static func _listing_key(path: String) -> String:
	var out := ""
	for i in path.length():
		var c := path.unicode_at(i)
		out += char(c + 32) if c >= 65 and c <= 90 else char(c)
	return out
