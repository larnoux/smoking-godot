extends RefCounted
## Deterministic recoil, least-squares fitted to each weapon's original view-model clips at
## 1:1 amplitude. A discharge is an angular impulse into an underdamped wrist spring,
## theta'' + 2 zeta wn theta' + wn^2 theta = 0 with theta'(0) = v0, plus the authored
## handling (cocking, lever, pump) as Gaussian raises. Yaw and roll follow pitch by fitted
## ratios plus their own Gaussian terms. Gun and bore rotate rigidly about one pivot.
## `strength` and `recovery` shape a sample, never the stored events; `recovery` (>1
## faster) acts only after the kick's peak, so the peak is unchanged.

const MAX_EVENTS: int = 16
const RecoilTuning = preload("res://scripts/domain/aim/recoil_tuning.gd")
const STRENGTH_MAX := RecoilTuning.STRENGTH_MAX
const RECOVERY_MIN := RecoilTuning.RECOVERY_MIN
const RECOVERY_MAX := RecoilTuning.RECOVERY_MAX
const ACTIONS: Array[String] = ["primary", "alternate"]


## Null when malformed. A left-hand gun is the right-hand motion mirrored.
static func decode(raw: Variant, hand: String) -> RecoilProfile:
	if not (raw is Dictionary):
		return null
	var pivot: Variant = _vector3(raw.get("pivot_bore_m", null))
	var limit: Variant = _vector3(raw.get("angle_limit_rad", null))
	var raw_actions: Variant = raw.get("actions", null)
	if pivot == null or limit == null or not (raw_actions is Dictionary) or not (raw_actions as Dictionary).has(RecoilProfile.PRIMARY):
		return null
	if (limit as Vector3).x < 0.0 or (limit as Vector3).y <= 0.0 or (limit as Vector3).z < 0.0:
		return null
	var mirror := -1.0 if hand == "left" else 1.0
	var profile := RecoilProfile.new()
	for key: Variant in (raw_actions as Dictionary).keys():
		if not ACTIONS.has(str(key)):
			return null
		var action := _decode_action(raw_actions[key], mirror)
		if action == null:
			return null
		profile.actions[str(key)] = action
	for action: RecoilProfile.Action in profile.actions.values():
		profile.max_life_ms = maxi(profile.max_life_ms, action.peak_ms + ceili(float(action.duration_ms - action.peak_ms) / RECOVERY_MIN))
	profile.pivot_bore_m = Vector3((pivot as Vector3).x * mirror, (pivot as Vector3).y, (pivot as Vector3).z)
	profile.angle_limit_rad = limit
	return profile


## (yaw, pitch, roll): +yaw muzzle left, +pitch muzzle up, +roll top of the gun left.
static func sample(profile: RecoilProfile, age_ms: int, alternate: bool, recovery: float = 1.0) -> Vector3:
	var action := profile.action_for(alternate)
	var duration: int = action.duration_ms
	var peak: int = action.peak_ms
	var age := float(age_ms)
	if age > float(peak):
		age = float(peak) + (age - float(peak)) * _recovery(recovery)
	if age_ms < 0 or age >= float(duration):
		return Vector3.ZERO
	var t := age / 1000.0
	var spring: Array = action.spring
	var pitch := _second_order(t + float(spring[3]), float(spring[0]), float(spring[1]), float(spring[2])) + _bumps(action.bumps, t)
	var coupling: Array = action.coupling
	var yaw := pitch * float(coupling[0]) + _bumps(action.yaw_bumps, t)
	var roll := pitch * float(coupling[1]) + _bumps(action.roll_bumps, t)
	var fade := _fade(float(duration) - age, float(action.fade_ms))
	return Vector3(deg_to_rad(yaw * fade), deg_to_rad(pitch * fade), deg_to_rad(roll * fade))


## Superposed, capped rigid motion about the pivot, in bore-0 local space.
static func transform_for(profile: RecoilProfile, events: Array[RecoilEvent], strength: float = 1.0, recovery: float = 1.0) -> Transform3D:
	if events.is_empty():
		return Transform3D.IDENTITY
	var scale := RecoilTuning.clamp_strength(strength)
	var angles := Vector3.ZERO
	for event: RecoilEvent in events:
		angles += sample(profile, event.age_ms, event.alternate, recovery)
	angles *= scale
	var limit := profile.angle_limit_rad
	angles = Vector3(clampf(angles.x, -limit.x, limit.x), clampf(angles.y, -limit.y, limit.y), clampf(angles.z, -limit.z, limit.z))
	var basis := Basis(Vector3.UP, angles.x) * Basis(Vector3.RIGHT, angles.y) * Basis(Vector3.BACK, angles.z)
	var pivot := profile.pivot_bore_m
	return Transform3D(basis, pivot - basis * pivot)


