# SPDX-License-Identifier: GPL-2.0-or-later
## When the server sends its admin state to every panel again. A change without an admin command
## (a team switch, a balance move, a score) is a new revision too; a quiet match sends nothing.
extends RefCounted

## Ticks between looks for a change nobody asked the admin for.
const WATCH_TICKS: int = 15

## Stored in every config sent, so a client can tell an older state. A roster change sets `due`
## alone and resends the same number: the state moved, the admin did not.
var revision: int = 0
## Sent from the tick after the poll, so a departed peer is out of the roster and a burst of
## accepted commands is one broadcast.
var due: bool = false
var _sent_signature: Array = []
var _state: Callable
var _send: Callable


## `state(revision)` builds the admin state stamped with `revision`; `send(state)` delivers it.
func _init(state: Callable, send: Callable) -> void:
	_state = state
	_send = send


func bump() -> void:
	revision += 1
	due = true


func watch(tick: int, has_peers: bool) -> void:
	if tick % WATCH_TICKS != 0 or due or not has_peers:
		return
	if signature_of(_state.call(0)) != _sent_signature:
		bump()


func broadcast_if_due() -> void:
	if not due:
		return
	due = false
	var state: Dictionary = _state.call(revision)
	_sent_signature = signature_of(state)
	_send.call(state)


func forget() -> void:
	_sent_signature = []


## What a panel draws that moves by itself. A seat's kind is in it so a seat closing is a change
## by itself, without relying on its id and side changing too.
static func signature_of(state: Dictionary) -> Array:
	var signature: Array = []
	for seat: Dictionary in (state["seats"] as Array):
		signature.append([seat["kind"], seat["occupied"], seat["id"], seat["name"], seat["side"], seat["model"], seat["skill"]])
	signature.append(state["scores"])
	for option: Dictionary in (state["options"] as Array):
		signature.append(option["value"])
	for entry: Dictionary in (state["pending"] as Array):
		signature.append([entry["id"], entry["text"]])
	signature.append([state["apply_when"], ceili(float(state["apply_countdown_ms"]) / 1000.0)])
	for row: Dictionary in (state["maps"] as Array):
		if not (row["missing_for"] as Array).is_empty():
			signature.append([row["id"], row["missing_for"]])
	return signature
