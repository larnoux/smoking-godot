extends RefCounted
## Apply lead, stock pivot, sliders and turn sway in eye space to both model and bores.
## Use radians (yaw left, pitch up) and metres unless marked cm. The lab shares this order.

## 1 degree, the hand-over half-width at zero stock angle. Across it the two pivots' origins
## differ by at most |angle| * |front - shouldered| (4 cm): short, never a jump.
const DIRECTIONAL_BAND_RAD := 0.017453292519943295
const TURN_SWAY_CAP_CM := 3.0
## The most negative stock angle (yaw, pitch; degrees) each rifle keeps in sights, so the
## butt and arm never swing across the eye.
const RIFLE_STOCK_CAP_DEG: Dictionary = {
	"wp_winchester66": Vector2(2.3, 1.0),
	"wp_lightning": Vector2(2.3, 1.0),
	"wp_sharps": Vector2(2.3, 1.0),
}
## Every stage off.
const ORIGINAL := {"rifle_arm_clearance": false, "stock_pivot_rear": false, "stock_pivot_directional": false,
	"hip_lower_cm": 0.0, "hip_centre_cm": 0.0, "sights_closeness_cm": 0.0,
	"right_pivot_kept_pct": 0.0, "down_pivot_kept_pct": 0.0, "turn_sway_cm_per_deg": 0.0,
	"turn_sway_cap_cm": TURN_SWAY_CAP_CM}


## Rifle arm clearance; camera and lead integration and the neutral calibration are untouched.
static func effective_stock_angle(weapon_id: String, combined: Vector2, ads: float) -> Vector2:
	if not RIFLE_STOCK_CAP_DEG.has(weapon_id) or ads <= 0.0 or combined == Vector2.ZERO:
		return combined
	var caps: Vector2 = RIFLE_STOCK_CAP_DEG[weapon_id]
	var saturated := combined
	# Independent axes avoid a pitch-driven yaw swing at a quadrant gate.
	# Both branches meet identity with slope 1 at zero; slope stays in [0,1].
	if combined.x < 0.0:
		var cap_x := deg_to_rad(caps.x)
		saturated.x = -cap_x * tanh(-combined.x / cap_x)
	if combined.y < 0.0:
		var cap_y := deg_to_rad(caps.y)
		saturated.y = -cap_y * tanh(-combined.y / cap_y)
	return combined.lerp(saturated, smoothstep(0.0, 1.0, ads))


## Where the calibrated full-sights pose places the eye; `eye_relief` is in source units.
static func shouldered_point(rear_sight: Vector3, front_sight: Vector3, eye_relief: float) -> Vector3:
	return rear_sight - (front_sight - rear_sight).normalized() * eye_relief


## `asset` is already lead-corrected. Off, at hip, or with no shouldered point: the front sight.
static func stock_pivot(asset: Transform3D, front: Vector3, rear: Variant, ads: float, rear_enabled: bool) -> Vector3:
	var front_eye: Vector3 = asset * front
	var weight := smoothstep(0.0, 1.0, ads)
	if not rear_enabled or not (rear is Vector3) or weight <= 0.0:
		return front_eye
	return front_eye.lerp(asset * (rear as Vector3), weight)


## Right and down pivot at the shouldered point, left and up at the front sight. `kept` (0-1,
## x right, y down) touches only right and down, and kept 0 multiplies by exactly 1.
static func directional_weights(angle: Vector2, ads: float, kept := Vector2.ZERO) -> Vector2:
	var raised := smoothstep(0.0, 1.0, ads)
	var weights := Vector2(smoothstep(-DIRECTIONAL_BAND_RAD, DIRECTIONAL_BAND_RAD, -angle.x),
		smoothstep(-DIRECTIONAL_BAND_RAD, DIRECTIONAL_BAND_RAD, -angle.y)) * raised
	if kept.x != 0.0: weights.x *= 1.0 - kept.x * smoothstep(0.0, DIRECTIONAL_BAND_RAD, -angle.x)
	if kept.y != 0.0: weights.y *= 1.0 - kept.y * smoothstep(0.0, DIRECTIONAL_BAND_RAD, -angle.y)
	return weights


## Yaw about its own pivot after pitch about its own (Ry * Rx). Equal weights take the
## single-pivot expression, so those poses equal the single-pivot modes bitwise.
static func directional_stock_transform(asset: Transform3D, front: Vector3, rear: Variant, ads: float, angle: Vector2, kept: Vector2) -> Transform3D:
	var front_eye: Vector3 = asset * front
	var weights := directional_weights(angle, ads, kept) if rear is Vector3 else Vector2.ZERO
	var yaw := Basis(Vector3.UP, angle.x)
	var pitch := Basis(Vector3.RIGHT, angle.y)
	if weights.x == weights.y:
		var pivot := front_eye if weights.x <= 0.0 else front_eye.lerp(asset * (rear as Vector3), weights.x)
		var stock_basis := yaw * pitch
		return Transform3D(stock_basis, pivot - stock_basis * pivot)
	var rear_eye: Vector3 = asset * (rear as Vector3)
	var pivot_yaw := front_eye.lerp(rear_eye, weights.x)
	var pivot_pitch := front_eye.lerp(rear_eye, weights.y)
	return Transform3D(yaw, pivot_yaw - yaw * pivot_yaw) * Transform3D(pitch, pivot_pitch - pitch * pivot_pitch)


