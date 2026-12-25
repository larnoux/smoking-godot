# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Keep the importer's existing generation lock open for reading until process exit.
## The live handle prevents exclusive replacement even if timestamps or process IDs
## would suggest the generation is idle.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

## "" once the open succeeds.
var reason: String = ContentAbi.LEASE_UNAVAILABLE
var path: String = ""
var generation_id: String = ""
var detail: String = ""

var _file: FileAccess = null


## Always returns a lease; ask `is_held()`. `generation_id` must be `hex64`, so a caller cannot
## reach outside `leases/`.
static func acquire(store_root: String, generation_id: String) -> RefCounted:
	var lease := new()
	lease.generation_id = generation_id
	var root := store_root.replace("\\", "/")
	while root.length() > 1 and root.ends_with("/") and not root.ends_with(":/"):
		root = root.substr(0, root.length() - 1)
	if not ContentAbi.is_hex64(generation_id):
		lease.detail = "generation id is not hex64"
		return lease
	lease.path = root.path_join("leases").path_join(generation_id + ".lock")
	if not FileAccess.file_exists(lease.path):
		lease.detail = "no lease file"
		return lease
	var file := FileAccess.open(lease.path, FileAccess.READ)
	if file == null:
		lease.detail = "open error %d" % FileAccess.get_open_error()
		return lease
	lease._file = file
	lease.reason = ""
	return lease


func is_held() -> bool:
	return _file != null


## Safe to call twice.
func release() -> void:
	if _file != null:
		_file.close()
	_file = null
