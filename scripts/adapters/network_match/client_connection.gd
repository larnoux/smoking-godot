# SPDX-License-Identifier: GPL-2.0-or-later
## Owns one ENet or WebSocket connection. Read only message IDs for the conditioner queues.
## Suppress the disconnect notification after a local close.
extends RefCounted

const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")
const LinkConditioner = preload("res://scripts/adapters/network_match/link_conditioner.gd")
const WebSocketLink = preload("res://scripts/adapters/network_match/web_socket_link.gd")

## As the transport delivers it, or when a conditioned downlink lets it go.
signal packet_arrived(packet: PackedByteArray)
## A refusal or an undecodable reply, also kept as `auth_reason`. The link is still open:
## whoever listens closes it.
signal authentication_refused(reason: String)
signal authentication_failed()
signal connection_made()
signal connection_failed()
signal server_disconnected()

## ENet's default gives up after five seconds; a Windows window drag freezes the whole
## process, and a first join loads every character.
const TIMEOUT_LIMIT: int = 32
const TIMEOUT_MINIMUM_MS: int = 20000
const TIMEOUT_MAXIMUM_MS: int = 40000

var api: SceneMultiplayer
var peer: MultiplayerPeer
var connected: bool = false
var command_transfer_mode: MultiplayerPeer.TransferMode = MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED
var auth_reason: String = ""

## Null when the link is unconditioned.
var uplink: RefCounted = null
var downlink: RefCounted = null
## Physics ticks, not wall time: see `flush_uplink`.
var link_tick: int = 0
## Out before the uplink, in after the downlink. Packets arriving after a close from this
## end are still counted.
var bytes_in: int = 0
var bytes_out: int = 0

var _counters: Dictionary = {}
var _auth_request: Callable
var _handshake_over: Callable
var _closed_here: bool = false
var keep_trying: Callable = Callable()
var attempt_msec: int = 4000
var _address: String = ""
var _port: int = 0
var _attempt_started_msec: int = 0


## `send_errors` in the client's `counters` is counted here.
func _init(counters: Dictionary) -> void:
	_counters = counters


## A negative override is "not given"; nothing given leaves the link unconditioned. Returns
## an error for an unknown preset.
func configure_link(preset_name: String, latency_override_ms: float, jitter_override_ms: float, loss_override_percent: float, rng_seed: int) -> String:
	uplink = null
	downlink = null
	var latency: float = 0.0
	var jitter: float = 0.0
	var loss_percent: float = 0.0
	var active: bool = false
	if not preset_name.is_empty():
		var values: Array = LinkConditioner.preset(preset_name)
		if values.is_empty():
			return "unknown_net_preset:" + preset_name
		latency = float(values[0])
		jitter = float(values[1])
		loss_percent = float(values[2])
		active = true
	if latency_override_ms >= 0.0:
		latency = latency_override_ms
		active = true
	if jitter_override_ms >= 0.0:
		jitter = jitter_override_ms
		active = true
	if loss_override_percent >= 0.0:
		loss_percent = loss_override_percent
		active = true
	if not active:
		return ""
	uplink = LinkConditioner.new()
	uplink.configure(latency, jitter, loss_percent / 100.0, rng_seed)
	# Separate streams, so a lost command does not decide which snapshot is lost.
	downlink = LinkConditioner.new()
	downlink.configure(latency, jitter, loss_percent / 100.0, rng_seed * 7919 + 1)
	return ""


## `auth_request` gives the auth bytes; `handshake_over` decides whether the downlink holds
## a packet (the handshake is never conditioned). On error no peer is kept. Turns the tree's
## multiplayer poll off (the client pumps ENet on its physics tick); `menu_return` restores it.
func open(tree: SceneTree, root_path: NodePath, address: String, port: int, auth_request: Callable, handshake_over: Callable) -> String:
	_auth_request = auth_request
	_handshake_over = handshake_over
	_closed_here = false
	_address = address
	_port = port
	var result: Error = _dial()
	if result != OK:
		return "connect_failed:%s" % error_string(result)
	api = SceneMultiplayer.new()
	api.server_relay = false
	api.allow_object_decoding = false
	api.auth_callback = _on_auth_reply
	api.multiplayer_peer = peer
	api.peer_authenticating.connect(_on_peer_authenticating)
	api.peer_authentication_failed.connect(_on_auth_failed)
	api.connected_to_server.connect(_on_connected)
	api.connection_failed.connect(_on_connection_failed)
	api.server_disconnected.connect(_on_server_disconnected)
	api.peer_packet.connect(_on_peer_packet)
	tree.set_multiplayer(api, root_path)
	tree.multiplayer_poll = false
	return ""


func _dial() -> Error:
	_attempt_started_msec = Time.get_ticks_msec()
	if WebSocketLink.handles(_address):
		peer = WebSocketLink.dial(_address, _port)
		return OK if peer != null else ERR_CANT_CONNECT
	var dialled := ENetMultiplayerPeer.new()
	var result: Error = dialled.create_client(_address, _port, Protocol.CHANNEL_COUNT)
	peer = dialled if result == OK else null
	return result


## ENet doubles the wait between its own calls, so a server that opens late is missed.
func _dial_again_if_unanswered() -> void:
	if _closed_here or not keep_trying.is_valid() or not is_instance_valid(peer):
		return
	if peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTING:
		return
	if Time.get_ticks_msec() - _attempt_started_msec < attempt_msec or not bool(keep_trying.call()):
		return
	var unanswered: MultiplayerPeer = peer
	if _dial() != OK:
		peer = unanswered
		return
	api.multiplayer_peer = peer
	unanswered.close()


