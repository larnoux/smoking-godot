extends RefCounted
## The one file format of the sun caches (.sge, .sgs): the `tagged_file.gd` header, a u64 payload
## size so a truncated file is told apart at once, then var_to_bytes of the cache's Dictionary, no
## objects. Files already on players' disks must keep reading. Per page, in order: {key, w, h},
## then per field its ZSTD bytes and `<field>_size`. Static and scene-free, so a builder's driver
## thread may `write`; no read crashes on a bad file.

const TaggedFile = preload("res://scripts/adapters/files/tagged_file.gd")

## The tagged header and the payload size.
const HEADER_BYTES := 16
## A payload larger than this is not ours (the largest real one is a few MB).
const MAX_PAYLOAD := 1 << 30


## SHA-256 hex of `normalized`'s values joined by "|", in their order.
static func key_of(normalized: Dictionary) -> String:
	var parts := PackedStringArray()
	for value: Variant in normalized.values():
		parts.append(str(value))
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update("|".join(parts).to_utf8_buffer())
	return hashing.finish().hex_encode()


static func path_for(directory: String, bsp_sha256: String, key: String, extension: String) -> String:
	return "%s/%s_%s.%s" % [directory, bsp_sha256.substr(0, 12), key.substr(0, 16), extension]


static func hash_pages(hashing: HashingContext, pages: Array, fields: Array[String]) -> void:
	hashing.update(("pages=%d;" % pages.size()).to_utf8_buffer())
	for raw_item: Variant in pages:
		var item: Dictionary = raw_item
		hashing.update(("%s:%d:%d;" % [str(item["key"]), int(item["w"]), int(item["h"])]).to_utf8_buffer())
		for field: String in fields:
			var bytes: PackedByteArray = item[field]
			hashing.update(("%d;" % bytes.size()).to_utf8_buffer())
			if bytes.size() > 0:
				hashing.update(bytes)


static func compress_pages(pages: Array, fields: Array[String]) -> Array:
	var entries: Array = []
	for raw_item: Variant in pages:
		var item: Dictionary = raw_item
		var entry := {"key": str(item["key"]), "w": int(item["w"]), "h": int(item["h"])}
		for field: String in fields:
			var raw: PackedByteArray = item[field]
			entry[field] = raw.compress(FileAccess.COMPRESSION_ZSTD) if raw.size() > 0 else PackedByteArray()
			entry[field + "_size"] = raw.size()
		entries.append(entry)
	return entries


## Through a temporary file renamed over `path`, so a reader never sees half a file. `started`
## is the caller's Time.get_ticks_usec() at its start, for write_us.
static func write(path: String, magic: int, version: int, payload: Dictionary, started: int) -> Dictionary:
	var body: PackedByteArray = var_to_bytes(payload)
	var make_error := DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if make_error != OK and not DirAccess.dir_exists_absolute(path.get_base_dir()):
		return write_failed("cannot create %s (%d)" % [path.get_base_dir(), make_error], started)
	var temporary := path + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return write_failed("cannot write %s (%d)" % [temporary, FileAccess.get_open_error()], started)
	TaggedFile.write_header(file, magic, version)
	file.store_64(body.size())
	file.store_buffer(body)
	var store_error := file.get_error()
	var length: int = file.get_length()
	file.close()
	if store_error != OK:
		DirAccess.remove_absolute(temporary)
		return write_failed("writing %s failed (%d)" % [temporary, store_error], started)
	var rename_error := DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary), ProjectSettings.globalize_path(path))
	if rename_error != OK:
		DirAccess.remove_absolute(temporary)
		return write_failed("cannot rename %s over %s (%d)" % [temporary, path, rename_error], started)
	return {"ok": true, "error": "", "bytes": length, "write_us": Time.get_ticks_usec() - started}


static func write_failed(reason: String, started: int) -> Dictionary:
	return {"ok": false, "error": reason, "bytes": 0, "write_us": Time.get_ticks_usec() - started}


