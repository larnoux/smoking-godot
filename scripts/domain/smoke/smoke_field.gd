extends RefCounted
## The shared black-powder smoke field: Gaussian puffs, their optical depth, jets and keyframes.
## Pure state and arithmetic: no Node, no physics calls, no global RNG. Tunings are guesses, not measurements.

const Profiles = preload("res://scripts/domain/smoke/smoke_profiles.gd")
const Jet = preload("res://scripts/domain/smoke/smoke_jet.gd")

const STRIDE: int = 8  # floats per puff in puffs(): x, y, z, sigma, mass, age_s, seed01, flags
const MAX_PUFFS: int = 96
const SUBSTEP_MS: int = 50
const FLAG_INDOOR: int = 1

const EXTINCTION: float = 1.0  # multiplies the integrated density to give optical depth
const INDOOR_CEILING_M: float = 6.0  # a puff with a blocked probe this far straight up is indoor
const BACKOFF_M: float = 0.1  # a blocked puff stops this far short of the surface
const TAU_DRAG_S: float = 0.25  # time constant of the jet velocity decay (and of wind pickup)
const BUOYANCY_MPS: float = 0.35  # initial rise speed of hot smoke
const BUOYANCY_S: float = 4.0  # the rise falls linearly to zero over this age
const DIFFUSION_OUT: float = 0.08  # D in sigma^2 += 2 D dt, outdoors, m^2/s
const DIFFUSION_IN: float = 0.03  # the same indoors, still air
const SIGMA_MAX_OUT: float = 3.0  # largest sigma outdoors, metres
const SIGMA_MAX_IN: float = 1.8  # largest sigma indoors, metres
const HALF_LIFE_OUT_S: float = 12.0  # mass dilution half-life outdoors
const HALF_LIFE_IN_S: float = 40.0  # mass dilution half-life indoors
const REMOVE_DEPTH: float = 0.02  # a puff is dropped when its centre optical depth is below this
const MERGE_AGE_S: float = 1.0  # puffs younger than this are never merged
const MERGE_DIST_FRAC: float = 0.5  # merge when centres are closer than this times the smaller sigma
const MERGE_SIGMA_RATIO: float = 1.3  # and the larger sigma is under this times the smaller
const MERGE_EVERY_SUBSTEPS: int = 4  # the routine merge pass runs on every Nth substep
const GAP_SIDE_MPS: float = 0.8  # sideways speed of a revolver's cylinder-gap puff
const GAP_UP_MPS: float = 0.3  # upward speed of that puff
const APPLIED_AGE_S: float = 2.0  # age given to a puff received in a keyframe
const CULL_SIGMAS: float = 6.0  # a line farther than this many sigma from a centre adds nothing
const MAX_HANDOVER_S: float = 4.0  # the longest a silent jet may be held
const MAX_HANDOVER_PUFFS: int = 8  # the most puffs a held silent jet may be handed over into
const HANDOVER_FIELDS: int = 5  # floats per supplied puff: x, y, z, sigma, mass

const KEYFRAME_VERSION: int = 1
const KEYFRAME_HEADER_BYTES: int = 4
const KEYFRAME_PUFF_BYTES: int = 10
const KEYFRAME_UNITS_PER_M: float = 32.0
const KEYFRAME_MASS_UNITS: float = 256.0

const DT: float = SUBSTEP_MS / 1000.0
const SQRT2: float = 1.4142135623730951

const _X: int = 0
const _Y: int = 1
const _Z: int = 2
const _VX: int = 3
const _VY: int = 4
const _VZ: int = 5
const _SIG: int = 6
const _MASS: int = 7
const _AGE: int = 8
const _SEED: int = 9  # 0..127
const _FLAGS: int = 10
const _ID: int = 11  # the hand-over id that made the puff, or 0; never sent, never drawn
const _W: int = 12

var jet_mode: bool = false
## Jet-mode multipliers of every profile's `jet_s1_m` and `jet_alpha`; 1.0 is the profile as it stands.
var jet_reach_scale: float = 1.0
var jet_spread_scale: float = 1.0
## With `jet_mode`: the live jets stay out of the state (the design document, Silent jets).
var jet_silent: bool = false

var _match_seed: int = 0
var _wind: Vector3 = Vector3.ZERO
var _probe: Callable = Callable()
var _has_probe: bool = false
var _d: PackedFloat64Array = PackedFloat64Array()
var _n: int = 0
var _accum_ms: int = 0
var _elapsed_ms: int = 0
var _spawn_counter: int = 0
var _shot_counter: int = 0
var _substep_counter: int = 0
var _k_drag: float = 0.0
var _k_decay_out: float = 0.0
var _k_decay_in: float = 0.0
# Live jets, Jet.REC floats each, oldest first. Their clock is their own: a keyframe moves
# _elapsed_ms but must not move a jet's age.
var _j: PackedFloat64Array = PackedFloat64Array()
var _jn: int = 0
# Parallel to _j: own hand-over age in seconds (0.0 = SmokeJet.GRADUATE_S), supplied puffs
# (empty = the closed form's two) and hand-over id (0 = none).
var _j_hold: PackedFloat64Array = PackedFloat64Array()
var _j_puffs: Array[PackedFloat32Array] = []
var _j_ids: PackedInt32Array = PackedInt32Array()
var _handover_counter: int = 0
var _jet_clock_ms: int = 0
var _forced_merges: int = 0
var _last_jet_seed: int = -1
# The beads of the live jets at the substep state (Jet.B_W floats each), valid until the next change.
var _beads: PackedFloat64Array = PackedFloat64Array()
var _beads_valid: bool = false


