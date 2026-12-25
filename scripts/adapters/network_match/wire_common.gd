# SPDX-License-Identifier: GPL-2.0-or-later
## What every message of the wire between the dedicated server and its clients shares. Every
## codec beside this file preloads it; it preloads none of them, and none of them preloads
## `net_protocol.gd`.
extends RefCounted


const MSG_WELCOME: int = 1
const MSG_COMMANDS: int = 2
const MSG_SNAPSHOT: int = 3
const MSG_EVENTS: int = 4
const MSG_RESPAWN_REQUEST: int = 5
const MSG_MATCH_PHASE: int = 6
const MSG_DISCONNECT: int = 7
## Reliable, and only on a change.
const MSG_OWNER_STATE: int = 8
## Client to server, reliable, one per message. Names no participant: the server acts for
## the peer's own slot only.
const MSG_INTENT: int = 9
## Client to server, once. The server seats the peer's slot on this, not on the welcome.
const MSG_READY: int = 10
## Client to server, once, before MSG_READY; until then the server sends only the welcome and
## the reliable events. An unserviced Godot ENet client socket holds about 64 kB, then the
## system drops every later datagram, and loading a map blocks the client for seconds.
const MSG_WORLD_BUILT: int = 11
## Reliable, only on a change.
const MSG_DUEL_STATE: int = 12
## Reliable, at join and on a change. Never sent in a mode without teams.
const MSG_ROUND_STATE: int = 13
## `{names: PackedStringArray}`, one per roster slot, "" when empty. The whole table each
## time, so a client never merges.
const MSG_NAMES: int = 14
## Client to server. The decoder checks shape only; whether it is allowed is the server's.
const MSG_ADMIN: int = 15
## To the asker alone, carrying the client's request number.
const MSG_ADMIN_RESULT: int = 16
## The whole admin state on every change and after a join, so a client never merges.
const MSG_SERVER_CONFIG: int = 17
## The welcome's fields for a rebuilt match, to a peer that stays connected and keeps its slot.
const MSG_REWELCOME: int = 18
## Client to server: `{ids: PackedStringArray}`, the maps this client can load.
const MSG_MAPS_REPORT: int = 19
## To the one peer concerned: whose body their commands drive now.
const MSG_OWNER_CHANGED: int = 20
## Who the host is: `{nonce}` to each new peer of a server that has one, `{proof}` back (one
## answer, right or wrong), then the grant, to that peer alone.
const MSG_HOST_CHALLENGE: int = 21
const MSG_HOST_PROOF: int = 22
const MSG_HOST_GRANTED: int = 23
const MSG_VOTE_CALL: int = 24
const MSG_VOTE_CAST: int = 25
const MSG_VOTE_STATE: int = 26
const MSG_VOTE_RESULT: int = 27
const MSG_VOTE_HOST: int = 28

## Channel 0 is the system channel for whichever transfer mode is requested; the others keep
## snapshots and commands from ordering against each other.
const CH_RELIABLE: int = 0
const CH_SNAPSHOT: int = 1
const CH_COMMANDS: int = 2
const CHANNEL_COUNT: int = 3

const MAX_ACTORS: int = 32
const MAX_U32: int = 4294967295


static func message_id(bytes: PackedByteArray) -> int:
	return int(bytes[0]) if bytes.size() > 0 else -1


## A message id byte followed by a dictionary of plain values.
static func encode_control(message: int, fields: Dictionary) -> PackedByteArray:
	var bytes := PackedByteArray([message])
	bytes.append_array(var_to_bytes(fields))
	return bytes


static func decode_control(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < 2:
		return {}
	var value: Variant = bytes_to_var(bytes.slice(1))
	if not value is Dictionary:
		return {}
	return value


static func _carries_on_wire(kind: int) -> bool:
	return kind != TYPE_OBJECT and kind != TYPE_RID and kind != TYPE_CALLABLE and kind != TYPE_SIGNAL


## A copy of `value` without what `var_to_bytes` cannot carry. Session events hold nodes and
## RIDs; `var_to_bytes` would encode them as EncodedObjectAsID, which a decoder refusing
## objects rejects. The copy also keeps the server from mutating what the session shares.
## Only containers recurse: this runs on the authoritative clock.
static func wire_safe(value: Variant) -> Variant:
	var kind: int = typeof(value)
	if kind == TYPE_DICTIONARY:
		var source: Dictionary = value
		var copy: Dictionary = {}
		for key: Variant in source:
			var entry: int = typeof(source[key])
			if not _carries_on_wire(entry) or not _carries_on_wire(typeof(key)):
				continue
			copy[key] = wire_safe(source[key]) if entry == TYPE_DICTIONARY or entry == TYPE_ARRAY else source[key]
		return copy
	if kind == TYPE_ARRAY:
		var items: Array = value
		var kept: Array = []
		for item: Variant in items:
			var entry: int = typeof(item)
			if not _carries_on_wire(entry):
				continue
			kept.append(wire_safe(item) if entry == TYPE_DICTIONARY or entry == TYPE_ARRAY else item)
		return kept
	return value
