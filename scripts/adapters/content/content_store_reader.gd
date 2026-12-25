# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Validate only the selected generation without mounting it or trying a newer one.
## A failure's path identifies the file on disk.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")
const ContentSelection := preload("res://scripts/domain/content/content_selection.gd")
const ContentRegistration := preload("res://scripts/domain/content/content_registration.gd")
const ContentCompatibility := preload("res://scripts/domain/content/content_compatibility.gd")
const GenerationLease := preload("res://scripts/adapters/content/generation_lease.gd")

## An atomic replace of a selection file refuses a concurrent open for an instant, so the
## open is retried a bounded number of times.
const SELECTION_OPEN_TRIES := 20
const SELECTION_OPEN_DELAY_MSEC := 10
## A selection is about 150 bytes; anything this large is not one.
const MAX_SELECTION_BYTES := 65536
## Refused without being read.
const MAX_REGISTRATION_BYTES := 16 * 1024 * 1024
## Fewer files than this are hashed one after the other: the pool is not worth waking.
const HASH_PARALLEL_MIN_FILES := 2
## A verified stamp is about 400 bytes; anything this large is not one.
const MAX_STAMP_BYTES := 4096


## `which` is "active" or "previous".
static func read_selection(store_root: String, which: String) -> Dictionary:
	var root := _normal(store_root)
	if which != "active" and which != "previous":
		return _fail(ContentAbi.SELECTION_MISSING, root, "unknown selection '%s'" % which)
	if not DirAccess.dir_exists_absolute(root):
		return _fail(ContentAbi.STORE_MISSING, root)
	var path := root.path_join(which + ".json")
	var file: FileAccess = null
	var last_error := OK
	for attempt in SELECTION_OPEN_TRIES:
		file = FileAccess.open(path, FileAccess.READ)
		if file != null:
			break
		last_error = FileAccess.get_open_error()
		if last_error == ERR_FILE_NOT_FOUND or last_error == ERR_FILE_BAD_PATH:
			return _fail(ContentAbi.SELECTION_MISSING, path)
		if attempt + 1 < SELECTION_OPEN_TRIES:
			OS.delay_msec(SELECTION_OPEN_DELAY_MSEC)
	if file == null:
		return _fail(ContentAbi.SELECTION_BUSY, path,
			"open refused %d times (error %d)" % [SELECTION_OPEN_TRIES, last_error])
	var length := file.get_length()
	if length <= 0 or length > MAX_SELECTION_BYTES:
		return _fail(ContentAbi.SELECTION_CORRUPT, path, "size %d" % length)
	var bytes := file.get_buffer(length)
	file.close()
	if bytes.size() != length:
		return _fail(ContentAbi.SELECTION_CORRUPT, path, "short read")
	var parsed := _parse_object(bytes)
	if not parsed["ok"]:
		return _fail(ContentAbi.SELECTION_CORRUPT, path, String(parsed["detail"]))
	var record := ContentSelection.from_dictionary(parsed["value"])
	if not record["ok"]:
		var reason := String(record["reason"])
		var detail := "%s at %s" % [reason, record["path"]]
		if reason == ContentAbi.UNSUPPORTED_SCHEMA:
			return _fail(ContentAbi.UNSUPPORTED_SCHEMA, path, detail)
		return _fail(ContentAbi.SELECTION_CORRUPT, path, detail)
	return {"ok": true, "value": record["value"], "path": path}


## The lease is taken before validating, so a repair cannot replace the generation between
## the two, and released on any later failure. Keep the returned `"lease"` until the process
## exits. `stamp_mode` "" is exactly `validate_generation`.
static func open_selected(store_root: String, which: String, runtime: Dictionary,
		verify_files: bool, stamp_mode: String = "", now_seconds: int = -1) -> Dictionary:
	var selected := read_selection(store_root, which)
	if not selected["ok"]:
		return selected
	var record: Dictionary = selected["value"]
	var lease: RefCounted = GenerationLease.acquire(store_root, record["generation_id"])
	if not lease.is_held():
		return _fail(ContentAbi.LEASE_UNAVAILABLE, lease.path, lease.detail)
	var validated := _validate(store_root, record, runtime, verify_files, stamp_mode, now_seconds)
	if not validated["ok"]:
		lease.release()
		return validated
	validated["selection"] = record
	validated["lease"] = lease
	return validated


