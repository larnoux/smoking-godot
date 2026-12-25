# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The content ABI this build reads, its schema ids and reason codes, and the shape checks
## every record shares. The contract is `tools/content_importer/contracts/V1_CONTRACT.md`;
## the reason codes are the same strings the Python side uses.
##
## Every record validator returns the same two shapes:
##   {"ok": true,  "value": <value>}
##   {"ok": false, "reason": "<code>", "path": "<JSON pointer of the offending field>"}
## A path of "" is the document itself.

const CONTENT_ABI := 1

const SELECTION_SCHEMA := "sg.content.selection/1"
const REGISTRATION_SCHEMA := "sg.content.registration/1"

## JSON numbers arrive as floats; this is the largest integer a float holds exactly.
const MAX_INT := 9007199254740991

const CAPABILITY_CLIENT := "client"
const CAPABILITY_SERVER := "server"
const CAPABILITIES: Array[String] = ["client", "server"]

const FILES_PREFIX := "files/"

## Only the generation's directory name is shortened to this many characters of its 64-hex
## id, so an installed path fits Windows' path limit. Equal to the importer's own constant.
const GENERATION_DIR_CHARS := 16

const UNSUPPORTED_SCHEMA := "unsupported_schema"
const MISSING_FIELD := "missing_field"
const UNKNOWN_FIELD := "unknown_field"
const WRONG_TYPE := "wrong_type"
const PATTERN_MISMATCH := "pattern_mismatch"
const OUT_OF_RANGE := "out_of_range"
const NOT_SORTED := "not_sorted"
const DUPLICATE_ENTRY := "duplicate_entry"
const DANGLING_REFERENCE := "dangling_reference"

const STORE_MISSING := "store_missing"
const SELECTION_MISSING := "selection_missing"
const SELECTION_BUSY := "selection_busy"
const SELECTION_CORRUPT := "selection_corrupt"
const GENERATION_MISSING := "generation_missing"
const REGISTRATION_MISSING := "registration_missing"
const REGISTRATION_UNREADABLE := "registration_unreadable"
const REGISTRATION_HASH_MISMATCH := "registration_hash_mismatch"
const REGISTRATION_INVALID := "registration_invalid"
const GENERATION_ID_MISMATCH := "generation_id_mismatch"
const CONTENT_ABI_MISMATCH := "content_abi_mismatch"
const NATIVE_FORMAT_MISMATCH := "native_format_mismatch"
const CAPABILITY_MISSING := "capability_missing"
const FILE_MISSING := "file_missing"
const FILE_SIZE_MISMATCH := "file_size_mismatch"
const FILE_HASH_MISMATCH := "file_hash_mismatch"
const UNLISTED_FILE := "unlisted_file"
const LINK_IN_GENERATION := "link_in_generation"
const LEASE_UNAVAILABLE := "lease_unavailable"
## A `--content-verify` argument that is not given once with the value `fast` or `full`.
const INVALID_CONTENT_VERIFY := "invalid_content_verify"

# The verified stamp, `<store>/checked/<generation dir name>.json`: written by a start that
# hashed every file and found it sound, trusted by a later start that finds every listed
# file's size and modified time unchanged.
const CHECKED_SCHEMA := "sg.content.checked/1"
const CHECKED_DIR := "checked"
## `fast` (the default) trusts a matching stamp; `full` hashes regardless and rewrites it.
const VERIFY_FAST := "fast"
const VERIFY_FULL := "full"
const VERIFY_MODES: Array[String] = ["fast", "full"]
## What a start did about the files' bytes. `unchecked`: the caller asked for no hashing.
const CHECKED_HASHED := "hashed"
const CHECKED_STAMP := "stamp"
const CHECKED_UNCHECKED := "unchecked"
## A stamp is not written while any listed file was modified less than this many seconds
## before the start: a change in the same second as the stamped one would look unchanged.
const STAMP_RACY_SECONDS := 2

const _MAX_PATH_BYTES := 240
const _FORBIDDEN_PATH_CHARS := ":*?\"<>|"
const _DEVICE_STEMS: Array[String] = [
	"con", "prn", "aux", "nul",
	"conin$", "conout$",
	"com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
	"lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
]


static func ok(value: Variant) -> Dictionary:
	return {"ok": true, "value": value}


static func fail(reason: String, path: String) -> Dictionary:
	return {"ok": false, "reason": reason, "path": path}


## A JSON pointer segment appended to `base` (`~` and `/` in a key are escaped).
static func join(base: String, segment: Variant) -> String:
	var text := str(segment).replace("~", "~0").replace("/", "~1")
	return "%s/%s" % [base, text]


