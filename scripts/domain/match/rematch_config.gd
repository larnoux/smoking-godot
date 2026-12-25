# SPDX-License-Identifier: GPL-2.0-or-later
## The config a rematch repeats: rebuilt from the running match's snapshot, then changed by what
## the admin carries into the next match.
extends RefCounted

const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const BotViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const MovementRuleChoices = preload("res://scripts/domain/movement/movement_rule_choices.gd")


## The limits as configured, not the mode's standing limit: a rematch repeats what was set.
static func from_snapshot(configured: Dictionary, asked_gametype: String, default_fixture: String,
		default_movement_model: String) -> Dictionary:
	var config: Dictionary = {"frag_limit": int(configured.get("configured_frag_limit", configured.frag_limit)), "score_limit": int(configured.get("configured_score_limit", 10)), "duel_limit": int(configured.get("configured_duel_limit", 3)), "time_limit_seconds": int(configured.time_limit_ms) / 1000, "bot_difficulty": str(configured.bot_difficulty), "bot_count": int(configured.get("bot_count", 1)), "fixture": str(configured.get("fixture", default_fixture))}
	config.bot_explore = str(configured.get("bot_explore", "explore"))
	config.bot_plans = bool(configured.get("bot_plans", true))
	config.spare_bot_slots = bool(configured.get("spare_bot_slots", false))
	config.loadout_profile = configured.get("loadout_profile", EconomyRules.PROFILE_SANDBOX)
	config.sight_cone_degrees = float(configured.get("sight_cone_degrees", BotViewCone.DEFAULT_DEGREES))
	config.friendly_fire = bool(configured.get("friendly_fire", true))
	config.br_teamrole = int(configured.get("br_teamrole", 0))
	config.br_respawns = str(configured.get("br_respawns", WaveRespawns.RESPAWNS_NONE))
	config.br_tickets = int(configured.get("br_tickets", WaveRespawns.DEFAULT_TICKETS))
	config.br_wave_seconds = int(configured.get("br_wave_seconds", WaveRespawns.DEFAULT_WAVE_SECONDS))
	config.movement_model = str(configured.get("movement_model", default_movement_model))
	config.velocity_step_msec = int(configured.get("velocity_step_msec", MovementRuleChoices.VELOCITY_STEP_VANILLA_MSEC))
	config.gametype = asked_gametype
	return config


## The admin's limits go into the config as well as the plan: the session obeys the plan, the
## loading screen reads the config.
static func carried(last_config: Dictionary, carry: Dictionary) -> Dictionary:
	var config: Dictionary = last_config.duplicate(true)
	var change: Dictionary = carry.get("change", {})
	var options: Dictionary = change.get("options", {})
	if not str(change.get("map", "")).is_empty():
		config.fixture = str(change["map"])
	if options.has("gametype"):
		config.gametype = str(options["gametype"])
	if options.has("loadout"):
		config.loadout_profile = str(options["loadout"])
	if carry.has("plan"):
		config.carry_plan = carry["plan"]
		config.bot_count = int(carry["bot_count"])
		var limits: Dictionary = (carry["plan"] as Dictionary).get("limits", {})
		for key: String in limits:
			config["time_limit_seconds" if key == "time_limit" else key] = int(limits[key])
	return config