## Stops at the first failure. Links, unlisted files, and each listed file's presence and size
## are always checked; `verify_files` switches off only the hashing, so a file altered without
## changing its size is then accepted. Never reads or writes a verified stamp.
static func validate_generation(store_root: String, selection: Dictionary, runtime: Dictionary,
		verify_files: bool) -> Dictionary:
	return _validate(store_root, selection, runtime, verify_files, "", -1)


## `validate_generation` with hashing, where a fitting stamp lets a `fast` start skip the
## hashing. A stamp is a witness of file sizes and modified times, not of bytes, and never turns
## a refusal into an acceptance: the structure checks still run. `now_seconds` -1 is the clock.
static func validate_generation_stamped(store_root: String, selection: Dictionary,
		runtime: Dictionary, stamp_mode: String, now_seconds: int = -1) -> Dictionary:
	return _validate(store_root, selection, runtime, true, stamp_mode, now_seconds)


static func _validate(store_root: String, selection: Dictionary, runtime: Dictionary,
		verify_files: bool, stamp_mode: String, now_seconds: int) -> Dictionary:
	var root := _normal(store_root)
	var chosen := ContentSelection.from_dictionary(selection)
	if not chosen["ok"]:
		return _fail(ContentAbi.SELECTION_CORRUPT, root,
			"%s at %s" % [chosen["reason"], chosen["path"]])
	var record: Dictionary = chosen["value"]
	var generation_id: String = record["generation_id"]
	var generation_dir := root.path_join("generations").path_join(generation_id.left(ContentAbi.GENERATION_DIR_CHARS))
	if not DirAccess.dir_exists_absolute(generation_dir):
		return _fail(ContentAbi.GENERATION_MISSING, generation_dir)
	var generation_access := DirAccess.open(generation_dir)
	if generation_access == null:
		return _fail(ContentAbi.GENERATION_MISSING, generation_dir, "cannot be opened")
	if generation_access.is_link(generation_dir):
		return _fail(ContentAbi.LINK_IN_GENERATION, generation_dir, "the generation directory")

	var registration_path := generation_dir.path_join("registration.json")
	if not FileAccess.file_exists(registration_path):
		return _fail(ContentAbi.REGISTRATION_MISSING, registration_path)
	if generation_access.is_link(registration_path):
		return _fail(ContentAbi.LINK_IN_GENERATION, registration_path, "registration.json")
	var file := FileAccess.open(registration_path, FileAccess.READ)
	if file == null:
		return _fail(ContentAbi.REGISTRATION_UNREADABLE, registration_path,
			"open error %d" % FileAccess.get_open_error())
	var length := file.get_length()
	if length > MAX_REGISTRATION_BYTES:
		file.close()
		return _fail(ContentAbi.REGISTRATION_INVALID, registration_path,
			"%d bytes is more than %d" % [length, MAX_REGISTRATION_BYTES])
	var bytes := file.get_buffer(length)
	file.close()
	if bytes.size() != length:
		return _fail(ContentAbi.REGISTRATION_UNREADABLE, registration_path, "short read")
	if _sha256_of(bytes) != record["registration_sha256"]:
		return _fail(ContentAbi.REGISTRATION_HASH_MISMATCH, registration_path)

	var parsed := _parse_object(bytes)
	if not parsed["ok"]:
		return _fail(ContentAbi.REGISTRATION_INVALID, registration_path,
			String(parsed["detail"]))
	var registration := ContentRegistration.from_dictionary(parsed["value"])
	if not registration["ok"]:
		var reason := String(registration["reason"])
		var detail := "%s at %s" % [reason, registration["path"]]
		if reason == ContentAbi.UNSUPPORTED_SCHEMA:
			return _fail(ContentAbi.UNSUPPORTED_SCHEMA, registration_path, detail)
		return _fail(ContentAbi.REGISTRATION_INVALID, registration_path, detail, reason)
	var value: Dictionary = registration["value"]

	if value["generation_id"] != generation_id:
		return _fail(ContentAbi.GENERATION_ID_MISMATCH, registration_path,
			"registration names %s, selection names %s" % [value["generation_id"], generation_id])

	var reasons := ContentCompatibility.check(value, runtime)
	if not reasons.is_empty():
		var refused := _fail(String(reasons[0]), registration_path,
			"incompatible: %s" % ", ".join(reasons))
		refused["reasons"] = reasons
		return refused

	var files: Array = value["files"]
	var stamp := {}
	if verify_files and ContentAbi.VERIFY_MODES.has(stamp_mode):
		stamp = {"root": root, "mode": stamp_mode, "generation_id": generation_id,
			"registration_sha256": record["registration_sha256"], "files": files.size(),
			"now": now_seconds if now_seconds >= 0 else int(Time.get_unix_time_from_system())}
	var failure := _check_files(generation_dir, files, verify_files, stamp)
	if not failure.is_empty():
		return failure
	var result := {"ok": true, "value": value, "generation_dir": generation_dir,
		"files_checked": files.size(), "files_verified": files.size() if verify_files else 0,
		"checked": ContentAbi.CHECKED_HASHED if verify_files else ContentAbi.CHECKED_UNCHECKED,
		"stamp_state": "none", "stamp_note": ""}
	if stamp.is_empty():
		return result
	if stamp.get("hit", false):
		result["checked"] = ContentAbi.CHECKED_STAMP
		result["files_verified"] = 0
		result["stamp_state"] = "hit"
		return result
	var written := _write_stamp(stamp)
	result["stamp_state"] = written["state"]
	result["stamp_note"] = written["note"]
	return result


