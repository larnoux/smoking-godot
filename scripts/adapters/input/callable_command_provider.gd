# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/gameplay/contracts/participant_command_source.gd"
## A bare `Callable(id, elapsed_ms)` from a session's `command_providers` as a command source. It
## never asks for a catch-up step and carries no wire number, so the seat numbers its own
## commands. An answer that is not a `ParticipantCommand` is nothing this tick.

const Command = preload("res://scripts/domain/participants/participant_command.gd")

## The router compares it to tell whether a seat's entry is still the one it wrapped.
var callable: Callable


func _init(source: Callable = Callable()) -> void:
	callable = source


func next_command(id: String, elapsed_ms: int) -> RefCounted:
	var provided: Variant = callable.call(id, elapsed_ms)
	return provided if provided is Command else null
