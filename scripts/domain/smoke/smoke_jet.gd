extends RefCounted
## The jet emission model of the smoke field: a shot as a few beads whose place, width and mass are
## closed-form functions of age, folded into ordinary puffs at GRADUATE_S. Coefficients are estimates.

const T0_S: float = 0.002  # virtual-origin time of the front law: the barrel's blow-down (1-5 ms)
const BLOWDOWN_S: float = 0.005  # time the first rush takes to settle into the t^(1/4) law
const GRADUATE_S: float = 1.0  # age at which the beads become ordinary puffs (a multiple of the substep)
const COLLAPSE_START_S: float = 0.5  # age at which the trail starts to draw together
## Axial place of each bead as a share of s(t): the wisp, five trail beads, the head. Found by a search
## against three criteria a test checks (the design document, Beads).
const FRACTIONS: Array[float] = [0.0, 0.12, 0.30, 0.50, 0.56, 0.76, 1.0]
const WISP_SHARE: float = 0.02  # the muzzle wisp's share of the jet's mass
const SEED_STEP: int = 37  # bead i's seed is the jet's seed plus i times this, modulo 128

const TABLE_SAMPLES: int = 65  # samples on the age grid: what 1 cm needs for a 13 m front
## GRADUATE_S plus one 50 ms substep: a jet drawn at its next substep state just before it hands over
## is a little older than GRADUATE_S.
const TABLE_MAX_AGE_S: float = 1.05
# Table header: [N, beads, grid end in age^(1/4), sigma0, alpha, trail centre / s, trail spread / s^2, shares...].
const TB_N: int = 0
const TB_BEADS: int = 1
const TB_UMAX: int = 2
const TB_SIGMA0: int = 3
const TB_ALPHA: int = 4
const TB_CENTRE: int = 5
const TB_SPREAD: int = 6
const TB_SHARES: int = 7
# One table sample: the front distance, the rise, the wind pickup factor, the outdoor and the indoor dilution.
const TS_FRONT: int = 0
const TS_RISE: int = 1
const TS_WIND: int = 2
const TS_DECAY_OUT: int = 3
const TS_DECAY_IN: int = 4
const TS_W: int = 5

const R_OX: int = 0
const R_OY: int = 1
const R_OZ: int = 2
const R_DX: int = 3
const R_DY: int = 4
const R_DZ: int = 5
const R_S1: int = 6  # front distance at 1 s, metres (already scaled for the barrels)
const R_ALPHA: int = 7
const R_SIGMA0: int = 8
const R_HEAD: int = 9  # the head's share of the mass
const R_MASS: int = 10  # the beads' total mass at birth
const R_FREE: int = 11  # free distance along the bore, metres (very large when open)
const R_INDOOR: int = 12  # 1.0 when indoor
const R_BIRTH: int = 13  # jet clock, milliseconds, at which it was fired
const R_SEED: int = 14  # 0..127
const REC: int = 15

const B_X: int = 0
const B_Y: int = 1
const B_Z: int = 2
const B_SIG: int = 3
const B_MASS: int = 4
const B_W: int = 5

const OPEN: float = 1.0e9  # the free distance of an unobstructed bore


static func bead_count() -> int:
	return FRACTIONS.size()


## Metres travelled `t` seconds after the shot by a front that is `s1` metres out at one second.
static func front(t: float, s1: float) -> float:
	var u: float = maxf(t, 0.0)
	return s1 * (pow(u + T0_S, 0.25) - pow(T0_S, 0.25) * exp(-u / BLOWDOWN_S))


static func front_speed(t: float, s1: float) -> float:
	var u: float = maxf(t, 0.0)
	return s1 * (0.25 * pow(u + T0_S, -0.75) + pow(T0_S, 0.25) / BLOWDOWN_S * exp(-u / BLOWDOWN_S))


static func sigma_at(x: float, sigma0: float, alpha: float) -> float:
	return sigma0 + 0.5 * alpha * x


## Sums to 1. The trail gets what the wisp and head leave, in proportion to sigma(x_i)^2 times the axial
## length bead i covers at the front distance `s1`, as a cone of uniform density holds it.
static func shares(head_share: float, sigma0: float, alpha: float, s1: float) -> PackedFloat64Array:
	var count: int = FRACTIONS.size()
	var out := PackedFloat64Array()
	out.resize(count)
	var weight_sum: float = 0.0
	for i: int in range(1, count - 1):
		var s_i: float = sigma_at(FRACTIONS[i] * s1, sigma0, alpha)
		out[i] = s_i * s_i * (FRACTIONS[i + 1] - FRACTIONS[i - 1]) * 0.5 * s1
		weight_sum += out[i]
	var rest: float = maxf(1.0 - head_share - WISP_SHARE, 0.0)
	for i: int in range(1, count - 1):
		out[i] = rest * out[i] / maxf(weight_sum, 1.0e-12)
	out[0] = WISP_SHARE
	out[count - 1] = head_share
	return out


