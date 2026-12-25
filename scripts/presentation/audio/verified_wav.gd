# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Reads a source WAV through the process's content resolver, checks its SHA-256 and decodes
## it from memory, with one of two decoders chosen by the caller.

const ContentServices = preload("res://scripts/adapters/content/content_services.gd")

const SOURCE_KIND := "sound_wav"
## PCM only, 8 or 16 bits, one or two channels, an odd data chunk kept whole.
const DECODER_PCM := &"pcm"
## `AudioStreamWAV.load_from_buffer`, which prints why it refuses a file.
const DECODER_ENGINE := &"engine"

const REASON_MISSING := &"missing"
const REASON_HASH_MISMATCH := &"hash_mismatch"
const REASON_UNDECODABLE := &"undecodable"
const REASON_VERIFIED := &"verified"


## Empty when the resolver has no such asset or cannot read it; its diagnostics say why.
static func read_legacy(legacy_path: String, kind: String = SOURCE_KIND) -> PackedByteArray:
	var resolver := ContentServices.resolver()
	var location := resolver.resolve_legacy_path(legacy_path, kind)
	if location == null:
		return PackedByteArray()
	return resolver.read_bytes(location)


static func sha256(bytes: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(bytes)
	return context.finish().hex_encode()


static func decode(bytes: PackedByteArray, decoder: StringName) -> AudioStreamWAV:
	if decoder == DECODER_ENGINE:
		return AudioStreamWAV.load_from_buffer(bytes)
	assert(decoder == DECODER_PCM, "unknown WAV decoder %s" % decoder)
	return _pcm(bytes)


## `{"reason": REASON_*, "stream": AudioStreamWAV or null}`.
static func load_verified(legacy_path: String, expected_sha256: String, decoder: StringName) -> Dictionary:
	var bytes := read_legacy(legacy_path)
	if bytes.is_empty():
		return {"reason": REASON_MISSING, "stream": null}
	if sha256(bytes) != expected_sha256:
		return {"reason": REASON_HASH_MISMATCH, "stream": null}
	var stream := decode(bytes, decoder)
	if stream == null:
		return {"reason": REASON_UNDECODABLE, "stream": null}
	return {"reason": REASON_VERIFIED, "stream": stream}


static func _pcm(bytes: PackedByteArray) -> AudioStreamWAV:
	if bytes.size() < 44 or _ascii(bytes, 0, 4) != "RIFF" or _ascii(bytes, 8, 4) != "WAVE":
		return null
	var cursor := 12
	var channels := 0
	var sample_rate := 0
	var bits_per_sample := 0
	var pcm_format := 0
	var pcm_data := PackedByteArray()
	while cursor + 8 <= bytes.size():
		var chunk_id := _ascii(bytes, cursor, 4)
		var chunk_size := bytes.decode_u32(cursor + 4)
		var content := cursor + 8
		if content + chunk_size > bytes.size():
			return null
		if chunk_id == "fmt " and chunk_size >= 16:
			pcm_format = bytes.decode_u16(content)
			channels = bytes.decode_u16(content + 2)
			sample_rate = bytes.decode_u32(content + 4)
			bits_per_sample = bytes.decode_u16(content + 14)
		elif chunk_id == "data":
			pcm_data = bytes.slice(content, content + chunk_size)
		cursor = content + chunk_size + (chunk_size & 1)
	if pcm_format != 1 or channels < 1 or channels > 2 or sample_rate <= 0:
		return null
	if bits_per_sample != 8 and bits_per_sample != 16:
		return null
	if pcm_data.is_empty():
		return null
	if bits_per_sample == 8:
		# RIFF 8-bit is unsigned (silence 128); FORMAT_8_BITS is signed: flip the top bit.
		for index: int in pcm_data.size():
			pcm_data[index] ^= 0x80
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_8_BITS if bits_per_sample == 8 else AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = sample_rate
	stream.stereo = channels == 2
	stream.data = pcm_data
	return stream


static func _ascii(bytes: PackedByteArray, offset: int, length: int) -> String:
	return bytes.slice(offset, offset + length).get_string_from_ascii()
