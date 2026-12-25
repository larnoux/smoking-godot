## The wire format between the dedicated server and its clients: its version and every name
## callers use, each a constant alias or a one-line forward to the codecs beside it, which
## never preload this file. Commands and snapshots are packed by hand, so a client cannot
## smuggle anything and a snapshot costs tens of bytes per actor; the small rare messages use
## variant serialisation with objects refused. Malformed input decodes to an empty result.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")

const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")
const HandshakeCodec = preload("res://scripts/adapters/network_match/handshake_codec.gd")
const ModeStateCodec = preload("res://scripts/adapters/network_match/mode_state_codec.gd")
const CommandCodec = preload("res://scripts/adapters/network_match/command_codec.gd")
const SnapshotCodec = preload("res://scripts/adapters/network_match/snapshot_codec.gd")
const OwnerStateCodec = preload("res://scripts/adapters/network_match/owner_state_codec.gd")
const IntentCodec = preload("res://scripts/adapters/network_match/intent_codec.gd")
const AdminCodec = preload("res://scripts/adapters/network_match/admin_codec.gd")
const EventCodec = preload("res://scripts/adapters/network_match/event_codec.gd")
const SessionControlCodec = preload("res://scripts/adapters/network_match/session_control_codec.gd")

## A mismatch is refused outright. Each version's change: PROTOCOL_HISTORY.md beside this file.
const PROTOCOL_VERSION: int = 38


const MSG_WELCOME: int = WireCommon.MSG_WELCOME
const MSG_COMMANDS: int = WireCommon.MSG_COMMANDS
const MSG_SNAPSHOT: int = WireCommon.MSG_SNAPSHOT
const MSG_EVENTS: int = WireCommon.MSG_EVENTS
const MSG_RESPAWN_REQUEST: int = WireCommon.MSG_RESPAWN_REQUEST
const MSG_MATCH_PHASE: int = WireCommon.MSG_MATCH_PHASE
const MSG_DISCONNECT: int = WireCommon.MSG_DISCONNECT
const MSG_OWNER_STATE: int = WireCommon.MSG_OWNER_STATE
const MSG_INTENT: int = WireCommon.MSG_INTENT
const MSG_READY: int = WireCommon.MSG_READY
const MSG_WORLD_BUILT: int = WireCommon.MSG_WORLD_BUILT
const MSG_DUEL_STATE: int = WireCommon.MSG_DUEL_STATE
const MSG_ROUND_STATE: int = WireCommon.MSG_ROUND_STATE
const MSG_NAMES: int = WireCommon.MSG_NAMES
const MSG_ADMIN: int = WireCommon.MSG_ADMIN
const MSG_ADMIN_RESULT: int = WireCommon.MSG_ADMIN_RESULT
const MSG_SERVER_CONFIG: int = WireCommon.MSG_SERVER_CONFIG
const MSG_REWELCOME: int = WireCommon.MSG_REWELCOME
const MSG_MAPS_REPORT: int = WireCommon.MSG_MAPS_REPORT
const MSG_OWNER_CHANGED: int = WireCommon.MSG_OWNER_CHANGED
const MSG_HOST_CHALLENGE: int = WireCommon.MSG_HOST_CHALLENGE
const MSG_HOST_PROOF: int = WireCommon.MSG_HOST_PROOF
const MSG_HOST_GRANTED: int = WireCommon.MSG_HOST_GRANTED
const MSG_VOTE_CALL: int = WireCommon.MSG_VOTE_CALL
const MSG_VOTE_CAST: int = WireCommon.MSG_VOTE_CAST
const MSG_VOTE_STATE: int = WireCommon.MSG_VOTE_STATE
const MSG_VOTE_RESULT: int = WireCommon.MSG_VOTE_RESULT
const MSG_VOTE_HOST: int = WireCommon.MSG_VOTE_HOST
const CH_RELIABLE: int = WireCommon.CH_RELIABLE
const CH_SNAPSHOT: int = WireCommon.CH_SNAPSHOT
const CH_COMMANDS: int = WireCommon.CH_COMMANDS
const CHANNEL_COUNT: int = WireCommon.CHANNEL_COUNT
const MAX_ACTORS: int = WireCommon.MAX_ACTORS
const MAX_U32: int = WireCommon.MAX_U32


