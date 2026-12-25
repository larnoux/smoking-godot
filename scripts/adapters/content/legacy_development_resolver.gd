# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/content/content_resolver.gd"
## Try lowercase paths first. Packs are case-sensitive, so on a miss compare each path
## component ignoring ASCII case and refuse ambiguous matches.

const MAP_CAPABILITIES_NOT_MIGRATED := "map_capabilities_not_migrated"
const AMBIGUOUS_CASE := "ambiguous_case"

const _ASSETS_PREFIX := "res://assets/"
## The lane components below `res://assets/` (`_restricted_upstream/sg_pak0`) are lowercase by
## construction of the alias table, so the case search starts below them.
const _LANE_COMPONENTS := 2

var _assets_root: String = ""
## `res://assets/...` resource path -> the path actually read, in its real spelling.
var _resolved: Dictionary = {}
## `"d:<directory>"` or `"f:<directory>"` -> `{lowercase name: [real names]}`.
var _listings: Dictionary = {}
var _listing_count: int = 0


func _init(root_override: String = "") -> void:
	var text := root_override.replace("\\", "/")
	while text.length() > 1 and text.ends_with("/") and not text.ends_with(":/"):
		text = text.substr(0, text.length() - 1)
	_assets_root = text


## Only the directory cache fills. A caller's `spelling` that names an existing file is used
## before the lowercase path, so it also tells an ambiguous pair apart.
func _lookup(id: String, kind: String, spelling: String) -> Dictionary:
	var legacy := ContentAliases.legacy_path(id)
	if not legacy["ok"]:
		return _refusal(String(legacy["reason"]), "")
	var expected := ContentAliases.kind_for_asset_id(id)
	if expected.is_empty() or expected != kind:
		return _refusal(KIND_MISMATCH, "the kind table gives %s" % (expected if not expected.is_empty() else "no kind"))
	var resource: String = legacy["value"]
	var path := _real_path(resource)
	var written := _real_path(spelling) if not spelling.is_empty() else path
	var chosen := ""
	if written != path and FileAccess.file_exists(written):
		chosen = written
	elif FileAccess.file_exists(path):
		chosen = path
	else:
		var found := _search(resource)
		var candidates: Array = found["paths"]
		if candidates.size() > 1:
			return _refusal(AMBIGUOUS_CASE, "%d files differ only by letter case: %s" % [
				candidates.size(), ", ".join(PackedStringArray(candidates))])
		if candidates.size() == 1:
			chosen = String(candidates[0])
	if chosen.is_empty():
		return _refusal(ASSET_MISSING, "no file at %s" % path)
	var made := ContentLocation.for_development(id, kind, resource)
	if not made["ok"]:
		return _refusal(ASSET_MISSING, "location refused at %s" % made["path"])
	return {"ok": true, "location": made["value"], "resource": resource, "path": chosen}


## From the real folder, file names as the disk spells them under the folder's lowercase
## spelling; only files `_lookup` finds. Two files that differ only by case are both listed.
func _list_folder(folder: String, kind: String) -> PackedStringArray:
	var asked := folder
	while asked.length() > 1 and asked.ends_with("/"):
		asked = asked.substr(0, asked.length() - 1)
	var probe := ContentAliases.asset_id_for_legacy_path(asked + "/x")
	if not probe["ok"]:
		return PackedStringArray()
	var legacy := ContentAliases.legacy_path(String(probe["value"]))
	if not legacy["ok"]:
		return PackedStringArray()
	var canonical := String(legacy["value"]).get_base_dir()
	var parts := canonical.trim_prefix(_ASSETS_PREFIX).split("/", false)
	if parts.size() < _LANE_COMPONENTS:
		return PackedStringArray()
	var directories: Array[String] = [_real_path(_ASSETS_PREFIX + "/".join(parts.slice(0, _LANE_COMPONENTS)))]
	for index in range(_LANE_COMPONENTS, parts.size()):
		var deeper: Array[String] = []
		for directory in directories:
			for real: String in (_entries(directory, false).get(parts[index], []) as Array):
				deeper.append(directory.path_join(real))
		directories = deeper
	var listed := PackedStringArray()
	var seen: Dictionary = {}
	for directory in directories:
		for names: Array in _entries(directory, true).values():
			for real: String in names:
				var path := canonical + "/" + real
				if seen.has(path):
					continue
				var alias := ContentAliases.asset_id_for_legacy_path(path)
				if not alias["ok"] or ContentAliases.kind_for_asset_id(String(alias["value"])) != kind:
					continue
				if bool(_lookup(String(alias["value"]), kind, path)["ok"]):
					seen[path] = true
					listed.append(path)
	return _sort_listing(listed)


