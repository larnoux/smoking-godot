# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The header adapters' binary files begin with: a u32 tag (four bytes read little-endian, so
## "SGNV" is 0x564E4753) and a u32 version, both little-endian. Each format keeps its own tag
## and version and words its own refusals, which its readers match on. Static and scene-free,
## so a builder's worker thread may call it.

const HEADER_BYTES := 8

## In the order `read_header` checks them.
const REFUSED_SHORT := "short"
const REFUSED_TAG := "tag"
const REFUSED_VERSION := "version"


static func ascii_tag(letters: String) -> int:
	return letters.to_ascii_buffer().decode_u32(0)


static func write_header(file: FileAccess, tag: int, version: int) -> void:
	file.store_32(tag)
	file.store_32(version)


## A `min_length` of 0 checks no length, and a short file then fails on its tag. "version" is -1
## when it was not read. The file stays open, after what was read.
static func read_header(file: FileAccess, tag: int, version: int, min_length: int = HEADER_BYTES) -> Dictionary:
	if min_length > 0 and file.get_length() < min_length:
		return {"refusal": REFUSED_SHORT, "version": -1}
	if not read_tag(file, tag):
		return {"refusal": REFUSED_TAG, "version": -1}
	var stored: int = file.get_32()
	if stored != version:
		return {"refusal": REFUSED_VERSION, "version": stored}
	return {"refusal": "", "version": stored}


## `words` maps each REFUSED_ word to the format's own reason; "" when accepted.
static func refusal(file: FileAccess, tag: int, version: int, words: Dictionary, min_length: int = HEADER_BYTES) -> String:
	var read: Dictionary = read_header(file, tag, version, min_length)
	var refused: String = read["refusal"]
	return "" if refused.is_empty() else str(words[refused])


## For a section whose tag and version are checked apart, with something between them.
static func read_tag(file: FileAccess, tag: int) -> bool:
	return file.get_32() == tag


static func read_version(file: FileAccess, version: int) -> bool:
	return file.get_32() == version