static func message_id(bytes: PackedByteArray) -> int:
	return WireCommon.message_id(bytes)


static func encode_control(message: int, fields: Dictionary) -> PackedByteArray:
	return WireCommon.encode_control(message, fields)


static func decode_control(bytes: PackedByteArray) -> Dictionary:
	return WireCommon.decode_control(bytes)


static func wire_safe(value: Variant) -> Variant:
	return WireCommon.wire_safe(value)


static func encode_match_playing(match_generation: int) -> PackedByteArray:
	return SessionControlCodec.encode_match_playing(match_generation)


static func encode_match_finished(match_record: Dictionary, rematch_in_ticks: int) -> PackedByteArray:
	return SessionControlCodec.encode_match_finished(match_record, rematch_in_ticks)


static func decode_match_phase(bytes: PackedByteArray) -> Dictionary:
	return SessionControlCodec.decode_match_phase(bytes)


static func encode_disconnect(reason: String) -> PackedByteArray:
	return SessionControlCodec.encode_disconnect(reason)


static func decode_disconnect(bytes: PackedByteArray) -> Dictionary:
	return SessionControlCodec.decode_disconnect(bytes)


static func encode_world_built(predicts_aim: bool) -> PackedByteArray:
	return SessionControlCodec.encode_world_built(predicts_aim)


static func decode_world_built(bytes: PackedByteArray) -> Dictionary:
	return SessionControlCodec.decode_world_built(bytes)


static func encode_ready() -> PackedByteArray:
	return SessionControlCodec.encode_ready()


static func decode_ready(bytes: PackedByteArray) -> Dictionary:
	return SessionControlCodec.decode_ready(bytes)


static func encode_respawn_request() -> PackedByteArray:
	return SessionControlCodec.encode_respawn_request()


static func decode_respawn_request(bytes: PackedByteArray) -> Dictionary:
	return SessionControlCodec.decode_respawn_request(bytes)


const MAX_PLAYER_NAME: int = HandshakeCodec.MAX_PLAYER_NAME
const MAX_RAW_PLAYER_NAME: int = HandshakeCodec.MAX_RAW_PLAYER_NAME
const MAX_AUTH_BYTES: int = HandshakeCodec.MAX_AUTH_BYTES
const PARTICIPANT_ID_PREFIXES: PackedStringArray = HandshakeCodec.PARTICIPANT_ID_PREFIXES


static func encode_auth(fields: Dictionary) -> PackedByteArray:
	return HandshakeCodec.encode_auth(fields, PROTOCOL_VERSION)


static func decode_auth(bytes: PackedByteArray) -> Dictionary:
	return HandshakeCodec.decode_auth(bytes)


static func sanitize_player_name(raw: String) -> String:
	return HandshakeCodec.sanitize_player_name(raw)


static func encode_auth_reply(accepted: bool, reason: String) -> PackedByteArray:
	return HandshakeCodec.encode_auth_reply(accepted, reason)


static func decode_auth_reply(bytes: PackedByteArray) -> Dictionary:
	return HandshakeCodec.decode_auth_reply(bytes)


static func encode_welcome(fields: Dictionary) -> PackedByteArray:
	return HandshakeCodec.encode_welcome(fields)


static func decode_welcome(bytes: PackedByteArray) -> Dictionary:
	return HandshakeCodec.decode_welcome(bytes)


static func encode_rewelcome(welcome: Dictionary) -> PackedByteArray:
	return HandshakeCodec.encode_rewelcome(welcome)


static func decode_rewelcome(bytes: PackedByteArray) -> Dictionary:
	return HandshakeCodec.decode_rewelcome(bytes)


static func encode_names(names: PackedStringArray) -> PackedByteArray:
	return HandshakeCodec.encode_names(names)


static func decode_names(bytes: PackedByteArray, roster_size: int) -> PackedStringArray:
	return HandshakeCodec.decode_names(bytes, roster_size)


