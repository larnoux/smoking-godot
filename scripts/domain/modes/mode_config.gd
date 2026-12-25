# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived default cvar registrations: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c:243 (fraglimit 20),
# :244 (timelimit 0), :248 (scorelimit 10), :249 (duellimit 3). The installed
# server.cfg/default.cfg that ships alongside the reference install differ from
# these registrations and are **not in this repository**; their values are
# unconfirmed and must not be read as "the original's" defaults. Only the
# registration defaults cited above are used here.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## Commit configuration only once every field validates. Return stable refusal tokens.
## Each rules class supplies any mode-specific keys, limits and defaults through its
## optional config_schema method.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const MatchRules = preload("res://scripts/domain/modes/match_rules.gd")

## Before the map's prefix rule (`BG_MapPrefix`) had a say.
var requested_gametype: int = Gametype.GT_FFA
## Always read this one: `G_InitGame` keeps only the effective mode.
var effective_gametype: int = Gametype.GT_FFA
var map_id: String = ""
## Validated and defaulted, keyed by the rules class's `config_schema()`.
var limits: Dictionary = {}


## True when the map's prefix overrode the request, as `du_highnoon` always plays Duel.
func mode_was_substituted() -> bool:
	return not Gametype.is_requested_gametype_kept(map_id, requested_gametype)


## Commits all four fields, or returns a token and changes nothing. `rules` must be
## the rules object for the effective mode, which the caller derives with
## `Gametype.gametype_for_map`; a mismatch is refused.
func configure(requested_mode: Variant, requested_map_id: Variant, requested_limits: Variant, rules: MatchRules) -> String:
	if not requested_mode is int or not Gametype.is_valid(requested_mode):
		return "invalid_gametype"
	if not requested_map_id is String:
		return "invalid_map_id"
	if not requested_limits is Dictionary:
		return "invalid_limits"
	if rules == null:
		return "invalid_rules"
	var next_map_id: String = requested_map_id
	var next_effective: int = Gametype.gametype_for_map(next_map_id, requested_mode)
	if rules.gametype() != next_effective:
		return "rules_gametype_mismatch"
	var schema: Dictionary = schema_for(rules)
	var next_limits: Dictionary = {}
	for key: Variant in schema:
		next_limits[key] = (schema[key] as Dictionary).get("default")
	for key: Variant in requested_limits:
		if not (key is String) or not schema.has(key):
			return "unknown_config_key"
		var field: Dictionary = schema[key]
		var value: Variant = requested_limits[key]
		var error: String = _validate_field(field, value)
		if not error.is_empty():
			return error
		next_limits[key] = value
	requested_gametype = requested_mode
	effective_gametype = next_effective
	map_id = next_map_id
	limits = next_limits
	return ""


## Empty, so no key is accepted, for rules without `config_schema()`.
func schema_for(rules: MatchRules) -> Dictionary:
	if rules != null and rules.has_method("config_schema"):
		var contributed: Variant = rules.call("config_schema")
		if contributed is Dictionary:
			return contributed
	return {}


func permitted_keys(rules: MatchRules) -> PackedStringArray:
	var keys := PackedStringArray()
	for key: Variant in schema_for(rules):
		keys.append(str(key))
	return keys


## `fallback` when the effective mode does not accept `key`.
func value(key: String, fallback: Variant = null) -> Variant:
	return limits.get(key, fallback)


func _validate_field(field: Dictionary, value: Variant) -> String:
	var error_token: String = str(field.get("error", "invalid_config_value"))
	match int(field.get("type", TYPE_INT)):
		TYPE_INT:
			if not value is int:
				return error_token
			var lo: Variant = field.get("min")
			var hi: Variant = field.get("max")
			if lo != null and value < int(lo):
				return error_token
			if hi != null and value > int(hi):
				return error_token
		TYPE_FLOAT:
			if not (value is float or value is int):
				return error_token
			var flo: Variant = field.get("min")
			var fhi: Variant = field.get("max")
			if flo != null and float(value) < float(flo):
				return error_token
			if fhi != null and float(value) > float(fhi):
				return error_token
		TYPE_BOOL:
			if not value is bool:
				return error_token
		TYPE_STRING:
			if not value is String:
				return error_token
			var choices: Variant = field.get("choices")
			if choices is Array and not (choices as Array).has(value):
				return error_token
		_:
			return error_token
	return ""
