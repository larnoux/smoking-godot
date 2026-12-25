# SPDX-License-Identifier: GPL-2.0-or-later
## The event stream (`MSG_EVENTS`): who may see each kind the session emits (`EVENT_POLICY`),
## the participant ids swapped for slots and back, and the batch itself.
extends RefCounted

const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_EVENTS: int = WireCommon.MSG_EVENTS

const MAX_EVENTS_PER_BATCH: int = 256


## On the wire the slot integer stands under the same key. The server only maps ids and
## never reshapes an event per kind, so an unhandled kind and a new field still arrive.
const ACTOR_ID_KEYS: PackedStringArray = ["actor_id", "victim_id", "killer_id"]

## OWNER_ONLY goes to the peer holding the event's `actor_id` slot; SERVER_ONLY never
## leaves the process.
const POLICY_PUBLIC: String = "public"
const POLICY_OWNER_ONLY: String = "owner_only"
const POLICY_SERVER_ONLY: String = "server_only"

## Every kind the session and its services emit; the protocol suite fails on a missing one.
## A thing that happened in the world is public; one player's own paperwork is not.
const EVENT_POLICY: Dictionary = {
	"restart": POLICY_PUBLIC,
	"join": POLICY_PUBLIC,
	"leave": POLICY_PUBLIC,
	# The original puts a spectator and a team change in the configstring every client
	# reads. Neither carries a position: a spectator's camera is their own machine's business.
	"spectate": POLICY_PUBLIC,
	"join_play": POLICY_PUBLIC,
	"team_switch": POLICY_PUBLIC,
	# A port addition; who plays whom shows on every scoreboard through the bot's name.
	"take_over": POLICY_PUBLIC,
	"take_over_end": POLICY_PUBLIC,
	"pause": POLICY_PUBLIC,
	"weapon": POLICY_PUBLIC,
	"shot": POLICY_PUBLIC,
	"melee": POLICY_PUBLIC,
	"hurt": POLICY_PUBLIC,
	# In the original a missile is an ordinary snapshot entity, and dynamite and the
	# Molotov are sent through walls (SVF_BROADCAST, g_missile.c:1429/1466).
	"projectile_spawn": POLICY_PUBLIC,
	"projectile_impact": POLICY_PUBLIC,
	"projectile_segment": POLICY_PUBLIC,
	"projectile_gone": POLICY_PUBLIC,
	"death": POLICY_PUBLIC,
	# Also sent once per lying body, marked `catch_up`, to a joiner, which has no other way
	# to hear of a body whose player has respawned.
	"body": POLICY_PUBLIC,
	"stride": POLICY_PUBLIC,
	# Tier very_short to very_far (EV_FALL_*, bg_pmove.c:1255-1302); cg_event.c:820-927 plays
	# it for any entity.
	"land": POLICY_PUBLIC,
	"water": POLICY_PUBLIC,
	# Carries the owner's instance ids; others learn the weapon from the owner's snapshot record.
	"selection": POLICY_OWNER_ONLY,
	# Every client predicts against the map and bots see through it. A joiner also gets one
	# per door and breakable straight after the welcome.
	"map_entity": POLICY_PUBLIC,
	"gatling_fell": POLICY_PUBLIC,
	"gatling": POLICY_PUBLIC,
	# Carries no load and no instance id.
	"world_item": POLICY_PUBLIC,
	# `CG_DrawPickupItem` is the picker's own; others hear the `world_item` tombstone. Emitted
	# from `world_item_service.gd`, not the session.
	"item_pickup": POLICY_OWNER_ONLY,
}


## An unlisted kind is public: it should arrive and be ignored, not vanish silently.
static func policy_for(kind: String) -> String:
	return str(EVENT_POLICY.get(kind, POLICY_PUBLIC))


## One copy with participant ids replaced by slots and nothing the link cannot carry.
static func to_wire_event(event: Dictionary, slots: Dictionary) -> Dictionary:
	var wire: Dictionary = WireCommon.wire_safe(event)
	for key: String in ACTOR_ID_KEYS:
		if wire.has(key):
			wire[key] = int(slots.get(str(wire[key]), -1))
	return wire


## In place, on a freshly decoded dictionary. A slot outside the roster becomes "".
static func from_wire_event(event: Dictionary, ids: PackedStringArray) -> Dictionary:
	for key: String in ACTOR_ID_KEYS:
		if event.has(key) and typeof(event[key]) == TYPE_INT:
			event[key] = slot_to_id(int(event[key]), ids)
	return event


static func slot_to_id(index: int, ids: PackedStringArray) -> String:
	return ids[index] if index >= 0 and index < ids.size() else ""


static func encode_events(events: Array) -> PackedByteArray:
	var bytes := PackedByteArray([MSG_EVENTS])
	var trimmed: Array = events.slice(0, MAX_EVENTS_PER_BATCH)
	bytes.append_array(var_to_bytes(trimmed))
	return bytes


static func decode_events(bytes: PackedByteArray) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if bytes.size() < 2 or bytes[0] != MSG_EVENTS:
		return result
	var value: Variant = bytes_to_var(bytes.slice(1))
	if not value is Array:
		return result
	for entry: Variant in value:
		if entry is Dictionary and typeof((entry as Dictionary).get("kind")) == TYPE_STRING:
			result.append(entry)
	return result
