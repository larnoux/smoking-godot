# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The match over WebSockets, for a browser, which cannot open the game's UDP socket. TCP
## delivers everything reliably and in order, whatever mode and channel a packet asks for.

const ReliablePacer = preload("res://scripts/adapters/network_match/reliable_pacer.gd")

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


## Null with no socket. `address` is the scheme and the host.
static func dial(address: String, port: int) -> WebSocketMultiplayerPeer:
	var peer := _peer()
	return peer if peer.create_client("%s:%d" % [address, port]) == OK else null


static func listen(port: int, bind_address: String) -> WebSocketMultiplayerPeer:
	var peer := _peer()
	return peer if peer.create_server(port, bind_address) == OK else null


static func is_backed_up(peer: MultiplayerPeer, peer_id: int) -> bool:
	var socket: WebSocketPeer = _socket(peer, peer_id)
	return socket != null and socket.get_current_outbound_buffered_amount() > BACKED_UP_BYTES


## Drops a peer that leaves a ping unanswered for `SILENCE_SECONDS`.
static func watch(peer: MultiplayerPeer, peer_id: int) -> void:
	var socket: WebSocketPeer = _socket(peer, peer_id)
	if socket != null:
		socket.heartbeat_interval = SILENCE_SECONDS


## Otherwise a small packet can wait for the one before it to be acknowledged.
static func hurry(peer: MultiplayerPeer, peer_id: int) -> void:
	var socket: WebSocketPeer = _socket(peer, peer_id)
	if socket != null and not OS.has_feature("web"):
		socket.set_no_delay(true)


## "" for a peer of another transport.
static func requested_url(peer: MultiplayerPeer, peer_id: int) -> String:
	var socket: WebSocketPeer = _socket(peer, peer_id)
	return socket.get_requested_url() if socket != null else ""


static func _socket(peer: MultiplayerPeer, peer_id: int) -> WebSocketPeer:
	var sockets := peer as WebSocketMultiplayerPeer
	return sockets.get_peer(peer_id) if sockets != null else null


static func _peer() -> WebSocketMultiplayerPeer:
	var peer := WebSocketMultiplayerPeer.new()
	peer.inbound_buffer_size = BUFFER_BYTES
	peer.outbound_buffer_size = BUFFER_BYTES
	peer.max_queued_packets = MAX_QUEUED_PACKETS
	return peer
