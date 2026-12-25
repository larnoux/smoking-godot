# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Read names from maps/*.cfg as UI_LoadArenas does (ui_gameinfo.c:188). Without
## private staging data, the development catalogue still offers three box fixtures.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const Fixtures = preload("res://scripts/adapters/arenas/diagnostic_fixtures.gd")
const ArenaFactory = preload("res://scripts/adapters/maps/map_arena_factory.gd")
const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const ContentResolver = preload("res://scripts/adapters/content/content_resolver.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")

const MANIFEST_PATH := "res://assets/_restricted_derivatives/reference_maps/manifest.json"
const UPSTREAM_ROOT := "res://assets/_restricted_upstream/"
## Where `.cfg` blocks are looked for, in order. `sg_pak0` holds the bulk catalogue
## plus four single-map files; `dm_xmas` ships its own.
const CFG_ROOTS: Array[String] = [UPSTREAM_ROOT + "sg_pak0/maps", UPSTREAM_ROOT + "dm_xmas_source/maps"]
## The lane searched for a levelshot after the entry's own roots.
const FALLBACK_LEVELSHOT_ROOT := UPSTREAM_ROOT + "sg_pak0"
## `va("levelshots/%s", mapLoadName)` in the original (`ui_gameinfo.c:240`), with
## the extensions the loading screen already tries.
const LEVELSHOT_EXTENSIONS: Array[String] = [".jpg", ".tga", ".png"]
## Spellings that predate the catalogue and still resolve; the old word is still in
## call sites.
const ALIASES: Dictionary = {"canyon": "dm_canyon"}

## Cached because a picker rebuilds on every bot count change.
static var _shared: MapCatalogue = null
## What the latest `build` read (`cfg_files`, `maps`, `named`, `levelshots`, `from_store`).
static var _last_info: Dictionary = {}
static var _info_printed := false


## In an installed process the first read also prints `info_line` once.
static func shared() -> MapCatalogue:
	if _shared == null:
		_shared = build({})
		if bool(_last_info.get("from_store", false)) and not _info_printed:
			_info_printed = true
			print(info_line(_last_info))
	return _shared


## `cfg_files=0 named=0` means the store predates the map info files: a menu of bare ids.
static func info_line(info: Dictionary) -> String:
	return "MAP_CATALOGUE_INFO source=store cfg_files=%d named=%d of %d levelshots=%d of %d" % [
		int(info.get("cfg_files", 0)), int(info.get("named", 0)), int(info.get("maps", 0)),
		int(info.get("levelshots", 0)), int(info.get("maps", 0))]


static func last_info() -> Dictionary:
	return _last_info.duplicate()


static func _store_serves() -> bool:
	return ContentServices.mode() == ContentServices.MODE_INSTALLED


static func invalidate() -> void:
	_shared = null


## `options` lets a suite point at another lane: `manifest_path`, `cfg_roots`,
## `levelshot_roots` (searched after the entry's own roots), `require_bundles` and
## `bundle_root`. `require_bundles` defaults to "not the editor": a checkout can build any
## staged map from source, while a package can only read a baked bundle.
static func build(options: Dictionary) -> MapCatalogue:
	var catalogue := MapCatalogue.new()
	for box: MapCatalogue.Entry in Fixtures.catalogue_entries():
		catalogue.add(box)
	# A root a caller names is read as a folder in every process.
	var cfg_from_store: bool = _store_serves() and not options.has("cfg_roots")
	var shots_from_store: bool = _store_serves() and not options.has("levelshot_roots")
	var info: Dictionary = {"from_store": cfg_from_store and shots_from_store, "cfg_files": 0,
		"maps": 0, "named": 0, "levelshots": 0}
	_last_info = info
	var manifest_path: String = str(options.get("manifest_path", MANIFEST_PATH))
	var rows: Array = _manifest_maps(manifest_path)
	if rows.is_empty():
		return catalogue
	var counted: Dictionary = {"files": 0}
	var blocks: Dictionary = _read_cfg_blocks(_string_list(options.get("cfg_roots", CFG_ROOTS)),
		cfg_from_store, counted)
	info["cfg_files"] = int(counted["files"])
	var extra_roots: Array[String] = _string_list(options.get("levelshot_roots", [FALLBACK_LEVELSHOT_ROOT]))
	var require_bundles: bool = bool(options.get("require_bundles", not OS.has_feature("editor")))
	var bundle_root: String = str(options.get("bundle_root", ""))
	for row: Variant in rows:
		if not row is Dictionary:
			continue
		var built: MapCatalogue.Entry = _entry_from_row(row as Dictionary, blocks, extra_roots,
			require_bundles, bundle_root, shots_from_store)
		if built != null:
			catalogue.add(built)
			info["maps"] = int(info["maps"]) + 1
			var block: Dictionary = blocks.get(built.id.to_lower(), {}) as Dictionary
			if not _one_line(str(block.get("longname", ""))).is_empty():
				info["named"] = int(info["named"]) + 1
			if not built.levelshot_path.is_empty():
				info["levelshots"] = int(info["levelshots"]) + 1
	for alias: String in ALIASES:
		catalogue.add_alias(alias, str(ALIASES[alias]))
	return catalogue


