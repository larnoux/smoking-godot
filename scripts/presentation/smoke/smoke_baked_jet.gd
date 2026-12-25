extends RefCounted
## The replay of a baked shot: a table of Gaussian beads fitted offline to a 3D simulation, sampled at an
## age into the renderer's STRIDE buffer, and reduced by `collapse` to a few puffs the smoke field carries on.

const Field = preload("res://scripts/domain/smoke/smoke_field.gd")
const Jet = preload("res://scripts/domain/smoke/smoke_jet.gd")

const STRIDE: int = 8
const HEADER: int = 4
const FIELDS: int = 5
const COLLAPSE_ITERATIONS: int = 10  # Lloyd iterations of the weighted grouping


## The shape every function here relies on; `sample` and the rest do not check again.
static func valid(table: PackedFloat32Array) -> bool:
	if table.size() < HEADER:
		return false
	var n: float = table[0]
	var s: float = table[1]
	if n < 1.0 or s < 2.0 or n != floorf(n) or s != floorf(s):
		return false
	if not (table[2] > 0.0 and table[3] > table[2]) or not is_finite(table[3]):
		return false
	return table.size() == HEADER + int(s) * int(n) * FIELDS


static func bead_count(table: PackedFloat32Array) -> int:
	return int(table[0])


static func sample_count(table: PackedFloat32Array) -> int:
	return int(table[1])


## Seconds.
static func age_of(table: PackedFloat32Array, k: int) -> float:
	var u0: float = table[2]
	var u1: float = table[3]
	var u: float = u0 + (u1 - u0) * float(k) / float(sample_count(table) - 1)
	return u * u * u * u


static func first_age(table: PackedFloat32Array) -> float:
	return age_of(table, 0)


static func last_age(table: PackedFloat32Array) -> float:
	return age_of(table, sample_count(table) - 1)


## Local-frame beads into `out`, linear in the age^(1/4) grid and held at the ends. Returns N.
static func sample(table: PackedFloat32Array, age_s: float, out: PackedFloat32Array) -> int:
	var n: int = bead_count(table)
	var s: int = sample_count(table)
	out.resize(n * FIELDS)
	var age: float = maxf(age_s, 0.0)
	var first: float = first_age(table)
	if age < first:
		# Out of the muzzle: the first sample's beads, pulled back onto the muzzle and thinned in proportion.
		var w0: float = age / first
		for j: int in n:
			var a0: int = HEADER + j * FIELDS
			out[j * FIELDS] = table[a0] * w0
			out[j * FIELDS + 1] = table[a0 + 1] * w0
			out[j * FIELDS + 2] = table[a0 + 2] * w0
			out[j * FIELDS + 3] = table[a0 + 3]
			out[j * FIELDS + 4] = table[a0 + 4] * w0
		return n
	var u0: float = table[2]
	var u1: float = table[3]
	var f: float = clampf((sqrt(sqrt(age)) - u0) / (u1 - u0), 0.0, 1.0) * float(s - 1)
	var k: int = mini(int(f), s - 2)
	var w: float = f - float(k)
	var a: int = HEADER + k * n * FIELDS
	var b: int = a + n * FIELDS
	for i: int in n * FIELDS:
		out[i] = lerpf(table[a + i], table[b + i], w)
	return n


## Radians: the middle of one of 128 equal turns.
static func roll_for_seed(seed7: int) -> float:
	return TAU * (float(seed7 & 127) + 0.5) / 128.0


## Right-handed: z the direction, y the world's up taken off it (forward for a vertical shot), turned by `roll`.
static func frame(direction: Vector3, roll: float) -> Basis:
	var z: Vector3 = direction.normalized()
	var up: Vector3 = Vector3.UP
	if absf(z.dot(up)) > 0.999:
		up = Vector3.FORWARD
	var y0: Vector3 = (up - z * z.dot(up)).normalized()
	var x0: Vector3 = y0.cross(z)
	var c: float = cos(roll)
	var sn: float = sin(roll)
	return Basis(x0 * c + y0 * sn, y0 * c - x0 * sn, z)


## Shares become masses (times `mass`); `shift` is the drift to add.
static func to_world(local: PackedFloat32Array, count: int, origin: Vector3, direction: Vector3, roll: float,
		mass: float, shift: Vector3, out: PackedFloat32Array) -> void:
	out.resize(count * FIELDS)
	var basis: Basis = frame(direction, roll)
	for i: int in count:
		var o: int = i * FIELDS
		var p: Vector3 = origin + basis * Vector3(local[o], local[o + 1], local[o + 2]) + shift
		out[o] = p.x
		out[o + 1] = p.y
		out[o + 2] = p.z
		out[o + 3] = local[o + 3]
		out[o + 4] = local[o + 4] * mass


