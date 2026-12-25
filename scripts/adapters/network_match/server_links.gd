# SPDX-License-Identifier: GPL-2.0-or-later
## The dedicated server's listeners behind one set of peer ids: what is sent to a peer leaves by
## the transport the peer came in by.
extends RefCounted

const WebSocketLink = preload("res://scripts/adapters/network_match/web_socket_link.gd")

signal auth_received(peer_id: int, data: PackedByteArray)
signal auth_failed(peer_id: int)
signal peer_connected(peer_id: int)
signal peer_disconnected(peer_id: int)
signal packet_received(peer_id: int, packet: PackedByteArray)

## Past every id a transport gives out, so peers of two listeners never share one.
const ID_SPAN: int = 1 << 32
const AUTH_TIMEOUT_SECONDS: float = 3.0
## Lets a joiner to a full server be told why.
const EXTRA_SOCKETS: int = 4
## ENet sheds unreliable packets when its round-trip estimate jitters, as a 60 Hz cadence does.
const THROTTLE_INTERVAL_MS: int = 5000
const THROTTLE_ACCELERATION: int = 32
const THROTTLE_DECELERATION: int = 0
## Above ENet's 5 s default, because a client freezes while its window is dragged and while loading.
const TIMEOUT_LIMIT: int = 32
const TIMEOUT_MINIMUM_MS: int = 20000
const TIMEOUT_MAXIMUM_MS: int = 40000


class Link extends RefCounted:
	var first_id: int = 0
	var api: SceneMultiplayer = null
	var peer: MultiplayerPeer = null

	func enet(raw_id: int) -> ENetPacketPeer:
		var host := peer as ENetMultiplayerPeer
		return host.get_peer(raw_id) if host != null else null


## The first listener. Its peers keep the ids their transport gave them.
var main: Link = Link.new()

var _links: Array[Link] = [main]
var _max_sockets: int = 0
var _tree: SceneTree = null


static func listen_enet(enet: ENetMultiplayerPeer, port: int, bind_address: String, players: int) -> Error:
	if bind_address != "*" and not bind_address.is_empty():
		enet.set_bind_ip(bind_address)
	# Channels stay 0: Godot's create_server passes `max_channels + 2` to ENet as the incoming
	# bandwidth limit, which throttles every client's unreliable packets to nothing.
	return enet.create_server(port, players + EXTRA_SOCKETS, 0)


## `listeners` are polled in the order given, and only by `poll`: the tree's own polling is
## turned off, so that commands arrive at a known point of the tick.
func open(tree: SceneTree, root_path: NodePath, listeners: Array[MultiplayerPeer], players: int) -> void:
	_tree = tree
	_max_sockets = players + EXTRA_SOCKETS
	_links.clear()
	for peer: MultiplayerPeer in listeners:
		var link := Link.new()
		link.first_id = _links.size() * ID_SPAN
		link.peer = peer
		link.api = _new_api(peer, root_path, link.first_id)
		_links.append(link)
	main = _links[0]
	tree.set_multiplayer(main.api, root_path)
	tree.multiplayer_poll = false


func poll() -> void:
	for link: Link in _links:
		_bound_sockets(link)
		link.api.poll()


func close() -> void:
	for link: Link in _links:
		if link.peer != null:
			link.peer.close()


func has_peer(peer_id: int) -> bool:
	var link: Link = _link_of(peer_id)
	return link != null and link.api != null and link.api.get_peers().has(peer_id % ID_SPAN)


func send(peer_id: int, bytes: PackedByteArray, mode: MultiplayerPeer.TransferMode, channel: int) -> void:
	_link_of(peer_id).api.send_bytes(bytes, peer_id % ID_SPAN, mode, channel)


## True while a peer's line takes less than it is sent. Only a WebSocket queues what a snapshot
## sent later would replace; ENet drops it.
func is_backed_up(peer_id: int) -> bool:
	return WebSocketLink.is_backed_up(_link_of(peer_id).peer, peer_id % ID_SPAN)


## The address a browser dialled, "" for an installed player.
func requested_url(peer_id: int) -> String:
	return WebSocketLink.requested_url(_link_of(peer_id).peer, peer_id % ID_SPAN)


## For a peer just admitted.
func tune(peer_id: int) -> void:
	var link: Link = _link_of(peer_id)
	WebSocketLink.hurry(link.peer, peer_id % ID_SPAN)
	WebSocketLink.watch(link.peer, peer_id % ID_SPAN)
	var enet: ENetPacketPeer = link.enet(peer_id % ID_SPAN)
	if enet != null:
		enet.throttle_configure(THROTTLE_INTERVAL_MS, THROTTLE_ACCELERATION, THROTTLE_DECELERATION)
		enet.set_timeout(TIMEOUT_LIMIT, TIMEOUT_MINIMUM_MS, TIMEOUT_MAXIMUM_MS)