const NO_DUEL_ORDER: int = ModeStateCodec.NO_DUEL_ORDER
const MAX_DUEL_PRINT_KIND: int = ModeStateCodec.MAX_DUEL_PRINT_KIND
const NO_DUEL_PRINT_WINNER: int = ModeStateCodec.NO_DUEL_PRINT_WINNER
const MAX_TEAM_SIDE: int = ModeStateCodec.MAX_TEAM_SIDE
const TEAM_SIDE_RED: int = ModeStateCodec.TEAM_SIDE_RED
const TEAM_SIDE_BLUE: int = ModeStateCodec.TEAM_SIDE_BLUE
const NO_BAG_SLOT: int = ModeStateCodec.NO_BAG_SLOT
const VERDICT_EVENT_NONE: int = ModeStateCodec.VERDICT_EVENT_NONE
const VERDICT_EVENT_DECIDED: int = ModeStateCodec.VERDICT_EVENT_DECIDED
const VERDICT_EVENT_ROBBED: int = ModeStateCodec.VERDICT_EVENT_ROBBED
const BR_RESPAWNS_NONE: String = ModeStateCodec.BR_RESPAWNS_NONE
const BR_RESPAWNS_WAVES: String = ModeStateCodec.BR_RESPAWNS_WAVES


static func encode_duel_state(fields: Dictionary) -> PackedByteArray:
	return ModeStateCodec.encode_duel_state(fields)


static func decode_duel_state(bytes: PackedByteArray) -> Dictionary:
	return ModeStateCodec.decode_duel_state(bytes)


static func encode_round_state(fields: Dictionary) -> PackedByteArray:
	return ModeStateCodec.encode_round_state(fields)


static func decode_round_state(bytes: PackedByteArray) -> Dictionary:
	return ModeStateCodec.decode_round_state(bytes)


static func duel_state_fields(wave_start_ms: int, epoch: int, slots: Array[Dictionary]) -> Dictionary:
	return ModeStateCodec.duel_state_fields(wave_start_ms, epoch, slots)


static func round_state_fields(view: Dictionary) -> Dictionary:
	return ModeStateCodec.round_state_fields(view)


static func complete_round_announcements(view: Dictionary) -> void:
	ModeStateCodec.complete_round_announcements(view)


const BUTTON_JUMP: int = CommandCodec.BUTTON_JUMP
const BUTTON_CROUCH: int = CommandCodec.BUTTON_CROUCH
const BUTTON_WALK: int = CommandCodec.BUTTON_WALK
const BUTTON_PRIMARY: int = CommandCodec.BUTTON_PRIMARY
const BUTTON_ALTERNATE: int = CommandCodec.BUTTON_ALTERNATE
const BUTTON_RELOAD: int = CommandCodec.BUTTON_RELOAD
const BUTTON_LEAN_LEFT: int = CommandCodec.BUTTON_LEAN_LEFT
const BUTTON_LEAN_RIGHT: int = CommandCodec.BUTTON_LEAN_RIGHT
const AIM_FLAG_V2: int = CommandCodec.AIM_FLAG_V2
const AIM_FLAG_ADS: int = CommandCodec.AIM_FLAG_ADS
const AIM_FLAG_USE: int = CommandCodec.AIM_FLAG_USE
const AIM_FLAG_HOLDABLE: int = CommandCodec.AIM_FLAG_HOLDABLE
const AIM_FLAG_DYNAMIC: int = CommandCodec.AIM_FLAG_DYNAMIC
const AIM_FLAG_ALLOWED: int = CommandCodec.AIM_FLAG_ALLOWED
const DYNAMIC_STOCK_SCALE: float = CommandCodec.DYNAMIC_STOCK_SCALE
const DYNAMIC_STOCK_BYTES: int = CommandCodec.DYNAMIC_STOCK_BYTES
const LEAD_WIRE_TOLERANCE: float = CommandCodec.LEAD_WIRE_TOLERANCE
const MAX_COMMANDS_PER_BATCH: int = CommandCodec.MAX_COMMANDS_PER_BATCH
const COMMAND_BYTES: int = CommandCodec.COMMAND_BYTES
const RENDER_TICK_FRACTION_BITS: int = CommandCodec.RENDER_TICK_FRACTION_BITS
const RENDER_TICK_SCALE: float = CommandCodec.RENDER_TICK_SCALE


