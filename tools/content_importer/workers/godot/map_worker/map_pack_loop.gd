class_name SgMapWorkerPack
extends SceneTree
## Writes the map pack (`mapdata.pck`) from a staged root's bundle and navigation lanes, at the `res://` paths the game reads.
## Unlike pack_map_data.gd, a needed file that is missing is a failure naming its path, and files go in sorted order.
##     <exe> --headless -- out=<abs .pck> maps=<id,id,...> listing=<abs .json> [profiles=play,collision]
## Exit 0 written, 1 a failure (no pack is left), 2 bad arguments.

const BUNDLE_ROOT := "res://assets/_restricted_derivatives/map_bundles"
const NAVIGATION_ROOT := "res://assets/_restricted_derivatives/map_navigation"
const MANIFEST := "res://assets/_restricted_derivatives/reference_maps/manifest.json"
const SCHEMA := "sg.maps.pack_listing/1"
const DEFAULT_PROFILES := ["play", "collision"]

var _sources: Dictionary = {}  # res:// path -> size
var _external: Dictionary = {}  # res:// path outside the lane that a scene names
var _failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var options := _options()
	for required: String in ["out", "maps", "listing"]:
		if not options.has(required):
			printerr("MAP_PACK usage: -- out=<abs .pck> maps=<id,id,...> listing=<abs .json> [profiles=play,collision]")
			quit(2)
			return
	var maps: PackedStringArray = []
	for part: String in String(options["maps"]).split(",", false):
		maps.append(part.strip_edges())
	var profiles: PackedStringArray = PackedStringArray(DEFAULT_PROFILES)
	if options.has("profiles"):
		profiles = String(options["profiles"]).split(",", false)
	if maps.is_empty() or profiles.is_empty():
		printerr("MAP_PACK nothing to pack")
		quit(2)
		return
	_consider(MANIFEST)
	for map_id: String in maps:
		_consider(BUNDLE_ROOT.path_join(map_id + ".lightgrid"))
		_consider(BUNDLE_ROOT.path_join(map_id + ".mapvis"))
		_consider(NAVIGATION_ROOT.path_join(map_id + ".navgraph"))
		for profile: String in profiles:
			_add_bundle(map_id, profile)
	var out_bytes := 0
	if _failures.is_empty():
		out_bytes = _write(String(options["out"]))
	if _failures.is_empty():
		_write_listing(String(options["listing"]), maps, profiles)
	if not _failures.is_empty():
		_discard(String(options["out"]))  # a failed run leaves no pack: the packer may have written part of one before `add_file` or `flush` failed
		out_bytes = 0
	var source_bytes := 0
	for path: String in _sources:
		source_bytes += int(_sources[path])
	for line: String in _failures:
		print("MAP_PACK_FAILURE ", line)
	print("MAP_PACK_TOTAL files=%d source_bytes=%d maps=%d profiles=%d out_bytes=%d failures=%d"
		% [_sources.size(), source_bytes, maps.size(), profiles.size(), out_bytes, _failures.size()])
	quit(0 if _failures.is_empty() else 1)


func _options() -> Dictionary:
	var parsed: Dictionary = {}
	for argument: String in OS.get_cmdline_user_args():
		var at := argument.find("=")
		if at > 0:
			parsed[argument.substr(0, at)] = argument.substr(at + 1)
	return parsed


## `.scene.res` is required (the default payload mode writes one); the other two suffixes exist only for the `blob` payload.
func _add_bundle(map_id: String, profile: String) -> void:
	var stem := "%s.%s" % [map_id, profile]
	_consider(BUNDLE_ROOT.path_join(stem + ".mapbundle"))
	_consider(BUNDLE_ROOT.path_join(stem + ".scene.res"))
	for suffix: String in [".scene.res", ".materials.res", ".navigation.res"]:
		var path := BUNDLE_ROOT.path_join(stem + suffix)
		if FileAccess.file_exists(path):
			_consider(path)
			_follow(path)


## A `get_dependencies` row may carry a UID and a type; its path is the last `::` field that starts with `res://`.
## A dependency outside the bundle lane is listed, not packed.
func _follow(path: String) -> void:
	for row: String in ResourceLoader.get_dependencies(path):
		var dependency := row
		for field: String in row.split("::"):
			if field.begins_with("res://"):
				dependency = field
		if not dependency.begins_with(BUNDLE_ROOT + "/"):  # with the slash: "map_bundles_other/..." is not in the lane
			_external[dependency] = true
			continue
		if _sources.has(dependency):
			continue
		if not FileAccess.file_exists(dependency):
			_fail("dependency of %s is missing: %s" % [path, dependency])
			continue
		_consider(dependency)
		_follow(dependency)


func _consider(res_path: String) -> void:
	if _sources.has(res_path):
		return
	if not FileAccess.file_exists(res_path):
		_fail("missing: " + res_path)
		return
	_sources[res_path] = FileAccess.get_file_as_bytes(res_path).size()


func _fail(text: String) -> void:
	if not _failures.has(text):
		_failures.append(text)


func _discard(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func _write(out: String) -> int:
	var packer := PCKPacker.new()
	if packer.pck_start(out) != OK:
		_fail("could not start " + out)
		return 0
	var paths: Array = _sources.keys()
	paths.sort()
	for res_path: String in paths:
		# The third argument is `encrypt`: nothing here is secret and an encrypted entry reads only in a binary built with the key.
		if packer.add_file(res_path, ProjectSettings.globalize_path(res_path), false) != OK:
			_fail("could not add " + res_path)
			return 0
	if packer.flush(false) != OK:
		_fail("could not flush " + out)
		return 0
	var written := FileAccess.open(out, FileAccess.READ)
	if written == null:
		_fail("the pack was not written: " + out)
		return 0
	var length := written.get_length()
	written.close()
	return length


func _write_listing(listing: String, maps: PackedStringArray, profiles: PackedStringArray) -> void:
	var paths: Array = _sources.keys()
	paths.sort()
	var rows: Array = []
	for res_path: String in paths:
		rows.append({"path": res_path, "size": int(_sources[res_path]), "sha256": FileAccess.get_sha256(res_path)})
	var external: Array = _external.keys()
	external.sort()
	var handle := FileAccess.open(listing, FileAccess.WRITE)
	if handle == null:
		_fail("could not write the listing " + listing)
		return
	handle.store_string(JSON.stringify({
		"schema": SCHEMA, "files": rows, "external_dependencies": external, "maps": Array(maps), "profiles": Array(profiles),
	}, "  ", true))
	handle.close()