## Fixes the real spelling the lookup found for the life of the resolver.
func _on_issued(_location: ContentLocation, found: Dictionary) -> void:
	_resolved[String(found["resource"])] = String(found["path"])


static func _refusal(reason: String, detail: String) -> Dictionary:
	return {"ok": false, "reason": reason, "detail": detail}


## Not migrated: the map seams still read their own sources.
func map_capabilities(map_id: String) -> ContentCapabilities:
	_record(MAP_CAPABILITIES_NOT_MIGRATED, map_id, "map",
		"the map seams still read their own sources")
	return _empty_capabilities()


func selected_generation() -> String:
	return ""


func mode() -> String:
	return MODE_DEVELOPMENT


## The directory that stands for `res://assets/`, "" for the project's own.
func assets_root() -> String:
	return _assets_root


## A directory counts once, however many lookups use it.
func directory_listings() -> int:
	return _listing_count


func _path_of(location: ContentLocation) -> String:
	return String(_resolved.get(location.resource_path, _real_path(location.resource_path)))


func _real_path(resource: String) -> String:
	if _assets_root.is_empty():
		return resource
	return _assets_root.path_join(resource.trim_prefix(_ASSETS_PREFIX))


## `{"paths"}`: at most two real paths; two are ambiguous.
func _search(resource: String) -> Dictionary:
	var parts := resource.trim_prefix(_ASSETS_PREFIX).split("/", false)
	var found: Array = []
	if parts.size() > _LANE_COMPONENTS:
		var lane := "/".join(parts.slice(0, _LANE_COMPONENTS))
		_walk(_real_path(_ASSETS_PREFIX + lane), parts.slice(_LANE_COMPONENTS), 0, found)
	return {"paths": found}


## Two full matches are enough to know the name is ambiguous, so the walk stops there.
func _walk(directory: String, tail: PackedStringArray, index: int, found: Array) -> void:
	if found.size() > 1:
		return
	var last := index == tail.size() - 1
	var names: Dictionary = _entries(directory, last)
	var matches: Array = names.get(tail[index], [])
	for real: String in matches:
		var next := directory.path_join(real)
		if last:
			found.append(next)
		else:
			_walk(next, tail, index + 1, found)


## Listed once, by lowercase name. A missing directory is not listed through the engine,
## which would print an error.
func _entries(directory: String, files: bool) -> Dictionary:
	var key := ("f:" if files else "d:") + directory
	if _listings.has(key):
		return _listings[key]
	var index: Dictionary = {}
	if DirAccess.dir_exists_absolute(directory):
		_listing_count += 1
		var listed := DirAccess.get_files_at(directory) if files else DirAccess.get_directories_at(directory)
		for listed_name: String in listed:
			var lowered := _ascii_lower(listed_name)
			if index.has(lowered):
				(index[lowered] as Array).append(listed_name)
			else:
				index[lowered] = [listed_name]
	_listings[key] = index
	return index


## As the alias table does: no Unicode case table decides a match.
static func _ascii_lower(text: String) -> String:
	var out := ""
	for i in text.length():
		var c := text.unicode_at(i)
		out += char(c + 32) if c >= 65 and c <= 90 else char(c)
	return out