static func encode_commands(newest_seq: int, commands: Array, render_tick: float) -> PackedByteArray:
	return CommandCodec.encode_commands(newest_seq, commands, render_tick)


static func decode_commands(bytes: PackedByteArray) -> Dictionary:
	return CommandCodec.decode_commands(bytes)


const FLAG_ALIVE: int = SnapshotCodec.FLAG_ALIVE
const FLAG_CROUCHED: int = SnapshotCodec.FLAG_CROUCHED
const FLAG_GROUNDED: int = SnapshotCodec.FLAG_GROUNDED
const FLAG_IN_WATER: int = SnapshotCodec.FLAG_IN_WATER
const FLAG_RELOADING: int = SnapshotCodec.FLAG_RELOADING
const FLAG_BOT: int = SnapshotCodec.FLAG_BOT
const FLAG_VACANT: int = SnapshotCodec.FLAG_VACANT
const FLAG_SELF: int = SnapshotCodec.FLAG_SELF
const FLAG_WALKING: int = SnapshotCodec.FLAG_WALKING
const FLAG_SWIMMING: int = SnapshotCodec.FLAG_SWIMMING
const FLAG_LADDER: int = SnapshotCodec.FLAG_LADDER
const FLAG_GATLING_DEPLOYED: int = SnapshotCodec.FLAG_GATLING_DEPLOYED
const FLAG_GATLING_FIRING: int = SnapshotCodec.FLAG_GATLING_FIRING
const FLAG_DUAL_WIELD: int = SnapshotCodec.FLAG_DUAL_WIELD
const FLAG_GATLING_PLACED: int = SnapshotCodec.FLAG_GATLING_PLACED
const FLAG_SPAWNED: int = SnapshotCodec.FLAG_SPAWNED
const PHASE_IDLE: int = SnapshotCodec.PHASE_IDLE
const PHASE_PLAYING: int = SnapshotCodec.PHASE_PLAYING
const PHASE_FINISHED: int = SnapshotCodec.PHASE_FINISHED
const PHASE_NAMES: PackedStringArray = SnapshotCodec.PHASE_NAMES
const MATCH_FLAG_OVERTIME: int = SnapshotCodec.MATCH_FLAG_OVERTIME
const MATCH_FLAG_ROUND_FREEZE: int = SnapshotCodec.MATCH_FLAG_ROUND_FREEZE
const MATCH_FLAGS_ALLOWED: int = SnapshotCodec.MATCH_FLAGS_ALLOWED
static var WEAPON_IDS: PackedStringArray = SnapshotCodec.WEAPON_IDS
static var SOURCE_WEAPON_IDS: PackedStringArray = SnapshotCodec.SOURCE_WEAPON_IDS
const WEAPON_NONE: int = SnapshotCodec.WEAPON_NONE
const CHARACTER_NONE: int = SnapshotCodec.CHARACTER_NONE
const RELOAD_PHASES: PackedStringArray = SnapshotCodec.RELOAD_PHASES
const SNAPSHOT_HEADER_BYTES: int = SnapshotCodec.SNAPSHOT_HEADER_BYTES
const ACTOR_BYTES: int = SnapshotCodec.ACTOR_BYTES
const DEATH_ANIM_NONE: int = SnapshotCodec.DEATH_ANIM_NONE
const ACTOR_CHARACTER_OFFSET: int = SnapshotCodec.ACTOR_CHARACTER_OFFSET
const ACTOR_WEAPON_OFFSET: int = SnapshotCodec.ACTOR_WEAPON_OFFSET
const ACTOR_PHASE_OFFSET: int = SnapshotCodec.ACTOR_PHASE_OFFSET
const ACTOR_DEATH_ANIM_OFFSET: int = SnapshotCodec.ACTOR_DEATH_ANIM_OFFSET
const ENET_MTU_BYTES: int = SnapshotCodec.ENET_MTU_BYTES
const MAX_SNAPSHOT_BYTES: int = SnapshotCodec.MAX_SNAPSHOT_BYTES
const MAX_ACTORS_PER_PART: int = SnapshotCodec.MAX_ACTORS_PER_PART
const MAX_SNAPSHOT_PARTS: int = SnapshotCodec.MAX_SNAPSHOT_PARTS
const MAX_AIM_POSE_BYTES: int = SnapshotCodec.MAX_AIM_POSE_BYTES
const AIM_POSE_TOKENS: PackedStringArray = SnapshotCodec.AIM_POSE_TOKENS
const MAX_AIM_POSE_TOKEN: int = SnapshotCodec.MAX_AIM_POSE_TOKEN
const MAX_AIM_POSE_BORES: int = SnapshotCodec.MAX_AIM_POSE_BORES
const AIM_SUFFIX_STATES: int = SnapshotCodec.AIM_SUFFIX_STATES
const AIM_SUFFIX_POSES: int = SnapshotCodec.AIM_SUFFIX_POSES
const AIM_STATE_BYTES: int = SnapshotCodec.AIM_STATE_BYTES
const AIM_HANDS: PackedStringArray = SnapshotCodec.AIM_HANDS
const TRANSFORM_BYTES: int = SnapshotCodec.TRANSFORM_BYTES