## Weight of the trail's collapse at `age` seconds.
static func collapse(age: float) -> float:
	var u: float = clampf((age - COLLAPSE_START_S) / (GRADUATE_S - COLLAPSE_START_S), 0.0, 1.0)
	return u * u * (3.0 - 2.0 * u)


static func collapse_rate(age: float) -> float:
	var u: float = clampf((age - COLLAPSE_START_S) / (GRADUATE_S - COLLAPSE_START_S), 0.0, 1.0)
	if u <= 0.0 or u >= 1.0:
		return 0.0
	return 6.0 * u * (1.0 - u) / (GRADUATE_S - COLLAPSE_START_S)


## Barrels fired together reach farther by the fourth root of the charge.
static func make_record(origin: Vector3, direction: Vector3, params: Dictionary, mass: float, barrels: int,
		free_distance: float, indoor: bool, birth_ms: float, seed7: int) -> PackedFloat64Array:
	var r := PackedFloat64Array()
	r.resize(REC)
	r[R_OX] = origin.x
	r[R_OY] = origin.y
	r[R_OZ] = origin.z
	r[R_DX] = direction.x
	r[R_DY] = direction.y
	r[R_DZ] = direction.z
	r[R_S1] = float(params["jet_s1_m"]) * pow(float(maxi(barrels, 1)), 0.25)
	r[R_ALPHA] = float(params["jet_alpha"])
	r[R_SIGMA0] = float(params["jet_sigma0_m"])
	r[R_HEAD] = float(params["jet_head_share"])
	r[R_MASS] = mass
	r[R_FREE] = free_distance
	r[R_INDOOR] = 1.0 if indoor else 0.0
	r[R_BIRTH] = birth_ms
	r[R_SEED] = float(seed7)
	return r


## The farthest any bead gets from the muzzle before hand-over: the length the bore probe needs.
static func max_reach(s1: float, barrels: int) -> float:
	return front(GRADUATE_S, s1 * pow(float(maxi(barrels, 1)), 0.25))


## Displacement at age `t` from wind pickup (a puff starting at rest, outdoors only) and buoyant rise.
static func drift(t: float, wind: Vector3, indoor: bool, tau: float, buoyancy_mps: float, buoyancy_s: float) -> Vector3:
	var u: float = maxf(t, 0.0)
	var rise_t: float = minf(u, buoyancy_s)
	var up: float = buoyancy_mps * (rise_t - rise_t * rise_t / (2.0 * buoyancy_s))
	var along: Vector3 = Vector3.ZERO
	if not indoor:
		along = wind * (u - tau * (1.0 - exp(-u / tau)))
	return along + Vector3(0.0, up, 0.0)


## The wind part only: the rise is not part of a puff's velocity state.
static func drift_velocity(t: float, wind: Vector3, indoor: bool, tau: float) -> Vector3:
	if indoor:
		return Vector3.ZERO
	return wind * (1.0 - exp(-maxf(t, 0.0) / tau))


## The trail's mass-weighted centroid as a fraction of s, and the variance of its centres in units of s^2.
static func trail_moments(shares_in: PackedFloat64Array) -> Vector2:
	var last: int = FRACTIONS.size() - 1
	var total: float = 0.0
	var centre: float = 0.0
	for i: int in last:
		total += shares_in[i]
		centre += shares_in[i] * FRACTIONS[i]
	centre /= maxf(total, 1.0e-12)
	var variance: float = 0.0
	for i: int in last:
		variance += shares_in[i] * (FRACTIONS[i] - centre) * (FRACTIONS[i] - centre)
	variance /= maxf(total, 1.0e-12)
	return Vector2(centre, variance)