func _init() -> void:
	_d.resize((MAX_PUFFS + 2) * _W)
	_j.resize((MAX_PUFFS / Jet.bead_count() + 2) * Jet.REC)
	_beads.resize(MAX_PUFFS * Jet.B_W)
	_k_drag = exp(-DT / TAU_DRAG_S)
	_k_decay_out = pow(0.5, DT / HALF_LIFE_OUT_S)
	_k_decay_in = pow(0.5, DT / HALF_LIFE_IN_S)


## Starts a fresh field. `probe(from, to)` returns the free fraction 0..1 of the segment
## (1.0 = nothing hit); an invalid Callable means open air.
func configure(match_seed: int, wind: Vector3, probe: Callable) -> void:
	_match_seed = match_seed
	_wind = wind
	_probe = probe
	_has_probe = probe.is_valid()
	_spawn_counter = 0
	_shot_counter = 0
	_substep_counter = 0
	_handover_counter = 0
	clear()


## Removes every puff and the partial substep. The seed and shot counters keep counting.
func clear() -> void:
	_n = 0
	_accum_ms = 0
	_elapsed_ms = 0
	_jn = 0
	_jet_clock_ms = 0
	_last_jet_seed = -1
	_beads_valid = false


## The puffs of the array plus the live beads of the jets (a silent field counts the array alone).
func puff_count() -> int:
	return _n + _counted_jets() * Jet.bead_count()


func _counted_jets() -> int:
	return 0 if jet_silent else _jn


func total_mass() -> float:
	var total: float = 0.0
	for i: int in _n:
		total += _d[i * _W + _MASS]
	if _counted_jets() > 0:
		_refresh_beads()
		for i: int in _jn * Jet.bead_count():
			total += _beads[i * Jet.B_W + Jet.B_MASS]
	return total


## Jets not yet handed over to the array, a silent field's included.
func live_jets() -> int:
	return _jn


## The jets' clock: whole substeps run plus the pending part of one. A jet fired now is born at this value,
## so a replay told it draws the same age as `puffs_at(pending_ms())`.
func jet_now_ms() -> float:
	return float(_jet_clock_ms + _accum_ms)


## The birth, on the `jet_now_ms` clock, of the oldest live jet; INF with none.
func oldest_jet_birth_ms() -> float:
	return _j[Jet.R_BIRTH] if _jn > 0 else INF


## The birth, on the `jet_now_ms` clock, of live jet `k` (0 is the oldest); INF when there is no such jet.
func live_jet_birth_ms(k: int) -> float:
	return _j[k * Jet.REC + Jet.R_BIRTH] if k >= 0 and k < _jn else INF


## The seed (0..127) of the jet the last emit_shot made; -1 before any (and after `clear`).
func last_jet_seed() -> int:
	return _last_jet_seed


## Puffs of the array alone (what a keyframe carries).
func array_puff_count() -> int:
	return _n


## How many times the field was full and folded its closest pair of array puffs into one.
func forced_merge_count() -> int:
	return _forced_merges


## Milliseconds the field has been given since its last whole substep.
func pending_ms() -> int:
	return _accum_ms


## STRIDE floats per puff: x, y, z, sigma, mass, age_s, seed01, flags.
func puffs() -> PackedFloat32Array:
	return puffs_at(0)


## `puffs()` with only the live beads taken `ahead_ms` into the future, so a frame between two
## substeps draws a jet's fast first moments where they will be. Array puffs first, then the beads.
func puffs_at(ahead_ms: int) -> PackedFloat32Array:
	var beads: int = _counted_jets() * Jet.bead_count()
	var out := PackedFloat32Array()
	out.resize((_n + beads) * STRIDE)
	_fill_array_puffs(out)
	if beads > 0:
		_fill_beads(out, _n * STRIDE, ahead_ms)
	return out


func _fill_array_puffs(out: PackedFloat32Array) -> void:
	for i: int in _n:
		var b: int = i * _W
		var o: int = i * STRIDE
		out[o] = _d[b + _X]
		out[o + 1] = _d[b + _Y]
		out[o + 2] = _d[b + _Z]
		out[o + 3] = _d[b + _SIG]
		out[o + 4] = _d[b + _MASS]
		out[o + 5] = _d[b + _AGE]
		out[o + 6] = (_d[b + _SEED] + 0.5) / 128.0
		out[o + 7] = _d[b + _FLAGS]


