# SPDX-License-Identifier: GPL-2.0-or-later
## The bookkeeping of the commands a client sends: numbering, redundancy, send times, the
## input round trip, and the pacing the server's snapshots ask for (skip a tick when this
## client runs too far ahead of the server's clock). Sends and samples nothing; the
## client packs here, sends itself, then `advance`s. The round trip is measured above the
## link conditioner, so it includes the conditioner's delay, unlike ENet's.
extends RefCounted

const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")
const LinkConditioner = preload("res://scripts/adapters/network_match/link_conditioner.gd")

## The new command and the two before it, so a lost packet rarely costs a tick.
const REDUNDANT_COMMANDS: int = 3
const RTT_RING: int = 256
## Until a snapshot's `queue_target` says otherwise.
const TARGET_QUEUE_DEPTH: int = 4

## Never goes back, not across a death, a new body or a rewelcome: the server drops a number
## at or below the last consumed from a kept provider and takes any from a new one.
var seq: int = 0
## Oldest first: what the next packet resends.
var recent_sent: Array[RefCounted] = []
## `sent_seq` names the command each ring slot last held, so an acknowledgement matches its
## own send time.
var sent_at_ms := PackedFloat64Array()
var sent_seq := PackedInt64Array()
var rtt_acked_seq: int = -1
## Smoothed; -1 until the first acknowledgement.
var rtt_recent_ms: float = -1.0
var input_rtt: RefCounted = LinkConditioner.Histogram.new(1.0, 2000)
var skip_ticks: int = 0
## A pacing change shows in a report only a round trip later; acting on every snapshot in
## between overshoots.
var pacing_hold_ticks: int = 0
var queue_target: int = TARGET_QUEUE_DEPTH
var max_queue_target: int = TARGET_QUEUE_DEPTH


func _init() -> void:
	size_rings()


func size_rings() -> void:
	sent_at_ms.resize(RTT_RING)
	sent_seq.resize(RTT_RING)
	sent_seq.fill(-1)


## `command` must already carry `seq`. `seen_at` is when other players were last drawn.
## `advance` once it is sent.
func pack(command: RefCounted, seen_at: float, now_ms: float) -> PackedByteArray:
	recent_sent.append(command)
	while recent_sent.size() > REDUNDANT_COMMANDS:
		recent_sent.pop_front()
	var ring: int = seq % RTT_RING
	sent_at_ms[ring] = now_ms
	sent_seq[ring] = seq
	return Protocol.encode_commands(seq, recent_sent, maxf(0.0, seen_at))


func advance() -> void:
	seq += 1


## From sending command N to the first snapshot saying the server consumed N.
func note_ack(acknowledged_seq: int, now_ms: float) -> void:
	if acknowledged_seq <= rtt_acked_seq:
		return
	var first: int = maxi(rtt_acked_seq + 1, acknowledged_seq - RTT_RING + 1)
	for sequence: int in range(first, acknowledged_seq + 1):
		var ring: int = sequence % RTT_RING
		if sent_seq[ring] != sequence:
			continue
		var elapsed: float = now_ms - sent_at_ms[ring]
		input_rtt.add(elapsed)
		rtt_recent_ms = elapsed if rtt_recent_ms < 0.0 else lerpf(rtt_recent_ms, elapsed, 0.1)
	rtt_acked_seq = acknowledged_seq


## Not ENet's (`network_client.rtt_ms`).
func rtt_ms() -> float:
	return rtt_recent_ms


## The server drops commands in flight, so nothing is resent, no pacing is owed and the
## round trip restarts at the next command. The number and the server's targets are kept.
func reset_for_body() -> void:
	recent_sent.clear()
	skip_ticks = 0
	pacing_hold_ticks = 0
	rtt_acked_seq = seq - 1


func count_down_hold() -> void:
	if pacing_hold_ticks > 0:
		pacing_hold_ticks -= 1


func take_skip() -> bool:
	if skip_ticks > 0:
		skip_ticks -= 1
		return true
	return false


## Zero is a real target.
func adopt_pacing(snapshot: Dictionary, own_alive: bool, snapshot_interval: int, tick_rate: int) -> void:
	queue_target = int(snapshot.get("queue_target", TARGET_QUEUE_DEPTH))
	max_queue_target = maxi(max_queue_target, queue_target)
	if own_alive and pacing_hold_ticks <= 0 and int(snapshot.queue_depth) > queue_target:
		skip_ticks = 1
		pacing_hold_ticks = pacing_hold(snapshot_interval, tick_rate)


## The input round trip in ticks, never less than two snapshot intervals.
func pacing_hold(snapshot_interval: int, tick_rate: int) -> int:
	var floor_ticks: int = snapshot_interval * 2
	if rtt_recent_ms <= 0.0:
		return floor_ticks
	return maxi(floor_ticks, ceili(rtt_recent_ms / 1000.0 * float(tick_rate)))