static func weapon_index(weapon_id: String) -> int:
	return SnapshotCodec.weapon_index(weapon_id)


static func weapon_id_at(index: int, table: PackedStringArray) -> String:
	return SnapshotCodec.weapon_id_at(index, table)


static func build_character_ids() -> PackedStringArray:
	return SnapshotCodec.build_character_ids()


static func character_index(character_id: String) -> int:
	return SnapshotCodec.character_index(character_id)


static func character_id_at(index: int, table: PackedStringArray) -> String:
	return SnapshotCodec.character_id_at(index, table)


static func reload_phase_index(phase: String) -> int:
	return SnapshotCodec.reload_phase_index(phase)


static func phase_code(phase: String) -> int:
	return SnapshotCodec.phase_code(phase)


static func phase_name(code: int) -> String:
	return SnapshotCodec.phase_name(code)


static func encode_replica(buffer: StreamPeerBuffer, replica: ParticipantReplica, for_owner: bool) -> void:
	SnapshotCodec.encode_replica(buffer, replica, for_owner)


static func decode_replica(buffer: StreamPeerBuffer, weapon_ids: PackedStringArray, character_ids: PackedStringArray) -> ParticipantReplica:
	return SnapshotCodec.decode_replica(buffer, weapon_ids, character_ids)


static func encode_snapshot_parts(snapshot: Dictionary) -> Array[PackedByteArray]:
	return SnapshotCodec.encode_snapshot_parts(snapshot)


static func encode_snapshot(snapshot: Dictionary) -> PackedByteArray:
	return SnapshotCodec.encode_snapshot(snapshot)


static func _encode_aim_pose(buffer: StreamPeerBuffer, pose: Dictionary) -> bool:
	return SnapshotCodec._encode_aim_pose(buffer, pose)


static func decode_snapshot(bytes: PackedByteArray, weapon_ids: PackedStringArray, character_ids: PackedStringArray) -> Dictionary:
	return SnapshotCodec.decode_snapshot(bytes, weapon_ids, character_ids)


static func owner_state_fields(replica: ParticipantReplica, economy: Dictionary = {}, respawn_ready_ms: int = 0, spectating: int = 0, in_buy_zone: bool = false) -> Dictionary:
	return OwnerStateCodec.owner_state_fields(replica, economy, respawn_ready_ms, spectating, in_buy_zone)


static func encode_owner_state(replica: ParticipantReplica, economy: Dictionary = {}, respawn_ready_ms: int = 0, spectating: int = 0, in_buy_zone: bool = false) -> PackedByteArray:
	return OwnerStateCodec.encode_owner_state(replica, economy, respawn_ready_ms, spectating, in_buy_zone)


static func decode_owner_state(bytes: PackedByteArray) -> Dictionary:
	return OwnerStateCodec.decode_owner_state(bytes)


