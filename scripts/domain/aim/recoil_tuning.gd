extends RefCounted
## The bounds and steps of the two session recoil settings. Strength scales the angle
## (0 none, 1 original); recovery speeds up (>1) or slows (<1) what follows the kick's peak.
## Networked play always uses the defaults.

const DEFAULT := 1.0
const STRENGTH_MIN := 0.0
const STRENGTH_MAX := 2.0
const STRENGTH_STEP := 0.1
const RECOVERY_MIN := 0.25
const RECOVERY_MAX := 2.0
const RECOVERY_STEP := 0.25


static func clamp_strength(value: float) -> float:
	return clampf(value, STRENGTH_MIN, STRENGTH_MAX) if is_finite(value) else DEFAULT


static func clamp_recovery(value: float) -> float:
	return clampf(value, RECOVERY_MIN, RECOVERY_MAX) if is_finite(value) else DEFAULT


## "" when `value` is a finite number within bounds, else the config error.
static func strength_error(value: Variant) -> String:
	return "" if _within(value, STRENGTH_MIN, STRENGTH_MAX) else "invalid_recoil_strength"


static func recovery_error(value: Variant) -> String:
	return "" if _within(value, RECOVERY_MIN, RECOVERY_MAX) else "invalid_recoil_recovery"


static func _within(value: Variant, low: float, high: float) -> bool:
	return (value is float or value is int) and is_finite(float(value)) and float(value) >= low and float(value) <= high