static func _decode_action(raw: Variant, mirror: float) -> RecoilProfile.Action:
	if not (raw is Dictionary):
		return null
	var duration: Variant = raw.get("duration_ms", null)
	var fade: Variant = raw.get("fade_ms", null)
	var spring: Variant = _numbers(raw.get("spring", null), 4)
	var coupling: Variant = _numbers(raw.get("coupling", null), 2)
	var bumps: Variant = _bump_list(raw.get("bumps", []), 1.0)
	var yaw_bumps: Variant = _bump_list(raw.get("yaw_bumps", []), mirror)
	var roll_bumps: Variant = _bump_list(raw.get("roll_bumps", []), mirror)
	if not _whole(duration) or not _whole(fade) or spring == null or coupling == null or bumps == null or yaw_bumps == null or roll_bumps == null:
		return null
	if int(duration) <= 0 or int(fade) < 0 or int(fade) > int(duration):
		return null
	var v0: float = spring[0]
	var zeta: float = spring[1]
	var wn: float = spring[2]
	var onset: float = spring[3]
	# A positive onset starts the clip mid-kick; a negative one delays the kick.
	if zeta < 0.0 or zeta >= 1.0 or wn <= 0.0 or absf(onset) > 1.0:
		return null
	# The most displaced moment of the clip, kick or handling, whichever is larger.
	var peak_ms := 0
	var peak_deg := 0.0
	for ms in int(duration):
		var t := float(ms) / 1000.0
		var deg := absf(_second_order(t + onset, v0, zeta, wn) + _bumps(bumps, t))
		if deg > peak_deg:
			peak_deg = deg
			peak_ms = ms
	var action := RecoilProfile.Action.new()
	action.duration_ms = int(duration)
	action.fade_ms = int(fade)
	action.spring = [v0, zeta, wn, onset]
	action.bumps = bumps
	action.yaw_bumps = yaw_bumps
	action.roll_bumps = roll_bumps
	action.coupling = [float(coupling[0]) * mirror, float(coupling[1]) * mirror]
	action.peak_ms = peak_ms
	return action


## Gaussian terms [deg, centre s, width s], validated; `sign` mirrors them.
static func _bump_list(raw: Variant, sign: float) -> Variant:
	if not (raw is Array):
		return null
	var out: Array = []
	for bump: Variant in raw:
		var numbers: Variant = _numbers(bump, 3)
		if numbers == null or float(numbers[2]) <= 0.0:
			return null
		out.append([float(numbers[0]) * sign, float(numbers[1]), float(numbers[2])])
	return out


static func _bumps(bumps: Array, t: float) -> float:
	var total := 0.0
	for bump: Array in bumps:
		total += float(bump[0]) * exp(-pow((t - float(bump[1])) / float(bump[2]), 2.0))
	return total


## Impulse response in degrees for an underdamped (zeta < 1) wrist.
static func _second_order(t: float, v0: float, zeta: float, wn: float) -> float:
	if t < 0.0:
		return 0.0
	var wd := wn * sqrt(1.0 - zeta * zeta)
	return v0 / wd * exp(-zeta * wn * t) * sin(wd * t)


## The source clips end at rest; the fitted spring does not, so each response
## eases to zero over its final interval rather than stopping on a jump.
static func _fade(remaining_ms: float, fade_ms: float) -> float:
	if remaining_ms >= fade_ms:
		return 1.0
	var x := clampf(remaining_ms / fade_ms, 0.0, 1.0)
	return x * x * (3.0 - 2.0 * x)


static func _recovery(value: float) -> float:
	return RecoilTuning.clamp_recovery(value)


static func _whole(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value))


static func _numbers(value: Variant, count: int) -> Variant:
	if not (value is Array) or (value as Array).size() != count:
		return null
	var out: Array = []
	for item: Variant in value:
		if not (item is int or item is float) or not is_finite(float(item)):
			return null
		out.append(float(item))
	return out


static func _vector3(value: Variant) -> Variant:
	var numbers: Variant = _numbers(value, 3)
	return null if numbers == null else Vector3(numbers[0], numbers[1], numbers[2])
