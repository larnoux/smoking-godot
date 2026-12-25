# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Plan and mount installed maps. Refuse uncertainty instead of silently skipping a pack.
## Keep preloads inside the content directories so the pack child can load this script.

const MODE_INSTALLED := "installed"

const ACTION_NONE := "none"
const ACTION_MOUNT := "mount"
const ACTION_REFUSE := "refuse"

## The engine prints nothing on a failed mount, so the detail is the absolute path.
const MAP_PACK_MOUNT_FAILED := "map_pack_mount_failed"
const MAP_PACK_UNMOUNTABLE_HERE := "map_pack_unmountable_here"
const MAP_SET_INVALID := "map_set_invalid"

## Staged beside the executable by `build_release.ps1`; a generation's maps replace it.
const LEGACY_MAP_PACK_NAME := "MapData.pck"


## The fields that do not apply to the action are empty (false, "", 0).
static func plan(mode: String, is_editor: bool, map_set: Dictionary) -> Dictionary:
	if mode != MODE_INSTALLED:
		return _plan(ACTION_NONE)
	var malformed := _malformed(map_set)
	if not malformed.is_empty():
		return _refuse(MAP_SET_INVALID, "the resolver's map set is malformed: %s" % malformed)
	if not map_set["ok"]:
		return _refuse(map_set["reason"], map_set["detail"])
	if not map_set["installed"]:
		return _plan(ACTION_NONE)
	# The mount would walk the whole project, and the loose lane files would silently win a
	# shared path over the generation's maps. To allow it, change only this branch.
	if is_editor:
		return _refuse(MAP_PACK_UNMOUNTABLE_HERE,
			"an editor or --script run cannot mount a generation's map pack (the loose map lane would win silently and the mount would index the whole project); start an exported build, or a generation without maps")
	var made := _plan(ACTION_MOUNT)
	made["skip_legacy_map_pack"] = true
	made["pack_path"] = map_set["pack_path"]
	made["map_count"] = (map_set["map_ids"] as Array).size()
	return made


## `replace_files` is false: nothing in a data pack may shadow a file the build carries. The
## engine's `false` covers a missing file and a non-pack alike, so the caller gets the path.
static func mount(pack_path: String) -> Dictionary:
	if ProjectSettings.load_resource_pack(pack_path, false):
		return {"ok": true}
	return {"ok": false, "reason": MAP_PACK_MOUNT_FAILED, "detail": pack_path}


static func _plan(action: String) -> Dictionary:
	return {"action": action, "skip_legacy_map_pack": false, "pack_path": "", "map_count": 0,
		"reason": "", "detail": ""}


static func _refuse(reason: String, detail: String) -> Dictionary:
	var made := _plan(ACTION_REFUSE)
	made["reason"] = reason
	made["detail"] = detail
	return made


## "" when `map_set` has the documented shape, else what is wrong with it.
static func _malformed(map_set: Dictionary) -> String:
	if typeof(map_set.get("ok")) != TYPE_BOOL:
		return "no boolean ok"
	if not map_set["ok"]:
		if typeof(map_set.get("reason")) != TYPE_STRING or String(map_set["reason"]).is_empty():
			return "a refusal without a reason"
		if typeof(map_set.get("detail")) != TYPE_STRING:
			return "a refusal without a detail"
		return ""
	if typeof(map_set.get("installed")) != TYPE_BOOL:
		return "no boolean installed"
	if not map_set["installed"]:
		return ""
	if typeof(map_set.get("pack_path")) != TYPE_STRING or not String(map_set["pack_path"]).is_absolute_path():
		return "no absolute pack_path"
	if typeof(map_set.get("record_path")) != TYPE_STRING or not String(map_set["record_path"]).is_absolute_path():
		return "no absolute record_path"
	if typeof(map_set.get("map_ids")) != TYPE_ARRAY or (map_set["map_ids"] as Array).is_empty():
		return "no map_ids"
	for id: Variant in map_set["map_ids"]:
		if typeof(id) != TYPE_STRING or String(id).is_empty():
			return "a map id that is not a non-empty string"
	return ""
