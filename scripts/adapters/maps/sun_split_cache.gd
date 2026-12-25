extends RefCounted
## The on-disk cache of `sun_split_builder.gd`'s result for one map, sun and geometry, so
## only a map's first load with the option on pays for the build. "weak_sun" is cached
## too. All static and off the scene tree, so the builder's thread may `write`; `read`
## answers {"ok": false, "error"} on a bad file and never crashes.

const _File = preload("res://scripts/adapters/maps/sun/sun_cache_file.gd")

const DIRECTORY := "user://sun_shadows"
const FORMAT_VERSION := 1
## Always in the key. Bump it whenever a change to sun_split_builder.gd could alter a
## byte of its result; the builder's suite pins that file's hash.
const ALGORITHM_VERSION := "split-1"
## "SGSS" read as a big-endian number.
const MAGIC := 0x53475353
const EXTENSION := "sgs"
const FIELDS: Array[String] = ["t", "v2"]
const VERDICTS: Array[String] = ["live", "weak_sun"]
## The builder's SCALE: v2 is this many times the page in each direction.
const _V_SCALE := 4
const _TEXEL_BYTES := {"t": 3, "v2": _V_SCALE * _V_SCALE}
const _PAYLOAD_FIELDS: Array[String] = ["key", "inputs", "verdict", "k_rgb", "explained", "pairs", "t_scale", "raw_sha256", "pages"]


## The sun in hundredths of a degree and the reach rounded, so a float that prints
## differently keys the same. `inputs`: {trace_algorithm, bsp_sha256, degrees,
## elevation, deviance, reach, geometry_digest}; ALGORITHM_VERSION is added here.
static func normalize_inputs(inputs: Dictionary) -> Dictionary:
	return {
		"algorithm": ALGORITHM_VERSION,
		"trace_algorithm": str(inputs.get("trace_algorithm", "")),
		"bsp_sha256": str(inputs.get("bsp_sha256", "")),
		"degrees_x100": roundi(float(inputs.get("degrees", 0.0)) * 100.0),
		"elevation_x100": roundi(float(inputs.get("elevation", 0.0)) * 100.0),
		"deviance_x100": roundi(float(inputs.get("deviance", 0.0)) * 100.0),
		"reach": roundi(float(inputs.get("reach", 0.0))),
		"geometry_digest": str(inputs.get("geometry_digest", "")),
	}


## SHA-256 (hex) over the normalised inputs.
static func key_for(inputs: Dictionary) -> String:
	return _File.key_of(normalize_inputs(inputs))


## `<directory>/<first 12 of the bsp sha256>_<first 16 of the key>.sgs`.
static func path_for(key: String, bsp_sha256: String, directory: String = DIRECTORY) -> String:
	return _File.path_for(directory, bsp_sha256, key, EXTENSION)


## SHA-256 over what the result holds: the verdict and the fit numbers, then the page keys, sizes and the
## two raw arrays, in order.
static func raw_digest(result: Dictionary) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	var numbers: Array = [str(result.get("verdict", "")), _floats(result.get("k_rgb", [])), float(result.get("explained", 0.0)),
		int(result.get("pairs", 0)), float(result.get("t_scale", 0.0))]
	hashing.update(var_to_bytes(numbers))
	_File.hash_pages(hashing, result.get("pages", []), FIELDS)
	return hashing.finish().hex_encode()


static func _floats(value: Variant) -> Array:
	var out: Array = []
	if value is Array:
		for item: Variant in value:
			out.append(float(item))
	return out