func _fill_beads(out: PackedFloat32Array, at: int, ahead_ms: int) -> void:
	var count: int = Jet.bead_count()
	var scratch: PackedFloat64Array = _beads
	if ahead_ms != 0:
		scratch = PackedFloat64Array()
		scratch.resize(_jn * count * Jet.B_W)
		_evaluate_beads(ahead_ms, scratch)
	else:
		_refresh_beads()
	for k: int in _jn:
		var base: int = k * Jet.REC
		var age: float = _jet_age(base, ahead_ms)
		var seed7: int = int(_j[base + Jet.R_SEED])
		var flags: float = float(FLAG_INDOOR) if _j[base + Jet.R_INDOOR] > 0.5 else 0.0
		for i: int in count:
			var s: int = (k * count + i) * Jet.B_W
			var o: int = at + (k * count + i) * STRIDE
			out[o] = scratch[s + Jet.B_X]
			out[o + 1] = scratch[s + Jet.B_Y]
			out[o + 2] = scratch[s + Jet.B_Z]
			out[o + 3] = scratch[s + Jet.B_SIG]
			out[o + 4] = scratch[s + Jet.B_MASS]
			out[o + 5] = age
			out[o + 6] = (float(Jet.bead_seed(seed7, i)) + 0.5) / 128.0
			out[o + 7] = flags


## Clamped at zero: a shot fired part way through a substep is born after the substep state.
func _jet_age(base: int, ahead_ms: int = 0) -> float:
	return maxf(0.0, (float(_jet_clock_ms) - _j[base + Jet.R_BIRTH] + float(ahead_ms)) / 1000.0)


## The mass a jet holds at `age` seconds, as a share of what it had.
func _jet_decay(age: float, indoor: bool) -> float:
	return pow(0.5, age / (HALF_LIFE_IN_S if indoor else HALF_LIFE_OUT_S))


func _evaluate_beads(ahead_ms: int, out: PackedFloat64Array) -> void:
	var count: int = Jet.bead_count()
	for k: int in _jn:
		var base: int = k * Jet.REC
		var age: float = _jet_age(base, ahead_ms)
		var indoor: bool = _j[base + Jet.R_INDOOR] > 0.5
		Jet.evaluate(_j, base, age, _wind, _jet_decay(age, indoor), TAU_DRAG_S, BUOYANCY_MPS, BUOYANCY_S, out, k * count * Jet.B_W)


func _refresh_beads() -> void:
	if _beads_valid:
		return
	_evaluate_beads(0, _beads)
	_beads_valid = true