## `inputs` is the cache's normalize_inputs of the expected inputs; the stored ones must match
## exactly, as must the non-empty `key`.
static func read_payload(path: String, magic: int, version: int, required: Array[String], key: String, inputs: Dictionary) -> Dictionary:
	if not FileAccess.file_exists(path):
		return _refused("no file")
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _refused("cannot open (%d)" % FileAccess.get_open_error())
	var length: int = file.get_length()
	var header: Dictionary = TaggedFile.read_header(file, magic, version, HEADER_BYTES)
	var refused: String = header["refusal"]
	if refused == TaggedFile.REFUSED_SHORT:
		file.close()
		return _refused("truncated: %d bytes" % length)
	if refused == TaggedFile.REFUSED_TAG:
		file.close()
		return _refused("bad magic")
	if refused == TaggedFile.REFUSED_VERSION:
		file.close()
		return _refused("format version %d, expected %d" % [int(header["version"]), version])
	var declared: int = file.get_64()
	if declared <= 0 or declared > MAX_PAYLOAD or HEADER_BYTES + declared != length:
		file.close()
		return _refused("truncated or padded: payload says %d bytes, file has %d" % [declared, length - HEADER_BYTES])
	var body: PackedByteArray = file.get_buffer(declared)
	file.close()
	var stored: Variant = bytes_to_var(body)
	if not stored is Dictionary:
		return _refused("payload unreadable")
	var payload: Dictionary = stored
	for field: String in required:
		if not payload.has(field):
			return _refused("payload lacks %s" % field)
	if typeof(payload["key"]) != TYPE_STRING or str(payload["key"]) != key or str(payload["key"]).is_empty():
		return _refused("key differs")
	if not payload["inputs"] is Dictionary or not same_inputs(payload["inputs"] as Dictionary, inputs):
		return _refused("inputs differ")
	return {"ok": true, "payload": payload, "error": ""}


## The caller has checked the page counts. `texel_bytes`: per field, raw bytes per page texel
## (a field at 4x the page each way, one byte a sample, is 16).
static func decode_pages(entries: Array, wanted: Array, fields: Array[String], texel_bytes: Dictionary) -> Dictionary:
	var pages: Array[Dictionary] = []
	for index: int in entries.size():
		if not entries[index] is Dictionary or not wanted[index] is Dictionary:
			return _refused("page %d unreadable" % index)
		var entry: Dictionary = entries[index]
		var want: Dictionary = wanted[index]
		if str(entry.get("key", "")) != str(want.get("key", "")) or int(entry.get("w", -1)) != int(want.get("w", -2)) \
				or int(entry.get("h", -1)) != int(want.get("h", -2)):
			return _refused("page %d differs (key or size)" % index)
		var w: int = int(entry["w"])
		var h: int = int(entry["h"])
		var item := {"key": str(entry["key"]), "w": w, "h": h}
		for field: String in fields:
			var size: int = w * h * int(texel_bytes[field])
			var packed: Variant = entry.get(field)
			if not packed is PackedByteArray or int(entry.get(field + "_size", -1)) != size:
				return _refused("page %d %s: declared size wrong" % [index, field])
			var raw: PackedByteArray = (packed as PackedByteArray).decompress(size, FileAccess.COMPRESSION_ZSTD)
			if raw.size() != size:
				return _refused("page %d %s: decompressed %d bytes, expected %d" % [index, field, raw.size(), size])
			item[field] = raw
		pages.append(item)
	return {"ok": true, "pages": pages, "error": ""}


static func _refused(reason: String) -> Dictionary:
	return {"ok": false, "error": reason}


static func same_inputs(stored: Dictionary, wanted: Dictionary) -> bool:
	if stored.size() != wanted.size():
		return false
	for key: Variant in wanted.keys():
		if not stored.has(key) or typeof(stored[key]) != typeof(wanted[key]) or stored[key] != wanted[key]:
			return false
	return true


## Deletes the same map's other files in `directory`; an empty prefix deletes nothing.
static func prune(directory: String, keep_path: String, bsp_prefix: String, extension: String) -> int:
	if bsp_prefix.is_empty():
		return 0
	var access := DirAccess.open(directory)
	if access == null:
		return 0
	var keep_name := keep_path.get_file()
	var keep_directory := ProjectSettings.globalize_path(keep_path.get_base_dir()).simplify_path()
	var here := ProjectSettings.globalize_path(directory).simplify_path()
	var removed := 0
	for name: String in access.get_files():
		if name.get_extension() != extension or not name.begins_with(bsp_prefix + "_"):
			continue
		if name == keep_name and keep_directory == here:
			continue
		if access.remove(name) == OK:
			removed += 1
	return removed
