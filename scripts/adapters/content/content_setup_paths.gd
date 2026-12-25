# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted

const ContentBoot := preload("res://scripts/adapters/content/content_boot.gd")
const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

const SOURCE_ARGUMENT := "--content-source"
const VENDOR_FOLDER := "SmokinGunsGodot"
const STORE_FOLDER := "content"
const PORTABLE_PREFERENCES := "user://portable-setup.cfg"
const ORIGINAL_FOLDER := "original"
const REPORT_FOLDER := "content-reports"
const INVALID_REQUEST := "invalid_request"
const REPORTS_KEPT := 20


static func local_data_dir() -> String:
	return _folder(OS.get_cache_dir())


## "" when `local_data_dir` is not absolute. Nothing is created.
static func default_store(local_data_dir: String) -> String:
	var base := _folder(local_data_dir)
	if base.is_empty():
		return ""
	if OS.get_environment("SG_WINDOWS_INSTALL") == "1":
		return _folder(OS.get_environment("SG_SETUP_APP_ROOT")).path_join("Content")
	return previous_store(base)


## The default store off a Windows install. A Windows install only reads it to find an earlier one: never import into it.
static func previous_store(base: String) -> String:
	var portable := bool(ProjectSettings.get_setting("installer/portable", false))
	if portable:
		var preferences := ConfigFile.new()
		if preferences.load(PORTABLE_PREFERENCES) == OK:
			var saved := _folder(String(preferences.get_value("setup", "store", "")))
			if saved.ends_with("/SmokinGunsGodot/compact47") and not saved.begins_with("//"):
				return saved
	return base.path_join(VENDOR_FOLDER).path_join("compact47" if portable else STORE_FOLDER)


## Where a download of the original game is unpacked; "" when `local_data_dir` is not absolute.
static func original_folder(local_data_dir: String) -> String:
	var base := _folder(local_data_dir)
	if base.is_empty():
		return ""
	if OS.get_environment("SG_WINDOWS_INSTALL") == "1":
		return _folder(OS.get_environment("SG_SETUP_APP_ROOT")).path_join("Cache/original")
	return base.path_join(VENDOR_FOLDER).path_join(ORIGINAL_FOLDER)


## `explicit`: the store came from `--content-store`.
static func store_for(user_arguments: PackedStringArray, local_data_dir: String) -> Dictionary:
	var parsed := ContentBoot.store_argument(user_arguments)
	if not parsed["ok"]:
		return parsed
	var given := String(parsed["value"])
	if not given.is_empty():
		return {"ok": true, "value": given, "explicit": true}
	var fallback := default_store(local_data_dir)
	if fallback.is_empty():
		return ContentAbi.fail(INVALID_REQUEST, "the game's local data folder is not known, so there is no default content store; start the game with %s=<an absolute folder> to choose one" % ContentBoot.STORE_ARGUMENT)
	return {"ok": true, "value": fallback, "explicit": false}


## The screen and the host both call this and nothing else, so they always name the same store.
static func process_store(user_arguments: PackedStringArray) -> Dictionary:
	return store_for(user_arguments, local_data_dir())


## "" when the argument is absent.
static func source_argument(user_arguments: PackedStringArray) -> Dictionary:
	var found := 0
	var value := ""
	var i := 0
	while i < user_arguments.size():
		var argument := user_arguments[i]
		if argument == SOURCE_ARGUMENT:
			found += 1
			if i + 1 >= user_arguments.size():
				return ContentAbi.fail(INVALID_REQUEST, "%s has no value" % SOURCE_ARGUMENT)
			value = user_arguments[i + 1]
			i += 1
		elif argument.begins_with(SOURCE_ARGUMENT + "="):
			found += 1
			value = argument.substr(SOURCE_ARGUMENT.length() + 1)
		i += 1
		if found > 1:
			return ContentAbi.fail(INVALID_REQUEST, "%s is given more than once" % SOURCE_ARGUMENT)
	if found == 0:
		return ContentAbi.ok("")
	var path := value.replace("\\", "/")
	if path.is_empty():
		return ContentAbi.fail(INVALID_REQUEST, "%s has an empty value" % SOURCE_ARGUMENT)
	if path.contains("://") or not path.is_absolute_path():
		return ContentAbi.fail(INVALID_REQUEST, "%s must be an absolute path, not '%s'" % [
			SOURCE_ARGUMENT, value])
	while path.length() > 1 and path.ends_with("/") and not path.ends_with(":/"):
		path = path.substr(0, path.length() - 1)
	return ContentAbi.ok(path)