## Empty when the lane is absent or unreadable, which is not an error.
static func _manifest_maps(manifest_path: String) -> Array:
	if manifest_path.is_empty() or not FileAccess.file_exists(manifest_path):
		return []
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
	if not parsed is Dictionary:
		return []
	var rows: Variant = (parsed as Dictionary).get("maps", [])
	if not rows is Array:
		return []
	return rows as Array


static func _entry_from_row(row: Dictionary, blocks: Dictionary, extra_roots: Array[String],
		require_bundles: bool, bundle_root: String, shots_from_store: bool = false) -> MapCatalogue.Entry:
	var map_id: String = str(row.get("id", ""))
	if not MapCatalogue.is_valid_id(map_id):
		return null
	var built := MapCatalogue.Entry.new()
	built.id = map_id
	built.kind = MapCatalogue.KIND_MAP
	built.archive = str(row.get("archive", ""))
	built.loader_resource = str(row.get("loader_resource", ""))
	built.roots = PackedStringArray(_string_list(row.get("material_roots", [])))
	built.gametypes = MapCatalogue.gametypes_for_id(map_id)
	var block: Dictionary = blocks.get(map_id.to_lower(), {}) as Dictionary
	built.display_name = MapCatalogue.display_name_for(map_id, _one_line(str(block.get("longname", ""))))
	built.author = _one_line(str(block.get("author", "")))
	built.description = _description_lines(block)
	built.levelshot_path = _levelshot_for(map_id, built.roots, extra_roots, shots_from_store)
	_apply_availability(built, row, require_bundles, bundle_root)
	_apply_playability(built)
	return built


## A half-imported lane says "not staged" rather than failing inside the loader.
static func _apply_availability(built: MapCatalogue.Entry, row: Dictionary,
		require_bundles: bool, bundle_root: String) -> void:
	var status: String = str(row.get("status", ""))
	var errors: Array[String] = _string_list(row.get("errors", []))
	if status != MapCatalogue.AVAILABILITY_AVAILABLE or not errors.is_empty():
		built.availability = MapCatalogue.AVAILABILITY_BLOCKED
		built.availability_detail = status if errors.is_empty() else ", ".join(PackedStringArray(errors))
		return
	# The manifest ships whole, but a package carries only the bundles it was built with
	# and `map_arena.gd` refuses every other route there.
	if require_bundles and not ArenaFactory.packaged(built.id, bundle_root):
		built.availability = MapCatalogue.AVAILABILITY_NOT_IN_BUILD
		built.availability_detail = "no baked map bundle in this package"
		return
	# Before the path checks: `bsp_path` and `tex_path` are absolute paths into the
	# checkout that staged them, true only on that machine.
	if ArenaFactory.serves(built.id):
		built.availability = MapCatalogue.AVAILABILITY_AVAILABLE
		return
	for key: String in ["bsp_path", "tex_path"]:
		var path: String = str(row.get(key, ""))
		if path.is_empty() or not FileAccess.file_exists(path):
			built.availability = MapCatalogue.AVAILABILITY_NOT_STAGED
			built.availability_detail = "missing %s" % key
			return
	built.availability = MapCatalogue.AVAILABILITY_AVAILABLE


## Reasons in the order they are worth telling somebody.
static func _apply_playability(built: MapCatalogue.Entry) -> void:
	if built.availability == MapCatalogue.AVAILABILITY_NOT_STAGED:
		built.playable = false
		built.reason = MapCatalogue.REASON_NOT_STAGED
		return
	if built.availability == MapCatalogue.AVAILABILITY_BLOCKED:
		built.playable = false
		built.reason = MapCatalogue.REASON_BLOCKED
		return
	if not MapCatalogue.mode_available(built.gametypes):
		built.playable = false
		built.reason = MapCatalogue.REASON_MODE_UNAVAILABLE
		return
	# After the mode: a missing mode is the root reason, which packing the bundle would
	# not fix.
	if built.availability == MapCatalogue.AVAILABILITY_NOT_IN_BUILD:
		built.playable = false
		built.reason = MapCatalogue.REASON_NOT_IN_BUILD
		return
	if not ArenaFactory.serves(built.id):
		built.playable = false
		built.reason = MapCatalogue.REASON_NOT_PLAYABLE_YET
		return
	built.playable = true
	built.reason = ""