static func append_puffs(buffer: PackedFloat32Array, world: PackedFloat32Array, count: int, age_s: float, seed7: int,
		flags: float) -> void:
	var at: int = buffer.size()
	buffer.resize(at + count * STRIDE)
	for i: int in count:
		var s: int = i * FIELDS
		var o: int = at + i * STRIDE
		buffer[o] = world[s]
		buffer[o + 1] = world[s + 1]
		buffer[o + 2] = world[s + 2]
		buffer[o + 3] = world[s + 3]
		buffer[o + 4] = world[s + 4]
		buffer[o + 5] = age_s
		buffer[o + 6] = (float(Jet.bead_seed(seed7, i)) + 0.5) / 128.0
		buffer[o + 7] = flags


## As the game's own puffs drift and dilute, so the field's puffs carry on from the same place and speed.
static func drift_of(age_s: float, wind: Vector3, indoor: bool) -> Vector3:
	return Jet.drift(age_s, wind, indoor, Field.TAU_DRAG_S, Field.BUOYANCY_MPS, Field.BUOYANCY_S)


static func dilution_of(age_s: float, indoor: bool) -> float:
	return pow(0.5, age_s / (Field.HALF_LIFE_IN_S if indoor else Field.HALF_LIFE_OUT_S))


## `roll` NAN takes the seed's roll. Returns the beads appended.
static func build(buffer: PackedFloat32Array, table: PackedFloat32Array, age_s: float, origin: Vector3, direction: Vector3,
		seed7: int, mass: float, wind: Vector3, indoor: bool, roll: float = NAN) -> int:
	var local := PackedFloat32Array()
	var count: int = sample(table, age_s, local)
	var world := PackedFloat32Array()
	var turn: float = roll_for_seed(seed7) if is_nan(roll) else roll
	to_world(local, count, origin, direction, turn, mass * dilution_of(age_s, indoor), drift_of(age_s, wind, indoor), world)
	append_puffs(buffer, world, count, age_s, seed7, float(Field.FLAG_INDOOR) if indoor else 0.0)
	return count


## "trace" is the sum of the three variances about the centroid; "tensor" the 3x3 covariance as a Basis.
static func moments(beads: PackedFloat32Array, count: int) -> Dictionary:
	var mass: float = 0.0
	var centroid := Vector3.ZERO
	for i: int in count:
		var o: int = i * FIELDS
		mass += beads[o + 4]
		centroid += Vector3(beads[o], beads[o + 1], beads[o + 2]) * beads[o + 4]
	centroid /= maxf(mass, 1.0e-30)
	var tensor := Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	var trace: float = 0.0
	for i: int in count:
		var o: int = i * FIELDS
		var d: Vector3 = Vector3(beads[o], beads[o + 1], beads[o + 2]) - centroid
		var w: float = beads[o + 4] / maxf(mass, 1.0e-30)
		var v: float = beads[o + 3] * beads[o + 3]
		tensor.x += w * Vector3(d.x * d.x + v, d.x * d.y, d.x * d.z)
		tensor.y += w * Vector3(d.y * d.x, d.y * d.y + v, d.y * d.z)
		tensor.z += w * Vector3(d.z * d.x, d.z * d.y, d.z * d.z + v)
		trace += w * (3.0 * v + d.length_squared())
	return {"mass": mass, "centroid": centroid, "trace": trace, "tensor": tensor}


