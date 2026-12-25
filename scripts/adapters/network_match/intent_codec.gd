# SPDX-License-Identifier: GPL-2.0-or-later
## What an owner asks of the rules that a command cannot carry (`MSG_INTENT`: the intent kinds,
## their field schema and the token bounds), and the server's answer to a takeover
## (`MSG_OWNER_CHANGED`).
extends RefCounted

const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_INTENT: int = WireCommon.MSG_INTENT
const MSG_OWNER_CHANGED: int = WireCommon.MSG_OWNER_CHANGED
const MAX_ACTORS: int = WireCommon.MAX_ACTORS
const MAX_U32: int = WireCommon.MAX_U32

const INTENT_PURCHASE: String = "purchase"
const INTENT_SELECT_WEAPON: String = "select_weapon"
const INTENT_SELECT_INSTANCE: String = "select_instance"
const INTENT_SELECT_PISTOL_PAIR: String = "select_pistol_pair"
const INTENT_SUICIDE: String = "suicide"
## `team s` and `team free`. No follow target: `Cmd_FollowCycle_f` runs on client state.
const INTENT_SPECTATE: String = "spectate"
const INTENT_JOIN_PLAY: String = "join_play"
## The dead duellist's attack press (`g_active.c:1809-1821`) and the medalled winner's
## (`:1833-1845`): leave this wave early, rejoin at the next. Unlike `spectate` it does not
## set `realspec`. Duel only.
const INTENT_LEAVE_SESSION: String = "leave_session"
## `dropweapon` (`g_cmds.c` Cmd_DropWeapon_f, 2419-2466). Applied when the packet is read,
## along the yaw of the last simulated command, never a yaw a round trip old.
const INTENT_DROP: String = "drop_weapon"
## `team red|blue|auto` (`Cmd_Team_f`, `g_cmds.c:1069-1175`); the server moves the peer's
## own seat. `r` and `b` (`:1120`, `:1128`) are the UI's to expand. Answered with `from`, `to`
## and `bot_moved` besides `accepted` and `reason`.
const INTENT_TEAM: String = "team"
## A dead player asks to drive a living bot of their side; `target` is the bot's snapshot slot.
## The server still acts for the asker's home seat; an accepted one is followed by
## `MSG_OWNER_CHANGED`.
const INTENT_TAKE_OVER: String = "take_over"
## Fields besides `kind` and `request`, strings unless `INTENT_INT_FIELDS` names them. Any
## other key, above all one naming a participant, refuses the message.
const INTENT_FIELDS: Dictionary = {
	INTENT_PURCHASE: ["item"],
	INTENT_SELECT_WEAPON: ["weapon"],
	INTENT_SELECT_INSTANCE: ["instance"],
	INTENT_SELECT_PISTOL_PAIR: ["left", "right"],
	INTENT_SUICIDE: [],
	INTENT_SPECTATE: [],
	INTENT_JOIN_PLAY: [],
	INTENT_LEAVE_SESSION: [],
	INTENT_DROP: [],
	INTENT_TEAM: ["team"],
	INTENT_TAKE_OVER: ["target"],
}
## Inclusive ranges. Whether a slot is a seat of this roster is the server's to ask.
const INTENT_INT_FIELDS: Dictionary = {
	INTENT_TAKE_OVER: {"target": [0, MAX_ACTORS - 1]},
}
## A value outside its list is refused at decode and never reaches the session.
const INTENT_VALUES: Dictionary = {
	INTENT_TEAM: {"team": ["red", "blue", "auto"]},
}
## `ammo_bullets`, `wp_winch97`, `schofield:3`.
const MAX_INTENT_TOKEN: int = 48
## Refused before Godot is asked to parse it.
const MAX_INTENT_BYTES: int = 256
## The answer rides the owner's own event stream. Not in EVENT_POLICY: the session never
## emits it, and the client takes it out of the stream.
const EVENT_INTENT_RESULT: String = "intent_result"


