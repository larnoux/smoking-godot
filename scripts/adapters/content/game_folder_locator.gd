# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Suggest local game folders for setup. Only importer inspect can confirm support.
## Stay on the system drive because probing a network drive can block until SMB times out.

const NAME_HINT := "smokin"
const GAME_DIRECTORY := "smokinguns"
const BASE_DIRECTORY := "baseq3"
const ARCHIVE_EXTENSION := "pk3"
const APP_SUFFIX := ".app"
const APP_INNER: Array[String] = ["Contents/Resources", "Contents/MacOS"]
## Per directory listing: entries read, and matching child names kept.
const MAX_ENTRIES := 4096
const MAX_MATCHES := 16
const ENVIRONMENT_VARIABLES: Array[String] = ["ProgramFiles(x86)", "ProgramFiles", "ProgramW6432",
	"LOCALAPPDATA", "SystemDrive", "USERPROFILE", "OneDrive", "HOME", "XDG_DATA_HOME"]
const UNIX_PLATFORMS: Array[String] = ["Linux", "FreeBSD", "NetBSD", "OpenBSD", "BSD"]


## Pure text, most likely first. `platform` is `OS.get_name()`; `extra` goes in front.
static func candidates(platform: String, environment: Dictionary, extra: PackedStringArray = PackedStringArray()) -> PackedStringArray:
	var raw := PackedStringArray()
	raw.append_array(extra)
	if platform == "Windows":
		raw.append_array(_windows_candidates(environment))
	elif platform == "macOS":
		raw.append_array(_mac_candidates(environment))
	elif UNIX_PLATFORMS.has(platform):
		raw.append_array(_unix_candidates(environment))
	var result := PackedStringArray()
	var seen := {}
	var fold := _folds_case(platform)
	for path in raw:
		_add(result, seen, _folder(path), fold)
	return result


## Directly holds `smokinguns/` and `baseq3/`, each with a `.pk3` file; names without case.
static func looks_like_game_folder(folder: String) -> bool:
	var root := _folder(folder)
	if root.is_empty() or not DirAccess.dir_exists_absolute(root):
		return false
	var directory := DirAccess.open(root)
	if directory == null:
		return false
	var game := ""
	var base := ""
	directory.list_dir_begin()
	var entry := directory.get_next()
	var read := 0
	while not entry.is_empty() and read < MAX_ENTRIES:
		read += 1
		if directory.current_is_dir():
			var lower := entry.to_lower()
			if lower == GAME_DIRECTORY and game.is_empty():
				game = entry
			elif lower == BASE_DIRECTORY and base.is_empty():
				base = entry
		entry = directory.get_next()
	directory.list_dir_end()
	if game.is_empty() or base.is_empty():
		return false
	return _has_archive(root.path_join(game)) and _has_archive(root.path_join(base))


## Looks no deeper than two levels of children named with "smokin", and a macOS bundle's inner
## folders.
static func probe(folders: PackedStringArray) -> PackedStringArray:
	var found := PackedStringArray()
	var seen := {}
	var fold := _folds_case(OS.get_name())
	for folder in folders:
		var root := _folder(folder)
		if root.is_empty() or not DirAccess.dir_exists_absolute(root):
			continue
		if looks_like_game_folder(root):
			_add(found, seen, root, fold)
			continue
		for child in _hinted_children(root):
			var path := root.path_join(child)
			if looks_like_game_folder(path):
				_add(found, seen, path, fold)
				continue
			for grandchild in _hinted_children(path):
				var inner := path.path_join(grandchild)
				if looks_like_game_folder(inner):
					_add(found, seen, inner, fold)
			if child.to_lower().ends_with(APP_SUFFIX):
				for relative in APP_INNER:
					var bundled := path.path_join(relative)
					if looks_like_game_folder(bundled):
						_add(found, seen, bundled, fold)
	return found


static func locate(extra: PackedStringArray = PackedStringArray()) -> PackedStringArray:
	var environment := {}
	for variable in ENVIRONMENT_VARIABLES:
		if OS.has_environment(variable):
			environment[variable] = OS.get_environment(variable)
	return probe(candidates(OS.get_name(), environment, extra))