static func apply_owner_state(replica: ParticipantReplica, fields: Dictionary) -> void:
	OwnerStateCodec.apply_owner_state(replica, fields)


const INTENT_PURCHASE: String = IntentCodec.INTENT_PURCHASE
const INTENT_SELECT_WEAPON: String = IntentCodec.INTENT_SELECT_WEAPON
const INTENT_SELECT_INSTANCE: String = IntentCodec.INTENT_SELECT_INSTANCE
const INTENT_SELECT_PISTOL_PAIR: String = IntentCodec.INTENT_SELECT_PISTOL_PAIR
const INTENT_SUICIDE: String = IntentCodec.INTENT_SUICIDE
const INTENT_SPECTATE: String = IntentCodec.INTENT_SPECTATE
const INTENT_JOIN_PLAY: String = IntentCodec.INTENT_JOIN_PLAY
const INTENT_LEAVE_SESSION: String = IntentCodec.INTENT_LEAVE_SESSION
const INTENT_DROP: String = IntentCodec.INTENT_DROP
const INTENT_TEAM: String = IntentCodec.INTENT_TEAM
const INTENT_TAKE_OVER: String = IntentCodec.INTENT_TAKE_OVER
const INTENT_FIELDS: Dictionary = IntentCodec.INTENT_FIELDS
const INTENT_INT_FIELDS: Dictionary = IntentCodec.INTENT_INT_FIELDS
const INTENT_VALUES: Dictionary = IntentCodec.INTENT_VALUES
const MAX_INTENT_TOKEN: int = IntentCodec.MAX_INTENT_TOKEN
const MAX_INTENT_BYTES: int = IntentCodec.MAX_INTENT_BYTES
const EVENT_INTENT_RESULT: String = IntentCodec.EVENT_INTENT_RESULT
const OWNER_CHANGE_TAKE_OVER: String = IntentCodec.OWNER_CHANGE_TAKE_OVER
const OWNER_CHANGE_ENDED: String = IntentCodec.OWNER_CHANGE_ENDED
const MAX_OWNER_CHANGED_BYTES: int = IntentCodec.MAX_OWNER_CHANGED_BYTES
const OWNER_CHANGED_KEYS: PackedStringArray = IntentCodec.OWNER_CHANGED_KEYS


static func encode_intent(kind: String, request: int, fields: Dictionary = {}) -> PackedByteArray:
	return IntentCodec.encode_intent(kind, request, fields)


static func decode_intent(bytes: PackedByteArray) -> Dictionary:
	return IntentCodec.decode_intent(bytes)


static func encode_owner_changed(fields: Dictionary) -> PackedByteArray:
	return IntentCodec.encode_owner_changed(fields)


static func decode_owner_changed(bytes: PackedByteArray) -> Dictionary:
	return IntentCodec.decode_owner_changed(bytes)


const MAX_ADMIN_BYTES: int = AdminCodec.MAX_ADMIN_BYTES
const MAX_ADMIN_TOKEN: int = AdminCodec.MAX_ADMIN_TOKEN
const MAX_HOST_BYTES: int = AdminCodec.MAX_HOST_BYTES
const HOST_TOKEN_BYTES: int = AdminCodec.HOST_TOKEN_BYTES
const MAX_SERVER_CONFIG_BYTES: int = AdminCodec.MAX_SERVER_CONFIG_BYTES
const MAX_CONFIG_OPTIONS: int = AdminCodec.MAX_CONFIG_OPTIONS
const MAX_CONFIG_MAPS: int = AdminCodec.MAX_CONFIG_MAPS
const MAX_CONFIG_PENDING: int = AdminCodec.MAX_CONFIG_PENDING
const MAX_CONFIG_LIST: int = AdminCodec.MAX_CONFIG_LIST
const MAX_CONFIG_TEXT: int = AdminCodec.MAX_CONFIG_TEXT
const MAX_CONFIG_DEPTH: int = AdminCodec.MAX_CONFIG_DEPTH
const SERVER_CONFIG_KEYS: PackedStringArray = AdminCodec.SERVER_CONFIG_KEYS
const CONFIG_SEAT_KEYS: PackedStringArray = AdminCodec.CONFIG_SEAT_KEYS
const CONFIG_SEAT_KINDS: PackedStringArray = AdminCodec.CONFIG_SEAT_KINDS
const CONFIG_OPTION_KEYS: PackedStringArray = AdminCodec.CONFIG_OPTION_KEYS
const CONFIG_OPTION_KINDS: PackedStringArray = AdminCodec.CONFIG_OPTION_KINDS
const CONFIG_MAP_KEYS: PackedStringArray = AdminCodec.CONFIG_MAP_KEYS
const CONFIG_PENDING_KEYS: PackedStringArray = AdminCodec.CONFIG_PENDING_KEYS
const CONFIG_APPLY_WHEN: PackedStringArray = AdminCodec.CONFIG_APPLY_WHEN
const MAX_MAPS_REPORT_BYTES: int = AdminCodec.MAX_MAPS_REPORT_BYTES


