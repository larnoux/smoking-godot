extends RefCounted
## Command-owned sight motion. It is independent of the rendered view and its settings.
const Bob = preload("res://scripts/domain/view/view_bob.gd")
var bob := Bob.new()
var sequence := -1
var first_sequence := -1
var grounded := true
var vertical_units := 0.0
var sample: Dictionary = {}


func reset() -> void:
	bob.cycle = 0
	sequence = -1
	first_sequence = -1
	grounded = true
	vertical_units = 0.0
	sample = {}


func advance(seq: int, delta: float, steps: int, step_ms: int, velocity: Vector3,
		on_ground: bool, ladder: bool, moving: bool, crouched: bool, walking: bool,
		water: int, land_delta: float) -> void:
	if seq <= sequence or delta <= 0.0:
		return
	var speed := Vector2(velocity.x, velocity.z).length() * 32.0
	if on_ground and not grounded:
		var landing := land_delta if land_delta > 0.0 else vertical_units * vertical_units * 0.00013 * (0.9 if crouched else 1.0)
		if Bob.crash_land_resets(landing, water):
			bob.land()
	var count := steps if steps > 0 else 1
	var msec := step_ms if steps > 0 else roundi(delta * 1000.0)
	for i in count:
		bob.step(msec, speed, on_ground, ladder, moving, crouched, walking)
	# A reset starts the same idle phase even when the host continues
	# numbering commands. Replaying an acknowledgement restores this origin.
	if first_sequence < 0:
		first_sequence = seq
	var ticks := seq - first_sequence + 1
	var clock_ms: float
	if steps > 0:
		var rate := roundi(1.0 / delta)
		clock_ms = floor(float(ticks * 1000) / float(rate * step_ms)) * step_ms
	else:
		clock_ms = float(ticks * msec)
	var phase := Bob.fracsin(bob.cycle)
	var idle := Bob.gun_drift_angles(speed, clock_ms)
	var share := Bob.gun_push_speed_share(speed)
	sample = {"angles": Bob.gun_bob_angles(speed, phase, Bob.leg(bob.cycle)) + idle,
		"push": velocity.normalized() * (Bob.gun_push_units(phase) / 32.0) * share,
		"push_share": share, "cycle": bob.cycle, "speed": speed, "time_ms": clock_ms}
	sequence = seq
	grounded = on_ground
	vertical_units = velocity.y * 32.0


func snapshot() -> Dictionary:
	return {"cycle": bob.cycle, "sequence": sequence, "first_sequence": first_sequence, "grounded": grounded,
		"vertical_units": vertical_units, "sample": sample.duplicate(true)}


func restore(state: Dictionary) -> void:
	if state.is_empty():
		reset()
		return
	bob.cycle = int(state.cycle)
	sequence = int(state.sequence)
	first_sequence = int(state.first_sequence)
	grounded = bool(state.grounded)
	vertical_units = float(state.vertical_units)
	sample = (state.sample as Dictionary).duplicate(true)