static func _windows_candidates(environment: Dictionary) -> PackedStringArray:
	var result := PackedStringArray()
	for variable in ["ProgramFiles(x86)", "ProgramFiles", "ProgramW6432"]:
		result.append(_join(_value(environment, variable), ""))
	result.append(_join(_value(environment, "LOCALAPPDATA"), "Programs"))
	var drive := _value(environment, "SystemDrive")
	if drive.length() == 2 and drive[1] == ":" and _is_letter(drive.unicode_at(0)):
		result.append(drive + "/Games")
		result.append(drive + "/")
	var profile := _value(environment, "USERPROFILE")
	var one_drive := _value(environment, "OneDrive")
	result.append(_join(profile, "Desktop"))
	result.append(_join(one_drive, "Desktop"))
	result.append(_join(profile, "Downloads"))
	result.append(_join(profile, "Documents"))
	result.append(_join(one_drive, "Documents"))
	result.append(_join(profile, "Games"))
	result.append(_join(profile, ""))
	return result


static func _unix_candidates(environment: Dictionary) -> PackedStringArray:
	var home := _value(environment, "HOME")
	var result := PackedStringArray()
	result.append(_join(home, "Games"))
	result.append(_join(home, "games"))
	result.append(_join(home, "Downloads"))
	result.append(_join(home, "Desktop"))
	var data_home := _join(_value(environment, "XDG_DATA_HOME"), "")
	result.append(data_home if not data_home.is_empty() else _join(home, ".local/share"))
	for fixed in ["/usr/share/games", "/usr/local/share/games", "/usr/local/games", "/usr/games", "/opt"]:
		result.append(fixed)
	result.append(_join(home, ""))
	return result


static func _mac_candidates(environment: Dictionary) -> PackedStringArray:
	var home := _value(environment, "HOME")
	var result := PackedStringArray()
	result.append("/Applications")
	for relative in ["Applications", "Games", "Downloads", "Desktop", "Documents", "Library/Application Support", ""]:
		result.append(_join(home, relative))
	return result


static func _value(environment: Dictionary, name: String) -> String:
	var value: Variant = environment.get(name, "")
	return value if value is String else ""


## "" when `base` is not an absolute folder.
static func _join(base: String, relative: String) -> String:
	var root := _folder(base)
	if root.is_empty():
		return ""
	return root if relative.is_empty() else root.path_join(relative)


static func _add(list: PackedStringArray, seen: Dictionary, path: String, fold: bool) -> void:
	if path.is_empty():
		return
	var key := path.to_lower() if fold else path
	if seen.has(key):
		return
	seen[key] = true
	list.append(path)


## Windows and macOS file systems ignore case by default.
static func _folds_case(platform: String) -> bool:
	return platform == "Windows" or platform == "macOS"


## Sorted, so the answer does not depend on the listing order.
static func _hinted_children(folder: String) -> PackedStringArray:
	var names := PackedStringArray()
	if not DirAccess.dir_exists_absolute(folder):
		return names
	var directory := DirAccess.open(folder)
	if directory == null:
		return names
	directory.list_dir_begin()
	var entry := directory.get_next()
	var read := 0
	while not entry.is_empty() and read < MAX_ENTRIES:
		read += 1
		if directory.current_is_dir() and entry.to_lower().contains(NAME_HINT):
			names.append(entry)
		entry = directory.get_next()
	directory.list_dir_end()
	names.sort()
	return names.slice(0, MAX_MATCHES)


static func _has_archive(folder: String) -> bool:
	var directory := DirAccess.open(folder)
	if directory == null:
		return false
	directory.list_dir_begin()
	var entry := directory.get_next()
	var read := 0
	var found := false
	while not entry.is_empty() and read < MAX_ENTRIES:
		read += 1
		if not directory.current_is_dir() and entry.get_extension().to_lower() == ARCHIVE_EXTENSION:
			found = true
			break
		entry = directory.get_next()
	directory.list_dir_end()
	return found


## "" for a `scheme://` path and for a UNC path, whose server may not answer for many seconds.
static func _folder(path: String) -> String:
	var cleaned := path.strip_edges().replace("\\", "/")
	if cleaned.is_empty() or cleaned.contains("://") or cleaned.begins_with("//") or not cleaned.is_absolute_path():
		return ""
	if cleaned.split("/").has(".."):
		return ""
	while cleaned.length() > 1 and cleaned.ends_with("/") and not cleaned.ends_with(":/"):
		cleaned = cleaned.substr(0, cleaned.length() - 1)
	return cleaned


static func _is_letter(code: int) -> bool:
	return (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