## `{}` when all is well. Adds `stat_ok`, `racy`, `stat_sha256` and, when a fast stamp fits,
## `hit` to a non-empty `stamp`; the modified times are read before any file is hashed.
static func _check_files(generation_dir: String, files: Array, hash_files: bool,
		stamp: Dictionary = {}) -> Dictionary:
	# One walk of the whole directory, never into a link. A link anywhere ends it before any
	# file is read through it; whatever cannot be listed is reported as unlisted below.
	var found: Array[String] = []
	var links: Array[String] = []
	_collect_files(generation_dir, "", found, links)
	if not links.is_empty():
		links.sort()
		return _fail(ContentAbi.LINK_IN_GENERATION, generation_dir.path_join(links[0]), links[0])
	if not stamp.is_empty():
		_read_modified_times(generation_dir, files, stamp)
		if stamp["mode"] == ContentAbi.VERIFY_FAST and stamp["stat_ok"] and _stamp_fits(stamp):
			stamp["hit"] = true
			hash_files = false
	var listed := {}
	# Hashing is a second pass over the files before the first structural failure, so a hash
	# mismatch of an earlier file wins over a missing or resized later one, as an interleaved
	# loop would report.
	var structure_failure := {}
	var hashable := files.size()
	for index in files.size():
		var entry: Dictionary = files[index]
		listed[entry["path"]] = true
		var path := generation_dir.path_join(entry["path"])
		# One open answers presence and size; `file_exists` is asked only after a failed open, to
		# tell "not there" from "there but refused": asked first, it costs a start noticeably.
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			var open_error := FileAccess.get_open_error()
			if not FileAccess.file_exists(path):
				structure_failure = _fail(ContentAbi.FILE_MISSING, path, entry["path"])
			else:
				structure_failure = _fail(ContentAbi.FILE_MISSING, path,
					"%s (open error %d)" % [entry["path"], open_error])
		else:
			var size := file.get_length()
			file.close()
			if size != entry["size"]:
				structure_failure = _fail(ContentAbi.FILE_SIZE_MISMATCH, path,
					"%s is %d bytes, registration says %d" % [entry["path"], size, entry["size"]])
		if not structure_failure.is_empty():
			hashable = index
			break
	if hash_files:
		var mismatch := _first_hash_mismatch(generation_dir, files, hashable)
		if mismatch >= 0:
			var entry: Dictionary = files[mismatch]
			return _fail(ContentAbi.FILE_HASH_MISMATCH, generation_dir.path_join(entry["path"]),
				entry["path"])
	if not structure_failure.is_empty():
		return structure_failure
	found.sort()
	for relative in found:
		if relative != "registration.json" and not listed.has(relative):
			return _fail(ContentAbi.UNLISTED_FILE, generation_dir.path_join(relative), relative)
	return {}


