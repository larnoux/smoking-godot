# SPDX-License-Identifier: GPL-2.0-or-later
## The five small messages that steer a peer's stay rather than the match, each a control
## envelope around one small dictionary. A client also sends `MSG_DISCONNECT` when it cannot
## play. The decoders are lenient; each says where.
extends RefCounted

const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_RESPAWN_REQUEST: int = WireCommon.MSG_RESPAWN_REQUEST
const MSG_MATCH_PHASE: int = WireCommon.MSG_MATCH_PHASE
const MSG_DISCONNECT: int = WireCommon.MSG_DISCONNECT
const MSG_READY: int = WireCommon.MSG_READY
const MSG_WORLD_BUILT: int = WireCommon.MSG_WORLD_BUILT


## A new match is playing under `match_generation` (a rematch, or a restart from the admin panel).
static func encode_match_playing(match_generation: int) -> PackedByteArray:
	return WireCommon.encode_control(MSG_MATCH_PHASE, {"phase": "playing", "match_generation": match_generation})


## `match_record` is `MatchReplica.to_dictionary()`. No client reads `rematch_in_ticks`.
static func encode_match_finished(match_record: Dictionary, rematch_in_ticks: int) -> PackedByteArray:
	return WireCommon.encode_control(MSG_MATCH_PHASE, {
		"phase": "finished", "match": match_record, "rematch_in_ticks": rematch_in_ticks,
	})


## Lenient: any phase other than "finished" is a new generation; `match_generation` is read
## from an int, float, bool or any String (`int("x")` is 0) and left out when absent or of
## another type; a `match` that is not a dictionary is {}.
static func decode_match_phase(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_MATCH_PHASE:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty():
		return {}
	var phase: String = str(data.get("phase", ""))
	var result: Dictionary = {"phase": phase}
	if phase == "finished":
		var carried: Variant = data.get("match", {})
		result["match"] = carried as Dictionary if carried is Dictionary else {}
	elif data.has("match_generation") and _numeric_or_text(data["match_generation"]):
		result["match_generation"] = int(data["match_generation"])
	if typeof(data.get("rematch_in_ticks")) == TYPE_INT:
		result["rematch_in_ticks"] = int(data["rematch_in_ticks"])
	return result


## `reason`: the server's (`server_shutdown`, `server_full`, `not_ready_in_time`) or a
## client's (`missing_map:<id>` and the like).
static func encode_disconnect(reason: String) -> PackedByteArray:
	return WireCommon.encode_control(MSG_DISCONNECT, {"reason": reason})


## {} when no reason is named. Lenient: a non-String reason is `str`-ed.
static func decode_disconnect(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_DISCONNECT:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if not data.has("reason"):
		return {}
	return {"reason": str(data["reason"])}


## `predicts_aim`: the client solves its own first-person aim pose.
static func encode_world_built(predicts_aim: bool) -> PackedByteArray:
	return WireCommon.encode_control(MSG_WORLD_BUILT, {"predicts_aim": predicts_aim})


## {} unless `predicts_aim` is a bool or a number (read by its truth); the server takes {} as
## a world built without prediction.
static func decode_world_built(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_WORLD_BUILT:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	var kind: int = typeof(data.get("predicts_aim"))
	if kind != TYPE_BOOL and kind != TYPE_INT and kind != TYPE_FLOAT:
		return {}
	return {"predicts_aim": bool(data["predicts_aim"])}


static func encode_ready() -> PackedByteArray:
	return WireCommon.encode_control(MSG_READY, {})


## The server does not call this: it seats a loading peer on the message id alone, a bare
## id byte included.
static func decode_ready(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_READY or not _envelope_is_dictionary(bytes):
		return {}
	return {"ready": true}


static func encode_respawn_request() -> PackedByteArray:
	return WireCommon.encode_control(MSG_RESPAWN_REQUEST, {})


## The server does not call this: it acts on the message id alone.
static func decode_respawn_request(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_RESPAWN_REQUEST or not _envelope_is_dictionary(bytes):
		return {}
	return {"respawn": true}


static func _numeric_or_text(value: Variant) -> bool:
	var kind: int = typeof(value)
	return kind == TYPE_INT or kind == TYPE_FLOAT or kind == TYPE_BOOL or kind == TYPE_STRING


## `decode_control` answers {} for both an empty dictionary and a malformed envelope.
static func _envelope_is_dictionary(bytes: PackedByteArray) -> bool:
	return bytes.size() >= 2 and bytes_to_var(bytes.slice(1)) is Dictionary
