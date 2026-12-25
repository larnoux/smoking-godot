# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Reads the fields of a tar header and a pax record block: pure functions of bytes, which come
## from a downloaded archive.


## Leading spaces, octal digits, then NUL or spaces; -1 for anything else, or no digit.
static func tar_octal(block: PackedByteArray, offset: int, length: int) -> int:
	var value := 0
	var digits := 0
	var index := offset
	var end := offset + length
	while index < end and block[index] == 32:
		index += 1
	while index < end and block[index] >= 48 and block[index] <= 55:
		value = value * 8 + block[index] - 48
		digits += 1
		index += 1
	while index < end:
		if block[index] != 0 and block[index] != 32:
			return -1
		index += 1
	return value if digits > 0 and digits <= 22 else -1


## Octal, or base-256 when the first byte's top bit is set; a negative one is -1.
static func tar_size(block: PackedByteArray, offset: int, length: int) -> int:
	if block[offset] & 0x80 == 0:
		return tar_octal(block, offset, length)
	if block[offset] == 0xFF:
		return -1
	var value := block[offset] & 0x7F
	for index in range(offset + 1, offset + length):
		if value > 0x7FFFFFFFFFFFFF:
			return -1
		value = value * 256 + block[index]
	return value


static func tar_text(block: PackedByteArray, offset: int, length: int) -> String:
	var field := block.slice(offset, offset + length)
	var end := field.find(0)
	return printable(field if end < 0 else field.slice(0, end))


## Anything but printable ASCII gives a tab, a name no rule accepts.
static func printable(bytes: PackedByteArray) -> String:
	for byte in bytes:
		if byte < 32 or byte > 126:
			return "\t"
	return bytes.get_string_from_ascii()


## `<length> <key>=<value>\n` records; `{}` when not well formed.
static func pax_records(block: PackedByteArray) -> Dictionary:
	var records := {}
	var position := 0
	while position < block.size():
		var space := block.find(32, position)
		if space < 0 or space == position or space - position > 20:
			return {}
		var digits := block.slice(position, space).get_string_from_ascii()
		if not digits.is_valid_int():
			return {}
		var length := int(digits)
		if length <= space - position + 2 or position + length > block.size() or block[position + length - 1] != 10:
			return {}
		var record := block.slice(space + 1, position + length - 1)
		var equals := record.find(61)
		if equals <= 0:
			return {}
		records[record.slice(0, equals).get_string_from_ascii()] = printable(record.slice(equals + 1))
		position += length
	return records
