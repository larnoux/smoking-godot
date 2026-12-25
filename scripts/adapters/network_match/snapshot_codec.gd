# SPDX-License-Identifier: GPL-2.0-or-later
## The per-tick snapshot (`MSG_SNAPSHOT`), packed by hand into MTU-sized parts, and its wire
## tables. It runs every tick for every peer, so nothing in it calls out of this file per field.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const CharacterRoster = preload("res://scripts/domain/characters/character_roster.gd")
const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const AimContracts = preload("res://scripts/domain/aim/aim_contracts.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_SNAPSHOT: int = WireCommon.MSG_SNAPSHOT
const MAX_ACTORS: int = WireCommon.MAX_ACTORS
const MAX_U32: int = WireCommon.MAX_U32

const FLAG_ALIVE: int = 1
const FLAG_CROUCHED: int = 2
const FLAG_GROUNDED: int = 4
const FLAG_IN_WATER: int = 8
const FLAG_RELOADING: int = 16
const FLAG_BOT: int = 32
const FLAG_VACANT: int = 64
## Only in the copy addressed to this participant: its owner-only fields are real.
const FLAG_SELF: int = 128
const FLAG_WALKING: int = 256
const FLAG_SWIMMING: int = 512
const FLAG_LADDER: int = 1024
const FLAG_GATLING_DEPLOYED: int = 2048
const FLAG_GATLING_FIRING: int = 4096
const FLAG_DUAL_WIELD: int = 8192
## Zero is a legal place to stand a gatling, so the position cannot say this itself.
const FLAG_GATLING_PLACED: int = 16384
## A body to draw. Not derivable: a player taking over a used slot has a life count and no
## vacancy while they wait for a spawn.
const FLAG_SPAWNED: int = 32768

const PHASE_IDLE: int = 0
const PHASE_PLAYING: int = 1
const PHASE_FINISHED: int = 2
const PHASE_NAMES: PackedStringArray = ["idle", "playing", "finished"]
const MATCH_FLAG_OVERTIME: int = 1
## The no-move window is open (`g_active.c:1597-1604`). Rides every snapshot because a client
## predicts it. Match-level: a viewer applies it only if they are on a side and have a body.
const MATCH_FLAG_ROUND_FREEZE: int = 2
const MATCH_FLAGS_ALLOWED: int = MATCH_FLAG_OVERTIME | MATCH_FLAG_ROUND_FREEZE

## The weapon registry's `wire_index` order; a reordered row fails
## `weapon_behaviour_golden_test.gd`.
static var WEAPON_IDS: PackedStringArray = _wire_table(false)
## The canonical source ids, in the same order: what the welcome carries.
static var SOURCE_WEAPON_IDS: PackedStringArray = _wire_table(true)
## A value of its own, so an unknown index stays unknown instead of becoming a gun.
const WEAPON_NONE: int = 255
const CHARACTER_NONE: int = 255

## A phase outside the list is an encode error, never shipped as another phase.
const RELOAD_PHASES: PackedStringArray = ["", "initial", "insert", "final", "magazine", "lowering_opposite", "raising_opposite", "reloading"]

## Every part carries the whole header, so a part is read on its own.
const SNAPSHOT_HEADER_BYTES: int = 23
## Fixed width: a truncated or padded snapshot is caught by arithmetic.
const ACTOR_BYTES: int = 73
## A player who is standing.
const DEATH_ANIM_NONE: int = 255
## For tampering with a single field in a test.
const ACTOR_CHARACTER_OFFSET: int = 39
const ACTOR_WEAPON_OFFSET: int = 40
const ACTOR_PHASE_OFFSET: int = 41
const ACTOR_DEATH_ANIM_OFFSET: int = 47
## ENet's default MTU; Godot warns above it.
const ENET_MTU_BYTES: int = 1392
## The MTU less ENet's protocol header (4) and fragment header (24): the real bound before
## fragmenting, tighter than Godot's warning.
const MAX_SNAPSHOT_BYTES: int = ENET_MTU_BYTES - 28
const MAX_ACTORS_PER_PART: int = (MAX_SNAPSHOT_BYTES - SNAPSHOT_HEADER_BYTES - 2) / ACTOR_BYTES
const MAX_SNAPSHOT_PARTS: int = 8
## Leaves room for the owner's record in the same datagram. A larger pose is dropped and
## the client falls back to its own view.
const MAX_AIM_POSE_BYTES: int = MAX_SNAPSHOT_BYTES - SNAPSHOT_HEADER_BYTES - 2 - ACTOR_BYTES
## Packed in this order.
const AIM_POSE_TOKENS: PackedStringArray = ["actor_id", "weapon_id", "instance_id", "hand", "definition_id", "definition_revision"]
## One length byte; a longer token leaves the whole suffix off rather than truncated.
const MAX_AIM_POSE_TOKEN: int = 255
## A derringer or a double-barrelled shotgun.
const MAX_AIM_POSE_BORES: int = 2
## The suffix's first byte names its shape; a reader never infers it from what it asked for.
const AIM_SUFFIX_STATES: int = 0
const AIM_SUFFIX_POSES: int = 1
## Hand u8, ADS blend u16 (of 65535), shot sequence u16, revision digest u32.
const AIM_STATE_BYTES: int = 9
const AIM_HANDS: PackedStringArray = ["single", "left", "right"]
const TRANSFORM_BYTES: int = 48


## An unreadable registry yields an empty table, which refuses every weapon index.
static func _wire_table(canonical: bool) -> PackedStringArray:
	var ids: PackedStringArray = []
	for entry: Variant in WeaponCatalogue.entries():
		ids.append(entry.id if canonical else entry.short_id)
	if ids.is_empty():
		push_error("The weapon registry is unreadable, so this build has no wire weapon table.")
	return ids


## -1 for an id this build has never heard of.
static func weapon_index(weapon_id: String) -> int:
	if weapon_id.is_empty():
		return WEAPON_NONE
	return SOURCE_WEAPON_IDS.find(weapon_id)


## "" for WEAPON_NONE and for an index out of range; callers check the range first.
static func weapon_id_at(index: int, table: PackedStringArray) -> String:
	if index == WEAPON_NONE or index < 0 or index >= table.size():
		return ""
	return table[index]


## Served in the welcome; a client decodes against the copy it was sent, never this one.
static func build_character_ids() -> PackedStringArray:
	return PackedStringArray(CharacterRoster.CHARACTER_IDS)


static func character_index(character_id: String) -> int:
	if character_id.is_empty():
		return CHARACTER_NONE
	return PackedStringArray(CharacterRoster.CHARACTER_IDS).find(character_id)


## "" for CHARACTER_NONE and for an index out of range; callers check the range first.
static func character_id_at(index: int, table: PackedStringArray) -> String:
	if index == CHARACTER_NONE or index < 0 or index >= table.size():
		return ""
	return table[index]


## -1 for a phase missing from RELOAD_PHASES, which then never travels.
static func reload_phase_index(phase: String) -> int:
	return RELOAD_PHASES.find(phase)


static func phase_code(phase: String) -> int:
	var index: int = PHASE_NAMES.find(phase)
	return index if index >= 0 else PHASE_PLAYING


static func phase_name(code: int) -> String:
	return PHASE_NAMES[code] if code >= 0 and code < PHASE_NAMES.size() else "playing"


static func _replica_flags(replica: ParticipantReplica, for_owner: bool) -> int:
	var flags: int = 0
	if replica.alive: flags |= FLAG_ALIVE
	if replica.crouched: flags |= FLAG_CROUCHED
	if replica.grounded: flags |= FLAG_GROUNDED
	if replica.water_level > 0: flags |= FLAG_IN_WATER
	if replica.reloading: flags |= FLAG_RELOADING
	if replica.is_bot: flags |= FLAG_BOT
	if replica.vacant: flags |= FLAG_VACANT
	if for_owner: flags |= FLAG_SELF
	if replica.walking: flags |= FLAG_WALKING
	if replica.swimming: flags |= FLAG_SWIMMING
	if replica.ladder: flags |= FLAG_LADDER
	if replica.gatling_deployed: flags |= FLAG_GATLING_DEPLOYED
	if replica.gatling_firing: flags |= FLAG_GATLING_FIRING
	if replica.dual_wield: flags |= FLAG_DUAL_WIELD
	if replica.gatling_placed: flags |= FLAG_GATLING_PLACED
	if replica.spawned: flags |= FLAG_SPAWNED
	return flags


## Always ACTOR_BYTES. Other copies than the owner's carry zero health, ammo, reserve and
## air, so a client cannot read another player's condition.
static func encode_replica(buffer: StreamPeerBuffer, replica: ParticipantReplica, for_owner: bool) -> void:
	buffer.put_u8(clampi(int(replica.slot), 0, 255))
	buffer.put_u16(_replica_flags(replica, for_owner))
	buffer.put_u16(clampi(int(replica.life), 0, 65535))
	buffer.put_float(replica.position.x)
	buffer.put_float(replica.position.y)
	buffer.put_float(replica.position.z)
	buffer.put_float(replica.velocity.x)
	buffer.put_float(replica.velocity.y)
	buffer.put_float(replica.velocity.z)
	buffer.put_float(replica.yaw)
	buffer.put_float(replica.pitch)
	# Hundredths: others must see the body leaned, or they shoot at an upright one.
	buffer.put_8(clampi(int(round(replica.lean * 100.0)), -100, 100))
	buffer.put_u8(clampi(replica.water_level, 0, 255))
	var character: int = character_index(replica.character_id)
	if character < 0:
		push_error("[protocol] unknown character id on encode: %s" % replica.character_id)
		character = CHARACTER_NONE
	buffer.put_u8(character)
	var weapon: int = weapon_index(replica.weapon_id)
	if weapon < 0:
		push_error("[protocol] unknown weapon id on encode: %s" % replica.weapon_id)
		weapon = WEAPON_NONE
	buffer.put_u8(weapon)
	var phase: int = reload_phase_index(replica.reload_phase)
	if phase < 0:
		push_error("[protocol] unknown reload phase on encode: %s" % replica.reload_phase)
		phase = 0
	buffer.put_u8(phase)
	buffer.put_u8(clampi(int(round(replica.reload_progress * 255.0)), 0, 255))
	buffer.put_16(clampi(replica.score, -32768, 32767))
	buffer.put_u16(clampi(replica.deaths, 0, 65535))
	buffer.put_u8(clampi(replica.death_anim, 0, DEATH_ANIM_NONE - 1) if replica.death_anim >= 0 else DEATH_ANIM_NONE)
	buffer.put_u32(clampi(replica.death_time_ms, 0, MAX_U32))
	buffer.put_float(replica.gatling_origin.x)
	buffer.put_float(replica.gatling_origin.y)
	buffer.put_float(replica.gatling_origin.z)
	buffer.put_float(replica.gatling_yaw)
	buffer.put_u8(clampi(replica.health, 0, 255) if for_owner else 0)
	buffer.put_u8(clampi(replica.ammo, 0, 255) if for_owner else 0)
	buffer.put_u8(clampi(replica.reserve, 0, 255) if for_owner else 0)
	buffer.put_u16(clampi(replica.air_remaining_ms, 0, 65535) if for_owner else 0)


## Null for a record this build cannot read; the caller drops and counts it. The tables are
## the sender's, from the welcome. Exactly ACTOR_BYTES are consumed either way.
static func decode_replica(buffer: StreamPeerBuffer, weapon_ids: PackedStringArray, character_ids: PackedStringArray) -> ParticipantReplica:
	var replica: ParticipantReplica = ParticipantReplica.new()
	replica.slot = buffer.get_u8()
	var flags: int = buffer.get_u16()
	replica.life = buffer.get_u16()
	replica.position = Vector3(buffer.get_float(), buffer.get_float(), buffer.get_float())
	replica.velocity = Vector3(buffer.get_float(), buffer.get_float(), buffer.get_float())
	replica.yaw = buffer.get_float()
	replica.pitch = buffer.get_float()
	replica.lean = clampf(float(buffer.get_8()) / 100.0, -1.0, 1.0)
	replica.water_level = buffer.get_u8()
	var character: int = buffer.get_u8()
	var weapon: int = buffer.get_u8()
	var phase: int = buffer.get_u8()
	replica.reload_progress = float(buffer.get_u8()) / 255.0
	replica.score = buffer.get_16()
	replica.deaths = buffer.get_u16()
	var death_anim: int = buffer.get_u8()
	replica.death_time_ms = buffer.get_u32()
	replica.gatling_origin = Vector3(buffer.get_float(), buffer.get_float(), buffer.get_float())
	replica.gatling_yaw = buffer.get_float()
	replica.health = buffer.get_u8()
	replica.ammo = buffer.get_u8()
	replica.reserve = buffer.get_u8()
	replica.air_remaining_ms = buffer.get_u16()
	if weapon != WEAPON_NONE and weapon >= weapon_ids.size():
		return null
	if character != CHARACTER_NONE and character >= character_ids.size():
		return null
	if phase >= RELOAD_PHASES.size():
		return null
	# Only a clip player_die plays can be a corpse's.
	if death_anim != DEATH_ANIM_NONE and DeathAnimRule.death_sound_index(death_anim) < 0:
		return null
	replica.death_anim = -1 if death_anim == DEATH_ANIM_NONE else death_anim
	if not replica.position.is_finite() or not replica.velocity.is_finite():
		return null
	if not is_finite(replica.yaw) or not is_finite(replica.pitch):
		return null
	if not replica.gatling_origin.is_finite() or not is_finite(replica.gatling_yaw):
		return null
	replica.character_id = character_id_at(character, character_ids)
	replica.weapon_id = weapon_id_at(weapon, weapon_ids)
	replica.reload_phase = RELOAD_PHASES[phase]
	replica.alive = (flags & FLAG_ALIVE) != 0
	replica.crouched = (flags & FLAG_CROUCHED) != 0
	replica.grounded = (flags & FLAG_GROUNDED) != 0
	replica.reloading = (flags & FLAG_RELOADING) != 0
	replica.is_bot = (flags & FLAG_BOT) != 0
	replica.vacant = (flags & FLAG_VACANT) != 0
	replica.walking = (flags & FLAG_WALKING) != 0
	replica.swimming = (flags & FLAG_SWIMMING) != 0
	replica.ladder = (flags & FLAG_LADDER) != 0
	replica.gatling_deployed = (flags & FLAG_GATLING_DEPLOYED) != 0
	replica.gatling_firing = (flags & FLAG_GATLING_FIRING) != 0
	replica.dual_wield = (flags & FLAG_DUAL_WIELD) != 0
	replica.gatling_placed = (flags & FLAG_GATLING_PLACED) != 0
	replica.spawned = (flags & FLAG_SPAWNED) != 0
	return replica


## Self-contained parts, in send order. `owner_slot` is -1 for a copy nobody owns. The
## owner's record leads, so it and the owner's pose are always in part 0.
static func encode_snapshot_parts(snapshot: Dictionary) -> Array[PackedByteArray]:
	var actors: Array = snapshot.get("actors", [])
	var owner_slot: int = int(snapshot.get("owner_slot", -1))
	var count: int = mini(actors.size(), MAX_ACTORS)
	var owner: ParticipantReplica = null
	var ordered: Array = []
	for index: int in count:
		var replica: ParticipantReplica = actors[index]
		if owner == null and int(replica.slot) == owner_slot:
			owner = replica
			continue
		ordered.append(replica)
	if owner != null:
		ordered.push_front(owner)
	# Per peer: false only for a client that solves its own pose.
	var pose_payload: PackedByteArray = _aim_pose_payload(owner, bool(snapshot.get("owner_aim_full", true)))
	var first: int = maxi(1, (MAX_SNAPSHOT_BYTES - SNAPSHOT_HEADER_BYTES - 2 - pose_payload.size()) / ACTOR_BYTES)
	var groups: Array[Array] = []
	var at: int = 0
	while at < ordered.size() and groups.size() < MAX_SNAPSHOT_PARTS:
		var take: int = first if groups.is_empty() else MAX_ACTORS_PER_PART
		groups.append(ordered.slice(at, at + take))
		at += take
	if groups.is_empty():
		# A roster nobody is in is still a tick with a clock and a phase on it.
		groups.append([])
	var encoded: Array[PackedByteArray] = []
	for index: int in groups.size():
		encoded.append(_encode_snapshot_part(
			snapshot, groups[index], owner_slot, index, groups.size(),
			pose_payload if index == 0 else PackedByteArray()))
	return encoded


## Part 0 only: the whole roster only when it fits one datagram. The server sends parts.
static func encode_snapshot(snapshot: Dictionary) -> PackedByteArray:
	return encode_snapshot_parts(snapshot)[0]


static func _encode_snapshot_part(snapshot: Dictionary, group: Array, owner_slot: int, part: int, parts: int, pose_payload: PackedByteArray) -> PackedByteArray:
	var buffer := StreamPeerBuffer.new()
	buffer.put_u8(MSG_SNAPSHOT)
	buffer.put_u32(clampi(int(snapshot.get("server_tick", 0)), 0, MAX_U32))
	buffer.put_u16(clampi(int(snapshot.get("match_generation", 0)), 0, 65535))
	buffer.put_u32(clampi(int(snapshot.get("elapsed_ms", 0)), 0, MAX_U32))
	buffer.put_u8(clampi(int(snapshot.get("phase", PHASE_PLAYING)), 0, 2))
	var match_flags: int = 0
	if bool(snapshot.get("overtime", false)):
		match_flags |= MATCH_FLAG_OVERTIME
	if bool(snapshot.get("round_freeze", false)):
		match_flags |= MATCH_FLAG_ROUND_FREEZE
	buffer.put_u8(match_flags)
	buffer.put_u32(clampi(int(snapshot.get("last_processed_seq", 0)), 0, MAX_U32))
	buffer.put_u8(clampi(int(snapshot.get("queue_depth", 0)), 0, 255))
	buffer.put_u8(clampi(int(snapshot.get("frozen", 0)), 0, 255))
	buffer.put_u8(clampi(int(snapshot.get("queue_target", 0)), 0, 255))
	buffer.put_u8(clampi(part, 0, MAX_SNAPSHOT_PARTS - 1))
	buffer.put_u8(clampi(parts, 1, MAX_SNAPSHOT_PARTS))
	buffer.put_u8(group.size())
	for replica: ParticipantReplica in group:
		encode_replica(buffer, replica, int(replica.slot) == owner_slot)
	# Only the owner's addressed copy carries the pose suffix.
	buffer.put_u16(pose_payload.size())
	buffer.put_data(pose_payload)
	return buffer.data_array


## Empty when anything is wrong: no owner or poses, too many hands, a refused pose, a token
## too long. Packed by hand: `var_to_bytes` repeats every key name and overflows the MTU.
## `full` false sends only the per-hand state a self-solving client cannot know.
static func _aim_pose_payload(owner: ParticipantReplica, full: bool = true) -> PackedByteArray:
	if owner == null or owner.aim_poses.is_empty() or owner.aim_poses.size() > 2:
		return PackedByteArray()
	var buffer := StreamPeerBuffer.new()
	buffer.put_u8(AIM_SUFFIX_POSES if full else AIM_SUFFIX_STATES)
	buffer.put_u8(owner.aim_poses.size())
	for value: Variant in owner.aim_poses:
		if not value is Dictionary or not _aim_pose_valid(value, owner):
			return PackedByteArray()
		if full:
			if not _encode_aim_pose(buffer, value):
				return PackedByteArray()
		elif not _encode_aim_state(buffer, value):
			return PackedByteArray()
	var payload: PackedByteArray = buffer.data_array
	return PackedByteArray() if payload.size() > MAX_AIM_POSE_BYTES else payload


## False for an unnamed hand, which leaves the whole suffix off.
static func _encode_aim_state(buffer: StreamPeerBuffer, pose: Dictionary) -> bool:
	var hand: int = AIM_HANDS.find(str(pose.get("hand", "")))
	if hand < 0:
		return false
	buffer.put_u8(hand)
	buffer.put_u16(clampi(int(roundf(clampf(float(pose.get("ads_blend", 0.0)), 0.0, 1.0) * 65535.0)), 0, 65535))
	buffer.put_u16(clampi(int(pose.get("shot_sequence", 0)), 0, 65535))
	buffer.put_u32(AimContracts.revision_digest(str(pose.get("definition_revision", ""))))
	return true


## No tick or life on the wire: the caller takes them from the record and the header.
static func _decode_aim_state(buffer: StreamPeerBuffer) -> Dictionary:
	if _left(buffer) < AIM_STATE_BYTES:
		return {}
	var hand: int = buffer.get_u8()
	if hand >= AIM_HANDS.size():
		return {}
	return {
		"ok": true,
		"hand": AIM_HANDS[hand],
		"ads_blend": float(buffer.get_u16()) / 65535.0,
		"shot_sequence": buffer.get_u16(),
		"revision_digest": buffer.get_u32(),
	}


## False for a token too long for its length byte, which leaves the whole suffix off.
static func _encode_aim_pose(buffer: StreamPeerBuffer, pose: Dictionary) -> bool:
	buffer.put_u32(clampi(int(pose["tick"]), 0, MAX_U32))
	buffer.put_u16(clampi(int(pose["life"]), 0, 65535))
	for key: String in AIM_POSE_TOKENS:
		var token: PackedByteArray = str(pose[key]).to_utf8_buffer()
		if token.size() > MAX_AIM_POSE_TOKEN:
			return false
		buffer.put_u8(token.size())
		buffer.put_data(token)
	_put_transform(buffer, pose["asset_to_eye"])
	var bores: Array = pose["bores_eye"]
	buffer.put_u8(bores.size())
	for bore: Variant in bores:
		_put_transform(buffer, bore)
	for key: String in ["ads_blend", "fov_scale", "near_clip_m", "hold_frame"]:
		buffer.put_float(float(pose[key]))
	return true


## Every read is counted against what is left first: reading past the end of a
## StreamPeerBuffer answers zero instead of failing.
static func _decode_aim_pose(buffer: StreamPeerBuffer) -> Dictionary:
	if _left(buffer) < 6:
		return {}
	var pose: Dictionary = {"ok": true, "tick": buffer.get_u32(), "life": buffer.get_u16()}
	for key: String in AIM_POSE_TOKENS:
		if _left(buffer) < 1:
			return {}
		var length: int = buffer.get_u8()
		if _left(buffer) < length:
			return {}
		pose[key] = buffer.get_data(length)[1].get_string_from_utf8() if length > 0 else ""
	if _left(buffer) < TRANSFORM_BYTES + 1:
		return {}
	pose["asset_to_eye"] = _get_transform(buffer)
	var bores: int = buffer.get_u8()
	if bores > MAX_AIM_POSE_BORES or _left(buffer) < bores * TRANSFORM_BYTES + 16:
		return {}
	var barrels: Array = []
	for index: int in bores:
		barrels.append(_get_transform(buffer))
	pose["bores_eye"] = barrels
	for key: String in ["ads_blend", "fov_scale", "near_clip_m", "hold_frame"]:
		pose[key] = buffer.get_float()
	return pose


static func _left(buffer: StreamPeerBuffer) -> int:
	return buffer.get_size() - buffer.get_position()


static func _put_transform(buffer: StreamPeerBuffer, value: Variant) -> void:
	var transform: Transform3D = value if value is Transform3D else Transform3D.IDENTITY
	for column: Vector3 in [transform.basis.x, transform.basis.y, transform.basis.z, transform.origin]:
		buffer.put_float(column.x)
		buffer.put_float(column.y)
		buffer.put_float(column.z)


static func _get_transform(buffer: StreamPeerBuffer) -> Transform3D:
	var columns: Array[Vector3] = []
	for index: int in 4:
		columns.append(Vector3(buffer.get_float(), buffer.get_float(), buffer.get_float()))
	return Transform3D(Basis(columns[0], columns[1], columns[2]), columns[3])


## {} for a malformed packet. `refused` counts unreadable records. `actors` is this part's
## slice only; a caller leaves the slots it was not sent alone.
static func decode_snapshot(bytes: PackedByteArray, weapon_ids: PackedStringArray, character_ids: PackedStringArray) -> Dictionary:
	if bytes.size() < SNAPSHOT_HEADER_BYTES or bytes[0] != MSG_SNAPSHOT:
		return {}
	var buffer := StreamPeerBuffer.new()
	buffer.data_array = bytes
	buffer.seek(1)
	var result := {
		"server_tick": buffer.get_u32(),
		"match_generation": buffer.get_u16(),
		"elapsed_ms": buffer.get_u32(),
		"phase": buffer.get_u8(),
		"match_flags": buffer.get_u8(),
		"last_processed_seq": buffer.get_u32(),
		"queue_depth": buffer.get_u8(),
		"frozen": buffer.get_u8(),
		"queue_target": buffer.get_u8(),
		"part": buffer.get_u8(),
		"parts": buffer.get_u8(),
	}
	var count: int = buffer.get_u8()
	var fixed_end: int = SNAPSHOT_HEADER_BYTES + count * ACTOR_BYTES
	if count > MAX_ACTORS or bytes.size() < fixed_end + 2 or (int(result.match_flags) & ~MATCH_FLAGS_ALLOWED) != 0:
		return {}
	if int(result.parts) < 1 or int(result.parts) > MAX_SNAPSHOT_PARTS or int(result.part) >= int(result.parts):
		return {}
	result["overtime"] = (int(result.match_flags) & MATCH_FLAG_OVERTIME) != 0
	result["round_freeze"] = (int(result.match_flags) & MATCH_FLAG_ROUND_FREEZE) != 0
	var actors: Array = []
	var refused: int = 0
	var owner: ParticipantReplica = null
	for index: int in count:
		var flags_offset: int = SNAPSHOT_HEADER_BYTES + index * ACTOR_BYTES + 1
		var flags: int = int(bytes[flags_offset]) | (int(bytes[flags_offset + 1]) << 8)
		var replica: ParticipantReplica = decode_replica(buffer, weapon_ids, character_ids)
		if replica == null:
			if (flags & FLAG_SELF) != 0:
				return {}
			refused += 1
			continue
		if (flags & FLAG_SELF) != 0:
			if owner != null:
				return {}
			owner = replica
		actors.append(replica)
	var pose_length: int = buffer.get_u16()
	if pose_length > MAX_AIM_POSE_BYTES or bytes.size() != fixed_end + 2 + pose_length:
		return {}
	if pose_length > 0:
		if owner == null:
			return {}
		var suffix := StreamPeerBuffer.new()
		suffix.data_array = bytes.slice(fixed_end + 2)
		if _left(suffix) < 2:
			return {}
		var kind: int = suffix.get_u8()
		if kind != AIM_SUFFIX_POSES and kind != AIM_SUFFIX_STATES:
			return {}
		var expected: int = suffix.get_u8()
		if expected < 1 or expected > 2:
			return {}
		var decoded: Array = []
		var hands: Array[String] = []
		for index: int in expected:
			var pose: Dictionary = _decode_aim_pose(suffix) if kind == AIM_SUFFIX_POSES else _decode_aim_state(suffix)
			if pose.is_empty() or not _aim_hand_valid(str(pose.get("hand", "")), owner):
				return {}
			if kind == AIM_SUFFIX_POSES and not _aim_pose_valid(pose, owner):
				return {}
			var hand: String = str(pose["hand"])
			if hands.has(hand):
				return {}
			hands.append(hand)
			if kind == AIM_SUFFIX_STATES:
				pose["life"] = owner.life
				pose["tick"] = int(result.get("server_tick", 0))
			decoded.append(pose)
		if _left(suffix) != 0:
			return {}
		if kind == AIM_SUFFIX_POSES:
			owner.aim_poses = decoded
		else:
			owner.aim_states = decoded
	result["actors"] = actors
	result["refused"] = refused
	return result


static func _aim_hand_valid(hand: String, replica: ParticipantReplica) -> bool:
	return hand in (["left", "right"] if replica.dual_wield else ["single"])


static func _aim_pose_valid(pose: Dictionary, replica: ParticipantReplica) -> bool:
	if pose.get("ok") != true or typeof(pose.get("tick")) != TYPE_INT or int(pose["tick"]) < 0:
		return false
	if typeof(pose.get("life")) != TYPE_INT or int(pose["life"]) != replica.life:
		return false
	for key: String in ["actor_id", "weapon_id", "instance_id", "hand", "definition_id", "definition_revision"]:
		if typeof(pose.get(key)) != TYPE_STRING or str(pose[key]).is_empty():
			return false
	if not replica.id.is_empty() and str(pose["actor_id"]) != replica.id:
		return false
	if not _aim_hand_valid(str(pose["hand"]), replica):
		return false
	if not replica.dual_wield and str(pose["weapon_id"]) != replica.weapon_id:
		return false
	if not pose.get("asset_to_eye") is Transform3D:
		return false
	var model: Transform3D = pose["asset_to_eye"]
	if not model.is_finite() or absf(model.basis.determinant()) < 0.000000001:
		return false
	if not pose.get("bores_eye") is Array or (pose["bores_eye"] as Array).is_empty() or (pose["bores_eye"] as Array).size() > 2:
		return false
	for value: Variant in pose["bores_eye"]:
		if not value is Transform3D:
			return false
		var bore: Transform3D = value
		if not bore.is_finite() or not _rigid_bore(bore.basis):
			return false
	for key: String in ["ads_blend", "fov_scale", "near_clip_m", "hold_frame"]:
		if typeof(pose.get(key)) not in [TYPE_FLOAT, TYPE_INT] or not is_finite(float(pose[key])):
			return false
	return float(pose["ads_blend"]) >= 0.0 and float(pose["ads_blend"]) <= 1.0 and float(pose["fov_scale"]) > 0.0 and float(pose["near_clip_m"]) > 0.0


static func _rigid_bore(basis: Basis) -> bool:
	return (
		absf(basis.determinant() - 1.0) <= 0.001
		and absf(basis.x.length_squared() - 1.0) <= 0.001
		and absf(basis.y.length_squared() - 1.0) <= 0.001
		and absf(basis.z.length_squared() - 1.0) <= 0.001
		and absf(basis.x.dot(basis.y)) <= 0.001
		and absf(basis.x.dot(basis.z)) <= 0.001
		and absf(basis.y.dot(basis.z)) <= 0.001
	)