## Lowercase only.
static func is_hex64(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.length() != 64:
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if not ((c >= 48 and c <= 57) or (c >= 97 and c <= 102)):
			return false
	return true


static func is_asset_id(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.is_empty():
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if c < 0x20 or c == 0x7f:
			return false
	return true


## Printable ASCII only (nothing needs Unicode normalization), no upper case, and nothing
## Windows refuses or reinterprets: a device name, a trailing dot or space, a drive or UNC.
static func is_rel_path(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.is_empty() or text.to_utf8_buffer().size() > _MAX_PATH_BYTES:
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if c < 0x20 or c > 0x7e or c == 0x5c:
			return false
		if c >= 65 and c <= 90:
			return false
		if _FORBIDDEN_PATH_CHARS.find(char(c)) != -1:
			return false
	if text.begins_with("/"):
		return false
	for segment in text.split("/", true):
		var part: String = segment
		if part.is_empty() or part == "." or part == "..":
			return false
		if part.ends_with(".") or part.ends_with(" "):
			return false
		# Windows opens `con .txt` as the console: the stem ends at the first dot,
		# trailing spaces ignored.
		if _DEVICE_STEMS.has(part.get_slice(".", 0).rstrip(" ")):
			return false
	return true


## A float is accepted only when integral. A bool or string, or a fractional, infinite or
## NaN float, is `wrong_type`; a number outside the range is `out_of_range`.
static func coerce_int(value: Variant, minimum: int, maximum: int, path: String) -> Dictionary:
	var number: int
	match typeof(value):
		TYPE_INT:
			number = value
		TYPE_FLOAT:
			var f: float = value
			if is_nan(f) or is_inf(f) or f != floorf(f):
				return fail(WRONG_TYPE, path)
			if f < float(minimum) or f > float(maximum):
				return fail(OUT_OF_RANGE, path)
			number = int(f)
		_:
			return fail(WRONG_TYPE, path)
	if number < minimum or number > maximum:
		return fail(OUT_OF_RANGE, path)
	return ok(number)


## `^[a-z][a-z0-9_]*$`: kinds, reasons and profile ids.
static func is_lower_id(value: Variant) -> bool:
	return _matches(value, false)


## `^[a-z0-9][a-z0-9_.-]*$` and also a one-segment `rel_path`: these ids become directory
## names.
static func is_module_id(value: Variant) -> bool:
	return _matches(value, true) and is_rel_path(value)


static func _matches(value: Variant, module_form: bool) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text: String = value
	if text.is_empty():
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		var lower := c >= 97 and c <= 122
		var digit := c >= 48 and c <= 57
		if i == 0:
			if not (lower or (module_form and digit)):
				return false
		elif not (lower or digit or c == 95 or (module_form and (c == 46 or c == 45))):
			return false
	return true


## Reports in the Python `records.validate` order: `schema`, then a missing required field,
## then an unknown one in ascending key order. `schema` is "" for a nested object.
static func check_object(data: Dictionary, schema: String, required: Array, optional: Array,
		path: String) -> Dictionary:
	if schema != "":
		if not data.has("schema"):
			return fail(MISSING_FIELD, join(path, "schema"))
		if typeof(data["schema"]) != TYPE_STRING:
			return fail(WRONG_TYPE, join(path, "schema"))
		if data["schema"] != schema:
			return fail(UNSUPPORTED_SCHEMA, join(path, "schema"))
	for field: Variant in required:
		if not data.has(field):
			return fail(MISSING_FIELD, join(path, field))
	var keys: Array = data.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return str(a) < str(b))
	for key: Variant in keys:
		if typeof(key) != TYPE_STRING or not (required.has(key) or optional.has(key)):
			return fail(UNKNOWN_FIELD, join(path, key))
	return ok(null)


## A `predicate` failure is `pattern_mismatch`; a non-string is `wrong_type`.
static func text_field(data: Dictionary, key: String, path: String,
		predicate: Callable = Callable()) -> Dictionary:
	var at := join(path, key)
	if typeof(data[key]) != TYPE_STRING:
		return fail(WRONG_TYPE, at)
	if predicate.is_valid() and not predicate.call(data[key]):
		return fail(PATTERN_MISMATCH, at)
	return ok(String(data[key]))


static func hex_field(data: Dictionary, key: String, path: String) -> Dictionary:
	return text_field(data, key, path, is_hex64)


static func int_field(data: Dictionary, key: String, path: String, minimum: int,
		maximum: int) -> Dictionary:
	return coerce_int(data[key], minimum, maximum, join(path, key))


static func string_array(value: Variant, path: String, predicate: Callable) -> Dictionary:
	if typeof(value) != TYPE_ARRAY:
		return fail(WRONG_TYPE, path)
	var out: Array[String] = []
	var items: Array = value
	for i in items.size():
		var at := join(path, i)
		if typeof(items[i]) != TYPE_STRING:
			return fail(WRONG_TYPE, at)
		if not predicate.call(items[i]):
			return fail(PATTERN_MISMATCH, at)
		out.append(String(items[i]))
	return ok(out)


## An unknown value is `out_of_range` at the element, as for a Python schema enum. Order and
## repeats are not checked.
static func capability_list(value: Variant, path: String, min_items: int) -> Dictionary:
	if typeof(value) != TYPE_ARRAY:
		return fail(WRONG_TYPE, path)
	var items: Array = value
	if items.size() < min_items:
		return fail(OUT_OF_RANGE, path)
	var out: Array[String] = []
	for i in items.size():
		var at := join(path, i)
		if typeof(items[i]) != TYPE_STRING:
			return fail(WRONG_TYPE, at)
		if not CAPABILITIES.has(items[i]):
			return fail(OUT_OF_RANGE, at)
		out.append(String(items[i]))
	return ok(out)


## Strictly ascending: a descent is `not_sorted`, a repeat `duplicate_entry`, both at the
## index of the second item.
static func check_ascending(items: Array, key_of: Callable, path: String) -> Dictionary:
	for i in range(1, items.size()):
		var before: Variant = key_of.call(items[i - 1])
		var after: Variant = key_of.call(items[i])
		if after < before:
			return fail(NOT_SORTED, join(path, i))
		if after == before:
			return fail(DUPLICATE_ENTRY, join(path, i))
	return ok(null)
