# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Turns a verified sound into a looping one, whether it is the developer checkout's OGG or
## an installed store's WAV, so callers need not know which they hold.


## Always a duplicate: a verified stream is a shared, cached resource. A WAV in another
## format than 8 or 16 bit has no known frame size and comes back unlooped.
static func looping_copy(stream: AudioStream) -> AudioStream:
	if stream == null:
		return null
	var copy := stream.duplicate() as AudioStream
	if copy is AudioStreamWAV:
		var wav := copy as AudioStreamWAV
		var sample_bytes := 0
		if wav.format == AudioStreamWAV.FORMAT_8_BITS:
			sample_bytes = 1
		elif wav.format == AudioStreamWAV.FORMAT_16_BITS:
			sample_bytes = 2
		if sample_bytes > 0:
			var frame_bytes := sample_bytes * (2 if wav.stereo else 1)
			wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
			wav.loop_begin = 0
			@warning_ignore("integer_division")
			wav.loop_end = wav.data.size() / frame_bytes
	elif copy is AudioStreamOggVorbis:
		(copy as AudioStreamOggVorbis).loop = true
	return copy
