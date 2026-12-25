# SPDX-License-Identifier: GPL-2.0-or-later
## The noises bots can hear. `table` is the instance the bot driver reads: it is cleared in place,
## never replaced. The match's clock and its emitted-noise counter are reached through Callables at
## call time, because the match replaces both its state and its counters dictionary.
extends RefCounted

const Hearing = preload("res://scripts/domain/ai/sound_perception.gd")

## actor id -> its latest noise {position, loudness, time_ms}. A louder noise is not replaced by a
## quieter one until it ages out, so a gunshot is not masked by the next footstep.
var table: Dictionary
var _now_ms: Callable
var _count_emitted: Callable
var _explosion_sequence: int = 0


func _init(noise_table: Dictionary, now_ms: Callable, count_emitted: Callable) -> void:
	table = noise_table
	_now_ms = now_ms
	_count_emitted = count_emitted


func reset() -> void:
	table.clear()
	_explosion_sequence = 0


## Explosion entries do not replace themselves as actor entries do.
func prune() -> void:
	var now: int = int(_now_ms.call())
	for key: String in table.keys():
		if not Hearing.is_current(int((table[key] as Dictionary).time_ms), now):
			table.erase(key)


func emit(id: String, position: Vector3, loudness: float) -> void:
	var existing: Variant = table.get(id)
	if existing != null:
		var previous: Dictionary = existing
		if float(previous.loudness) > loudness and Hearing.is_current(int(previous.time_ms), int(_now_ms.call())):
			return
	table[id] = {"position": position, "loudness": loudness, "time_ms": int(_now_ms.call())}
	_count_emitted.call()


func emit_weapon(id: String, position: Vector3, kind: String) -> void:
	match kind:
		"shot":
			emit(id, position, Hearing.LOUDNESS_GUNSHOT)
		"reload_started":
			emit(id, position, Hearing.LOUDNESS_RELOAD)


## A crouched actor makes no noise however far it moves.
func emit_step(id: String, position: Vector3, crouch_held: bool, walk_held: bool) -> void:
	var loudness: float = Hearing.step_loudness(crouch_held, walk_held)
	if loudness > 0.0:
		emit(id, position, loudness)


## Under its own key: an explosion would otherwise mask the thrower's footsteps, far from where it
## went off.
func emit_explosion(position: Vector3) -> void:
	_explosion_sequence += 1
	table["explosion:%d" % _explosion_sequence] = {
		"position": position, "loudness": Hearing.LOUDNESS_EXPLOSION, "time_ms": int(_now_ms.call()),
	}
	_count_emitted.call()
