# SPDX-License-Identifier: GPL-2.0-or-later
## The dedicated server's slow mode state built from its session, and what the peers were last
## told of each kind ("duel", "round", "names"), compared by value so a broadcast fires on change.
extends RefCounted

const ModeViewSource = preload("res://scripts/gameplay/match/read_ports/mode_view_source.gd")
const ModeStateCodec = preload("res://scripts/adapters/network_match/mode_state_codec.gd")

var _last: Dictionary


func _init() -> void:
	forget()


static func duel_part_names(session: Node3D) -> PackedStringArray:
	return ModeViewSource.part_names_of(session.duel_parts)


## {} outside Duel.
static func duel_state(session: Node3D, slot_count: int) -> Dictionary:
	if session.duel_schedule == null:
		return {}
	var view: Dictionary = ModeViewSource.duel_view_of(session.duel_schedule, Callable(session, &"duel_print_of"),
			slot_count, session.match_state, int(session.duel_epoch()))
	return ModeStateCodec.duel_state_fields(int(view.wave_start_ms), int(view.epoch), view.slots)


## Empty in a mode without teams. Asked of the session rather than of a `match_replica`: it
## runs every tick, and a replica deep-duplicates four dictionaries to answer six numbers.
static func round_state(session: Node3D) -> Dictionary:
	var view: Dictionary = session.round_state_view()
	if view.is_empty():
		return {}
	return ModeStateCodec.round_state_fields(view)


## Remembers `state` for `kind` and answers whether it differs from the one remembered before.
func changed(kind: String, state: Variant) -> bool:
	if state == _last[kind]:
		return false
	_last[kind] = state
	return true


func remember(kind: String, state: Variant) -> void:
	_last[kind] = state


func forget() -> void:
	_last = {"duel": {}, "round": {}, "names": PackedStringArray()}
