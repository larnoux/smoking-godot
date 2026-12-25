# SPDX-License-Identifier: GPL-2.0-or-later
## The event stream cut into reliable packets: a live batch, and the state a joiner catches up on.
extends RefCounted

const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")


## At most MAX_EVENTS_PER_BATCH a packet, which the codec would otherwise cut short.
static func packets(wire_events: Array) -> Array[PackedByteArray]:
	var result: Array[PackedByteArray] = []
	var batch_size: int = Protocol.MAX_EVENTS_PER_BATCH
	for start: int in range(0, wire_events.size(), batch_size):
		result.append(Protocol.encode_events(wire_events.slice(start, start + batch_size)))
	return result


## `mark` sets `catch_up`: a state, not a happening, so a window broken earlier throws no debris.
## Without `every_batch` only the first batch goes; nothing goes for no events.
static func catch_up(events: Array, slot_index: Dictionary, mark: bool, every_batch: bool) -> Array[PackedByteArray]:
	var wire_events: Array = []
	for event: Dictionary in events:
		var wire: Dictionary = Protocol.to_wire_event(event, slot_index)
		if mark:
			wire["catch_up"] = true
		wire_events.append(wire)
	if every_batch:
		return packets(wire_events)
	var result: Array[PackedByteArray] = []
	if not wire_events.is_empty():
		result.append(Protocol.encode_events(wire_events.slice(0, Protocol.MAX_EVENTS_PER_BATCH)))
	return result
