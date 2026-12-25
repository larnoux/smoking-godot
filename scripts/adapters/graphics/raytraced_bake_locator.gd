# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Where a raytraced lightmap bake is found, and whether the match about to start is drawn with
## it. Draws nothing: the app keeps the wiring and makes the pages node that applies a bake.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

## The developer override naming a bake; the launcher's `-RtLightmaps` passes the environment one.
const RT_LIGHTMAPS_ARGUMENT := "--rt-lightmaps="
const RT_LIGHTMAPS_ENV := DevSwitches.RT_LIGHTMAPS


static func rt_lightmaps_from(arguments: PackedStringArray, environment: String) -> String:
	for argument: String in arguments:
		if argument.begins_with(RT_LIGHTMAPS_ARGUMENT):
			return argument.trim_prefix(RT_LIGHTMAPS_ARGUMENT).strip_edges()
	return environment.strip_edges()


## user:// is made absolute through the user folder; a relative path is taken from the project's
## root, as the launcher does, and stays res://, which reads in an editor run (not globalize_path).
static func rt_bake_root(dir: String) -> String:
	var root: String = dir.strip_edges().replace("\\", "/")
	if root.is_empty():
		return ""
	if root.begins_with("user://"):
		root = OS.get_user_data_dir().replace("\\", "/").path_join(root.trim_prefix("user://"))
	elif root.is_relative_path() and not root.begins_with("res://"):
		root = "res://" + root
	return root.simplify_path()


## `raytraced` when the saved setting or the developer override (on for the run, whatever is saved)
## asks AND `raytraced_bake_for` finds a bake for the map; else `original`, `why` naming the failure.
## The pages node may still refuse the bake at map load, which also leaves the original lighting.
static func lighting_for_match(fixture: String, saved: String, override_dir: String) -> Dictionary:
	var decided: Dictionary = {"lighting": "original", "map": fixture, "dir": "", "split": {}, "why": ""}
	var overridden: bool = not override_dir.strip_edges().is_empty()
	if saved != "raytraced" and not overridden:
		decided["why"] = "the setting is original"
		return decided
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(fixture)
	if entry == null or not entry.is_map():
		decided["why"] = "%s is not a map, so it has no raytraced bake" % fixture
		return decided
	var bake: Dictionary = raytraced_bake_for(fixture, override_dir)
	if str(bake["dir"]).is_empty():
		decided["why"] = "no raytraced bake: %s" % str(bake["reason"])
		return decided
	decided["lighting"] = "raytraced"
	decided["dir"] = str(bake["dir"])
	decided["split"] = rt_sun_split_from(str(bake["dir"]))
	decided["why"] = "the bake in %s%s" % [str(bake["dir"]), " (the developer override turns raytraced on for this run; the saved setting is %s and unchanged)" % saved if saved != "raytraced" else ""]
	return decided


## THE ONE PLACE a bake is looked for; a shipped or cached bake belongs here, after the override.
## The override's bake serves the map its bake.json names, or any map when it names none. The
## pages are checked against the map at load (map_lightmap_pages.gd), not here.
static func raytraced_bake_for(map_id: String, override_dir: String) -> Dictionary:
	var root: String = rt_bake_root(override_dir)
	if root.is_empty():
		return {"dir": "", "reason": "none is shipped or cached for %s yet; only the developer override (--rt-lightmaps, SMOKING_RT_LIGHTMAPS, the launcher's -RtLightmaps) names one" % map_id}
	var index_path: String = root.path_join("bake.json")
	if not FileAccess.file_exists(index_path):
		return {"dir": "", "reason": "the developer override names %s, which holds no bake.json" % root}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(index_path)) != OK or not (json.data is Dictionary):
		return {"dir": "", "reason": "the developer override's %s is not a JSON object" % index_path}
	var named: String = str((json.data as Dictionary).get("map_id", ""))
	if not named.is_empty() and named != map_id:
		return {"dir": "", "reason": "the developer override's bake is for %s, not %s" % [named, map_id]}
	return {"dir": root, "reason": ""}


## The bake's own sun split (a sun_split_cache.gd file): `ok` only when the verdict is "live" and
## the file exists. map_sun_shadows.gd checks it against the map when it reads it.
static func rt_sun_split_from(dir: String) -> Dictionary:
	var found: Dictionary = {"ok": false, "reason": "", "file": "", "cache_dir": "", "key": ""}
	var root: String = rt_bake_root(dir)
	if root.is_empty():
		found["reason"] = "no bake"
		return found
	var index_path: String = root.path_join("bake.json")
	if not FileAccess.file_exists(index_path):
		found["reason"] = "no %s" % index_path
		return found
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(index_path)) != OK or not (json.data is Dictionary):
		found["reason"] = "%s is not a JSON object" % index_path
		return found
	var split_value: Variant = (json.data as Dictionary).get("sun_split")
	if not (split_value is Dictionary):
		found["reason"] = "no sun_split in the bake"
		return found
	var split: Dictionary = split_value
	if str(split.get("verdict", "")) != "live":
		found["reason"] = "the bake's sun_split verdict is \"%s\", not live" % str(split.get("verdict", ""))
		return found
	var file: String = str(split.get("file", "")).strip_edges()
	var cache_dir: String = root.path_join(str(split.get("dir", "")).strip_edges().replace("\\", "/")).simplify_path()
	if file.is_empty() or not FileAccess.file_exists(cache_dir.path_join(file)):
		found["reason"] = "the bake's sun_split file %s is missing" % cache_dir.path_join(file)
		return found
	found["ok"] = true
	found["file"] = file
	found["cache_dir"] = cache_dir
	found["key"] = str(split.get("key", ""))
	return found
