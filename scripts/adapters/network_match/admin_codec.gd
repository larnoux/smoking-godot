# SPDX-License-Identifier: GPL-2.0-or-later
## The server admin panel's wire: who the host is (`MSG_HOST_*`), one command (`MSG_ADMIN`), its
## verdict, the whole admin state and the maps a client can load.
extends RefCounted

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_ADMIN: int = WireCommon.MSG_ADMIN
const MSG_ADMIN_RESULT: int = WireCommon.MSG_ADMIN_RESULT
const MSG_SERVER_CONFIG: int = WireCommon.MSG_SERVER_CONFIG
const MSG_MAPS_REPORT: int = WireCommon.MSG_MAPS_REPORT
const MSG_HOST_CHALLENGE: int = WireCommon.MSG_HOST_CHALLENGE
const MSG_HOST_PROOF: int = WireCommon.MSG_HOST_PROOF
const MSG_HOST_GRANTED: int = WireCommon.MSG_HOST_GRANTED
const MAX_ACTORS: int = WireCommon.MAX_ACTORS
const MAX_U32: int = WireCommon.MAX_U32

## Refused before Godot is asked to parse it.
const MAX_ADMIN_BYTES: int = 512
const MAX_ADMIN_TOKEN: int = 48
const MAX_HOST_BYTES: int = 128
const HOST_TOKEN_BYTES: int = 32
## Far past any honest state; checked on both ends.
const MAX_SERVER_CONFIG_BYTES: int = 65536
## The panel pools its rows to these, so a state past them is refused, not drawn short.
const MAX_CONFIG_OPTIONS: int = 16
const MAX_CONFIG_MAPS: int = 96
const MAX_CONFIG_PENDING: int = 32
## Bodies, skills, one option's choices.
const MAX_CONFIG_LIST: int = 16
const MAX_CONFIG_TEXT: int = 96
## Deeper than the schema ever goes.
const MAX_CONFIG_DEPTH: int = 8

## Exactly these. A client adds its own `viewer_slot`; `bot_names` stays on the server.
const SERVER_CONFIG_KEYS: PackedStringArray = ["revision", "gametype", "has_teams", "map_id", "capacity", "team_names", "scores", "seats", "models", "skills", "options", "maps", "pending", "apply_countdown_ms", "apply_when"]
const CONFIG_SEAT_KEYS: PackedStringArray = ["slot", "kind", "occupied", "id", "name", "side", "model", "skill"]
const CONFIG_SEAT_KINDS: PackedStringArray = ["human", "bot", "closed"]
const CONFIG_OPTION_KEYS: PackedStringArray = ["id", "label", "kind", "value", "choices", "min", "max", "step", "live"]
const CONFIG_OPTION_KINDS: PackedStringArray = ["choice", "range", "toggle"]
## Only what the server knows; label and levelshot come from the client's own catalogue.
const CONFIG_MAP_KEYS: PackedStringArray = ["id", "playable", "reason", "missing_for"]
const CONFIG_PENDING_KEYS: PackedStringArray = ["id", "command", "text", "by"]
## "" is nothing waiting for the match to end.
const CONFIG_APPLY_WHEN: PackedStringArray = ["", "match_end"]


static func encode_host_challenge(nonce: PackedByteArray) -> PackedByteArray:
	return WireCommon.encode_control(MSG_HOST_CHALLENGE, {"nonce": nonce})


static func decode_host_challenge(bytes: PackedByteArray) -> PackedByteArray:
	return _host_bytes(bytes, MSG_HOST_CHALLENGE, "nonce")


static func encode_host_proof(proof: PackedByteArray) -> PackedByteArray:
	return WireCommon.encode_control(MSG_HOST_PROOF, {"proof": proof})


static func decode_host_proof(bytes: PackedByteArray) -> PackedByteArray:
	return _host_bytes(bytes, MSG_HOST_PROOF, "proof")


static func encode_host_granted() -> PackedByteArray:
	return PackedByteArray([MSG_HOST_GRANTED])


static func decode_host_granted(bytes: PackedByteArray) -> bool:
	return bytes == encode_host_granted()


static func _host_bytes(bytes: PackedByteArray, message: int, key: String) -> PackedByteArray:
	if WireCommon.message_id(bytes) != message or bytes.size() > MAX_HOST_BYTES:
		return PackedByteArray()
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.size() != 1 or typeof(data.get(key)) != TYPE_PACKED_BYTE_ARRAY:
		return PackedByteArray()
	var held: PackedByteArray = data[key]
	return held if held.size() == HOST_TOKEN_BYTES else PackedByteArray()


