# SPDX-License-Identifier: GPL-2.0-or-later
## The join: the auth a client presents and its reply, the display-name rules, the welcome (and
## the rewelcome under its own id) a client builds its world from, and the roster's names table.
## The protocol number is `net_protocol.gd`'s and is handed in to `encode_auth`.
extends RefCounted

const MovementMatchRules = preload("res://scripts/adapters/movement/movement_match_rules.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_WELCOME: int = WireCommon.MSG_WELCOME
const MSG_NAMES: int = WireCommon.MSG_NAMES
const MSG_REWELCOME: int = WireCommon.MSG_REWELCOME
const MAX_ACTORS: int = WireCommon.MAX_ACTORS

## One row of a console list; nothing keys off a name.
const MAX_PLAYER_NAME: int = 24
## A client is free to send a megabyte; only this much is looked at.
const MAX_RAW_PLAYER_NAME: int = 256
## A stranger's packet: past this it is refused before anything is decoded.
const MAX_AUTH_BYTES := 4096
## The session's slot spellings (`player_%02d`, `bot_%02d`). A name of that shape is refused
## outright: it impersonates another slot or a bot.
const PARTICIPANT_ID_PREFIXES: PackedStringArray = ["player_", "bot_"]


## `name` is only clipped here: cleaning happens on arrival (`sanitize_player_name`).
static func encode_auth(fields: Dictionary, protocol: int) -> PackedByteArray:
	return var_to_bytes({
		"protocol": protocol,
		"build": str(fields.get("build", "")),
		"fixture": str(fields.get("fixture", "")),
		"name": str(fields.get("name", "")).left(MAX_RAW_PLAYER_NAME),
	})


static func decode_auth(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() > MAX_AUTH_BYTES:
		return {}
	var value: Variant = bytes_to_var(bytes)
	if not value is Dictionary:
		return {}
	var data: Dictionary = value
	for key: String in ["protocol", "build", "fixture", "name"]:
		if not data.has(key):
			return {}
	if typeof(data.protocol) != TYPE_INT or typeof(data.build) != TYPE_STRING or typeof(data.fixture) != TYPE_STRING or typeof(data.name) != TYPE_STRING:
		return {}
	# Only shown to a human, so cleaned rather than refused, here at the boundary.
	return {"protocol": int(data.protocol), "build": str(data.build), "fixture": str(data.fixture), "name": sanitize_player_name(str(data.name))}


## Refused characters (`_breaks_a_name_row`) become a space so words never glue; whitespace
## runs collapse; the length limit applies last, to what is printed. "" (no usable name, the
## caller falls back to the slot id) for an empty name or a slot's spelling in any case.
static func sanitize_player_name(raw: String) -> String:
	var cleaned := ""
	for index: int in mini(raw.length(), MAX_RAW_PLAYER_NAME):
		cleaned += " " if _breaks_a_name_row(raw.unicode_at(index)) else raw[index]
	while cleaned.contains("  "):
		cleaned = cleaned.replace("  ", " ")
	cleaned = cleaned.strip_edges()
	if cleaned.length() > MAX_PLAYER_NAME:
		# The cut may land mid-word and leave a trailing space behind it.
		cleaned = cleaned.substr(0, MAX_PLAYER_NAME).strip_edges()
	var lowered := cleaned.to_lower()
	for prefix: String in PARTICIPANT_ID_PREFIXES:
		if lowered.begins_with(prefix) and _is_digits(lowered.substr(prefix.length())):
			return ""
	return cleaned


## In order: C0 and C1 controls; the comma a player list is joined with; spaces
## `strip_edges` misses; zero-width and directional marks; line separators and bidi
## overrides; the four isolates. Each could make a name rewrite or disguise a row.
static func _breaks_a_name_row(code: int) -> bool:
	if code < 32 or (code >= 127 and code <= 159):
		return true
	if code == 44:
		return true
	if code == 0xA0 or code == 0x3000 or code == 0xFEFF:
		return true
	if code >= 0x2000 and code <= 0x200F:
		return true
	if code >= 0x2028 and code <= 0x202E:
		return true
	if code >= 0x2066 and code <= 0x2069:
		return true
	return false


## Non-empty ASCII digits only.
static func _is_digits(text: String) -> bool:
	if text.is_empty():
		return false
	for index: int in text.length():
		var code: int = text.unicode_at(index)
		if code < 48 or code > 57:
			return false
	return true


static func encode_auth_reply(accepted: bool, reason: String) -> PackedByteArray:
	return var_to_bytes({"accepted": accepted, "reason": reason})


static func decode_auth_reply(bytes: PackedByteArray) -> Dictionary:
	var value: Variant = bytes_to_var(bytes)
	if not value is Dictionary or typeof((value as Dictionary).get("accepted")) != TYPE_BOOL:
		return {}
	return {"accepted": bool(value.accepted), "reason": str(value.get("reason", ""))}


static func encode_welcome(fields: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_WELCOME, fields)


## Refuses a rewelcome: only the message id tells them apart.
static func decode_welcome(bytes: PackedByteArray) -> Dictionary:
	return _decode_welcome_fields(bytes, MSG_WELCOME)


static func encode_rewelcome(welcome: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_REWELCOME, welcome)


static func decode_rewelcome(bytes: PackedByteArray) -> Dictionary:
	return _decode_welcome_fields(bytes, MSG_REWELCOME)


static func _decode_welcome_fields(bytes: PackedByteArray, expected_id: int) -> Dictionary:
	if WireCommon.message_id(bytes) != expected_id:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty():
		return {}
	var required := {
		"slot": TYPE_INT, "participant_ids": TYPE_PACKED_STRING_ARRAY, "human_ids": TYPE_PACKED_STRING_ARRAY,
		"fixture": TYPE_STRING, "tick_rate": TYPE_INT, "snapshot_interval": TYPE_INT,
		"match_generation": TYPE_INT, "weapon_ids": TYPE_PACKED_STRING_ARRAY,
		"character_ids": TYPE_PACKED_STRING_ARRAY, "frag_limit": TYPE_INT, "time_limit_ms": TYPE_INT,
		"gametype": TYPE_INT, "duel_part_names": TYPE_PACKED_STRING_ARRAY,
	}
	for key: String in required:
		if not data.has(key) or typeof(data[key]) != required[key]:
			return {}
	var ids: PackedStringArray = data.participant_ids
	if ids.is_empty() or ids.size() > MAX_ACTORS or int(data.slot) < 0 or int(data.slot) >= ids.size():
		return {}
	if int(data.tick_rate) < 10 or int(data.tick_rate) > 240 or int(data.snapshot_interval) < 1 or int(data.snapshot_interval) > 30:
		return {}
	if not MovementMatchRules.welcome_refusal(data).is_empty():
		return {}
	return data


static func encode_names(names: PackedStringArray) -> PackedByteArray:
	return WireCommon.encode_control(MSG_NAMES, {"names": names})


## A name is clipped rather than refused; only a table of the wrong length is refused.
static func decode_names(bytes: PackedByteArray, roster_size: int) -> PackedStringArray:
	var data: Dictionary = WireCommon.decode_control(bytes)
	if typeof(data.get("names")) != TYPE_PACKED_STRING_ARRAY:
		return PackedStringArray()
	var names: PackedStringArray = data.names
	if names.size() != roster_size or names.size() > MAX_ACTORS:
		return PackedStringArray()
	var clean := PackedStringArray()
	for entry: String in names:
		clean.append(entry.substr(0, MAX_PLAYER_NAME + 8))
	return clean
