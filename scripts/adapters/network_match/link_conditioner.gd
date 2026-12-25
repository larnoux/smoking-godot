# SPDX-License-Identifier: GPL-2.0-or-later
## A simulated bad network: one direction of one client's link, seeded and reproducible.
## Latency and jitter are one way; jitter is uniform in [-jitter, +jitter], never below zero.
##
## - Order holds within a channel: ENet's ordered modes would silently discard a late
##   packet, and the loss measured would be this shim's.
## - A reliable packet is only delayed, never dropped, as ENet guarantees.
extends RefCounted

## One-way presets: latency ms, jitter ms, loss percent.
const PRESETS: Dictionary = {
	"lan": [1.0, 0.0, 0.0],
	"good": [20.0, 5.0, 0.5],
	"average": [50.0, 10.0, 1.0],
	"bad": [100.0, 30.0, 3.0],
	"terrible": [180.0, 60.0, 8.0],
}

var latency_ms: float = 0.0
var jitter_ms: float = 0.0
## A fraction, 0 to 1.
var loss: float = 0.0
var seed: int = 1

var offered: int = 0
var dropped: int = 0
var delivered: int = 0
var queue_depth: int = 0
var max_queue_depth: int = 0
var offered_reliable: int = 0

var _rng := RandomNumberGenerator.new()
## channel -> Array of [due_ms, bytes, channel, reliable], due times non-decreasing.
var _channels: Dictionary = {}
var _last_due: Dictionary = {}
## Reused by `due()`; valid until the next call.
var _out: Array = []


func configure(one_way_latency_ms: float, one_way_jitter_ms: float, loss_fraction: float, rng_seed: int) -> void:
	latency_ms = maxf(0.0, one_way_latency_ms)
	jitter_ms = maxf(0.0, one_way_jitter_ms)
	loss = clampf(loss_fraction, 0.0, 1.0)
	seed = rng_seed
	_rng.seed = rng_seed


## [] for an unknown name.
static func preset(name: String) -> Array:
	var values: Variant = PRESETS.get(name)
	return (values as Array).duplicate() if values is Array else []


## False when dropped.
func offer(bytes: PackedByteArray, channel: int, reliable: bool, now_ms: float) -> bool:
	offered += 1
	if reliable:
		offered_reliable += 1
	elif loss > 0.0 and _rng.randf() < loss:
		dropped += 1
		return false
	var delay: float = latency_ms
	if jitter_ms > 0.0:
		delay = maxf(0.0, latency_ms + _rng.randf_range(-jitter_ms, jitter_ms))
	var due_ms: float = maxf(float(_last_due.get(channel, -INF)), now_ms + delay)
	_last_due[channel] = due_ms
	var queue: Array = _channels.get(channel, [])
	if queue.is_empty() and not _channels.has(channel):
		_channels[channel] = queue
	queue.append([due_ms, bytes, channel, reliable])
	queue_depth += 1
	max_queue_depth = maxi(max_queue_depth, queue_depth)
	return true


## Oldest first across channels. The array is reused by the next call.
func due(now_ms: float) -> Array:
	_out.clear()
	if queue_depth == 0:
		return _out
	while true:
		var best_channel: int = -1
		var best_due: float = INF
		for channel: int in _channels:
			var queue: Array = _channels[channel]
			if queue.is_empty():
				continue
			var head_due: float = float((queue[0] as Array)[0])
			if head_due <= now_ms and head_due < best_due:
				best_due = head_due
				best_channel = channel
		if best_channel < 0:
			break
		_out.append((_channels[best_channel] as Array).pop_front())
		queue_depth -= 1
		delivered += 1
	return _out


## Discarded packets count as neither delivered nor dropped.
func clear() -> void:
	for channel: int in _channels:
		(_channels[channel] as Array).clear()
	queue_depth = 0


func stats() -> Dictionary:
	return {
		"latency_ms": latency_ms, "jitter_ms": jitter_ms, "loss": loss, "seed": seed,
		"offered": offered, "offered_reliable": offered_reliable, "dropped": dropped,
		"delivered": delivered, "queue_depth": queue_depth, "max_queue_depth": max_queue_depth,
	}


## Fixed bins: constant cost per sample. Values past the last bin count in it; the exact
## maximum is kept, so a percentile never exceeds it.
class Histogram:
	extends RefCounted

	var bin_width: float = 1.0
	var count: int = 0
	var sum: float = 0.0
	var sum_squares: float = 0.0
	var maximum: float = 0.0
	var _bins: PackedInt32Array = PackedInt32Array()

	func _init(width: float = 1.0, bin_count: int = 1000) -> void:
		bin_width = maxf(width, 0.000001)
		_bins.resize(maxi(1, bin_count))

	func add(value: float) -> void:
		var index: int = clampi(int(value / bin_width), 0, _bins.size() - 1)
		_bins[index] += 1
		if count == 0 or value > maximum:
			maximum = value
		count += 1
		sum += value
		sum_squares += value * value

	func mean() -> float:
		return sum / float(count) if count > 0 else 0.0

	func stddev() -> float:
		if count < 2:
			return 0.0
		var average: float = mean()
		return sqrt(maxf(0.0, sum_squares / float(count) - average * average))

	## The upper edge of the bin holding `fraction` of the samples; 0 when empty.
	func percentile(fraction: float) -> float:
		if count == 0:
			return 0.0
		var wanted: int = maxi(1, int(ceil(clampf(fraction, 0.0, 1.0) * float(count))))
		var seen: int = 0
		for index: int in _bins.size():
			seen += _bins[index]
			if seen >= wanted:
				return minf(float(index + 1) * bin_width, maximum)
		return maximum

	func summary(digits: int = 2) -> Dictionary:
		var scale: float = pow(10.0, digits)
		return {
			"count": count,
			"mean": round(mean() * scale) / scale, "stddev": round(stddev() * scale) / scale,
			"p50": round(percentile(0.5) * scale) / scale, "p95": round(percentile(0.95) * scale) / scale,
			"p99": round(percentile(0.99) * scale) / scale, "max": round(maximum * scale) / scale,
		}