## `request` is echoed in the verdict; `command` is shaped by `AdminCommand.SHAPES`.
static func encode_admin(request: int, command: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_ADMIN, {"request": clampi(request, 0, MAX_U32), "command": command})


## {} for anything but one well-formed command. Structure only: whether it is allowed is
## `AdminCommand.refusal`'s, against the server's state.
static func decode_admin(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_ADMIN or bytes.size() > MAX_ADMIN_BYTES:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.size() != 2 or not data.has("request") or not data.has("command"):
		return {}
	var request: Variant = data["request"]
	if typeof(request) != TYPE_INT or int(request) < 0 or int(request) > MAX_U32:
		return {}
	if not _admin_command_valid(data["command"]):
		return {}
	return {"request": int(request), "command": (data["command"] as Dictionary).duplicate(true)}


## Also holds a server config's staged changes to the shape of an incoming command.
static func _admin_command_valid(command: Variant) -> bool:
	if not command is Dictionary:
		return false
	var data: Dictionary = command
	var op: Variant = data.get("op")
	if typeof(op) != TYPE_STRING or not AdminCommand.SHAPES.has(op):
		return false
	var shape: Dictionary = AdminCommand.SHAPES[op]
	if data.size() != shape.size() + 1:
		return false
	for key: String in shape:
		if not data.has(key):
			return false
		var value: Variant = data[key]
		var want: int = shape[key]
		if want == TYPE_NIL:
			if not _admin_value_valid(value):
				return false
			continue
		if typeof(value) != want:
			return false
		if want == TYPE_STRING and not _admin_token(value):
			return false
		if key == "slot" and (int(value) < 0 or int(value) >= MAX_ACTORS):
			return false
		if key == "side" and not AdminCommand.SIDES.has(str(value)):
			return false
		if key == "when" and not AdminCommand.WHEN.has(str(value)):
			return false
	return true


static func _admin_token(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and not str(value).is_empty() and str(value).length() <= MAX_ADMIN_TOKEN


## `set_option`'s value.
static func _admin_value_valid(value: Variant) -> bool:
	match typeof(value):
		TYPE_BOOL, TYPE_INT:
			return true
		TYPE_FLOAT:
			return is_finite(float(value))
		TYPE_STRING:
			return _admin_token(value)
	return false


## `reason` is `AdminCommand.refusal`'s token, "" when accepted.
static func encode_admin_result(request: int, accepted: bool, reason: String) -> PackedByteArray:
	return WireCommon.encode_control(MSG_ADMIN_RESULT, {"request": clampi(request, 0, MAX_U32), "accepted": accepted, "reason": reason})


static func decode_admin_result(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_ADMIN_RESULT or bytes.size() > MAX_ADMIN_BYTES:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.size() != 3 or not data.has("request") or not data.has("accepted") or not data.has("reason"):
		return {}
	var request: Variant = data["request"]
	if typeof(request) != TYPE_INT or int(request) < 0 or int(request) > MAX_U32:
		return {}
	if typeof(data["accepted"]) != TYPE_BOOL or typeof(data["reason"]) != TYPE_STRING:
		return {}
	if str(data["reason"]).length() > MAX_ADMIN_TOKEN:
		return {}
	return {"request": int(request), "accepted": bool(data["accepted"]), "reason": str(data["reason"])}


## `admin_state()` slimmed to the wire's keys. Empty past MAX_SERVER_CONFIG_BYTES: the caller
## sends nothing.
static func encode_server_config(state: Dictionary) -> PackedByteArray:
	var slim: Dictionary = state.duplicate(true)
	slim.erase("viewer_slot")
	slim.erase("bot_names")
	# A state that never staged anything may lack the key, and the wire's key set is exact.
	if not slim.has("apply_when"):
		slim["apply_when"] = ""
	if slim.get("maps") is Array:
		var rows: Array = []
		for row: Variant in (slim["maps"] as Array):
			if row is Dictionary:
				var map_row: Dictionary = row
				map_row.erase("label")
				map_row.erase("levelshot_path")
			rows.append(row)
		slim["maps"] = rows
	var bytes: PackedByteArray = WireCommon.encode_control(MSG_SERVER_CONFIG, slim)
	if bytes.size() > MAX_SERVER_CONFIG_BYTES:
		return PackedByteArray()
	return bytes


## {} for anything malformed, never clipped: a client indexes its seat pool with it, and keeps
## the state it had.
static func decode_server_config(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_SERVER_CONFIG or bytes.size() > MAX_SERVER_CONFIG_BYTES:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty() or not _config_plain(data, 0):
		return {}
	if not _config_keys(data, SERVER_CONFIG_KEYS):
		return {}
	if not _config_int(data["revision"], 0, MAX_U32) or not _config_text(data["gametype"]) or typeof(data["has_teams"]) != TYPE_BOOL or not _config_text(data["map_id"]):
		return {}
	if not _config_int(data["capacity"], 0, MAX_ACTORS) or not _config_int(data["apply_countdown_ms"], 0, MAX_U32):
		return {}
	if typeof(data["apply_when"]) != TYPE_STRING or not CONFIG_APPLY_WHEN.has(str(data["apply_when"])):
		return {}
	if not _config_sides(data["team_names"], true) or not _config_sides(data["scores"], false):
		return {}
	if not _config_seats(data["seats"], int(data["capacity"])):
		return {}
	if not _config_choices(data["models"]) or not _config_choices(data["skills"]):
		return {}
	# A seat's body and skill must come from the state's own lists, or be empty.
	if not _config_seats_listed(data["seats"], data["models"], "model") or not _config_seats_listed(data["seats"], data["skills"], "skill"):
		return {}
	if not _config_options(data["options"]) or not _config_maps(data["maps"]) or not _config_pending(data["pending"]):
		return {}
	return data


static func _config_text(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and str(value).length() <= MAX_CONFIG_TEXT


static func _config_id(value: Variant) -> bool:
	return _config_text(value) and not str(value).is_empty()


static func _config_int(value: Variant, low: int, high: int) -> bool:
	return typeof(value) == TYPE_INT and int(value) >= low and int(value) <= high


static func _config_number(value: Variant) -> bool:
	return typeof(value) == TYPE_INT or (typeof(value) == TYPE_FLOAT and is_finite(float(value)))


static func _config_keys(value: Variant, keys: PackedStringArray) -> bool:
	if not value is Dictionary:
		return false
	var data: Dictionary = value
	if data.size() != keys.size():
		return false
	for key: String in keys:
		if not data.has(key):
			return false
	return true


## What nowhere in the packet may hold, before the schema checks say what each place holds.
static func _config_plain(value: Variant, depth: int) -> bool:
	if depth > MAX_CONFIG_DEPTH:
		return false
	match typeof(value):
		TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return true
		TYPE_FLOAT:
			return is_finite(float(value))
		TYPE_ARRAY:
			for entry: Variant in (value as Array):
				if not _config_plain(entry, depth + 1):
					return false
			return true
		TYPE_DICTIONARY:
			var held: Dictionary = value
			for key: Variant in held:
				if typeof(key) != TYPE_STRING or not _config_plain(held[key], depth + 1):
					return false
			return true
	return false


static func _config_sides(value: Variant, names: bool) -> bool:
	if not _config_keys(value, PackedStringArray(["red", "blue"])):
		return false
	var data: Dictionary = value
	for side: String in ["red", "blue"]:
		if names and not _config_text(data[side]):
			return false
		if not names and typeof(data[side]) != TYPE_INT:
			return false
	return true


static func _config_seats(value: Variant, capacity: int) -> bool:
	if not value is Array or (value as Array).size() > MAX_ACTORS:
		return false
	var taken: Dictionary = {}
	for row: Variant in (value as Array):
		if not _config_keys(row, CONFIG_SEAT_KEYS):
			return false
		var seat: Dictionary = row
		if not _config_int(seat["slot"], 0, capacity - 1) or taken.has(int(seat["slot"])):
			return false
		taken[int(seat["slot"])] = true
		if typeof(seat["kind"]) != TYPE_STRING or not CONFIG_SEAT_KINDS.has(str(seat["kind"])):
			return false
		if typeof(seat["side"]) != TYPE_STRING or not AdminCommand.SIDES.has(str(seat["side"])):
			return false
		if typeof(seat["occupied"]) != TYPE_BOOL:
			return false
		for key: String in ["id", "name", "model", "skill"]:
			if not _config_text(seat[key]):
				return false
	return true


static func _config_seats_listed(seats: Array, rows: Array, key: String) -> bool:
	var ids: Dictionary = {}
	for row: Dictionary in rows:
		ids[str(row["id"])] = true
	for seat: Dictionary in seats:
		if not str(seat[key]).is_empty() and not ids.has(str(seat[key])):
			return false
	return true


static func _config_choices(value: Variant) -> bool:
	if not value is Array or (value as Array).size() > MAX_CONFIG_LIST:
		return false
	for row: Variant in (value as Array):
		if not _config_keys(row, PackedStringArray(["id", "label"])):
			return false
		if not _config_id((row as Dictionary)["id"]) or not _config_text((row as Dictionary)["label"]):
			return false
	return true


static func _config_options(value: Variant) -> bool:
	if not value is Array or (value as Array).size() > MAX_CONFIG_OPTIONS:
		return false
	for row: Variant in (value as Array):
		if not _config_keys(row, CONFIG_OPTION_KEYS):
			return false
		var option: Dictionary = row
		if not _config_id(option["id"]) or not _config_text(option["label"]) or typeof(option["live"]) != TYPE_BOOL:
			return false
		if not _config_choices(option["choices"]):
			return false
		for key: String in ["min", "max", "step"]:
			if not _config_number(option[key]):
				return false
		if typeof(option["kind"]) != TYPE_STRING:
			return false
		match str(option["kind"]):
			"choice":
				if not _config_text(option["value"]):
					return false
			"range":
				if not _config_number(option["value"]):
					return false
			"toggle":
				if typeof(option["value"]) != TYPE_BOOL:
					return false
			_:
				return false
	return true


static func _config_maps(value: Variant) -> bool:
	if not value is Array or (value as Array).size() > MAX_CONFIG_MAPS:
		return false
	for row: Variant in (value as Array):
		if not _config_keys(row, CONFIG_MAP_KEYS):
			return false
		var map_row: Dictionary = row
		if not _config_id(map_row["id"]) or typeof(map_row["playable"]) != TYPE_BOOL or not _config_text(map_row["reason"]):
			return false
		if not map_row["missing_for"] is Array or (map_row["missing_for"] as Array).size() > MAX_ACTORS:
			return false
		for missing: Variant in (map_row["missing_for"] as Array):
			if not _config_text(missing):
				return false
	return true


static func _config_pending(value: Variant) -> bool:
	if not value is Array or (value as Array).size() > MAX_CONFIG_PENDING:
		return false
	for row: Variant in (value as Array):
		if not _config_keys(row, CONFIG_PENDING_KEYS):
			return false
		var entry: Dictionary = row
		if not _config_int(entry["id"], 0, MAX_U32) or not _admin_command_valid(entry["command"]):
			return false
		if not _config_text(entry["text"]) or not _config_text(entry["by"]):
			return false
	return true


## The largest honest report: Godot lays out each `PackedStringArray` entry as a four-byte
## length, the text and up to four bytes of padding, plus the envelope.
const MAX_MAPS_REPORT_BYTES: int = 64 + MAX_CONFIG_MAPS * (MAX_CONFIG_TEXT + 8)


## Invalid ids, repeats and everything past `MAX_CONFIG_MAPS` (the server's own limit) are
## cut here, so the encoder never produces what the decoder refuses whole.
static func encode_maps_report(ids: PackedStringArray) -> PackedByteArray:
	var kept: PackedStringArray = PackedStringArray()
	var seen: Dictionary = {}
	for id: String in ids:
		if kept.size() >= MAX_CONFIG_MAPS:
			break
		if not _map_id_valid(id) or seen.has(id):
			continue
		seen[id] = true
		kept.append(id)
	return WireCommon.encode_control(MSG_MAPS_REPORT, {"ids": kept})


## Refused whole, never clipped.
static func decode_maps_report(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_MAPS_REPORT or bytes.size() > MAX_MAPS_REPORT_BYTES:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if not _config_keys(data, PackedStringArray(["ids"])) or typeof(data["ids"]) != TYPE_PACKED_STRING_ARRAY:
		return {}
	var ids: PackedStringArray = data["ids"]
	if ids.size() > MAX_CONFIG_MAPS:
		return {}
	var seen: Dictionary = {}
	for id: String in ids:
		if not _map_id_valid(id) or seen.has(id):
			return {}
		seen[id] = true
	return {"ids": ids}


## A `_config_id` of ASCII letters, digits, `_` and `-` only: a report is the one place a
## client chooses the bytes, so it is held to the catalogue's characters too.
static func _map_id_valid(value: Variant) -> bool:
	if not _config_id(value):
		return false
	var text: String = str(value)
	for index: int in text.length():
		var code: int = text.unicode_at(index)
		var allowed: bool = (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or code == 95 or code == 45
		if not allowed:
			return false
	return true