## The full lead over the bounded one; identity in the game, whose lead is already bounded.
static func lead_correction(lead: Vector2, bounded_lead: Vector2) -> Transform3D:
	var full := Basis(Vector3.UP, lead.x) * Basis(Vector3.RIGHT, lead.y)
	var original := Basis(Vector3.UP, bounded_lead.x) * Basis(Vector3.RIGHT, bounded_lead.y)
	return Transform3D(full * original.inverse(), Vector3.ZERO)


## After the lead correction. `base` is the simulation's asset_to_eye; `front` and `rear` are
## asset-space points, `rear` possibly null.
static func stock_stage(base: Transform3D, weapon_id: String, ads: float, motion: Dictionary, front: Vector3, rear: Variant, settings: Dictionary) -> Transform3D:
	var lead: Vector2 = motion.get("lead", Vector2.ZERO)
	var correction := lead_correction(lead, motion.get("bounded_lead", Vector2.ZERO))
	var asset: Transform3D = correction * base
	var stock_angle: Vector2 = motion.get("stock", Vector2.ZERO)
	stock_angle += lead * float(motion.get("shoulder_ratio", 0.18)) * ads
	if bool(settings.get("rifle_arm_clearance", false)):
		stock_angle = effective_stock_angle(weapon_id, stock_angle, ads)
	if bool(settings.get("stock_pivot_directional", false)):
		var kept := Vector2(float(settings.get("right_pivot_kept_pct", 0.0)), float(settings.get("down_pivot_kept_pct", 0.0))) * 0.01
		return directional_stock_transform(asset, front, rear, ads, stock_angle, kept) * correction
	var pivot := stock_pivot(asset, front, rear, ads, bool(settings.get("stock_pivot_rear", false)))
	var stock_basis := Basis(Vector3.UP, stock_angle.x) * Basis(Vector3.RIGHT, stock_angle.y)
	return Transform3D(stock_basis, pivot - stock_basis * pivot) * correction


## Closeness runs along the eye-to-front-sight line, so the full sight picture stays
## aligned. A null `front` is the asset origin.
static func pose_offset(asset: Transform3D, front: Variant, ads: float, settings: Dictionary) -> Vector3:
	var raised := smoothstep(0.0, 1.0, ads)
	var front_eye: Vector3 = asset * (front as Vector3) if front is Vector3 else asset.origin
	var side := -1.0 if front_eye.x < 0.0 else 1.0
	var offset := Vector3(-side * float(settings.get("hip_centre_cm", 0.0)), -float(settings.get("hip_lower_cm", 0.0)), 0.0) * (0.01 * (1.0 - raised))
	var closeness := float(settings.get("sights_closeness_cm", 0.0))
	if closeness != 0.0 and front_eye.length() > 0.0:
		offset -= front_eye.normalized() * (closeness * 0.01 * raised)
	return offset


static func has_pose_offset(settings: Dictionary) -> bool:
	return float(settings.get("hip_lower_cm", 0.0)) != 0.0 or float(settings.get("hip_centre_cm", 0.0)) != 0.0 or float(settings.get("sights_closeness_cm", 0.0)) != 0.0


## Opposite to the turn, from the transient stock inertia only, not the shoulder share.
## Saturates at `cap_cm`; weighted by ads, so hip is unchanged.
static func turn_sway_offset(stock: Vector2, ads: float, gain_cm_per_deg: float, cap_cm: float) -> Vector3:
	var raw := Vector2(rad_to_deg(stock.x), -rad_to_deg(stock.y)) * gain_cm_per_deg
	var length := raw.length()
	if length <= 0.0 or cap_cm <= 0.0: return Vector3.ZERO
	var shown := raw * (cap_cm * tanh(length / cap_cm) / length) * (0.01 * smoothstep(0.0, 1.0, ads))
	return Vector3(shown.x, shown.y, 0.0)


## `T` in `T * base`, which every bore takes too. Sliders and sway act on a single gun only,
## as in the lab.
static func transform(base: Transform3D, weapon_id: String, hand: String, ads: float, motion: Dictionary, front: Variant, rear: Variant, settings: Dictionary) -> Transform3D:
	var result := Transform3D.IDENTITY
	if front is Vector3:
		result = stock_stage(base, weapon_id, ads, motion, front, rear, settings)
	if hand == "single" and has_pose_offset(settings):
		result.origin += pose_offset(result * base, front, ads, settings)
	if hand == "single" and float(settings.get("turn_sway_cm_per_deg", 0.0)) != 0.0:
		result.origin += turn_sway_offset(motion.get("stock", Vector2.ZERO), ads, float(settings.get("turn_sway_cm_per_deg", 0.0)), float(settings.get("turn_sway_cap_cm", TURN_SWAY_CAP_CM)))
	return result


## The transient angle the gun lags a turn by; `turn` is this step's view turn.
static func step_stock(stock: Vector2, turn: Vector2, delta: float, ads_weight: float, values: Dictionary) -> Vector2:
	if not turn.is_finite() or not is_finite(delta) or delta <= 0.0:
		return stock
	var ads := clampf(ads_weight, 0.0, 1.0)
	var maximum := deg_to_rad(lerpf(float(values.get("hip_lag_deg", 8.0)), float(values.get("ads_lag_deg", 6.0)), ads))
	var target := (turn / delta / deg_to_rad(90.0) * maximum).limit_length(maximum)
	var tau := lerpf(float(values.get("hip_tau_s", 0.22)), float(values.get("ads_tau_s", 0.18)), ads)
	return stock.lerp(target, 1.0 - exp(-delta / tau))