## Abramowitz and Stegun 7.1.26. The smoke shaders carry a GLSL copy of exactly this formula.
static func erf_approx(x: float) -> float:
	var ax: float = absf(x)
	var t: float = 1.0 / (1.0 + 0.3275911 * ax)
	var poly: float = ((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592
	var y: float = 1.0 - poly * t * exp(-ax * ax)
	return y if x >= 0.0 else -y


## The integral of one puff's density along a -> b (no EXTINCTION factor).
static func segment_optical_depth(center: Vector3, sigma: float, mass: float, a: Vector3, b: Vector3) -> float:
	var ab: Vector3 = b - a
	var length: float = ab.length()
	if length < 1.0e-9 or sigma <= 0.0:
		return 0.0
	return _segment_tau(center, sigma, mass, a, ab / length, length)


static func _segment_tau(c: Vector3, sigma: float, mass: float, a: Vector3, u: Vector3, length: float) -> float:
	var ac: Vector3 = c - a
	var tc: float = ac.dot(u)  # where the closest point sits along the segment's line
	var d2: float = maxf(0.0, ac.length_squared() - tc * tc)
	var s2: float = sigma * sigma
	if d2 > CULL_SIGMAS * CULL_SIGMAS * s2:
		return 0.0
	var inv: float = 1.0 / (sigma * SQRT2)
	var span: float = 0.5 * (erf_approx((length - tc) * inv) - erf_approx(-tc * inv))
	return mass / (TAU * s2) * exp(-d2 / (2.0 * s2)) * span


## EXTINCTION times the summed integral of every puff's density along a -> b.
func optical_depth(a: Vector3, b: Vector3) -> float:
	var ab: Vector3 = b - a
	var length: float = ab.length()
	if length < 1.0e-9:
		return 0.0
	var u: Vector3 = ab / length
	var total: float = 0.0
	for i: int in _n:
		var o: int = i * _W
		total += _segment_tau(Vector3(_d[o + _X], _d[o + _Y], _d[o + _Z]), _d[o + _SIG], _d[o + _MASS], a, u, length)
	if _counted_jets() > 0:
		_refresh_beads()
		for i: int in _jn * Jet.bead_count():
			var o: int = i * Jet.B_W
			total += _segment_tau(Vector3(_beads[o], _beads[o + 1], _beads[o + 2]), _beads[o + Jet.B_SIG], _beads[o + Jet.B_MASS], a, u, length)
	return total * EXTINCTION


func transmittance(a: Vector3, b: Vector3) -> float:
	return exp(-optical_depth(a, b))


## Adds the smoke of one shot of `barrels` barrels; returns the puffs added, 0 for a weapon with no smoke.
## `gap_puff` false leaves out a revolver's cylinder-gap puff, for a viewer whose simulation holds it already.
func emit_shot(weapon_id: String, origin: Vector3, direction: Vector3, barrels: int = 1, gap_puff: bool = true) -> int:
	var prof: Dictionary = Profiles.profile(weapon_id)
	if prof.is_empty() or barrels < 1 or direction.length_squared() < 1.0e-12:
		return 0
	var dir: Vector3 = direction.normalized()
	if jet_mode:
		return _emit_jet(prof, origin, dir, barrels, gap_puff)
	var mass: float = float(prof["mass"]) * float(barrels)
	var gap: float = float(prof["gap_fraction"]) if gap_puff else 0.0
	var jets: int = int(prof["jet_puffs"])
	var length: float = float(prof["jet_length_m"])
	var sigma: float = float(prof["jet_sigma_m"])
	var speed: float = float(prof["jet_speed_mps"])
	var each: float = mass * (1.0 - gap) / float(jets)
	var added: int = 0
	for i: int in jets:
		var target: Vector3 = origin + dir * (length * float(i + 1) / float(jets))
		_spawn(origin, target, dir * speed, sigma, each)
		added += 1
	if gap > 0.0:
		var right: Vector3 = dir.cross(Vector3.UP)
		right = Vector3.RIGHT if right.length_squared() < 1.0e-6 else right.normalized()
		var side: float = 1.0 if (_shot_counter & 1) == 0 else -1.0
		_spawn(origin, origin, right * (side * GAP_SIDE_MPS) + Vector3(0.0, GAP_UP_MPS, 0.0), sigma, mass * gap)
		added += 1
	_shot_counter += 1
	return added


## A jet record in place of the classic puffs; the cylinder-gap puff is still an array puff.
func _emit_jet(prof: Dictionary, origin: Vector3, dir: Vector3, barrels: int, gap_puff: bool = true) -> int:
	var mass: float = float(prof["mass"]) * float(barrels)
	var gap: float = float(prof["gap_fraction"]) if gap_puff else 0.0
	var tuned: Dictionary = tuned_jet_profile(prof, jet_reach_scale, jet_spread_scale)
	var beads: int = Jet.bead_count()
	var added: int = beads + (1 if gap > 0.0 else 0)
	if not jet_silent:
		_make_room(added)
	var around: PackedFloat64Array = jet_surroundings(_probe if _has_probe else Callable(), origin, dir, float(tuned["jet_s1_m"]), barrels)
	var seed7: int = _hash7(_match_seed, _spawn_counter)
	_spawn_counter += 1
	# jet_beads_mass(prof, barrels), or the whole mass when there is no gap puff
	var record: PackedFloat64Array = Jet.make_record(origin, dir, tuned, mass * (1.0 - gap), barrels, around[0], around[1] > 0.5,
		float(_jet_clock_ms + _accum_ms), seed7)
	if (_jn + 1) * Jet.REC > _j.size():
		_j.resize(_j.size() * 2)  # only a silent field outgrows it: its jets are not under the cap
	var base: int = _jn * Jet.REC
	for k: int in Jet.REC:
		_j[base + k] = record[k]
	if _j_hold.size() <= _jn:
		_j_hold.resize(_jn + 1)
		_j_puffs.resize(_jn + 1)
		_j_ids.resize(_jn + 1)
	_j_hold[_jn] = 0.0
	_j_puffs[_jn] = PackedFloat32Array()
	_j_ids[_jn] = 0
	_jn += 1
	_last_jet_seed = seed7
	_beads_valid = false
	if gap > 0.0:
		var right: Vector3 = dir.cross(Vector3.UP)
		right = Vector3.RIGHT if right.length_squared() < 1.0e-6 else right.normalized()
		var side: float = 1.0 if (_shot_counter & 1) == 0 else -1.0
		_spawn(origin, origin, right * (side * GAP_SIDE_MPS) + Vector3(0.0, GAP_UP_MPS, 0.0), float(prof["jet_sigma_m"]), mass * gap)
	_shot_counter += 1
	return added


## Prototype. Hands the newest live jet of a silent jet-mode field over at age `graduate_s` into `puffs`
## (x, y, z, sigma, mass each: positions at that age, mass already diluted), or into the closed form's two
## when empty. False, changing nothing, for any argument the checks below refuse.
func set_last_jet_handover(graduate_s: float, puffs: PackedFloat32Array = PackedFloat32Array()) -> bool:
	if not (jet_mode and jet_silent) or _jn < 1:
		return false
	if not is_finite(graduate_s) or graduate_s < Jet.GRADUATE_S or graduate_s > MAX_HANDOVER_S:
		return false
	if puffs.size() % HANDOVER_FIELDS != 0 or puffs.size() / HANDOVER_FIELDS > MAX_HANDOVER_PUFFS:
		return false
	for i: int in puffs.size():
		if not is_finite(puffs[i]):
			return false
	for i: int in puffs.size() / HANDOVER_FIELDS:
		if puffs[i * HANDOVER_FIELDS + 3] <= 0.0 or puffs[i * HANDOVER_FIELDS + 4] < 0.0:
			return false
	_j_hold[_jn - 1] = graduate_s
	_j_puffs[_jn - 1] = puffs.duplicate()
	_handover_counter += 1
	_j_ids[_jn - 1] = _handover_counter
	return true


## The id the last accepted `set_last_jet_handover` gave its jet (1, 2, 3 ... since `configure`; 0 before any).
## Every puff that jet becomes carries it; a merged puff takes the heavier one's.
func last_handover_id() -> int:
	return _handover_counter


## In the order of `puffs()`; 0 for a puff no hand-over made.
func array_puff_ids() -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(_n)
	for i: int in _n:
		out[i] = int(_d[i * _W + _ID])
	return out


## A keyframe carries no ids, so a viewer owning both fields copies the server's onto the client's here.
## False, changing nothing, unless there is exactly one id per puff.
func set_array_ids(ids: PackedInt32Array) -> bool:
	if ids.size() != _n:
		return false
	for i: int in _n:
		_d[i * _W + _ID] = float(ids[i])
	return true


func _handover_age(k: int) -> float:
	var own: float = _j_hold[k]
	return own if own > 0.0 else Jet.GRADUATE_S


## The profile of a jet with the lab's two tuning scales applied (the profile itself when both are 1).
static func tuned_jet_profile(prof: Dictionary, reach_scale: float, spread_scale: float) -> Dictionary:
	if reach_scale == 1.0 and spread_scale == 1.0:
		return prof
	var tuned: Dictionary = prof.duplicate()
	tuned["jet_s1_m"] = float(prof["jet_s1_m"]) * reach_scale
	tuned["jet_alpha"] = float(prof["jet_alpha"]) * spread_scale
	return tuned


## The mass the beads of a shot of `barrels` barrels of this profile carry (the rest is the cylinder-gap puff).
static func jet_beads_mass(prof: Dictionary, barrels: int) -> float:
	return float(prof["mass"]) * float(barrels) * (1.0 - float(prof["gap_fraction"]))


## [free distance along the bore (SmokeJet.OPEN when nothing is hit), 1.0 when indoor], probed at the muzzle.
## `s1` is the tuned `jet_s1_m`. Static so a viewer replaying the jet asks the world exactly what the field asked.
static func jet_surroundings(probe: Callable, origin: Vector3, dir: Vector3, s1: float, barrels: int) -> PackedFloat64Array:
	var probed: float = Jet.max_reach(s1, barrels) + BACKOFF_M
	var frac: float = _free_by(probe, origin, origin + dir * probed)
	var free: float = Jet.OPEN
	if frac < 1.0:
		free = maxf(0.0, frac * probed - BACKOFF_M)
	var indoor: bool = _free_by(probe, origin, origin + Vector3(0.0, INDOOR_CEILING_M, 0.0)) < 1.0
	return PackedFloat64Array([free, 1.0 if indoor else 0.0])


static func _free_by(probe: Callable, a: Vector3, b: Vector3) -> float:
	if not probe.is_valid():
		return 1.0
	return clampf(float(probe.call(a, b)), 0.0, 1.0)


## Makes room under MAX_PUFFS, live beads counted: merges the closest array puffs, and with nothing left
## to merge hands the oldest jet over early.
func _make_room(needed: int) -> void:
	while _n + _counted_jets() * Jet.bead_count() + needed > MAX_PUFFS:
		if _n >= 2:
			_merge_closest_pair()
		elif _jn > 0:
			_graduate_jet(0)
		else:
			return


## After a keyframe: hands the oldest jets over early, and merges array puffs where the array alone is full.
func _trim_to_cap() -> void:
	while _n + _counted_jets() * Jet.bead_count() > MAX_PUFFS:
		if _jn > 0 and _n <= MAX_PUFFS:
			_graduate_jet(0)
		elif _n >= 2:
			_merge_closest_pair()
		else:
			return


## Replaces jet `k` by its (at most two) array puffs at its present age and removes it, keeping the
## order of the others. The puffs are probed from the muzzle as a classic puff is at its spawn.
func _graduate_jet(k: int) -> void:
	var base: int = k * Jet.REC
	var age: float = _jet_age(base)
	var indoor: bool = _j[base + Jet.R_INDOOR] > 0.5
	var flags: int = FLAG_INDOOR if indoor else 0
	var seed7: int = int(_j[base + Jet.R_SEED])
	var origin := Vector3(_j[base + Jet.R_OX], _j[base + Jet.R_OY], _j[base + Jet.R_OZ])
	var supplied: PackedFloat32Array = _j_puffs[k]
	if not supplied.is_empty():
		var pickup: Vector3 = Jet.drift_velocity(age, _wind, indoor, TAU_DRAG_S)
		for i: int in supplied.size() / HANDOVER_FIELDS:
			var s: int = i * HANDOVER_FIELDS
			_append(Vector3(supplied[s], supplied[s + 1], supplied[s + 2]), pickup, supplied[s + 3], supplied[s + 4], age, Jet.bead_seed(seed7, i), flags, _j_ids[k])
			if _n > MAX_PUFFS:
				_merge_closest_pair()  # as a spawn does: the array holds MAX_PUFFS + 2 records, never more
	else:
		var made: PackedFloat64Array = Jet.hand_over(_j, base, age, _wind, _jet_decay(age, indoor), TAU_DRAG_S, BUOYANCY_MPS, BUOYANCY_S)
		for which: int in 2:
			var o: int = which * 8
			var pos := Vector3(made[o], made[o + 1], made[o + 2])
			var vel := Vector3(made[o + 3], made[o + 4], made[o + 5])
			var reach: Vector3 = pos - origin
			if reach.length_squared() > 1.0e-12 and _has_probe:
				var length: float = reach.length()
				var along: Vector3 = reach / length
				var frac: float = _free(origin, origin + along * (length + BACKOFF_M))
				if frac < 1.0:
					pos = origin + along * minf(length, maxf(0.0, frac * (length + BACKOFF_M) - BACKOFF_M))
					vel = Vector3.ZERO
			var bead_seed: int = Jet.bead_seed(seed7, 2 if which == 0 else Jet.bead_count() - 1)
			_append(pos, vel, made[o + 6], made[o + 7], age, bead_seed, flags, _j_ids[k])
	if jet_silent:
		# No room was kept for this hand-over (the jets were not counted): fold the closest puffs, as a spawn does.
		while _n > MAX_PUFFS:
			_merge_closest_pair()
	for i: int in range(k + 1, _jn):
		for f: int in Jet.REC:
			_j[(i - 1) * Jet.REC + f] = _j[i * Jet.REC + f]
		_j_hold[i - 1] = _j_hold[i]
		_j_puffs[i - 1] = _j_puffs[i]
		_j_ids[i - 1] = _j_ids[i]
	_jn -= 1
	_beads_valid = false


func _spawn(origin: Vector3, target: Vector3, velocity: Vector3, sigma: float, mass: float) -> void:
	var pos: Vector3 = target
	var reach: Vector3 = target - origin
	if reach.length_squared() > 1.0e-12:
		# Probe a little past the target so a puff never starts closer than BACKOFF_M to a surface
		# lying along the bore, as in _substep.
		var length: float = reach.length()
		var dir: Vector3 = reach / length
		var probed: float = length + BACKOFF_M
		var frac: float = _free(origin, origin + dir * probed)
		if frac < 1.0:
			pos = origin + dir * minf(length, maxf(0.0, frac * probed - BACKOFF_M))
	var flags: int = 0
	if _free(pos, pos + Vector3(0.0, INDOOR_CEILING_M, 0.0)) < 1.0:
		flags = FLAG_INDOOR
	var seed7: int = _hash7(_match_seed, _spawn_counter)
	_spawn_counter += 1
	_append(pos, velocity, sigma, mass, 0.0, seed7, flags)
	if _n > MAX_PUFFS:
		_merge_closest_pair()


func _append(pos: Vector3, vel: Vector3, sigma: float, mass: float, age: float, seed7: int, flags: int, id: int = 0) -> void:
	var b: int = _n * _W
	_d[b + _X] = pos.x
	_d[b + _Y] = pos.y
	_d[b + _Z] = pos.z
	_d[b + _VX] = vel.x
	_d[b + _VY] = vel.y
	_d[b + _VZ] = vel.z
	_d[b + _SIG] = sigma
	_d[b + _MASS] = mass
	_d[b + _AGE] = age
	_d[b + _SEED] = float(seed7)
	_d[b + _FLAGS] = float(flags)
	_d[b + _ID] = float(id)
	_n += 1


## A private integer hash of (match seed, counter) down to 7 bits. Wraps on overflow.
static func _hash7(match_seed: int, counter: int) -> int:
	var x: int = match_seed * 0x2545F4914F6CDD1D + counter * 0x1B873593 + 0x5851F42D4C957F2D
	x ^= (x >> 29) & 0x7FFFFFFFF
	x *= 0x5851F42D4C957F2D
	x ^= (x >> 31) & 0x7FFFFFFFF
	x *= 0x2545F4914F6CDD1D
	return (x >> 40) & 0x7F


func _free(a: Vector3, b: Vector3) -> float:
	if not _has_probe:
		return 1.0
	return clampf(float(_probe.call(a, b)), 0.0, 1.0)


## Time is consumed in whole SUBSTEP_MS substeps, so slicing the same total differently gives the same result.
func step(delta_ms: int) -> void:
	if delta_ms <= 0:
		return
	_accum_ms += delta_ms
	while _accum_ms >= SUBSTEP_MS:
		_accum_ms -= SUBSTEP_MS
		_substep()


func _substep() -> void:
	_elapsed_ms += SUBSTEP_MS
	_jet_clock_ms += SUBSTEP_MS
	_beads_valid = false
	_substep_counter += 1
	var write: int = 0
	for i: int in _n:
		var b: int = i * _W
		var indoor: bool = (int(_d[b + _FLAGS]) & FLAG_INDOOR) != 0
		var age: float = _d[b + _AGE] + DT
		var target: Vector3 = Vector3.ZERO if indoor else _wind
		var vel: Vector3 = Vector3(_d[b + _VX], _d[b + _VY], _d[b + _VZ])
		vel = target + (vel - target) * _k_drag
		var rise: float = BUOYANCY_MPS * maxf(0.0, 1.0 - age / BUOYANCY_S)
		var disp: Vector3 = (vel + Vector3(0.0, rise, 0.0)) * DT
		var pos: Vector3 = Vector3(_d[b + _X], _d[b + _Y], _d[b + _Z])
		var disp2: float = disp.length_squared()
		if disp2 > 1.0e-10:
			var travel: float = sqrt(disp2)
			var dir: Vector3 = disp / travel
			var reach: float = travel + BACKOFF_M
			var frac: float = _free(pos, pos + dir * reach)
			if frac < 1.0:
				pos += dir * minf(travel, maxf(0.0, frac * reach - BACKOFF_M))
				vel = Vector3.ZERO
			else:
				pos += disp
		var sigma: float = _d[b + _SIG]
		var sigma_cap: float = SIGMA_MAX_IN if indoor else SIGMA_MAX_OUT
		sigma = minf(sqrt(sigma * sigma + 2.0 * (DIFFUSION_IN if indoor else DIFFUSION_OUT) * DT), sigma_cap)
		var mass: float = _d[b + _MASS] * (_k_decay_in if indoor else _k_decay_out)
		if mass / (TAU * sigma * sigma) * EXTINCTION < REMOVE_DEPTH:
			continue
		var w: int = write * _W
		_d[w + _X] = pos.x
		_d[w + _Y] = pos.y
		_d[w + _Z] = pos.z
		_d[w + _VX] = vel.x
		_d[w + _VY] = vel.y
		_d[w + _VZ] = vel.z
		_d[w + _SIG] = sigma
		_d[w + _MASS] = mass
		_d[w + _AGE] = age
		_d[w + _SEED] = _d[b + _SEED]
		_d[w + _FLAGS] = _d[b + _FLAGS]
		_d[w + _ID] = _d[b + _ID]
		write += 1
	_n = write
	# Every record is checked against its own age (a held record does not keep a younger default one waiting).
	var jet: int = 0
	while jet < _jn:
		if _jet_age(jet * Jet.REC) >= _handover_age(jet):
			_graduate_jet(jet)
		else:
			jet += 1
	if _substep_counter % MERGE_EVERY_SUBSTEPS == 0:
		_merge_pass()


## Routine merging of old, similar, overlapping puffs.
func _merge_pass() -> void:
	if _n < 2:
		return
	var dead := PackedByteArray()
	dead.resize(_n)
	var any: bool = false
	for i: int in range(_n - 1):
		if dead[i] != 0:
			continue
		var bi: int = i * _W
		if _d[bi + _AGE] < MERGE_AGE_S:
			continue
		for j: int in range(i + 1, _n):
			var bj: int = j * _W
			# Cheap rejection first: the merge distance never exceeds MERGE_DIST_FRAC * sigma_i.
			var dx: float = _d[bi + _X] - _d[bj + _X]
			if absf(dx) >= MERGE_DIST_FRAC * _d[bi + _SIG]:
				continue
			if dead[j] != 0 or _d[bj + _AGE] < MERGE_AGE_S:
				continue
			var si: float = _d[bi + _SIG]
			var sj: float = _d[bj + _SIG]
			var lo: float = minf(si, sj)
			if maxf(si, sj) >= lo * MERGE_SIGMA_RATIO:
				continue
			var dy: float = _d[bi + _Y] - _d[bj + _Y]
			var dz: float = _d[bi + _Z] - _d[bj + _Z]
			var limit: float = MERGE_DIST_FRAC * lo
			if dx * dx + dy * dy + dz * dz >= limit * limit:
				continue
			_merge_into(i, j)
			dead[j] = 1
			any = true
	if not any:
		return
	var write: int = 0
	for i: int in _n:
		if dead[i] != 0:
			continue
		if write != i:
			_copy_slot(i, write)
		write += 1
	_n = write


## Folds the closest pair of puffs into one, whatever their sizes. Used when the field is full.
func _merge_closest_pair() -> void:
	_forced_merges += 1
	var best_i: int = 0
	var best_j: int = 1
	var best: float = INF
	for i: int in range(_n - 1):
		var bi: int = i * _W
		var xi: float = _d[bi + _X]
		var yi: float = _d[bi + _Y]
		var zi: float = _d[bi + _Z]
		for j: int in range(i + 1, _n):
			var bj: int = j * _W
			var dx: float = xi - _d[bj + _X]
			var dd: float = dx * dx
			if dd >= best:
				continue
			var dy: float = yi - _d[bj + _Y]
			dd += dy * dy
			if dd >= best:
				continue
			var dz: float = zi - _d[bj + _Z]
			dd += dz * dz
			if dd < best:
				best = dd
				best_i = i
				best_j = j
	_merge_into(best_i, best_j)
	for k: int in range(best_j + 1, _n):
		_copy_slot(k, k - 1)
	_n -= 1


## Merges puff j into puff i; the caller removes j. Mass is summed, the centre and the
## velocity are mass-weighted, sigma^2 is mass-weighted plus the spread of the two centres
## (a mixture's variance), the age is the larger, and the seed and flags follow the heavier.
func _merge_into(i: int, j: int) -> void:
	var bi: int = i * _W
	var bj: int = j * _W
	var mi: float = _d[bi + _MASS]
	var mj: float = _d[bj + _MASS]
	var total: float = mi + mj
	var wi: float = 0.5 if total <= 0.0 else mi / total
	var wj: float = 1.0 - wi
	var dx: float = _d[bi + _X] - _d[bj + _X]
	var dy: float = _d[bi + _Y] - _d[bj + _Y]
	var dz: float = _d[bi + _Z] - _d[bj + _Z]
	var si: float = _d[bi + _SIG]
	var sj: float = _d[bj + _SIG]
	var var_new: float = wi * si * si + wj * sj * sj + wi * wj * (dx * dx + dy * dy + dz * dz) / 3.0
	if mj > mi:
		_d[bi + _SEED] = _d[bj + _SEED]
		_d[bi + _FLAGS] = _d[bj + _FLAGS]
		_d[bi + _ID] = _d[bj + _ID]
	for k: int in [_X, _Y, _Z, _VX, _VY, _VZ]:
		_d[bi + k] = wi * _d[bi + k] + wj * _d[bj + k]
	_d[bi + _SIG] = sqrt(var_new)
	_d[bi + _MASS] = total
	_d[bi + _AGE] = maxf(_d[bi + _AGE], _d[bj + _AGE])


func _copy_slot(from_slot: int, to_slot: int) -> void:
	var f: int = from_slot * _W
	var t: int = to_slot * _W
	for k: int in _W:
		_d[t + k] = _d[f + k]


func encode_keyframe() -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(KEYFRAME_HEADER_BYTES + _n * KEYFRAME_PUFF_BYTES)
	out.encode_u8(0, KEYFRAME_VERSION)
	out.encode_u8(1, _n)
	out.encode_u16(2, (_elapsed_ms / 100) & 0xFFFF)
	for i: int in _n:
		var b: int = i * _W
		var o: int = KEYFRAME_HEADER_BYTES + i * KEYFRAME_PUFF_BYTES
		out.encode_s16(o, clampi(roundi(_d[b + _X] * KEYFRAME_UNITS_PER_M), -32768, 32767))
		out.encode_s16(o + 2, clampi(roundi(_d[b + _Y] * KEYFRAME_UNITS_PER_M), -32768, 32767))
		out.encode_s16(o + 4, clampi(roundi(_d[b + _Z] * KEYFRAME_UNITS_PER_M), -32768, 32767))
		out.encode_u8(o + 6, clampi(roundi(_d[b + _SIG] * KEYFRAME_UNITS_PER_M), 0, 255))
		out.encode_u16(o + 7, clampi(roundi(_d[b + _MASS] * KEYFRAME_MASS_UNITS), 0, 65535))
		var indoor_bit: int = 0x80 if (int(_d[b + _FLAGS]) & FLAG_INDOOR) != 0 else 0
		out.encode_u8(o + 9, (int(_d[b + _SEED]) & 0x7F) | indoor_bit)
	return out


## Replaces every puff with the keyframe's. Returns false, leaving the field unchanged, for
## a keyframe that is too short, of another version, or whose size does not match its count.
func apply_keyframe(bytes: PackedByteArray) -> bool:
	if bytes.size() < KEYFRAME_HEADER_BYTES:
		return false
	if bytes.decode_u8(0) != KEYFRAME_VERSION:
		return false
	var count: int = bytes.decode_u8(1)
	if count > MAX_PUFFS or bytes.size() != KEYFRAME_HEADER_BYTES + count * KEYFRAME_PUFF_BYTES:
		return false
	_n = 0
	_elapsed_ms = bytes.decode_u16(2) * 100
	for i: int in count:
		var o: int = KEYFRAME_HEADER_BYTES + i * KEYFRAME_PUFF_BYTES
		var pos := Vector3(bytes.decode_s16(o), bytes.decode_s16(o + 2), bytes.decode_s16(o + 4)) / KEYFRAME_UNITS_PER_M
		var sigma: float = float(maxi(1, bytes.decode_u8(o + 6))) / KEYFRAME_UNITS_PER_M
		var mass: float = float(bytes.decode_u16(o + 7)) / KEYFRAME_MASS_UNITS
		var packed: int = bytes.decode_u8(o + 9)
		var flags: int = FLAG_INDOOR if (packed & 0x80) != 0 else 0
		var vel: Vector3 = Vector3.ZERO if flags != 0 else _wind
		_append(pos, vel, sigma, mass, APPLIED_AGE_S, packed & 0x7F, flags)
	if _jn > 0:
		_trim_to_cap()
	return true
