# SPDX-License-Identifier: GPL-2.0-or-later
## A tick's events, queued in the order the session emitted them and sent at each flush as one
## ordered batch per peer, so nobody learns of a death before the shot that caused it. The
## connected peers are read through Callables at call time: the server clears them in place.
extends RefCounted

const EventBatches = preload("res://scripts/adapters/network_match/event_batches.gd")

## The copy everybody is sent, or null for an event only some peers may see at all.
var _events: Array = []
## index into `_events` -> {peer id: the copy that peer is sent instead}.
var _overrides: Dictionary = {}
var _send: Callable
var _broadcast: Callable
var _peers: Callable
var _peer_of: Callable


## `send(peer_id, bytes)` and `broadcast(bytes)` deliver one reliable packet; `peers()` is the
## connected peers in send order; `peer_of(participant_id)` is a participant's peer, or -1.
func _init(send: Callable, broadcast: Callable, peers: Callable, peer_of: Callable) -> void:
	_send = send
	_broadcast = broadcast
	_peers = peers
	_peer_of = peer_of


func pending_count() -> int:
	return _events.size()


func queue(wire: Dictionary) -> void:
	_events.append(wire)


## Seen by `peer_id` alone; the null keeps every other peer's sequence aligned.
func queue_for(peer_id: int, wire: Dictionary) -> void:
	_overrides[_events.size()] = {peer_id: wire}
	_events.append(null)


## Harm carries the victim's remaining health, as the original's pain event does, for the
## pain voice; only the victim and the shooter receive it. Everybody else's copy lacks it.
func queue_with_private_health(event: Dictionary, wire: Dictionary) -> void:
	var entitled: Dictionary = {}
	for key: String in ["actor_id", "victim_id"]:
		var peer_id: int = int(_peer_of.call(str(event.get(key, ""))))
		if peer_id >= 0:
			entitled[peer_id] = wire
	var public: Dictionary = wire.duplicate()
	public.erase("health")
	if not entitled.is_empty():
		_overrides[_events.size()] = entitled
	_events.append(public)


## Every peer an override names gets its own batch in the same order; everybody else shares one.
## Answers how many events were queued.
func flush() -> int:
	var count: int = _events.size()
	if _overrides.is_empty():
		for chunk: PackedByteArray in EventBatches.packets(_events):
			_broadcast.call(chunk)
		_events.clear()
		return count
	var named: Dictionary = {}
	for index: int in _overrides:
		for peer_id: int in (_overrides[index] as Dictionary):
			named[peer_id] = true
	var shared: Array = []
	for value: Variant in _events:
		if value != null:
			shared.append(value)
	var others: Array[int] = []
	for peer_id: int in _peers.call():
		if not named.has(peer_id):
			others.append(peer_id)
			continue
		var own: Array = []
		for index: int in _events.size():
			var override: Dictionary = _overrides.get(index, {})
			var chosen: Variant = override.get(peer_id, _events[index])
			if chosen != null:
				own.append(chosen)
		for chunk: PackedByteArray in EventBatches.packets(own):
			_send.call(peer_id, chunk)
	if not shared.is_empty() and not others.is_empty():
		for chunk: PackedByteArray in EventBatches.packets(shared):
			for peer_id: int in others:
				_send.call(peer_id, chunk)
	clear()
	return count


func clear() -> void:
	_events.clear()
	_overrides.clear()
