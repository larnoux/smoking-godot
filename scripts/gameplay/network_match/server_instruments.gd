# SPDX-License-Identifier: GPL-2.0-or-later
## The dedicated server's report figures: one sample per tick into a fixed histogram and a
## handful of integer sums per packet. Nothing here sorts, allocates or builds a dictionary on
## the tick path; the percentiles are worked out once, when the report is written.
extends RefCounted

const LinkConditioner = preload("res://scripts/adapters/network_match/link_conditioner.gd")

## A tick longer than this is a tick the fixed 60 Hz clock could not keep.
const TICK_BUDGET_US: int = 16667

var tick_us := LinkConditioner.Histogram.new(10.0, 10000)
var tick_overruns: int = 0
var ticks_timed: int = 0
var first_tick_usec: int = -1
var last_tick_usec: int = -1
var bytes_in: int = 0
var bytes_out: int = 0
var snapshot_bytes: int = 0
var snapshot_max_bytes: int = 0
var snapshots_encoded: int = 0
## Microseconds the tick did not run for, taken out of the report's wall clock.
var stalled_usec: int = 0


func note_tick(started_usec: int, ended_usec: int) -> void:
	var duration_us: int = ended_usec - started_usec
	tick_us.add(float(duration_us))
	if duration_us > TICK_BUDGET_US:
		tick_overruns += 1
	if first_tick_usec < 0:
		first_tick_usec = started_usec
	last_tick_usec = ended_usec
	ticks_timed += 1


func note_snapshot(parts: Array[PackedByteArray]) -> void:
	snapshots_encoded += 1
	for part: PackedByteArray in parts:
		snapshot_bytes += part.size()
		snapshot_max_bytes = maxi(snapshot_max_bytes, part.size())


## The report's `ticks`, `bytes` and `snapshots` sections. `parts_sent` is the server's own
## counter and `bytes_limit` the codec's bound on one snapshot part.
func sections(parts_sent: int, bytes_limit: int) -> Dictionary:
	# A reconfigure's stall is not a slow tick.
	var wall_seconds: float = float(maxi(0, last_tick_usec - first_tick_usec - stalled_usec)) / 1000000.0 if first_tick_usec >= 0 else 0.0
	var per_second: float = 1.0 / wall_seconds if wall_seconds > 0.0 else 0.0
	return {
		"ticks": {
			"count": ticks_timed, "wall_seconds": snappedf(wall_seconds, 0.001),
			"per_second": snappedf(float(ticks_timed) * per_second, 0.01),
			"duration_us": tick_us.summary(1), "overruns": tick_overruns, "budget_us": TICK_BUDGET_US,
		},
		"bytes": {
			"in": bytes_in, "out": bytes_out,
			"in_per_second": snappedf(float(bytes_in) * per_second, 0.1),
			"out_per_second": snappedf(float(bytes_out) * per_second, 0.1),
		},
		"snapshots": {
			"sent": snapshots_encoded,
			"bytes_mean": snappedf(float(snapshot_bytes) / float(snapshots_encoded), 0.1) if snapshots_encoded > 0 else 0.0,
			"parts_sent": parts_sent,
			# Must stay under the codec's bound, or ENet fragments it and the pieces are lost together.
			"bytes_max": snapshot_max_bytes,
			"bytes_limit": bytes_limit,
		},
	}


## A copy of `stats` with the peer's name and, when it has a provider, the provider's counters
## and mean wait in ticks. `left_tick` is -1: the caller stamps a departure.
static func peer_record(stats: Dictionary, peer_name: String, provider: RefCounted) -> Dictionary:
	var record: Dictionary = stats.duplicate()
	record["name"] = peer_name
	if provider != null:
		var provided: Dictionary = provider.counters
		for key: String in ["received", "accepted", "duplicates", "stale", "dropped_overflow", "outlived", "frozen", "neutral", "consumed", "frozen_at_start", "lead_max"]:
			record[key] = int(provided.get(key, 0))
		record["queue_depth_mean"] = snappedf(float(provided.get("depth_sum", 0)) / float(maxi(1, int(provided.get("consumed", 0)))), 0.01)
	record["left_tick"] = -1
	return record