## Discards whatever has not left the host and whatever the conditioners held.
func close() -> void:
	_closed_here = true
	if is_instance_valid(peer) and peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED:
		peer.close()
	connected = false
	_drop_held()


func leave_saying(bytes: PackedByteArray) -> void:
	_closed_here = true
	# Past the conditioner: it drains on the client's tick, and there will be no other.
	if api != null:
		api.send_bytes(bytes, 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)
	_drop_held()
	# `peer.close()` would discard the unsent last word; `peer_disconnect_later` sends it
	# first. The socket must still be polled until it is out.
	var link: ENetPacketPeer = _enet_link()
	connected = false
	if link != null:
		link.peer_disconnect_later()
	else:
		close()


func _drop_held() -> void:
	if uplink != null:
		uplink.clear()
	if downlink != null:
		downlink.clear()


func _enet_link() -> ENetPacketPeer:
	var enet := peer as ENetMultiplayerPeer
	return enet.get_peer(1) if is_instance_valid(enet) else null


## -1 without a live ENet link. The bare hop: conditioning delays happen before ENet.
func rtt_ms() -> int:
	if not is_instance_valid(peer) or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return -1
	var server: ENetPacketPeer = _enet_link()
	return int(server.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME)) if server != null else -1


## The first thing in a client's physics tick.
func poll() -> void:
	link_tick += 1
	if api != null:
		# Served here only, so conditioned traffic keeps an unconditioned client's phase
		# against the server's tick. The uplink is served at the end of the tick.
		api.poll()
		_flush_downlink()
		_dial_again_if_unanswered()


func send(bytes: PackedByteArray, reliable: bool, channel: int) -> Error:
	bytes_out += bytes.size()
	if uplink != null:
		uplink.offer(bytes, channel, reliable, _link_now_ms())
		return OK
	return api.send_bytes(bytes, 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE if reliable else command_transfer_mode, channel)


## Delays round to the nearest tick, never up, and are served only on the tick: serving at
## the frame rate beats against the 60 Hz tick and makes the server freeze and catch up. The
## clock counts ticks, not wall time, since a headless client's ticks are unevenly spaced.
func flush_uplink() -> void:
	if uplink == null or int(uplink.queue_depth) == 0:
		return
	for entry: Array in uplink.due(_link_now_ms() + _half_tick_ms()):
		if peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
			return
		var reliable: bool = bool(entry[3])
		var sent: Error = api.send_bytes(entry[1] as PackedByteArray, 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE if reliable else command_transfer_mode, int(entry[2]))
		if sent != OK:
			_counters.send_errors += 1


func _flush_downlink() -> void:
	if downlink == null or int(downlink.queue_depth) == 0:
		return
	# Copied first: handling one packet can reach back into the conditioner.
	var arrived: Array = (downlink.due(_link_now_ms() + _half_tick_ms()) as Array).duplicate()
	for entry: Array in arrived:
		_deliver(entry[1] as PackedByteArray)


## The one place a packet is handed on and counted. After a close from this end it is
## counted and handed to nobody: handling the one before it may have closed the link.
func _deliver(packet: PackedByteArray) -> void:
	bytes_in += packet.size()
	if _closed_here:
		return
	packet_arrived.emit(packet)


func _link_now_ms() -> float:
	return float(link_tick) * 1000.0 / float(Engine.physics_ticks_per_second)


func _half_tick_ms() -> float:
	return 500.0 / float(Engine.physics_ticks_per_second)


func _on_peer_authenticating(peer_id: int) -> void:
	api.send_auth(peer_id, _auth_request.call() as PackedByteArray)


func _on_auth_reply(peer_id: int, data: PackedByteArray) -> void:
	var reply: Dictionary = Protocol.decode_auth_reply(data)
	if reply.is_empty() or not bool(reply.accepted):
		# Reported now, not when the server closes or the handshake times out.
		auth_reason = str(reply.get("reason", "malformed_auth_reply"))
		authentication_refused.emit(auth_reason)
		return
	api.complete_auth(peer_id)


func _on_auth_failed(_peer_id: int) -> void:
	authentication_failed.emit()


func _on_connected() -> void:
	connected = true
	# As on the server: ENet's throttle must never shed commands, and a window drag must
	# not drop the session.
	WebSocketLink.hurry(peer, 1)
	var link: ENetPacketPeer = _enet_link()
	if link != null:
		link.throttle_configure(5000, 32, 0)
		link.set_timeout(TIMEOUT_LIMIT, TIMEOUT_MINIMUM_MS, TIMEOUT_MAXIMUM_MS)
	connection_made.emit()


func _on_connection_failed() -> void:
	if _closed_here:
		return
	connection_failed.emit()


func _on_server_disconnected() -> void:
	connected = false
	if _closed_here:
		return
	server_disconnected.emit()


## The server sends snapshots unreliably on their own channel and everything else reliably,
## so the message id picks the downlink queue.
func _on_peer_packet(_peer_id: int, packet: PackedByteArray) -> void:
	if not _closed_here and downlink != null and bool(_handshake_over.call()):
		var snapshot: bool = Protocol.message_id(packet) == Protocol.MSG_SNAPSHOT
		downlink.offer(packet, Protocol.CH_SNAPSHOT if snapshot else Protocol.CH_RELIABLE, not snapshot, _link_now_ms())
		return
	_deliver(packet)
