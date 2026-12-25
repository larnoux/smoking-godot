# SPDX-License-Identifier: GPL-2.0-or-later
## The wire of match voting: a call, an answer, the host's order, the server's verdict on each and
## the whole vote state. A decoder answers {} for anything malformed. What may be voted on, and
## by whom, is the server's to judge.
extends RefCounted

const AdminCodec = preload("res://scripts/adapters/network_match/admin_codec.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_VOTE_CALL: int = WireCommon.MSG_VOTE_CALL
const MSG_VOTE_CAST: int = WireCommon.MSG_VOTE_CAST
const MSG_VOTE_STATE: int = WireCommon.MSG_VOTE_STATE
const MSG_VOTE_RESULT: int = WireCommon.MSG_VOTE_RESULT
const MSG_VOTE_HOST: int = WireCommon.MSG_VOTE_HOST
const FROM_CLIENT: PackedInt32Array = [MSG_VOTE_CALL, MSG_VOTE_CAST, MSG_VOTE_HOST]

const MAX_U32: int = WireCommon.MAX_U32
const MAX_ACTORS: int = WireCommon.MAX_ACTORS
const MAX_CALL_BYTES: int = 2048
const MAX_CAST_BYTES: int = 128
const MAX_HOST_BYTES: int = 128
const MAX_RESULT_BYTES: int = 256
const MAX_STATE_BYTES: int = 4096
const MAX_CHANGES: int = 8
const MAX_LINES: int = 8
const MAX_TEXT: int = 96
const MAX_TOKEN: int = 48
const MAX_REMAINING_MS: int = 30000
const MAX_WAIT_SECONDS: int = 3600

const PHASE_IDLE: String = ""
const PHASE_ENDED: String = "ended"
const PHASES: PackedStringArray = [PHASE_IDLE, "open", "passed", PHASE_ENDED]
const OUTCOMES: PackedStringArray = ["", "landed", "failed", "cancelled", "refused"]
const HOST_OPS: PackedStringArray = ["cancel", "enable", "disable"]

## Each message's exact fields. A rule is a Variant type, an inclusive integer range, or the
## closed list of strings allowed.
const CALL_FIELDS: Dictionary = {"request": [0, MAX_U32], "changes": TYPE_ARRAY}
const CAST_FIELDS: Dictionary = {"request": [0, MAX_U32], "vote": [1, MAX_U32], "yes": TYPE_BOOL}
const HOST_FIELDS: Dictionary = {"request": [0, MAX_U32], "op": HOST_OPS}
const RESULT_FIELDS: Dictionary = {
	"request": [0, MAX_U32], "accepted": TYPE_BOOL, "reason": TYPE_STRING, "wait_seconds": [0, MAX_WAIT_SECONDS],
}
const STATE_FIELDS: Dictionary = {
	"enabled": TYPE_BOOL, "vote": [0, MAX_U32], "phase": PHASES, "by": TYPE_STRING, "lines": TYPE_PACKED_STRING_ARRAY,
	"yes": [0, MAX_ACTORS], "no": [0, MAX_ACTORS], "voters": [0, MAX_ACTORS], "remaining_ms": [0, MAX_REMAINING_MS],
	"outcome": OUTCOMES, "reason": TYPE_STRING,
}


## `changes` goes out as it is: a package cut to fit would be another package.
static func encode_call(request: int, changes: Array) -> PackedByteArray:
	return WireCommon.encode_control(MSG_VOTE_CALL, {"request": clampi(request, 0, MAX_U32), "changes": changes})


static func decode_call(bytes: PackedByteArray) -> Dictionary:
	var data: Dictionary = _decode(bytes, MSG_VOTE_CALL, MAX_CALL_BYTES, CALL_FIELDS)
	if data.is_empty():
		return {}
	var changes: Array = data["changes"]
	if changes.is_empty() or changes.size() > MAX_CHANGES or not changes.all(_is_command):
		return {}
	return data


static func encode_cast(request: int, vote: int, yes: bool) -> PackedByteArray:
	return WireCommon.encode_control(MSG_VOTE_CAST, {"request": clampi(request, 0, MAX_U32), "vote": clampi(vote, 1, MAX_U32), "yes": yes})


static func decode_cast(bytes: PackedByteArray) -> Dictionary:
	return _decode(bytes, MSG_VOTE_CAST, MAX_CAST_BYTES, CAST_FIELDS)


static func encode_host(request: int, op: String) -> PackedByteArray:
	return WireCommon.encode_control(MSG_VOTE_HOST, {"request": clampi(request, 0, MAX_U32), "op": op})


static func decode_host(bytes: PackedByteArray) -> Dictionary:
	return _decode(bytes, MSG_VOTE_HOST, MAX_HOST_BYTES, HOST_FIELDS)


static func encode_result(request: int, accepted: bool, reason: String, wait_seconds: int) -> PackedByteArray:
	return WireCommon.encode_control(MSG_VOTE_RESULT, {
		"request": clampi(request, 0, MAX_U32),
		"accepted": accepted,
		"reason": "" if accepted else reason.left(MAX_TOKEN),
		"wait_seconds": clampi(wait_seconds, 0, MAX_WAIT_SECONDS),
	})


static func decode_result(bytes: PackedByteArray) -> Dictionary:
	var data: Dictionary = _decode(bytes, MSG_VOTE_RESULT, MAX_RESULT_BYTES, RESULT_FIELDS)
	if data.is_empty():
		return {}
	var reason: String = data["reason"]
	if reason.length() > MAX_TOKEN or reason.is_empty() != bool(data["accepted"]):
		return {}
	return data


## A field `state` lacks goes out empty, so `{"enabled": true}` is a server with no vote.
static func encode_state(state: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_VOTE_STATE, {
		"enabled": bool(state.get("enabled", false)),
		"vote": clampi(int(state.get("vote", 0)), 0, MAX_U32),
		"phase": str(state.get("phase", PHASE_IDLE)),
		"by": str(state.get("by", "")).left(MAX_TEXT),
		"lines": _cut_lines(PackedStringArray(state.get("lines", []))),
		"yes": clampi(int(state.get("yes", 0)), 0, MAX_ACTORS),
		"no": clampi(int(state.get("no", 0)), 0, MAX_ACTORS),
		"voters": clampi(int(state.get("voters", 0)), 0, MAX_ACTORS),
		"remaining_ms": clampi(int(state.get("remaining_ms", 0)), 0, MAX_REMAINING_MS),
		"outcome": str(state.get("outcome", "")),
		"reason": str(state.get("reason", "")).left(MAX_TOKEN),
	})


static func decode_state(bytes: PackedByteArray) -> Dictionary:
	var data: Dictionary = _decode(bytes, MSG_VOTE_STATE, MAX_STATE_BYTES, STATE_FIELDS)
	if data.is_empty() or not _state_texts_fit(data) or not _state_agrees(data):
		return {}
	return data


## The size is checked before Godot is asked to parse the bytes.
static func _decode(bytes: PackedByteArray, message: int, max_bytes: int, fields: Dictionary) -> Dictionary:
	if WireCommon.message_id(bytes) != message or bytes.size() > max_bytes:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.size() != fields.size():
		return {}
	for key: String in fields:
		if not data.has(key) or not _fits(data[key], fields[key]):
			return {}
	return data


static func _fits(value: Variant, rule: Variant) -> bool:
	match typeof(rule):
		TYPE_ARRAY:
			return typeof(value) == TYPE_INT and value >= rule[0] and value <= rule[1]
		TYPE_PACKED_STRING_ARRAY:
			return typeof(value) == TYPE_STRING and (rule as PackedStringArray).has(value)
	return typeof(value) == int(rule)


## A change is held to exactly what one admin command may be on the wire.
static func _is_command(change: Variant) -> bool:
	return change is Dictionary and not AdminCodec.decode_admin(AdminCodec.encode_admin(0, change)).is_empty()


static func _cut_lines(lines: PackedStringArray) -> PackedStringArray:
	var kept: PackedStringArray = lines.slice(0, MAX_LINES)
	for index: int in kept.size():
		kept[index] = kept[index].left(MAX_TEXT)
	return kept


static func _state_texts_fit(data: Dictionary) -> bool:
	var lines: PackedStringArray = data["lines"]
	if lines.size() > MAX_LINES or str(data["by"]).length() > MAX_TEXT or str(data["reason"]).length() > MAX_TOKEN:
		return false
	for line: String in lines:
		if line.length() > MAX_TEXT:
			return false
	return true


static func _state_agrees(data: Dictionary) -> bool:
	var idle: bool = data["phase"] == PHASE_IDLE
	if idle != (int(data["vote"]) == 0) or (idle and not (data["lines"] as PackedStringArray).is_empty()):
		return false
	return (data["phase"] == PHASE_ENDED) != str(data["outcome"]).is_empty()
