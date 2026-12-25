# SPDX-License-Identifier: GPL-2.0-or-later
## The network client's instruments and the report built from them. Samples go into fixed
## histograms and counts; percentiles are worked out at report time, never per tick. The
## client feeds it; `counters` is the client's shared ledger and is only read here.
extends RefCounted

const LinkConditioner = preload("res://scripts/adapters/network_match/link_conditioner.gd")
const CommandUplink = preload("res://scripts/adapters/network_match/command_uplink.gd")

const LOSS_GAPS_KEPT: int = 24

var snapshot_gaps: RefCounted = LinkConditioner.Histogram.new(0.5, 4000)
var frame_ms: RefCounted = LinkConditioner.Histogram.new(0.1, 5000)
var drawn_behind_ms: RefCounted = LinkConditioner.Histogram.new(0.5, 4000)
var snapshots_expected: int = 0
var snapshots_counted: int = 0
var interp_samples: int = 0
var interp_starved: int = 0
var interp_extrapolated: int = 0
var frames: int = 0
var frame_recent_ms: float = -1.0
var first_frame_usec: int = -1
var welcomed_usec: int = -1
var ready_usec: int = -1
var loss_gaps: Array[Dictionary] = []
var longest_recent_frame_ms: float = 0.0
## Missing between the welcome and MSG_READY: not the link's loss, kept out of
## `snapshot_loss`. A loading client's unserviced ENet socket overflows (`MSG_WORLD_BUILT`).
var join_missed_snapshots: int = 0
## Snapshots per reported queue depth while alive; the last index also counts deeper.
var depth_seen: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0])

var _counters: Dictionary
var _uplink: CommandUplink


func _init(counters: Dictionary, uplink: CommandUplink) -> void:
	_counters = counters
	_uplink = uplink


## Read at the tick the packet is handled. `last_snapshot_ms` and `latest_server_tick` are
## the previous snapshot's, -1 for none.
func note_snapshot(server_tick: int, latest_server_tick: int, snapshot_interval: int, now_ms: float, last_snapshot_ms: float, loading: bool) -> void:
	if latest_server_tick >= 0 and snapshot_interval > 0:
		var due: int = maxi(1, (server_tick - latest_server_tick + snapshot_interval / 2) / snapshot_interval)
		snapshots_expected += due
		snapshots_counted += 1
		if due > 1:
			note_loss_gap(server_tick, due - 1, now_ms - last_snapshot_ms if last_snapshot_ms >= 0.0 else -1.0, loading)
	if last_snapshot_ms >= 0.0:
		snapshot_gaps.add(now_ms - last_snapshot_ms)


func note_loss_gap(server_tick: int, missing: int, gap_ms: float, loading: bool) -> void:
	if loss_gaps.size() < LOSS_GAPS_KEPT:
		loss_gaps.append({
			"server_tick": server_tick, "missing": missing, "gap_ms": snappedf(gap_ms, 0.1),
			"longest_frame_ms": snappedf(longest_recent_frame_ms, 0.1), "loading": loading,
		})
	longest_recent_frame_ms = 0.0


func note_queue_depth(queue_depth: int) -> void:
	depth_seen[mini(queue_depth, depth_seen.size() - 1)] += 1


## The first frame only starts the clock.
func note_frame(delta: float) -> void:
	if first_frame_usec < 0:
		first_frame_usec = Time.get_ticks_usec()
		return
	frames += 1
	frame_ms.add(delta * 1000.0)
	longest_recent_frame_ms = maxf(longest_recent_frame_ms, delta * 1000.0)
	frame_recent_ms = delta * 1000.0 if frame_recent_ms < 0.0 else lerpf(frame_recent_ms, delta * 1000.0, 0.05)


func note_drawn(behind_ms: float) -> void:
	drawn_behind_ms.add(maxf(0.0, behind_ms))


## MSG_READY sent: loss is the link's from here on.
func note_ready() -> void:
	ready_usec = Time.get_ticks_usec()
	join_missed_snapshots = snapshots_expected - snapshots_counted
	snapshots_expected = 0
	snapshots_counted = 0