## The lowest mismatching index below `count`, or -1: the same answer as hashing in order. An
## unreadable file mismatches. Each pool task writes only its own slot, and the pool is waited
## for, so no task outlives the call.
static func _first_hash_mismatch(generation_dir: String, files: Array, count: int) -> int:
	if count <= 0:
		return -1
	if count < HASH_PARALLEL_MIN_FILES or OS.get_processor_count() < 2:
		for index in count:
			var entry: Dictionary = files[index]
			if FileAccess.get_sha256(generation_dir.path_join(entry["path"])) != entry["sha256"]:
				return index
		return -1
	var sound: Array = []
	sound.resize(count)
	var hash_one := func(position: int) -> void:
		var entry: Dictionary = files[position]
		sound[position] = FileAccess.get_sha256(generation_dir.path_join(entry["path"])) == entry["sha256"]
	var group := WorkerThreadPool.add_group_task(hash_one, count, -1, true, "content file hashing")
	WorkerThreadPool.wait_for_group_task_completion(group)
	for index in count:
		if sound[index] != true:
			return index
	return -1


## Metadata only: no file is opened. `racy`: a file changed within `STAMP_RACY_SECONDS` of
## `now`, or later, where a same-size change in the same second would look unchanged.
static func _read_modified_times(generation_dir: String, files: Array, stamp: Dictionary) -> void:
	var now: int = stamp["now"]
	var lines := PackedStringArray()
	var known := true
	var racy := false
	for entry: Dictionary in files:
		var modified := FileAccess.get_modified_time(generation_dir.path_join(entry["path"]))
		if modified <= 0:
			known = false
			break
		if now - modified < ContentAbi.STAMP_RACY_SECONDS:
			racy = true
		lines.append("%s\t%d\t%d\n" % [entry["path"], entry["size"], modified])
	stamp["stat_ok"] = known
	stamp["racy"] = racy
	stamp["stat_sha256"] = _sha256_of("".join(lines).to_utf8_buffer()) if known else ""


static func _stamp_path(stamp: Dictionary) -> String:
	var id: String = stamp["generation_id"]
	return String(stamp["root"]).path_join(ContentAbi.CHECKED_DIR).path_join(
		id.left(ContentAbi.GENERATION_DIR_CHARS) + ".json")


## Anything but an exact match on every field, a damaged stamp included, is false.
static func _stamp_fits(stamp: Dictionary) -> bool:
	var file := FileAccess.open(_stamp_path(stamp), FileAccess.READ)
	if file == null:
		return false
	var length := file.get_length()
	if length <= 0 or length > MAX_STAMP_BYTES:
		return false
	var bytes := file.get_buffer(length)
	file.close()
	var parsed := _parse_object(bytes)
	if not parsed["ok"]:
		return false
	var found: Dictionary = parsed["value"]
	if found.size() != 6:
		return false
	for key: String in ["schema", "generation_id", "registration_sha256", "store", "stat_sha256"]:
		if not found.has(key) or typeof(found[key]) != TYPE_STRING:
			return false
	if not found.has("files") or (typeof(found["files"]) != TYPE_FLOAT and typeof(found["files"]) != TYPE_INT):
		return false
	return found["schema"] == ContentAbi.CHECKED_SCHEMA \
		and found["generation_id"] == stamp["generation_id"] \
		and found["registration_sha256"] == stamp["registration_sha256"] \
		and found["store"] == stamp["root"] \
		and int(found["files"]) == int(stamp["files"]) \
		and found["stat_sha256"] == stamp["stat_sha256"]


