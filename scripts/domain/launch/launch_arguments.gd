# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Reads `--flag` and `--option=value` launch arguments. Names match exactly, a value is all that
## follows the first `=`, and the last one wins unless `first_wins`. The number readers take "12abc"
## as 12 and a word as 0, so check the raw `value` when malformed input must fail.

## The server's spellings (`MatchConfigBuilder.ARGUMENT_ON_WORDS`), compared lower-cased.
const ON_WORDS: Array[String] = ["1", "true", "yes", "on"]
const OFF_WORDS: Array[String] = ["0", "false", "no", "off"]

var _arguments: PackedStringArray


func _init(arguments: PackedStringArray = PackedStringArray()) -> void:
	_arguments = arguments


func all() -> PackedStringArray:
	return _arguments


func has_flag(flag: String) -> bool:
	return _arguments.has(flag)


## The empty value counts.
func has_value(flag: String) -> bool:
	return not values(flag).is_empty()


func values(flag: String) -> PackedStringArray:
	var prefix: String = flag + "="
	var found := PackedStringArray()
	for argument: String in _arguments:
		if argument.begins_with(prefix):
			found.append(argument.substr(prefix.length()))
	return found


func value(flag: String, default: String = "", first_wins: bool = false) -> String:
	return value_of_any(PackedStringArray([flag]), default, first_wins)


## Several spellings of one option (`--map=`, `--fixture=`) count as one option.
func value_of_any(flags: PackedStringArray, default: String = "", first_wins: bool = false) -> String:
	var found: String = default
	for argument: String in _arguments:
		for flag: String in flags:
			var prefix: String = flag + "="
			if argument.begins_with(prefix):
				if first_wins:
					return argument.substr(prefix.length())
				found = argument.substr(prefix.length())
				break
	return found


func int_value(flag: String, default: int = 0, first_wins: bool = false) -> int:
	if not has_value(flag):
		return default
	return value(flag, "", first_wins).to_int()


func float_value(flag: String, default: float = 0.0, first_wins: bool = false) -> float:
	if not has_value(flag):
		return default
	return value(flag, "", first_wins).to_float()


## The last on or off word, any case; another word changes nothing (`--x=on --x=maybe` is on).
func bool_value(flag: String, default: bool = false) -> bool:
	var found: bool = default
	for word: String in values(flag):
		if word.to_lower() in OFF_WORDS:
			found = false
		elif word.to_lower() in ON_WORDS:
			found = true
	return found


func positional() -> PackedStringArray:
	var found := PackedStringArray()
	for argument: String in _arguments:
		if not argument.begins_with("--"):
			found.append(argument)
	return found
