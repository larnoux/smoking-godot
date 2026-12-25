# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Planning estimates include a copy of the 1.36 GB generation for filesystems
## without hard links, temporary map work and the compressed and unpacked source.
const Paths := preload("res://scripts/adapters/content/content_setup_paths.gd")
const BUILD := 3600000000
const ORIGINAL := 1200000000


static func fits_path(store: String) -> bool:
	# Leave room for the longest generated map path and the short run identifier.
	return store.to_utf16_buffer().size() <= 94 * 2


static func measure(store: String, download: bool) -> Dictionary:
	if not fits_path(store):
		return {"ok": false, "message": "This location is too long for map setup. Choose a shorter folder in Installation options before selecting your original files."}
	var original := Paths.original_folder(Paths.local_data_dir()) if download else ""
	return estimate(store, original, _available)


static func estimate(store: String, original: String, probe: Callable) -> Dictionary:
	var volumes: Dictionary = {}
	for folder: String in [store, original]:
		if folder.is_empty():
			continue
		var key := folder.left(2).to_upper() if folder.substr(1, 1) == ":" else folder
		if not volumes.has(key):
			volumes[key] = {"free": int(probe.call(folder)), "need": 0}
		volumes[key]["need"] += BUILD if folder == store else ORIGINAL
	var messages := PackedStringArray()
	var ok := true
	for key: String in volumes:
		var need: int = volumes[key]["need"]
		var free: int = volumes[key]["free"]
		if free < 0:
			messages.append("%s  Allow %.1f GB. Free space unavailable." % [key, need / 1e9])
		elif free < need:
			ok = false
			messages.append("%s  Free another %.1f GB, then check again. %.1f GB available." % [
				key, ceilf((need - free) / 1e8) / 10, free / 1e9])
		else:
			messages.append("%s  Allow %.1f GB during setup · %.1f GB free" % [key, need / 1e9, free / 1e9])
	return {"ok": ok, "message": "\n".join(messages)}


static func _available(folder: String) -> int:
	var parent := folder
	while not parent.is_empty():
		if DirAccess.dir_exists_absolute(parent):
			var volume := DirAccess.open(parent)
			return volume.get_space_left() if volume != null else -1
		var next := parent.get_base_dir()
		if next == parent:
			break
		parent = next
	return -1
