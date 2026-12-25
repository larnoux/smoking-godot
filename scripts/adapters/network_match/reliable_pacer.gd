# SPDX-License-Identifier: GPL-2.0-or-later
## Holds a peer's reliable packets past `BYTES_PER_TICK` for the next ticks, in order, and
## answers which entries, [bytes, mode, channel], to hand to the transport now. It sends
## nothing. Its two tables are the peer table's columns, so releasing a peer forgets them.
extends RefCounted

## A client's socket holds about 64 kB and reads once a tick; a burst that overflows it loses
## its tail, and ENet's resend after a long load can be tens of seconds away. A message bigger
## than this goes out alone in its tick.
const BYTES_PER_TICK: int = 16384

var _outbox: Dictionary
var _spent: Dictionary


func _init(outbox: Dictionary, spent: Dictionary) -> void:
	_outbox = outbox
	_spent = spent


## Empty when the packet waits: behind any already waiting, or past the budget, though the
## first of a tick always goes. A flush (MSG_DISCONNECT cannot wait for a tick that will not
## come) answers everything waiting, past the budget, then the packet.
func admit(peer_id: int, bytes: PackedByteArray, mode: MultiplayerPeer.TransferMode, channel: int, flush: bool) -> Array:
	var released: Array = []
	if flush:
		released = _drain(peer_id, true)
	elif _outbox.has(peer_id) or (int(_spent.get(peer_id, 0)) > 0 and int(_spent.get(peer_id, 0)) + bytes.size() > BYTES_PER_TICK):
		var waiting: Array = _outbox.get(peer_id, [])
		waiting.append([bytes, mode, channel])
		_outbox[peer_id] = waiting
		return []
	_spent[peer_id] = int(_spent.get(peer_id, 0)) + bytes.size()
	released.append([bytes, mode, channel])
	return released


## The budget starts again; answers peer id -> the waiting entries it lets go, in order.
func begin_tick() -> Dictionary:
	_spent.clear()
	var released: Dictionary = {}
	for peer_id: int in _outbox.keys():
		released[peer_id] = _drain(peer_id, false)
	return released


func _drain(peer_id: int, everything: bool) -> Array:
	var released: Array = []
	var waiting: Array = _outbox.get(peer_id, [])
	while not waiting.is_empty():
		var entry: Array = waiting[0]
		var spent: int = int(_spent.get(peer_id, 0))
		if not everything and spent > 0 and spent + (entry[0] as PackedByteArray).size() > BYTES_PER_TICK:
			break
		waiting.pop_front()
		_spent[peer_id] = spent + (entry[0] as PackedByteArray).size()
		released.append(entry)
	if waiting.is_empty():
		_outbox.erase(peer_id)
	return released