## For `OS.set_restart_on_exit`, which adds nothing to the arguments it is given. The caller
## supplies the engine half: `OS.get_cmdline_args()` lacks the options the engine consumed.
## The setup and source arguments are dropped and the store is named once.
static func restart_arguments(engine_arguments: PackedStringArray, user_arguments: PackedStringArray,
		store: String) -> PackedStringArray:
	var kept := PackedStringArray()
	var store_at := -1
	var i := 0
	while i < user_arguments.size():
		var argument := user_arguments[i]
		if argument == ContentBoot.SETUP_ARGUMENT:
			pass
		elif argument == SOURCE_ARGUMENT:
			i += 1
		elif argument.begins_with(SOURCE_ARGUMENT + "="):
			pass
		elif argument == ContentBoot.STORE_ARGUMENT or argument.begins_with(ContentBoot.STORE_ARGUMENT + "="):
			if store_at < 0:
				store_at = kept.size()
			if argument == ContentBoot.STORE_ARGUMENT:
				i += 1
		else:
			kept.append(argument)
		i += 1
	var named := ContentBoot.STORE_ARGUMENT + "=" + store
	if store_at < 0:
		kept.append(named)
	else:
		kept.insert(store_at, named)
	var result := engine_arguments.duplicate()
	result.append("--")
	result.append_array(kept)
	return result


## "" when there is no safe place: a report must lie outside the source and the store. The
## importer refuses a store or report inside the source itself. Nothing is created.
static func report_path(user_data_dir: String, run_id: String, source: String = "",
		store: String = "") -> String:
	var base := _folder(user_data_dir)
	if base.is_empty() or not _is_token(run_id):
		return ""
	var folder := base.path_join(REPORT_FOLDER)
	for other: String in [source, store]:
		var root := _folder(other)
		if root.is_empty():
			continue
		if _same_or_inside(base, root) or _same_or_inside(folder, root):
			return ""
	var store_root := _folder(store)
	if not store_root.is_empty():
		if _same_or_inside(store_root, folder):
			return ""
		var source_root := _folder(source)
		if not source_root.is_empty() and _same_or_inside(source_root, store_root):
			return ""
	return folder.path_join(run_id + ".json")


## Returns how many it removed; never fails the caller. Touches only regular files named
## `<run id>.json` directly in the report folder, never a link, and nothing when the folder is
## itself a link or the base path holds `..`.
static func prune_reports(user_data_dir: String, keep: int = REPORTS_KEPT) -> int:
	var base := _folder(user_data_dir)
	if base.is_empty() or keep < 0 or base.split("/").has(".."):
		return 0
	var parent := DirAccess.open(base)
	if parent == null or not parent.dir_exists(REPORT_FOLDER) or parent.is_link(REPORT_FOLDER):
		return 0
	var folder := base.path_join(REPORT_FOLDER)
	var directory := DirAccess.open(folder)
	if directory == null:
		return 0
	var reports: Array[Dictionary] = []
	directory.list_dir_begin()
	var entry := directory.get_next()
	while not entry.is_empty():
		if not directory.current_is_dir() and not directory.is_link(entry) and _is_report_name(entry):
			reports.append({"name": entry, "time": FileAccess.get_modified_time(folder.path_join(entry))})
		entry = directory.get_next()
	directory.list_dir_end()
	reports.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["time"]) > int(b["time"]) or (int(a["time"]) == int(b["time"]) and String(a["name"]) > String(b["name"])))
	var removed := 0
	for position in range(keep, reports.size()):
		if DirAccess.remove_absolute(folder.path_join(String(reports[position]["name"]))) == OK:
			removed += 1
	return removed


## Also prunes old reports and removes one an earlier run left at the new path. "" when there
## is no safe path or the folder cannot be made.
static func prepare_report(user_data_dir: String, run_id: String, source: String = "",
		store: String = "") -> String:
	var path := report_path(user_data_dir, run_id, source, store)
	if path.is_empty():
		return ""
	prune_reports(user_data_dir)
	if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK:
		return ""
	if FileAccess.file_exists(path) and DirAccess.remove_absolute(path) != OK:
		return ""
	return path


## "" for anything but an absolute path.
static func _folder(path: String) -> String:
	var cleaned := path.replace("\\", "/")
	if cleaned.is_empty() or cleaned.contains("://") or not cleaned.is_absolute_path():
		return ""
	while cleaned.length() > 1 and cleaned.ends_with("/") and not cleaned.ends_with(":/"):
		cleaned = cleaned.substr(0, cleaned.length() - 1)
	return cleaned


## Windows paths do not care about case.
static func _same_or_inside(path: String, root: String) -> bool:
	var a := path.to_lower()
	var b := root.to_lower()
	if a == b:
		return true
	var prefix := b if b.ends_with("/") else b + "/"
	return a.begins_with(prefix)


static func _is_report_name(file_name: String) -> bool:
	return file_name.ends_with(".json") and _is_token(file_name.left(file_name.length() - 5))


## The importer's `RUN_ID`.
static func _is_token(token: String) -> bool:
	if token.is_empty() or token.length() > 64:
		return false
	for position in token.length():
		var code := token.unicode_at(position)
		var letter := (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
		var digit := code >= 48 and code <= 57
		if not (letter or digit or (position > 0 and (code == 95 or code == 45))):
			return false
	return true