func accept_auth(peer_id: int, reply: PackedByteArray) -> void:
	var api: SceneMultiplayer = _link_of(peer_id).api
	api.send_auth(peer_id % ID_SPAN, reply)
	api.complete_auth(peer_id % ID_SPAN)


## The socket closes once the reply has left; `closed` is called then.
func refuse_auth(peer_id: int, reply: PackedByteArray, closed: Callable) -> void:
	var link: Link = _link_of(peer_id)
	link.api.send_auth(peer_id % ID_SPAN, reply)
	_after(_last_word_seconds(link), _drop_authenticating.bind(peer_id, closed))


func disconnect_peer(peer_id: int) -> void:
	var link: Link = _link_of(peer_id)
	if _last_word_seconds(link) > 0.0:
		disconnect_later(peer_id)
	else:
		link.api.disconnect_peer(peer_id % ID_SPAN)


## Once what was sent to it has left.
func disconnect_later(peer_id: int) -> void:
	var enet: ENetPacketPeer = _link_of(peer_id).enet(peer_id % ID_SPAN)
	if enet != null:
		enet.peer_disconnect_later()
	else:
		_after(WebSocketLink.LAST_WORD_SECONDS, _drop_connected.bind(peer_id))


func _new_api(peer: MultiplayerPeer, root_path: NodePath, first_id: int) -> SceneMultiplayer:
	var api := SceneMultiplayer.new()
	api.server_relay = false
	api.allow_object_decoding = false
	api.auth_timeout = AUTH_TIMEOUT_SECONDS
	api.auth_callback = _on_auth.bind(first_id)
	api.multiplayer_peer = peer
	# The tree gives one API its path; without a path the others refuse every packet.
	api.root_path = root_path
	api.peer_authenticating.connect(_on_peer_authenticating.bind(first_id))
	api.peer_connected.connect(_on_peer_connected.bind(first_id))
	api.peer_disconnected.connect(_on_peer_disconnected.bind(first_id))
	api.peer_authentication_failed.connect(_on_auth_failed.bind(first_id))
	api.peer_packet.connect(_on_peer_packet.bind(first_id))
	return api


func _link_of(peer_id: int) -> Link:
	@warning_ignore("integer_division")
	var index: int = peer_id / ID_SPAN
	return _links[index] if index >= 0 and index < _links.size() else null


## ENet is given its bound when it opens; a WebSocket listener has none of its own.
func _bound_sockets(link: Link) -> void:
	if link.peer is WebSocketMultiplayerPeer:
		var taken: int = link.api.get_peers().size() + link.api.get_authenticating_peers().size()
		link.peer.refuse_new_connections = taken >= _max_sockets


func _last_word_seconds(link: Link) -> float:
	return WebSocketLink.LAST_WORD_SECONDS if link.peer is WebSocketMultiplayerPeer else 0.0


func _after(seconds: float, step: Callable) -> void:
	_tree.create_timer(seconds).timeout.connect(step)


func _drop_authenticating(peer_id: int, closed: Callable) -> void:
	var link: Link = _link_of(peer_id)
	if _is_open(link) and link.api.get_authenticating_peers().has(peer_id % ID_SPAN):
		link.api.disconnect_peer(peer_id % ID_SPAN)
	if closed.is_valid():
		closed.call()


func _drop_connected(peer_id: int) -> void:
	if has_peer(peer_id) and _is_open(_link_of(peer_id)):
		_link_of(peer_id).api.disconnect_peer(peer_id % ID_SPAN)


func _is_open(link: Link) -> bool:
	return link != null and link.peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


## At once, because one poll can finish several handshakes.
func _on_peer_authenticating(_raw_id: int, first_id: int) -> void:
	_bound_sockets(_link_of(first_id))


func _on_auth(raw_id: int, data: PackedByteArray, first_id: int) -> void:
	auth_received.emit(first_id + raw_id, data)


func _on_auth_failed(raw_id: int, first_id: int) -> void:
	auth_failed.emit(first_id + raw_id)


func _on_peer_connected(raw_id: int, first_id: int) -> void:
	peer_connected.emit(first_id + raw_id)


func _on_peer_disconnected(raw_id: int, first_id: int) -> void:
	peer_disconnected.emit(first_id + raw_id)


func _on_peer_packet(raw_id: int, packet: PackedByteArray, first_id: int) -> void:
	packet_received.emit(first_id + raw_id, packet)