## Never an error. A temporary file renamed over the stamp leaves one whole stamp when two
## processes write at once.
static func _write_stamp(stamp: Dictionary) -> Dictionary:
	if not stamp["stat_ok"]:
		return {"state": "no_time", "note": "no stamp was written (a listed file has no known modified time); the next start hashes every file"}
	if stamp["racy"]:
		return {"state": "racy", "note": ""}
	var directory := String(stamp["root"]).path_join(ContentAbi.CHECKED_DIR)
	if not DirAccess.dir_exists_absolute(directory):
		DirAccess.make_dir_recursive_absolute(directory)
		if not DirAccess.dir_exists_absolute(directory):
			return _unwritable("%s cannot be created" % directory)
	var document := {"schema": ContentAbi.CHECKED_SCHEMA, "generation_id": stamp["generation_id"],
		"registration_sha256": stamp["registration_sha256"], "store": stamp["root"],
		"files": stamp["files"], "stat_sha256": stamp["stat_sha256"]}
	var temporary := directory.path_join(".%s.%d_%d_%d.tmp" % [
		String(stamp["generation_id"]).left(ContentAbi.GENERATION_DIR_CHARS), OS.get_process_id(),
		Time.get_ticks_usec(), randi()])
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return _unwritable("%s cannot be written, error %d" % [directory, FileAccess.get_open_error()])
	var stored := file.store_string(JSON.stringify(document, "", true) + "\n")
	file.close()
	if not stored:
		DirAccess.remove_absolute(temporary)
		return _unwritable("%s cannot be written, disk error" % directory)
	if DirAccess.rename_absolute(temporary, _stamp_path(stamp)) != OK:
		DirAccess.remove_absolute(temporary)
		# A concurrent start renaming at the same moment is no failure when its stamp stands.
		if not _stamp_fits(stamp):
			return _unwritable("%s cannot be replaced" % _stamp_path(stamp))
	return {"state": "written", "note": ""}


static func _unwritable(why: String) -> Dictionary:
	return {"state": "unwritable", "note": "no stamp was written (%s); the next start hashes every file" % why}


## Hidden files included. A link goes to `links` and is never followed. A directory that
## cannot be opened is listed as an entry, so content nobody can enumerate is never accepted.
static func _collect_files(base: String, relative: String, into: Array[String],
		links: Array[String]) -> void:
	var here := base if relative.is_empty() else base.path_join(relative)
	var directory := DirAccess.open(here)
	if directory == null:
		into.append(relative)
		return
	directory.include_hidden = true
	var prefix := "" if relative.is_empty() else relative + "/"
	for entry in directory.get_files():
		if directory.is_link(here.path_join(entry)):
			links.append(prefix + entry)
		else:
			into.append(prefix + entry)
	for entry in directory.get_directories():
		if directory.is_link(here.path_join(entry)):
			links.append(prefix + entry)
		else:
			_collect_files(base, prefix + entry, into, links)


static func _parse_object(bytes: PackedByteArray) -> Dictionary:
	# `get_string_from_utf8` quietly substitutes U+FFFD for bytes that are not UTF-8, so the text
	# must encode back to exactly the bytes it came from.
	var text := bytes.get_string_from_utf8()
	if text.to_utf8_buffer() != bytes:
		return {"ok": false, "detail": "not valid UTF-8"}
	var json := JSON.new()
	if json.parse(text) != OK:
		return {"ok": false, "detail": "json line %d: %s" % [json.get_error_line(),
			json.get_error_message()]}
	if typeof(json.data) != TYPE_DICTIONARY:
		return {"ok": false, "detail": "not an object"}
	return {"ok": true, "value": json.data}


static func _sha256_of(bytes: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		hashing.update(bytes)
	return hashing.finish().hex_encode()


static func _normal(path: String) -> String:
	var text := path.replace("\\", "/")
	while text.length() > 1 and text.ends_with("/") and not text.ends_with(":/"):
		text = text.substr(0, text.length() - 1)
	return text


static func _fail(reason: String, path: String, detail: String = "",
		record_reason: String = "") -> Dictionary:
	var result := {"ok": false, "reason": reason, "path": path, "detail": detail}
	if not record_reason.is_empty():
		result["record_reason"] = record_reason
	return result