## `request` is echoed in the answer.
static func encode_intent(kind: String, request: int, fields: Dictionary = {}) -> PackedByteArray:
	var payload: Dictionary = {"kind": kind, "request": clampi(request, 0, MAX_U32)}
	var integers: Dictionary = INTENT_INT_FIELDS.get(kind, {})
	for key: String in INTENT_FIELDS.get(kind, []):
		# Sent as given (-1 for none): refusing a bad one is the decoder's job.
		payload[key] = int(fields.get(key, -1)) if integers.has(key) else str(fields.get(key, ""))
	return WireCommon.encode_control(MSG_INTENT, payload)


## {} for anything but exactly one well-formed intent.
static func decode_intent(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_INTENT or bytes.size() > MAX_INTENT_BYTES:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty() or typeof(data.get("kind")) != TYPE_STRING or typeof(data.get("request")) != TYPE_INT:
		return {}
	var kind: String = str(data.kind)
	if not INTENT_FIELDS.has(kind) or int(data.request) < 0 or int(data.request) > MAX_U32:
		return {}
	var names: Array = INTENT_FIELDS[kind]
	if data.size() != names.size() + 2:
		return {}
	var result: Dictionary = {"kind": kind, "request": int(data.request)}
	var integers: Dictionary = INTENT_INT_FIELDS.get(kind, {})
	for key: String in names:
		var value: Variant = data.get(key)
		if integers.has(key):
			var bounds: Array = integers[key]
			if typeof(value) != TYPE_INT or int(value) < int(bounds[0]) or int(value) > int(bounds[1]):
				return {}
			result[key] = int(value)
			continue
		if typeof(value) != TYPE_STRING or str(value).is_empty() or str(value).length() > MAX_INTENT_TOKEN:
			return {}
		if INTENT_VALUES.get(kind, {}).has(key) and not (INTENT_VALUES[kind][key] as Array).has(str(value)):
			return {}
		result[key] = str(value)
	return result


## The only `reason` that starts a takeover; any other is the session's `take_over_end` reason.
const OWNER_CHANGE_TAKE_OVER: String = "take_over"
## A defensive default for an end without a reason.
const OWNER_CHANGE_ENDED: String = "ended"
## Refused before Godot is asked to parse it.
const MAX_OWNER_CHANGED_BYTES: int = 192
const OWNER_CHANGED_KEYS: PackedStringArray = ["owner", "home", "reason", "match_generation"]


## `owner` is the driven body's slot (`home` when none); `home` never changes while connected;
## `match_generation` lets a client drop one from a match it left. Sent on `CH_RELIABLE` after
## the tick's `take_over`/`take_over_end` event and before the new body's owner state.
static func encode_owner_changed(fields: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(MSG_OWNER_CHANGED, {
		"owner": int(fields.get("owner", -1)), "home": int(fields.get("home", -1)),
		"reason": str(fields.get("reason", "")),
		"match_generation": int(fields.get("match_generation", -1)),
	})


## {} for anything malformed, including a pair the reason contradicts (`take_over` onto the player's
## own seat, or an end that leaves them on another body).
static func decode_owner_changed(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_OWNER_CHANGED or bytes.size() > MAX_OWNER_CHANGED_BYTES:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.size() != OWNER_CHANGED_KEYS.size():
		return {}
	for key: String in OWNER_CHANGED_KEYS:
		if not data.has(key):
			return {}
	if typeof(data["owner"]) != TYPE_INT or typeof(data["home"]) != TYPE_INT or typeof(data["match_generation"]) != TYPE_INT or typeof(data["reason"]) != TYPE_STRING:
		return {}
	var owner: int = int(data["owner"])
	var home: int = int(data["home"])
	var generation: int = int(data["match_generation"])
	var reason: String = str(data["reason"])
	if owner < 0 or owner >= MAX_ACTORS or home < 0 or home >= MAX_ACTORS or generation < 0 or generation > MAX_U32:
		return {}
	if reason.is_empty() or reason.length() > MAX_INTENT_TOKEN:
		return {}
	if (reason == OWNER_CHANGE_TAKE_OVER) == (owner == home):
		return {}
	return {"owner": owner, "home": home, "reason": reason, "match_generation": generation}
