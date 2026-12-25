extends RefCounted
## Use radians and seconds, positive yaw left and pitch up. input_share drives gun lead.
## The rest turns the view, including any lead the box rejects. The lab and game share
## this rule and read stock_inertia and motion from dynamic_aim.json.

const DynamicAimPose = preload("res://scripts/domain/aim/dynamic_aim_pose.gd")

## The lab's slider ranges; the profile's bounds are the same.
const CLAMPS := {
	"hip_lag_deg": [0.0, 16.0], "ads_lag_deg": [0.0, 12.0], "hip_tau_s": [0.04, 0.6], "ads_tau_s": [0.04, 0.6],
	"follow_turn": [0.0, 12.0], "follow_stop": [0.0, 12.0], "follow_transition_s": [0.0, 0.3],
	"turn_rate_low_deg_s": [0.0, 60.0], "turn_rate_high_deg_s": [0.5, 360.0],
	"input_share": [0.0, 1.0], "hip_bounds_deg": [0.0, 25.0], "ads_bounds_deg": [0.0, 30.0],
	"shoulder_ratio": [0.0, 0.4],
}
## Height over width.
const BOX_ASPECT := 0.625

var settings: Dictionary = {}
var lead := Vector2.ZERO
var stock := Vector2.ZERO
var turn_speed := 0.0
var activity := 0.0
var elapsed_s := 0.0


func _init(values: Dictionary = {}) -> void:
	configure(values)


func is_configured() -> bool:
	return CLAMPS.keys().all(func(key: String) -> bool: return settings.has(key))


## Takes every finite number for a known key, clamped.
func configure(values: Dictionary) -> void:
	for key: String in CLAMPS:
		if values.has(key) and (values[key] is float or values[key] is int) and is_finite(float(values[key])):
			var bounds: Array = CLAMPS[key]
			settings[key] = clampf(float(values[key]), float(bounds[0]), float(bounds[1]))


func reset() -> void:
	lead = Vector2.ZERO
	stock = Vector2.ZERO
	turn_speed = 0.0
	activity = 0.0
	elapsed_s = 0.0


func advance(turn: Vector2, delta: float, ads_weight: float) -> Dictionary:
	if not turn.is_finite() or not is_finite(delta) or delta <= 0.0:
		return snapshot(Vector2.ZERO)
	var ads := clampf(ads_weight, 0, 1)
	var previous := lead
	var drive := turn * float(settings.input_share)
	turn_speed = lerpf(turn_speed, turn.length() / delta, 1.0 - exp(-delta / 0.06))
	# Fast attack, smooth release: a stop changes follow on its first tick rather than
	# waiting for a filtered speed. An EMA of gated frames would scale activity with the
	# packet duty cycle. `turn_speed` is reported only.
	var rate := turn.length() / delta
	var low := deg_to_rad(float(settings.turn_rate_low_deg_s))
	var high := deg_to_rad(float(settings.turn_rate_high_deg_s))
	var attack := smoothstep(low, high, rate) if high > low else (1.0 if rate >= high else 0.0)
	var transition := float(settings.follow_transition_s)
	activity = maxf(attack, activity * exp(-delta / transition)) if transition > 0.0 else attack
	var follow := lerpf(float(settings.follow_stop), float(settings.follow_turn), ads * activity)
	var wanted := previous + drive
	if follow > 0.0001:
		var decay := exp(-follow * delta)
		wanted = previous * decay + drive * ((1.0 - decay) / (follow * delta))
	var width := deg_to_rad(lerpf(float(settings.hip_bounds_deg), float(settings.ads_bounds_deg), ads))
	var height := width * BOX_ASPECT
	lead = Vector2(clampf(wanted.x, -width, width), clampf(wanted.y, -height, height))
	var camera_delta := turn * (1.0 - float(settings.input_share)) + previous + drive - lead
	stock = DynamicAimPose.step_stock(stock, turn, delta, ads, settings)
	elapsed_s += delta
	return snapshot(camera_delta)


func snapshot(camera_delta: Vector2 = Vector2.ZERO) -> Dictionary:
	return {"camera_delta": camera_delta, "lead": lead, "stock": stock, "turn_speed": turn_speed,
		"activity": activity, "elapsed_s": elapsed_s, "settings": settings.duplicate(true)}