## World beads to `k` puffs by weighted k-means, each group merged as the field's merge does. Conserves the
## mass, the centroid and the trace of the second moment, not the tensor's components. k >= count returns
## the beads as they are.
static func collapse(beads: PackedFloat32Array, count: int, k: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if count <= 0 or k <= 0:
		return out
	if k >= count:
		out.resize(count * FIELDS)
		for i: int in count * FIELDS:
			out[i] = beads[i]
		return out
	var m: Dictionary = moments(beads, count)
	var centroid: Vector3 = m["centroid"]
	var tensor: Basis = m["tensor"]
	var axis: Vector3 = _longest_axis(beads, count, centroid, tensor)
	# Equal-mass cuts along the axis.
	var order: Array[int] = []
	for i: int in count:
		order.append(i)
	order.sort_custom(func(a: int, b: int) -> bool:
		return (_centre(beads, a) - centroid).dot(axis) < (_centre(beads, b) - centroid).dot(axis))
	var group: PackedInt32Array = PackedInt32Array()
	group.resize(count)
	var total: float = float(m["mass"])
	var run: float = 0.0
	for i: int in order:
		var mid: float = (run + 0.5 * beads[i * FIELDS + 4]) / maxf(total, 1.0e-30)
		group[i] = mini(int(mid * float(k)), k - 1)
		run += beads[i * FIELDS + 4]
	var centres: Array[Vector3] = []
	centres.resize(k)
	for iteration: int in COLLAPSE_ITERATIONS + 1:
		var sums: Array[Vector3] = []
		sums.resize(k)
		var weights: PackedFloat32Array = PackedFloat32Array()
		weights.resize(k)
		for i: int in count:
			sums[group[i]] += _centre(beads, i) * beads[i * FIELDS + 4]
			weights[group[i]] += beads[i * FIELDS + 4]
		for g: int in k:
			if weights[g] > 0.0:
				centres[g] = sums[g] / weights[g]
		if iteration == COLLAPSE_ITERATIONS:
			break
		var moved: bool = false
		for i: int in count:
			var best: int = group[i]
			var best_d: float = INF
			for g: int in k:
				if weights[g] <= 0.0:
					continue
				var d: float = (_centre(beads, i) - centres[g]).length_squared()
				if d < best_d:
					best_d = d
					best = g
			if best != group[i]:
				group[i] = best
				moved = true
		if not moved:
			break
	# An emptied group takes the bead farthest from its own centre (from a group of two or more), so exactly
	# k puffs come out whatever the cloud is.
	for g: int in k:
		var members: int = 0
		for i: int in count:
			if group[i] == g:
				members += 1
		if members > 0:
			continue
		var worst_bead: int = -1
		var worst_d: float = -1.0
		var counts: PackedInt32Array = PackedInt32Array()
		counts.resize(k)
		for i: int in count:
			counts[group[i]] += 1
		for i: int in count:
			if counts[group[i]] < 2:
				continue
			var d: float = (_centre(beads, i) - centres[group[i]]).length_squared()
			if d > worst_d:
				worst_d = d
				worst_bead = i
		if worst_bead >= 0:
			group[worst_bead] = g
	out.resize(k * FIELDS)
	var written: int = 0
	for g: int in k:
		var mass_g: float = 0.0
		var centre_g := Vector3.ZERO
		for i: int in count:
			if group[i] == g:
				mass_g += beads[i * FIELDS + 4]
				centre_g += _centre(beads, i) * beads[i * FIELDS + 4]
		if mass_g <= 0.0:
			continue
		centre_g /= mass_g
		var variance: float = 0.0
		for i: int in count:
			if group[i] == g:
				var w: float = beads[i * FIELDS + 4] / mass_g
				variance += w * (beads[i * FIELDS + 3] * beads[i * FIELDS + 3] + (_centre(beads, i) - centre_g).length_squared() / 3.0)
		var o: int = written * FIELDS
		out[o] = centre_g.x
		out[o + 1] = centre_g.y
		out[o + 2] = centre_g.z
		out[o + 3] = sqrt(variance)
		out[o + 4] = mass_g
		written += 1
	out.resize(written * FIELDS)
	return out


static func _centre(beads: PackedFloat32Array, i: int) -> Vector3:
	return Vector3(beads[i * FIELDS], beads[i * FIELDS + 1], beads[i * FIELDS + 2])


## Power iteration from a fixed start, so the result is deterministic.
static func _longest_axis(beads: PackedFloat32Array, count: int, centroid: Vector3, tensor: Basis) -> Vector3:
	var v: Vector3 = Vector3(1.0, 0.7, 0.4).normalized()
	for unused: int in 24:
		var next: Vector3 = tensor * v
		if next.length_squared() < 1.0e-30:
			break
		v = next.normalized()
	if v.length_squared() < 0.5 or count < 1:
		return Vector3.FORWARD
	# Sign: the farthest bead is on the positive side (deterministic).
	var far: float = 0.0
	for i: int in count:
		var d: float = (_centre(beads, i) - centroid).dot(v)
		if absf(d) > absf(far):
			far = d
	return v if far >= 0.0 else -v