## `decay` is the share of mass left by `age` (the field's own dilution).
static func evaluate(j: PackedFloat64Array, base: int, age: float, wind: Vector3, decay: float,
		tau: float, buoyancy_mps: float, buoyancy_s: float, out: PackedFloat64Array, out_base: int) -> void:
	var count: int = FRACTIONS.size()
	var origin := Vector3(j[base + R_OX], j[base + R_OY], j[base + R_OZ])
	var dir := Vector3(j[base + R_DX], j[base + R_DY], j[base + R_DZ])
	var alpha: float = j[base + R_ALPHA]
	var sigma0: float = j[base + R_SIGMA0]
	var mass: float = j[base + R_MASS] * decay
	var free: float = j[base + R_FREE]
	var indoor: bool = j[base + R_INDOOR] > 0.5
	var s: float = front(age, j[base + R_S1])
	var share: PackedFloat64Array = shares(j[base + R_HEAD], sigma0, alpha, j[base + R_S1])
	var moments: Vector2 = trail_moments(share)
	var centre: float = moments.x * s
	var extra: float = moments.y * s * s / 3.0
	var w: float = collapse(age)
	var shrink: float = 1.0 - w
	var widen: float = (1.0 - shrink * shrink) * extra
	var shift: Vector3 = drift(age, wind, indoor, tau, buoyancy_mps, buoyancy_s)
	for i: int in count:
		var x: float = FRACTIONS[i] * s
		var sigma: float = sigma_at(x, sigma0, alpha)
		if i < count - 1:
			x = centre + shrink * (x - centre)
			sigma = sqrt(sigma * sigma + widen)
		var pos: Vector3 = origin + dir * x + shift
		var over: float = (pos - origin).dot(dir) - free
		if over > 0.0:
			pos -= dir * over
		var o: int = out_base + i * B_W
		out[o + B_X] = pos.x
		out[o + B_Y] = pos.y
		out[o + B_Z] = pos.z
		out[o + B_SIG] = sigma
		out[o + B_MASS] = mass * share[i]


## Tabulates a jet's transcendental parts for `sample`; one table serves every jet of a weapon, barrel
## count and pair of scales. `s1` is as in R_S1, already scaled for barrels and tuning.
static func bake(s1: float, alpha: float, sigma0: float, head_share: float, tau: float, buoyancy_mps: float,
		buoyancy_s: float, half_life_out_s: float, half_life_in_s: float) -> PackedFloat32Array:
	var count: int = FRACTIONS.size()
	var share: PackedFloat64Array = shares(head_share, sigma0, alpha, s1)
	var moments: Vector2 = trail_moments(share)
	var table := PackedFloat32Array()
	table.resize(TB_SHARES + count + TABLE_SAMPLES * TS_W)
	table[TB_N] = float(TABLE_SAMPLES)
	table[TB_BEADS] = float(count)
	var u_max: float = pow(TABLE_MAX_AGE_S, 0.25)
	table[TB_UMAX] = u_max
	table[TB_SIGMA0] = sigma0
	table[TB_ALPHA] = alpha
	table[TB_CENTRE] = moments.x
	table[TB_SPREAD] = moments.y
	for i: int in count:
		table[TB_SHARES + i] = share[i]
	var at: int = TB_SHARES + count
	for k: int in TABLE_SAMPLES:
		var age: float = pow(u_max * float(k) / float(TABLE_SAMPLES - 1), 4.0)
		var shift: Vector3 = drift(age, Vector3.RIGHT, false, tau, buoyancy_mps, buoyancy_s)
		var o: int = at + k * TS_W
		table[o + TS_FRONT] = front(age, s1)
		table[o + TS_RISE] = shift.y
		table[o + TS_WIND] = shift.x
		table[o + TS_DECAY_OUT] = pow(0.5, age / half_life_out_s)
		table[o + TS_DECAY_IN] = pow(0.5, age / half_life_in_s)
	return table


## `evaluate` from a baked table, with no pow or exp; `mass` is the mass at birth. Ages beyond
## TABLE_MAX_AGE_S are held at its end.
static func sample(table: PackedFloat32Array, age: float, origin: Vector3, dir: Vector3, mass: float,
		free: float, indoor: bool, wind: Vector3, out: PackedFloat64Array, out_base: int) -> void:
	var count: int = int(table[TB_BEADS])
	var last: int = int(table[TB_N]) - 1
	var f: float = minf(sqrt(sqrt(maxf(age, 0.0))) / table[TB_UMAX], 1.0) * float(last)
	var k: int = mini(int(f), last - 1)
	var w: float = f - float(k)
	var a: int = TB_SHARES + count + k * TS_W
	var b: int = a + TS_W
	var s: float = lerpf(table[a + TS_FRONT], table[b + TS_FRONT], w)
	var rise: float = lerpf(table[a + TS_RISE], table[b + TS_RISE], w)
	var decay: float = lerpf(table[a + (TS_DECAY_IN if indoor else TS_DECAY_OUT)], table[b + (TS_DECAY_IN if indoor else TS_DECAY_OUT)], w)
	var shift := Vector3(0.0, rise, 0.0)
	if not indoor:
		shift += wind * lerpf(table[a + TS_WIND], table[b + TS_WIND], w)
	var sigma0: float = table[TB_SIGMA0]
	var half_alpha: float = 0.5 * table[TB_ALPHA]
	var u: float = clampf((age - COLLAPSE_START_S) / (GRADUATE_S - COLLAPSE_START_S), 0.0, 1.0)
	var shrink: float = 1.0 - u * u * (3.0 - 2.0 * u)
	var centre: float = table[TB_CENTRE]
	var widen: float = (1.0 - shrink * shrink) * table[TB_SPREAD] * s * s / 3.0
	var scaled_mass: float = mass * decay
	for i: int in count:
		var f_i: float = FRACTIONS[i]
		var x: float = f_i * s
		var sigma: float = sigma0 + half_alpha * x
		if i < count - 1:
			x = centre * s + shrink * (x - centre * s)
			sigma = sqrt(sigma * sigma + widen)
		var pos: Vector3 = origin + dir * x + shift
		var over: float = (pos - origin).dot(dir) - free
		if over > 0.0:
			pos -= dir * over
		var o: int = out_base + i * B_W
		out[o + B_X] = pos.x
		out[o + B_Y] = pos.y
		out[o + B_Z] = pos.z
		out[o + B_SIG] = sigma
		out[o + B_MASS] = scaled_mass * table[TB_SHARES + i]