## `result` is the builder's `result()`; `header` is {"key", "inputs": what key_for took}.
## Through a temporary file, so a reader never sees half a file. Returns {"ok", "error",
## "bytes", "write_us"}.
static func write(path: String, header: Dictionary, result: Dictionary) -> Dictionary:
	var started := Time.get_ticks_usec()
	var verdict := str(result.get("verdict", ""))
	if not VERDICTS.has(verdict):
		return _File.write_failed("no verdict to write: \"%s\"" % verdict, started)
	var entries: Array = _File.compress_pages(result.get("pages", []), FIELDS)
	var inputs: Dictionary = header.get("inputs", {})
	var payload := {"key": str(header.get("key", "")), "inputs": normalize_inputs(inputs), "verdict": verdict,
		"k_rgb": _floats(result.get("k_rgb", [])), "explained": float(result.get("explained", 0.0)),
		"pairs": int(result.get("pairs", 0)), "t_scale": float(result.get("t_scale", 0.0)),
		"raw_sha256": raw_digest(result), "pages": entries}
	return _File.write(path, MAGIC, FORMAT_VERSION, payload, started)


## `expect`: {"key", "inputs", "pages": [{key, w, h}] in page order}. Returns {"ok",
## "result" (the builder's shape, {} when not ok), "error", "read_us", "decompress_us"}.
## A "live" file must match the expected pages page for page.
static func read(path: String, expect: Dictionary) -> Dictionary:
	var started := Time.get_ticks_usec()
	var opened: Dictionary = _File.read_payload(path, MAGIC, FORMAT_VERSION, _PAYLOAD_FIELDS, str(expect.get("key", "")),
		normalize_inputs(expect.get("inputs", {})))
	if not bool(opened["ok"]):
		return _read_failed(str(opened["error"]), started, 0)
	var payload: Dictionary = opened["payload"]
	var verdict := str(payload["verdict"])
	if typeof(payload["verdict"]) != TYPE_STRING or not VERDICTS.has(verdict):
		return _read_failed("verdict unknown: \"%s\"" % verdict, started, 0)
	if not payload["k_rgb"] is Array or (payload["k_rgb"] as Array).size() != 3 or typeof(payload["explained"]) != TYPE_FLOAT \
			or typeof(payload["pairs"]) != TYPE_INT or typeof(payload["t_scale"]) != TYPE_FLOAT:
		return _read_failed("fit numbers malformed", started, 0)
	for value: Variant in payload["k_rgb"] as Array:
		if typeof(value) != TYPE_FLOAT:
			return _read_failed("fit numbers malformed", started, 0)
	if not payload["pages"] is Array or not expect.get("pages") is Array:
		return _read_failed("pages missing", started, 0)
	var entries: Array = payload["pages"]
	var wanted: Array = expect["pages"]
	if verdict == "weak_sun":
		if not entries.is_empty():
			return _read_failed("page count %d, a weak_sun file holds none" % entries.size(), started, 0)
	elif entries.size() != wanted.size():
		return _read_failed("page count %d, expected %d" % [entries.size(), wanted.size()], started, 0)
	var parsed := Time.get_ticks_usec()
	var decoded: Dictionary = _File.decode_pages(entries, wanted, FIELDS, _TEXEL_BYTES)
	if not bool(decoded["ok"]):
		return _read_failed(str(decoded["error"]), started, Time.get_ticks_usec() - parsed)
	var pages: Array[Dictionary] = decoded["pages"]
	var decompressed := Time.get_ticks_usec()
	var result := {"verdict": verdict, "k_rgb": _floats(payload["k_rgb"]), "explained": float(payload["explained"]),
		"pairs": int(payload["pairs"]), "t_scale": float(payload["t_scale"]), "pages": pages}
	if raw_digest(result) != str(payload["raw_sha256"]):
		return _read_failed("hash mismatch", started, decompressed - parsed)
	return {"ok": true, "result": result, "error": "", "read_us": parsed - started, "decompress_us": decompressed - parsed}


static func _read_failed(reason: String, started: int, decompress_us: int) -> Dictionary:
	return {"ok": false, "result": {}, "error": reason, "read_us": Time.get_ticks_usec() - started, "decompress_us": decompress_us}


## Deletes this map's other `.sgs` files (named `<bsp_prefix>_...`) than `keep_path`. An
## empty prefix deletes nothing. Returns the number removed.
static func prune(directory: String, keep_path: String, bsp_prefix: String) -> int:
	return _File.prune(directory, keep_path, bsp_prefix, EXTENSION)
