# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What the dedicated server says about rebuilding the match under its peers: the settings it
## builds, the record it keeps and emits, and the console lines it prints. Pure: no node.


## `{fixture, gametype, loadout_profile}`: `change` as `AdminPending.take_change` shapes it,
## over the live values where it is silent.
static func settings_after(change: Dictionary, fixture: String, gametype: String, loadout_profile: String) -> Dictionary:
	var options: Dictionary = change.get("options", {}) as Dictionary
	var target: String = str(change.get("map", ""))
	return {
		"fixture": target if not target.is_empty() else fixture,
		"gametype": str(options.get("gametype", gametype)),
		"loadout_profile": str(options.get("loadout", loadout_profile)),
	}


## One end of a record's `from` or `to`, the mode as the catalogue names it.
static func side(fixture: String, mode: String, loadout: String) -> Dictionary:
	return {"fixture": fixture, "gametype": mode, "loadout": loadout}


## `timing` holds `world_us`, `frames_us` and `session_us`; every duration is whole milliseconds.
static func record(by: String, reason: String, rolled_back: bool, failure: String, peers: int, was: Dictionary, now: Dictionary, total_us: int, timing: Dictionary) -> Dictionary:
	return {
		"by": by, "reason": reason, "rolled_back": rolled_back, "error": failure, "peers": peers,
		"from": was, "to": now,
		"total_ms": total_us / 1000, "world_ms": int(timing["world_us"]) / 1000, "frames_ms": int(timing["frames_us"]) / 1000, "session_ms": int(timing["session_us"]) / 1000,
	}


static func line(report: Dictionary, map_summary: String) -> String:
	var was: Dictionary = report["from"]
	var now: Dictionary = report["to"]
	var reason: String = str(report["reason"])
	var failure: String = str(report["error"])
	return "[server] reconfigured by %s (%s): map %s, mode %s, loadout %s; %d peer(s) re-seated; stalled %d ms (world %d, frames %d, session %d)%s%s" % [
		_asker(str(report["by"])), reason if not reason.is_empty() else "direct",
		change_text(str(was["fixture"]), str(now["fixture"])), change_text(str(was["gametype"]), str(now["gametype"])),
		change_text(str(was["loadout"]), str(now["loadout"])), int(report["peers"]), int(report["total_ms"]), int(report["world_ms"]),
		int(report["frames_ms"]), int(report["session_ms"]), " -- ROLLED BACK after: %s" % failure if bool(report["rolled_back"]) else "", map_summary]


static func refused_line(by: String, refused: String) -> String:
	return "[server] reconfigure refused (asked by %s): %s" % [_asker(by), refused]


## `missing` is the players who cannot load the map, already joined, or "".
static func staged_refused_line(reason: String, by: String, refused: String, missing: String) -> String:
	return "[server] staged change not applied (%s, asked by %s): %s%s" % [reason, _asker(by), refused, " -- %s cannot load the map" % missing if not missing.is_empty() else ""]


static func change_text(was: String, now: String) -> String:
	return was if was == now else "%s -> %s" % [was, now]


static func _asker(by: String) -> String:
	return by if not by.is_empty() else "the host"
