# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Where one participant's intent for a tick comes from, as the match asks for it. A source
## may extend this or merely answer the same methods. A network source also exposes
## `last_consumed_seq` (int, negative until a sent command is consumed) and
## `last_was_neutral`, read by name; without them the session sequence is used.


## Asked once per tick for a live seat with nothing submitted. Null means no step at all: the
## player does not move, fall or fire and their timers stop, as `ClientThink` never runs without a
## usercmd. A source that wants a silent seat to keep falling hands out a neutral command.
func next_command(_id: String, _elapsed_ms: int) -> RefCounted:
	return null


## Asked after each of the seat's steps; true gives one more command and step in the same tick.
func wants_catch_up() -> bool:
	return false


## Drops intent held for a life that has ended. The source's owner calls it, never the match.
func clear_pending() -> void:
	pass
