# SPDX-License-Identifier: GPL-2.0-or-later
## What a match's bots are configured with, read from their files: the fight stance table and the
## difficulty profile for a skill. Nothing is kept between calls.
extends RefCounted

const FightStance = preload("res://scripts/domain/ai/behaviours/fight_stance.gd")
const BotPolicyDataLoader = preload("res://scripts/adapters/ai/bot_policy_data_loader.gd")
const Config = preload("res://scripts/adapters/ai/bot_config.gd")


## `{"table": the loaded table or null, "error": the loader's refusal or ""}`.
static func load_stances(path: String) -> Dictionary:
	var table: RefCounted = FightStance.new()
	var table_error: String = BotPolicyDataLoader.load_fight_stances(table, path)
	if not table_error.is_empty():
		return {"table": null, "error": table_error}
	return {"table": table, "error": ""}


## `{"profile": the profile or null for an unknown skill, "errors": Array[String]}`; `stances` is
## the stance table or null.
static func load_profile(skill: String, config_path: String, stances: RefCounted) -> Dictionary:
	var loader := Config.new()
	var profile: RefCounted = loader.load_profile(skill, config_path)
	var errors: Array[String] = loader.errors.duplicate()
	# With stances on, searching turns at the fight rates.
	if stances != null and profile != null:
		profile.search_with_fight_rates(stances)
	return {"profile": profile, "errors": errors}
