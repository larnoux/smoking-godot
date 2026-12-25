# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Keep the last dialled address across scene restarts. Trim it but preserve its spelling.
## Validate with join_target.parse on both write and read so a damaged file cannot
## supply a misleading default.

const JoinTarget = preload("res://scripts/domain/network_match/join_target.gd")

const CONFIG_PATH := "user://network_join.cfg"
const SECTION := "join"
const KEY := "last_address"


static func last_address(config_path: String = CONFIG_PATH, parse: Callable = JoinTarget.parse) -> String:
	if not FileAccess.file_exists(config_path):
		return ""
	var config := ConfigFile.new()
	if config.load(config_path) != OK:
		return ""
	if not config.has_section_key(SECTION, KEY):
		return ""
	var stored: Variant = config.get_value(SECTION, KEY)
	if typeof(stored) != TYPE_STRING:
		return ""
	return _dialable(str(stored), parse)


## An undialable address is refused with `ERR_INVALID_DATA` and keeps the stored one; an
## empty `typed` clears the memory.
static func remember(typed: String, config_path: String = CONFIG_PATH, parse: Callable = JoinTarget.parse) -> Error:
	var keeping := _dialable(typed, parse)
	if keeping.is_empty() and not typed.strip_edges().is_empty():
		return ERR_INVALID_DATA
	var config := ConfigFile.new()
	# Loaded first so other keys survive; a corrupt file is replaced, never a reason to fail.
	if FileAccess.file_exists(config_path):
		config.load(config_path)
	config.set_value(SECTION, KEY, keeping)
	return config.save(config_path)


static func _dialable(typed: String, parse: Callable) -> String:
	var text := typed.strip_edges()
	if text.is_empty():
		return ""
	return text if bool(parse.call(text)["ok"]) else ""