static func _description_lines(block: Dictionary) -> PackedStringArray:
	var lines := PackedStringArray()
	for index: int in range(1, 7):
		var line: String = _one_line(str(block.get("desc_line%d" % index, "")))
		if not line.is_empty():
			lines.append(line)
	return lines


## The manifest's roots are absolute paths into the staging checkout, so each is taken
## by its folder name into this project's upstream lane.
static func _levelshot_for(map_id: String, roots: PackedStringArray, extra_roots: Array[String],
		from_store: bool = false) -> String:
	var searched := PackedStringArray()
	for root: String in roots:
		var folder: String = root.replace("\\", "/").trim_suffix("/").get_file()
		if not folder.is_empty():
			searched.append(UPSTREAM_ROOT + folder)
	for root: String in extra_roots:
		searched.append(root)
	var resolver: ContentResolver = ContentServices.resolver() if from_store else null
	for root: String in searched:
		for extension: String in LEVELSHOT_EXTENSIONS:
			var path: String = root.trim_suffix("/") + "/levelshots/" + map_id + extension
			if resolver != null:
				if resolver.has_legacy_path(path, ContentAliases.KIND_IMAGE):
					return path
			elif FileAccess.file_exists(path):
				return path
	return ""


## Keyed by lower-cased `map` value (`Q_stricmp`); a later block wins, as in the
## original. `counted["files"]` gets the number of `.cfg` files read.
static func _read_cfg_blocks(roots: Array[String], from_store: bool = false,
		counted: Dictionary = {}) -> Dictionary:
	var blocks: Dictionary = {}
	var files := 0
	for directory: String in roots:
		var texts: Array[String] = _store_cfg_texts(directory) if from_store else _folder_cfg_texts(directory)
		files += texts.size()
		for text: String in texts:
			for block: Dictionary in parse_cfg(text):
				var map_value: String = str(block.get("map", "")).strip_edges()
				if not map_value.is_empty():
					blocks[map_value.to_lower()] = block
	counted["files"] = int(counted.get("files", 0)) + files
	return blocks


## In name order, so a later file wins.
static func _folder_cfg_texts(directory: String) -> Array[String]:
	var texts: Array[String] = []
	if not DirAccess.dir_exists_absolute(directory):
		return texts
	var found: Array[String] = []
	for file_name: String in DirAccess.get_files_at(directory):
		if file_name.to_lower().ends_with(".cfg"):
			found.append(file_name)
	found.sort()
	for file_name: String in found:
		var path: String = directory.trim_suffix("/") + "/" + file_name
		if FileAccess.file_exists(path):
			texts.append(FileAccess.get_file_as_string(path))
	return texts


## The resolver lists by lower-cased path and installed names are lower case, so the
## order matches `_folder_cfg_texts`.
static func _store_cfg_texts(directory: String) -> Array[String]:
	var texts: Array[String] = []
	var resolver: ContentResolver = ContentServices.resolver()
	for path: String in resolver.list_legacy_folder(directory, ContentAliases.KIND_TEXT):
		if not path.to_lower().ends_with(".cfg"):
			continue
		var location := resolver.resolve_legacy_path(path, ContentAliases.KIND_TEXT)
		if location == null:
			continue
		texts.append(resolver.read_bytes(location).get_string_from_utf8())
	return texts


## `UI_ParseInfos` (ui_gameinfo.c:53): brace-delimited blocks of `key "value"` pairs.
static func parse_cfg(text: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var block_pattern := RegEx.new()
	if block_pattern.compile("\\{([^{}]*)\\}") != OK:
		return result
	var pair_pattern := RegEx.new()
	if pair_pattern.compile("([A-Za-z0-9_]+)[ \\t]+\"([^\"]*)\"") != OK:
		return result
	for block_match: RegExMatch in block_pattern.search_all(text):
		var fields: Dictionary = {}
		for pair: RegExMatch in pair_pattern.search_all(block_match.get_string(1)):
			fields[pair.get_string(1).to_lower()] = pair.get_string(2)
		if not fields.is_empty():
			result.append(fields)
	return result


## A quoted `.cfg` token may legally span lines, which would break a menu string.
static func _one_line(value: String) -> String:
	var flattened: String = value
	# Carriage return, line feed and tab.
	for code: int in [13, 10, 9]:
		flattened = flattened.replace(String.chr(code), " ")
	while flattened.contains("  "):
		flattened = flattened.replace("  ", " ")
	return flattened.strip_edges()


static func _string_list(value: Variant) -> Array[String]:
	var result: Array[String] = []
	if value is PackedStringArray:
		for item: String in value as PackedStringArray:
			result.append(item)
		return result
	if value is Array:
		for item: Variant in value as Array:
			result.append(str(item))
	return result