static func encode_host_challenge(nonce: PackedByteArray) -> PackedByteArray:
	return AdminCodec.encode_host_challenge(nonce)


static func decode_host_challenge(bytes: PackedByteArray) -> PackedByteArray:
	return AdminCodec.decode_host_challenge(bytes)


static func encode_host_proof(proof: PackedByteArray) -> PackedByteArray:
	return AdminCodec.encode_host_proof(proof)


static func decode_host_proof(bytes: PackedByteArray) -> PackedByteArray:
	return AdminCodec.decode_host_proof(bytes)


static func encode_host_granted() -> PackedByteArray:
	return AdminCodec.encode_host_granted()


static func decode_host_granted(bytes: PackedByteArray) -> bool:
	return AdminCodec.decode_host_granted(bytes)


static func encode_admin(request: int, command: Dictionary) -> PackedByteArray:
	return AdminCodec.encode_admin(request, command)


static func decode_admin(bytes: PackedByteArray) -> Dictionary:
	return AdminCodec.decode_admin(bytes)


static func encode_admin_result(request: int, accepted: bool, reason: String) -> PackedByteArray:
	return AdminCodec.encode_admin_result(request, accepted, reason)


static func decode_admin_result(bytes: PackedByteArray) -> Dictionary:
	return AdminCodec.decode_admin_result(bytes)


static func encode_server_config(state: Dictionary) -> PackedByteArray:
	return AdminCodec.encode_server_config(state)


static func decode_server_config(bytes: PackedByteArray) -> Dictionary:
	return AdminCodec.decode_server_config(bytes)


static func encode_maps_report(ids: PackedStringArray) -> PackedByteArray:
	return AdminCodec.encode_maps_report(ids)


static func decode_maps_report(bytes: PackedByteArray) -> Dictionary:
	return AdminCodec.decode_maps_report(bytes)


const MAX_EVENTS_PER_BATCH: int = EventCodec.MAX_EVENTS_PER_BATCH
const ACTOR_ID_KEYS: PackedStringArray = EventCodec.ACTOR_ID_KEYS
const POLICY_PUBLIC: String = EventCodec.POLICY_PUBLIC
const POLICY_OWNER_ONLY: String = EventCodec.POLICY_OWNER_ONLY
const POLICY_SERVER_ONLY: String = EventCodec.POLICY_SERVER_ONLY
const EVENT_POLICY: Dictionary = EventCodec.EVENT_POLICY


static func policy_for(kind: String) -> String:
	return EventCodec.policy_for(kind)


static func to_wire_event(event: Dictionary, slots: Dictionary) -> Dictionary:
	return EventCodec.to_wire_event(event, slots)


static func from_wire_event(event: Dictionary, ids: PackedStringArray) -> Dictionary:
	return EventCodec.from_wire_event(event, ids)


static func slot_to_id(index: int, ids: PackedStringArray) -> String:
	return EventCodec.slot_to_id(index, ids)


static func encode_events(events: Array) -> PackedByteArray:
	return EventCodec.encode_events(events)


static func decode_events(bytes: PackedByteArray) -> Array[Dictionary]:
	return EventCodec.decode_events(bytes)
