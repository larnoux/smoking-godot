# SPDX-License-Identifier: GPL-2.0-or-later
## The owner's own paperwork (`MSG_OWNER_STATE`): what the owner carries and has to spend, sent to
## the owner alone and only on a change.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_OWNER_STATE: int = WireCommon.MSG_OWNER_STATE

## Too big and slow-moving for a per-tick snapshot: sent reliably when it differs from what
## that peer last saw. `economy` is the session's `economy_snapshot`, empty with no economy;
## no price travels. `respawn_ready_ms` is a match-clock reading, 0 for no wait.
static func owner_state_fields(replica: ParticipantReplica, economy: Dictionary = {}, respawn_ready_ms: int = 0, spectating: int = 0, in_buy_zone: bool = false) -> Dictionary:
	return {
		"slot": int(replica.slot),
		"instance_id": str(replica.instance_id),
		"inventory": replica.inventory.duplicate(true),
		"dual": replica.dual.duplicate(true),
		"money": int(replica.money),
		"armor": int(replica.armor),
		"belt": int(replica.belt),
		"economy": WireCommon.wire_safe(economy),
		"respawn_ready_ms": maxi(0, respawn_ready_ms),
		# `sess.spectatorState`: 0 playing, else FREE or FOLLOW. The camera is the client's,
		# as the original leaves `SpectatorThink` to the client's `PM_SPECTATOR`.
		"spectating": maxi(0, spectating),
		# `ps.stats[STAT_FLAGS] & SF_CANBUY` (`g_active.c:497`, `:520`).
		# This peer's only: other slots' flags would reveal enemies at their spawn. The server
		# still refuses on its own; this lets the client check first (`cg_consolecmds.c:148`).
		"in_buy_zone": in_buy_zone,
	}


static func encode_owner_state(replica: ParticipantReplica, economy: Dictionary = {}, respawn_ready_ms: int = 0, spectating: int = 0, in_buy_zone: bool = false) -> PackedByteArray:
	return WireCommon.encode_control(MSG_OWNER_STATE, owner_state_fields(replica, economy, respawn_ready_ms, spectating, in_buy_zone))


static func decode_owner_state(bytes: PackedByteArray) -> Dictionary:
	if WireCommon.message_id(bytes) != MSG_OWNER_STATE:
		return {}
	var data: Dictionary = WireCommon.decode_control(bytes)
	if data.is_empty():
		return {}
	var required := {
		"slot": TYPE_INT, "instance_id": TYPE_STRING, "inventory": TYPE_DICTIONARY,
		"dual": TYPE_DICTIONARY, "money": TYPE_INT, "armor": TYPE_INT, "belt": TYPE_INT,
		"economy": TYPE_DICTIONARY, "respawn_ready_ms": TYPE_INT,
		"spectating": TYPE_INT, "in_buy_zone": TYPE_BOOL,
	}
	for key: String in required:
		if not data.has(key) or typeof(data[key]) != required[key]:
			return {}
	if int(data.respawn_ready_ms) < 0 or int(data.spectating) < 0:
		return {}
	return data


## The snapshot never carries these fields.
static func apply_owner_state(replica: ParticipantReplica, fields: Dictionary) -> void:
	if fields.is_empty():
		return
	replica.instance_id = str(fields.get("instance_id", ""))
	replica.inventory = (fields.get("inventory", {}) as Dictionary).duplicate(true)
	replica.dual = (fields.get("dual", {}) as Dictionary).duplicate(true)
	replica.money = int(fields.get("money", 0))
	replica.armor = int(fields.get("armor", 0))
	replica.belt = int(fields.get("belt", 0))
