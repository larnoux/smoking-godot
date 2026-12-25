# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Joins the voting to the dedicated server, and is the only file that knows both. The server calls
## the link; the desk asks its `Port`.

const VoteDesk = preload("res://scripts/gameplay/vote/vote_desk.gd")
const MatchAdmin = preload("res://scripts/gameplay/admin/match_admin.gd")
const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")
const ServerConsoleLines = preload("res://scripts/domain/network_match/server_console_lines.gd")
const VoteWords = preload("res://scripts/domain/vote/vote_words.gd")

var port: Port
var _server: Node
var _desk: VoteDesk
var _generation: int = 0
var _ticked_ms: int = 0


func _init(server: Node) -> void:
	_server = server
	port = Port.new(server)
	_desk = VoteDesk.new(port)


func open(enabled: bool) -> void:
	_desk.enabled = enabled


func receive(peer_id: int, packet: PackedByteArray) -> void:
	_follow_match()
	if not _desk.receive(peer_id, packet):
		_server.counters.rejected_packets += 1


## Last in the server's tick but for the host's own change, because a landing frees the session.
func tick() -> void:
	_follow_match()
	var now_ms: int = port.now_ms()
	_desk.tick(now_ms - _ticked_ms)
	_ticked_ms = now_ms


func joined(peer_id: int) -> void:
	_desk.joined(peer_id)


func left(peer_id: int) -> void:
	_desk.left(peer_id)


func match_ending() -> bool:
	return _desk.match_ending()


## Every new match, whoever asked for it, is a new generation.
func _follow_match() -> void:
	if _generation != _server.match_generation:
		_generation = _server.match_generation
		_desk.match_began()


## Apart from the link, which holds the desk that holds this: a ring of counted references never frees.
class Port:
	extends RefCounted

	## Moves the voting's clock on by itself.
	var clock_offset_ms: int = 0
	var _server: Node

	func _init(server: Node) -> void:
		_server = server

	func send(peer_id: int, bytes: PackedByteArray) -> void:
		_server._send_to(peer_id, bytes, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)

	func broadcast(bytes: PackedByteArray) -> void:
		_server._broadcast(bytes, MultiplayerPeer.TRANSFER_MODE_RELIABLE, Protocol.CH_RELIABLE)

	func now_ms() -> int:
		return _server.server_tick * 1000 / _server.TICK_RATE + clock_offset_ms

	func is_playing() -> bool:
		return _server.session.match_state.phase == "playing"

	## A real spectator has no vote. The dead have one, and so has whoever waits for a turn in Duel.
	func voters() -> Array[int]:
		var found: Array[int] = []
		for peer_id: int in _server._peer_slots:
			if _server.is_peer_seated(peer_id) and _server.session.admin_side_of(_server.slot_for_peer(peer_id)) != "spectator":
				found.append(peer_id)
		return found

	func is_host(peer_id: int) -> bool:
		return _server._peers.hosts.has(peer_id)

	func name_of(peer_id: int) -> String:
		return _server.peer_display_name(peer_id)

	func admin_state() -> Dictionary:
		return MatchAdmin.state_for_judging(_server.session, _server)

	func host_is_applying() -> bool:
		return _server._admin_pending.countdown_ms() > 0 or not _server._land_cause.is_empty()

	func rebuild_refusal(change: Dictionary) -> String:
		return "" if change.is_empty() else _server._reconfigure_error(change)

	## How many bots can be added. The admin state also shows those held for a player, and an open seat
	## the match wants filled takes the next bot to go to sleep.
	func bots_to_wake() -> int:
		return _server.session._free_dormant_bots().size() - _server.session.admin_fill_short()

	## "" once all of it has landed, the match's reason when nothing has, else `PART_LANDED`.
	func land(live: Array[Dictionary], change: Dictionary, by: String) -> String:
		var done: int = 0
		var reason: String = ""
		for command: Dictionary in live:
			reason = MatchAdmin.apply(_server.session, command, by, _server)["reason"]
			if not reason.is_empty():
				break
			done += 1
		if reason.is_empty() and not change.is_empty():
			# Not awaited: a refusal comes back at once, a rebuild runs on and answers a function state.
			var answer: Variant = _server.call(&"_reconfigure", change, by, "vote")
			reason = answer if answer is String else ""
		if reason.is_empty() or done == 0:
			return reason
		print(ServerConsoleLines.vote_half_landed(done, live.size() + int(not change.is_empty()), reason))
		return VoteWords.PART_LANDED
