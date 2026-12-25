# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The match over WebSockets, for a browser, which cannot open the game's UDP socket. TCP
## delivers everything reliably and in order, whatever mode and channel a packet asks for.

const ReliablePacer = preload("res://scripts/adapters/network_match/reliable_pacer.gd")

## Asked for by name: the Windows engine is built without them, and a script that names a missing
## class does not load.
const PEER_CLASS: StringName = &"WebSocketMultiplayerPeer"

const SCHEMES: Array[String] = ["ws://", "wss://"]
## A client building its world reads nothing for seconds; what overflows is lost for good.
const BUFFER_BYTES: int = 4 * 1024 * 1024
const MAX_QUEUED_PACKETS: int = 16384
## Godot's client drops what reaches it in the same poll as the close, so the close waits.
const LAST_WORD_SECONDS: float = 0.5
## A tick's budget of reliable data. The system's own buffers have filled by the time any waits here.
const BACKED_UP_BYTES: int = ReliablePacer.BYTES_PER_TICK
## A line that broke without a word is otherwise only noticed by TCP, minutes later.
const SILENCE_SECONDS: float = 30.0


static func handles(address: String) -> bool:
	return SCHEMES.any(func(scheme: String) -> bool: return address.begins_with(scheme))


static func carries(peer: MultiplayerPeer) -> bool:
	return peer != null and peer.is_class(PEER_CLASS)


## Null with no socket, or in an engine without WebSockets. `address` is the scheme and the host.
static func dial(address: String, port: int) -> MultiplayerPeer:
	var peer: Variant = _peer()
	return peer if peer != null and peer.create_client("%s:%d" % [address, port]) == OK else null


static func listen(port: int, bind_address: String) -> MultiplayerPeer:
	var peer: Variant = _peer()
	return peer if peer != null and peer.create_server(port, bind_address) == OK else null


static func is_backed_up(peer: MultiplayerPeer, peer_id: int) -> bool:
	var socket: Variant = _socket(peer, peer_id)
	return socket != null and socket.get_current_outbound_buffered_amount() > BACKED_UP_BYTES


## Drops a peer that leaves a ping unanswered for `SILENCE_SECONDS`.
static func watch(peer: MultiplayerPeer, peer_id: int) -> void:
	var socket: Variant = _socket(peer, peer_id)
	if socket != null:
		socket.heartbeat_interval = SILENCE_SECONDS


## Otherwise a small packet can wait for the one before it to be acknowledged.
static func hurry(peer: MultiplayerPeer, peer_id: int) -> void:
	var socket: Variant = _socket(peer, peer_id)
	if socket != null and not OS.has_feature("web"):
		socket.set_no_delay(true)


## "" for a peer of another transport.
static func requested_url(peer: MultiplayerPeer, peer_id: int) -> String:
	var socket: Variant = _socket(peer, peer_id)
	return socket.get_requested_url() if socket != null else ""


## A WebSocketPeer, or null.
static func _socket(peer: MultiplayerPeer, peer_id: int) -> Variant:
	var sockets: Variant = peer if carries(peer) else null
	return sockets.get_peer(peer_id) if sockets != null else null


static func _peer() -> Variant:
	if not ClassDB.can_instantiate(PEER_CLASS):
		return null
	var peer: Variant = ClassDB.instantiate(PEER_CLASS)
	peer.inbound_buffer_size = BUFFER_BYTES
	peer.outbound_buffer_size = BUFFER_BYTES
	peer.max_queued_packets = MAX_QUEUED_PACKETS
	return peer