## The trail merged into one puff as the field's merge does, then the head; eight floats each: x, y, z,
## vx, vy, vz, sigma, mass. A bead held at the wall keeps only the wind pickup.
static func hand_over(j: PackedFloat64Array, base: int, age: float, wind: Vector3, decay: float,
		tau: float, buoyancy_mps: float, buoyancy_s: float) -> PackedFloat64Array:
	var count: int = FRACTIONS.size()
	var beads := PackedFloat64Array()
	beads.resize(count * B_W)
	evaluate(j, base, age, wind, decay, tau, buoyancy_mps, buoyancy_s, beads, 0)
	var out := PackedFloat64Array()
	out.resize(16)
	var total: float = 0.0
	var centre := Vector3.ZERO
	for i: int in count - 1:
		var m: float = beads[i * B_W + B_MASS]
		total += m
		centre += Vector3(beads[i * B_W], beads[i * B_W + 1], beads[i * B_W + 2]) * m
	centre /= maxf(total, 1.0e-12)
	var var_sum: float = 0.0
	var spread: float = 0.0
	for i: int in count - 1:
		var m: float = beads[i * B_W + B_MASS]
		var p := Vector3(beads[i * B_W], beads[i * B_W + 1], beads[i * B_W + 2])
		var sig: float = beads[i * B_W + B_SIG]
		var_sum += m * sig * sig
		spread += m * (p - centre).length_squared() / 3.0
	var trail_sigma: float = sqrt((var_sum + spread) / maxf(total, 1.0e-12))
	var dir := Vector3(j[base + R_DX], j[base + R_DY], j[base + R_DZ])
	var indoor: bool = j[base + R_INDOOR] > 0.5
	var pickup: Vector3 = drift_velocity(age, wind, indoor, tau)
	var share: PackedFloat64Array = shares(j[base + R_HEAD], j[base + R_SIGMA0], j[base + R_ALPHA], j[base + R_S1])
	var moments: Vector2 = trail_moments(share)
	var speed: float = front_speed(age, j[base + R_S1])
	var free: float = j[base + R_FREE]
	var origin := Vector3(j[base + R_OX], j[base + R_OY], j[base + R_OZ])
	var head_at := Vector3(beads[(count - 1) * B_W], beads[(count - 1) * B_W + 1], beads[(count - 1) * B_W + 2])
	var trail_v: Vector3 = dir * (moments.x * speed) + pickup
	var head_v: Vector3 = dir * speed + pickup
	if (centre - origin).dot(dir) >= free - 1.0e-6:
		trail_v = pickup
	if (head_at - origin).dot(dir) >= free - 1.0e-6:
		head_v = pickup
	_put(out, 0, centre, trail_v, trail_sigma, total)
	_put(out, 8, head_at, head_v, beads[(count - 1) * B_W + B_SIG], beads[(count - 1) * B_W + B_MASS])
	return out


static func _put(out: PackedFloat64Array, at: int, p: Vector3, v: Vector3, sigma: float, mass: float) -> void:
	out[at] = p.x
	out[at + 1] = p.y
	out[at + 2] = p.z
	out[at + 3] = v.x
	out[at + 4] = v.y
	out[at + 5] = v.z
	out[at + 6] = sigma
	out[at + 7] = mass


static func bead_seed(seed7: int, i: int) -> int:
	return (seed7 + SEED_STEP * i) & 0x7F
