# SPDX-License-Identifier: GPL-2.0-or-later
## What a network client writes about itself: the report's gun-pose and bot-brain
## sections, and the lines `--diagnose` prints. The caller owns every node and number.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")


## `counters` is the aim predictor's own; the copy is shaped, never the original.
static func aim_report(counters: Dictionary) -> Dictionary:
	var stats: Dictionary = counters.duplicate(true)
	var reconciled: int = int(stats.reconciled)
	stats["enabled"] = true
	stats["mean_settle_deg"] = snappedf(float(stats.settle_deg_sum) / float(reconciled), 0.00001) if reconciled > 0 else 0.0
	stats["max_settle_deg"] = snappedf(float(stats.max_settle_deg), 0.00001)
	stats["max_settle_mm"] = snappedf(float(stats.max_settle_mm), 0.0001)
	stats["max_blend_error"] = snappedf(float(stats.max_blend_error), 0.00001)
	stats.erase("settle_deg_sum")
	return stats


## Reshapes `diagnosis` in place. `at` is Vector3.INF before the server placed the bot.
static func brain_report(diagnosis: Dictionary, at: Vector3) -> Dictionary:
	diagnosis["last_reason"] = str(diagnosis.get("reason", ""))
	diagnosis.erase("reason")
	diagnosis["position"] = [snappedf(at.x, 0.01), snappedf(at.y, 0.01), snappedf(at.z, 0.01)] if at.is_finite() else []
	diagnosis["decision_us_mean"] = snappedf(float(diagnosis.get("decision_us_mean", 0.0)), 0.1)
	return diagnosis


static func seen_text(replica: ParticipantReplica) -> String:
	var seen := "no snapshot yet"
	if replica != null:
		seen = "alive=%s life=%d model=%s weapon=%s walking=%s water=%d" % [str(replica.alive), replica.life, replica.character_id, replica.weapon_id, str(replica.walking), replica.water_level]
	return seen


static func proxy_row(id: String, view_ready: Variant, visible: bool, seen: String, drawn_at: Vector3) -> String:
	return "%s ready=%s visible=%s %s at=%s" % [id, str(view_ready), str(visible), seen, str(drawn_at)]


static func watching_text(watched_id: String, in_frustum: bool, distance: float) -> String:
	return " watching=%s in_frustum=%s distance=%.1f" % [watched_id, str(in_frustum), distance]


static func diagnosis_text(tick: int, own_alive: bool, own_at: Vector3, in_view: String, rows: Array[String]) -> String:
	return "[client diagnose] tick=%d own_alive=%s own_at=%s%s\n  %s" % [tick, str(own_alive), str(own_at), in_view, "\n  ".join(rows)]
