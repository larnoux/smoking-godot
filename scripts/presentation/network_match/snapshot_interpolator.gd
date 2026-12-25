## Where a remote participant is drawn at a server tick. Past the newest snapshot it
## extrapolates briefly along the last velocity and then holds (the Quake 3 rule: a short
## freeze, not a rubber band). Only magnitudes are interpolated (position, velocity,
## facing, lean); flags and weapon state come whole from the newer sample, never averaged
## into a state the server never had.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")

const MAX_SAMPLES: int = 32
const MAX_EXTRAPOLATION_TICKS: float = 4.0
## Snapshots are stamped in ticks; velocity is metres per second.
const TICK_RATE: float = 60.0

## The last `sample()` guessed past the newest snapshot.
var last_extrapolated: bool = false

var _samples: Array[Dictionary] = []


## Out-of-order ticks are inserted in order; a repeated tick replaces its sample. The
## replica is kept, not copied: the codec builds a fresh one per packet.
func push(tick: int, replica: ParticipantReplica) -> void:
	if replica == null:
		return
	var sample := {"tick": tick, "replica": replica}
	var index: int = _samples.size()
	while index > 0 and int(_samples[index - 1].tick) > tick:
		index -= 1
	if index > 0 and int(_samples[index - 1].tick) == tick:
		_samples[index - 1] = sample
	else:
		_samples.insert(index, sample)
	while _samples.size() > MAX_SAMPLES:
		_samples.pop_front()


func clear() -> void:
	_samples.clear()
	last_extrapolated = false


func sample_count() -> int:
	return _samples.size()


func latest_tick() -> int:
	return int(_samples[_samples.size() - 1].tick) if not _samples.is_empty() else -1


## A copy the caller may write on; null before any snapshot.
func sample(render_tick: float) -> ParticipantReplica:
	last_extrapolated = false
	if _samples.is_empty():
		return null
	var first: Dictionary = _samples[0]
	var last: Dictionary = _samples[_samples.size() - 1]
	if render_tick <= float(first.tick):
		return _copy(first.replica)
	if render_tick >= float(last.tick):
		var newest: ParticipantReplica = _copy(last.replica)
		var ahead: float = minf(render_tick - float(last.tick), MAX_EXTRAPOLATION_TICKS)
		last_extrapolated = ahead > 0.0
		# A dead player does not carry on walking.
		if last_extrapolated and newest.alive:
			newest.position += newest.velocity * (ahead / TICK_RATE)
		return newest
	var upper: int = 1
	while upper < _samples.size() and float(_samples[upper].tick) < render_tick:
		upper += 1
	var older: ParticipantReplica = _samples[upper - 1].replica
	var newer: ParticipantReplica = _samples[upper].replica
	# A new life is a teleport: never draw the walk from the corpse to the spawn.
	if older.life != newer.life:
		return _copy(newer)
	var span: float = float(_samples[upper].tick) - float(_samples[upper - 1].tick)
	var t: float = clampf((render_tick - float(_samples[upper - 1].tick)) / span, 0.0, 1.0) if span > 0.0 else 1.0
	var drawn: ParticipantReplica = _copy(newer)
	drawn.position = older.position.lerp(newer.position, t)
	drawn.velocity = older.velocity.lerp(newer.velocity, t)
	drawn.yaw = lerp_angle(older.yaw, newer.yaw, t)
	drawn.pitch = lerpf(older.pitch, newer.pitch, t)
	drawn.lean = lerpf(older.lean, newer.lean, t)
	return drawn


static func _copy(replica: ParticipantReplica) -> ParticipantReplica:
	return replica.duplicate_replica() as ParticipantReplica
