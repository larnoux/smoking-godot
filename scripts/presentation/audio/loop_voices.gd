# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Looping voices keyed by an id. The holder builds, parents and places each voice; this
## starts, finds and stops them.

## Never replaced, so a caller holding the table keeps seeing the live one.
var voices: Dictionary = {}


static func looping_wav(stream: AudioStreamWAV) -> AudioStreamWAV:
	var looping := stream.duplicate() as AudioStreamWAV
	looping.loop_mode = AudioStreamWAV.LOOP_FORWARD
	looping.loop_begin = 0
	looping.loop_end = 0
	return looping


func is_live(key: Variant) -> bool:
	return voices.has(key) and is_instance_valid(voices[key])


## `voice` is already in the tree.
func play(key: Variant, voice: Node) -> void:
	voices[key] = voice
	voice.call("play")


func stop(key: Variant) -> void:
	if not voices.has(key):
		return
	var voice: Node = voices[key]
	voices.erase(key)
	if is_instance_valid(voice):
		voice.call("stop")
		voice.queue_free()


func stop_all() -> void:
	for key: Variant in voices.keys():
		stop(key)
