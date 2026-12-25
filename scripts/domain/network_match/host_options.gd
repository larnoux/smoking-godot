# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What the Create Server screen adds up to: the server's own arguments, and the refusals
## that can be answered before a process is started. Temporary; pure.

const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")

const GAMETYPES: Array[String] = ModeChoice.GAMETYPES

## Bots and people together.
const MAX_BODIES := 21

## One list for both hosting screens (`create_server_screen.gd` `values` and
## `server_console.gd` `_values`).
const SETTING_IDS: Array[String] = [
	"network.host_port", "network.host_slots", "network.host_bot_count",
	"network.host_frag_limit", "network.host_score_limit", "network.host_duel_limit",
	"network.host_time_limit_seconds", "network.host_bot_difficulty",
	"network.host_bot_explore", "network.host_bot_plans", "network.host_gametype", "network.host_friendly_fire",
	"network.host_voting",
	"network.host_br_teamrole", "network.host_br_respawns", "network.host_br_tickets",
	"network.host_movement_model", "network.host_velocity_step_msec",
]


## Every key is written, even a server default, so the child's command line names the game
## it plays; only the gametype is omitted when unset ("let the map's prefix decide").
static func config(values: Dictionary, map_id: String) -> Dictionary:
	var built: Dictionary = {
		"port": int(values.get("network.host_port", 27960)),
		"max_clients": int(values.get("network.host_slots", 8)),
		"bots": int(values.get("network.host_bot_count", 4)),
		"fixture": map_id,
		# `fraglimit` 20 (`g_main.c:243`), `scorelimit` 10 rounds won (`:248`), `duellimit` 3
		# (`:249`); the server installs the one its mode reads.
		"frag_limit": int(values.get("network.host_frag_limit", 20)),
		"score_limit": int(values.get("network.host_score_limit", 10)),
		"duel_limit": int(values.get("network.host_duel_limit", 3)),
		"time_limit": int(values.get("network.host_time_limit_seconds", 0)),
		"difficulty": str(values.get("network.host_bot_difficulty", "easy")),
		"bot_explore": str(values.get("network.host_bot_explore", "explore")),
		"bot_plans": bool(values.get("network.host_bot_plans", true)),
		"loadout": EconomyRules.NETWORK_PROFILE,
		# On by default, as in the source (`g_main.c:267`), unlike Quake.
		"friendly_fire": bool(values.get("network.host_friendly_fire", true)),
		"voting": bool(values.get("network.host_voting", true)),
		# `g_main.c:254`; only Bank Robbery reads it.
		"br_teamrole": int(values.get("network.host_br_teamrole", 0)),
		# The wave variant is a port invention; its interval has no row.
		"br_respawns": str(values.get("network.host_br_respawns", WaveRespawns.RESPAWNS_NONE)),
		"br_tickets": int(values.get("network.host_br_tickets", WaveRespawns.DEFAULT_TICKETS)),
		"br_wave_seconds": WaveRespawns.DEFAULT_WAVE_SECONDS,
		# "original" or "legacy"; the real default comes from `config/movement.cfg` through
		# settings.json, and a domain file reads no file. The step is 8 (Vanilla) or 16 (per tick).
		"movement_model": str(values.get("network.host_movement_model", "original")),
		"velocity_step_msec": int(values.get("network.host_velocity_step_msec", 8)),
	}
	var mode := str(values.get("network.host_gametype", ""))
	if not mode.is_empty():
		built["gametype"] = mode
	return built


## Why this cannot be hosted, or "". The same tests `dedicated_server.configure_from_args`
## makes, asked before a child process starts. `unavailable` (the map picker's reason) is
## checked first.
static func refusal(map_id: String, gametype: String, bots: int, slots: int,
		unavailable: String = "") -> String:
	if map_id.is_empty():
		return "Pick a map first."
	if not unavailable.is_empty():
		return unavailable
	if bots + slots > MAX_BODIES:
		return "A match holds %d players: %d bots leaves room for %d, not %d." % [
			MAX_BODIES, bots, MAX_BODIES - bots, slots]
	return ModeChoice.refusal(map_id, gametype)


## A `du_` map is Duel and a `br_` map is Bank Robbery whatever was requested.
static func effective_gametype(map_id: String, gametype: String) -> String:
	return ModeChoice.effective_gametype(map_id, gametype)


## One string for both the screen and the clipboard.
static func advertised(address: String, port: int) -> String:
	if address.is_empty():
		return ""
	return "%s:%d" % [address, port]


## `dedicated_server.start`'s log token as an operator's sentence; a failed start never binds
## the port, so a client sees only a timeout. The raw token ends every sentence.
static func explain_failure(error: String, map_id: String) -> String:
	if error.is_empty():
		return "The server did not start, and did not say why. See the log beside this window."
	if error.begins_with("spawn_filter_starved"):
		return ("%s gave the server no usable spawn point, so it never opened the port. "
			+ "Its map bundle is most likely stale -- re-bake it with the map tools -- or "
			+ "the spawn filter is set too narrowly. Try a different map to keep playing. (%s)"
			) % [map_id, error]
	if error.contains("mapbundle") or error.contains("sha256"):
		return ("%s could not be loaded from its map bundle, which is stale against the "
			+ "sources it was baked from. Re-bake it with the map tools. (%s)") % [map_id, error]
	if error.begins_with("invalid_fixture"):
		return "%s is not a map this build knows. (%s)" % [map_id, error]
	if error.begins_with("bind") or error.contains("listen") or error.contains("port"):
		return ("The port could not be opened. Something else on this machine is probably "
			+ "already using it -- including, possibly, a server you started earlier. (%s)"
			) % error
	return "%s would not start: %s" % [map_id, error]


static func label_for(gametype: String) -> String:
	return ModeChoice.label_for(gametype)
