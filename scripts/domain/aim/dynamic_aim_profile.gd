extends RefCounted
## The dynamic aim defaults: which stances are long guns, the pose settings each class starts
## from, the stock inertia and the motion rule. One record for the game and the lab alike;
## `dynamic_aim_loader.gd` reads the file, this only parses and validates.

const DynamicAimPose = preload("res://scripts/domain/aim/dynamic_aim_pose.gd")
const PATH := "res://scripts/domain/aim/data/dynamic_aim.json"
const SCHEMA_VERSION := 1
const CLASSES: Array[String] = ["short", "long"]
## Empty bounds mark a bool. Every range is the lab's slider range, so whatever the lab can
## set the file can hold.
const SETTING_BOUNDS := {
	"rifle_arm_clearance": [], "stock_pivot_rear": [], "stock_pivot_directional": [],
	"hip_lower_cm": [-4.0, 16.0], "hip_centre_cm": [-4.0, 20.0], "sights_closeness_cm": [-10.0, 10.0],
	"right_pivot_kept_pct": [0.0, 100.0], "down_pivot_kept_pct": [0.0, 100.0],
	"turn_sway_cm_per_deg": [0.0, 3.0], "turn_sway_cap_cm": [0.5, 20.0],
}
const INERTIA_BOUNDS := {"hip_lag_deg": [0.0, 16.0], "ads_lag_deg": [0.0, 12.0], "hip_tau_s": [0.04, 0.6],
	"ads_tau_s": [0.04, 0.6], "shoulder_ratio": [0.0, 0.4]}
## The rest of `dynamic_aim_motion.gd`'s settings.
const MOTION_BOUNDS := {"input_share": [0.0, 1.0], "follow_turn": [0.0, 12.0], "follow_stop": [0.0, 12.0],
	"follow_transition_s": [0.0, 0.3], "hip_bounds_deg": [0.0, 25.0], "ads_bounds_deg": [0.0, 30.0],
	"turn_rate_low_deg_s": [0.0, 60.0], "turn_rate_high_deg_s": [0.5, 360.0]}

var long_gun_stances: Array[String] = ["rifle"]
var stock_inertia: Dictionary = {"hip_lag_deg": 8.0, "ads_lag_deg": 6.0, "hip_tau_s": 0.22, "ads_tau_s": 0.18, "shoulder_ratio": 0.18}
## Empty when the file is malformed: there is then no motion rule and no dynamic aim.
var motion: Dictionary = {}
var defaults: Dictionary = {"short": DynamicAimPose.ORIGINAL.duplicate(), "long": DynamicAimPose.ORIGINAL.duplicate()}
var errors: Array[String] = []


func weapon_class(stance: String) -> String:
	return "long" if long_gun_stances.has(stance) else "short"


func defaults_for_stance(stance: String) -> Dictionary:
	return (defaults[weapon_class(stance)] as Dictionary).duplicate()


## The stock inertia and the motion block together, for `dynamic_aim_motion.gd`.
func motion_settings() -> Dictionary:
	if motion.is_empty():
		return {}
	var values: Dictionary = stock_inertia.duplicate()
	values.merge(motion)
	return values


## Anything malformed is refused whole: `errors` names it and the built-ins stay (every
## stage off).
static func parse(text: String) -> RefCounted:
	var record := new()
	var raw: Variant = JSON.parse_string(text)
	if not (raw is Dictionary):
		record.errors.append("dynamic aim: not a JSON object")
		return record
	var data: Dictionary = raw
	var problems: Array[String] = []
	if int(data.get("schema_version", -1)) != SCHEMA_VERSION:
		problems.append("schema_version must be %d" % SCHEMA_VERSION)
	var stances: Variant = data.get("long_gun_stances", null)
	if not (stances is Array) or (stances as Array).any(func(value: Variant) -> bool: return not (value is String)):
		problems.append("long_gun_stances must be an array of strings")
	var inertia := _numbers(data.get("stock_inertia", null), INERTIA_BOUNDS, "stock_inertia", problems)
	var motion_values := _numbers(data.get("motion", null), MOTION_BOUNDS, "motion", problems)
	if motion_values.has("turn_rate_low_deg_s") and motion_values.has("turn_rate_high_deg_s") \
			and float(motion_values.turn_rate_low_deg_s) >= float(motion_values.turn_rate_high_deg_s):
		problems.append("motion.turn_rate_low_deg_s must be below motion.turn_rate_high_deg_s")
	var classes: Variant = data.get("defaults", null)
	var parsed: Dictionary = {}
	if not (classes is Dictionary):
		problems.append("defaults must be an object")
	else:
		for name: String in CLASSES:
			parsed[name] = _settings((classes as Dictionary).get(name, null), "defaults." + name, problems)
	if not problems.is_empty():
		for problem: String in problems: record.errors.append("dynamic aim: " + problem)
		return record
	record.long_gun_stances.assign(stances)
	record.stock_inertia = inertia
	record.motion = motion_values
	record.defaults = parsed
	return record


static func _settings(value: Variant, label: String, problems: Array[String]) -> Dictionary:
	if not (value is Dictionary):
		problems.append(label + " must be an object")
		return {}
	var row: Dictionary = value
	var result: Dictionary = {}
	for key: String in SETTING_BOUNDS:
		var bounds: Array = SETTING_BOUNDS[key]
		var item: Variant = row.get(key, null)
		if bounds.is_empty():
			if not (item is bool): problems.append("%s.%s must be a bool" % [label, key])
			else: result[key] = item
		elif not (item is float or item is int) or not is_finite(float(item)) or float(item) < float(bounds[0]) or float(item) > float(bounds[1]):
			problems.append("%s.%s must be a number in %s..%s" % [label, key, bounds[0], bounds[1]])
		else:
			result[key] = float(item)
	for key: Variant in row:
		if not SETTING_BOUNDS.has(key): problems.append("%s has an unknown key %s" % [label, key])
	return result


static func _numbers(value: Variant, bounds_by_key: Dictionary, label: String, problems: Array[String]) -> Dictionary:
	if not (value is Dictionary):
		problems.append(label + " must be an object")
		return {}
	var result: Dictionary = {}
	for key: String in bounds_by_key:
		var item: Variant = (value as Dictionary).get(key, null)
		var bounds: Array = bounds_by_key[key]
		if not (item is float or item is int) or not is_finite(float(item)) or float(item) < float(bounds[0]) or float(item) > float(bounds[1]):
			problems.append("%s.%s must be a number in %s..%s" % [label, key, bounds[0], bounds[1]])
		else:
			result[key] = float(item)
	return result