## Since MSG_READY; what the HUD shows as loss.
func snapshot_loss() -> float:
	if snapshots_expected <= 0:
		return 0.0
	return clampf(1.0 - float(snapshots_counted) / float(snapshots_expected), 0.0, 1.0)


## `head` is the client's identity, in report order; `last_reason` is why its connection
## ended, "" for not yet.
func build(now_usec: int, head: Dictionary, last_reason: String, brain: Dictionary, preset: String, connection: RefCounted,
		enet_rtt_ms: int, door_prediction: Variant, map_load_ms: int, aim_prediction: Dictionary, presenter: Dictionary) -> Dictionary:
	var seconds: float = float(now_usec - welcomed_usec) / 1000000.0 if welcomed_usec >= 0 else 0.0
	var frame_seconds: float = float(now_usec - first_frame_usec) / 1000000.0 if first_frame_usec >= 0 else 0.0
	var corrections: int = int(_counters.corrections)
	var minutes: float = seconds / 60.0
	# Written before the connection closes, so a client that played to the end has no reason yet.
	var connection_reason: String = last_reason if not last_reason.is_empty() else ("connected" if connection.connected else "not_connected")
	var report: Dictionary = head.duplicate()
	report.merge({
		"last_reason": connection_reason, "seconds_since_welcome": snappedf(seconds, 0.001),
		"brain": brain,
		"link": {
			"preset": preset, "conditioned": connection.uplink != null,
			"uplink": connection.uplink.stats() if connection.uplink != null else {},
			"downlink": connection.downlink.stats() if connection.downlink != null else {},
		},
		"frames": {
			"note": "process frames; only meaningful for a windowed client, a headless one runs unthrottled",
			"count": frames, "per_second": snappedf(float(frames) / frame_seconds, 0.1) if frame_seconds > 0.0 else 0.0,
			"frame_ms": frame_ms.summary(2),
		},
		"input_rtt_ms": _uplink.input_rtt.summary(1),
		"enet_rtt_ms": enet_rtt_ms,
		"door_prediction": door_prediction,
		"snapshots": {
			"received": snapshots_counted, "expected": snapshots_expected,
			"loss_seen": snappedf(snapshot_loss(), 0.0001), "stale": int(_counters.stale_snapshots),
			"note": "counted from MSG_READY; join_missed is what went missing while loading",
			"join_missed": join_missed_snapshots,
			"gap_ms": snapshot_gaps.summary(2),
			"loss_gaps": loss_gaps.duplicate(true),
		},
		"join": {
			"welcome_to_ready_ms": snappedf(float(ready_usec - welcomed_usec) / 1000.0, 0.1) if ready_usec >= 0 and welcomed_usec >= 0 else -1.0,
			"map_load_ms": map_load_ms,
		},
		"interpolation": {"samples": interp_samples, "starved": interp_starved, "extrapolated": interp_extrapolated, "held": interp_starved - interp_extrapolated, "behind_ms": drawn_behind_ms.summary(1)},
		"corrections": {
			"count": corrections, "max_m": snappedf(float(_counters.max_correction), 0.0001),
			"near_player": int(_counters.corrections_near_player),
			"mean_m": snappedf(float(_counters.correction_sum) / float(corrections), 0.0001) if corrections > 0 else 0.0,
			"per_minute": snappedf(float(corrections) / minutes, 0.01) if minutes > 0.0 else 0.0,
		},
		"pacing": {"skips": int(_counters.paced_skips), "queue_target": _uplink.queue_target, "max_queue_target": _uplink.max_queue_target, "frozen_ticks": int(_counters.frozen_ticks), "depth_seen": Array(depth_seen)},
		"bytes": {
			"note": "at the application boundary: out before the uplink, in after the downlink",
			"in": connection.bytes_in, "out": connection.bytes_out,
			"in_per_second": snappedf(float(connection.bytes_in) / seconds, 0.1) if seconds > 0.0 else 0.0,
			"out_per_second": snappedf(float(connection.bytes_out) / seconds, 0.1) if seconds > 0.0 else 0.0,
		},
		"counters": _counters.duplicate(true),
		"aim_prediction": aim_prediction,
		"presenter": presenter,
	})
	return report
