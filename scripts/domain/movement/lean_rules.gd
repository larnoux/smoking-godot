extends RefCounted
## What a lean is, without nodes: a fraction from -1 (left) to +1 (right) that walks toward the
## input at a constant rate, and a hinge at the waist that turns the upper body and the hit
## model's PART_UPPER and PART_HEAD while the legs stay put. Walls reach it only through
## `limited_by_clearance`. An intentional port addition; Smokin' Guns 1.1 has no lean.

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")


## Both keys held cancel out, rather than the newer key winning.
static func axis(lean_left: bool, lean_right: bool) -> float:
	return float(int(lean_right) - int(lean_left))


## `allowed` false walks back toward upright rather than snapping there.
static func advance(
	current: float, input: float, allowed: bool, transition_seconds: float, delta: float
) -> float:
	var held := clampf(input, -1.0, 1.0) if is_finite(input) else 0.0
	var target := held if allowed else 0.0
	var from := current if is_finite(current) else 0.0
	if transition_seconds <= 0.0 or not is_finite(transition_seconds):
		return target
	return move_toward(from, target, delta / transition_seconds)


## `clearance` is the clear fraction of the way out to the asked-for eye. Applied to the held
## fraction, not only to what is drawn, so the shot and the view agree on where the eye is.
static func limited_by_clearance(fraction: float, clearance: float) -> float:
	var clear := clampf(clearance, 0.0, 1.0) if is_finite(clearance) else 0.0
	var held := fraction if is_finite(fraction) else 0.0
	return held * clear


## An offset to add to the upright eye, in the body's axes (+X right, -Y down). `stance_scale`
## makes a crouched body lean the same angle, not the same distance, keeping it inside its box.
static func eye_offset(fraction: float, settings: RefCounted, stance_scale: float = 1.0) -> Vector3:
	var lean := clampf(fraction, -1.0, 1.0) if is_finite(fraction) else 0.0
	var scale := clampf(stance_scale, 0.0, 1.0) if is_finite(stance_scale) else 1.0
	return Vector3(
		lean * settings.lateral_metres() * scale,
		-absf(lean) * settings.drop_metres() * scale,
		0.0
	)


static func stance_scale(eye_height: float, standing_eye_height: float) -> float:
	if standing_eye_height <= 0.0 or not is_finite(eye_height) or not is_finite(standing_eye_height):
		return 1.0
	return clampf(eye_height / standing_eye_height, 0.0, 1.0)


## Godot's camera looks down -Z, so tipping the head right is a negative roll. A feel choice,
## unlike `body_tilt`: it reaches nobody else.
static func camera_roll(fraction: float, settings: RefCounted) -> float:
	var lean := clampf(fraction, -1.0, 1.0) if is_finite(fraction) else 0.0
	return -lean * settings.roll_radians()


## The bend about the waist that carries the head onto the leaned eye, positive to the right.
## Not a preference: others shoot the drawn body while bullets leave the eye. The head stops a
## few centimetres short, as the hinge keeps it at its own distance from the waist.
static func body_tilt(
	fraction: float, settings: RefCounted, eye_height: float, stance_scale: float = 1.0,
	crouched: bool = false
) -> float:
	if not is_finite(eye_height):
		return 0.0
	var offset: Vector3 = eye_offset(fraction, settings, stance_scale)
	var lever: float = eye_height + offset.y - settings.pivot_metres(crouched)
	if lever <= 0.0:
		return 0.0
	return atan2(offset.x, lever)


## The tilt every host hands a character view, so all hosts lean a body by the same angle.
## A crouched body bends at its lower waist: a shorter reach and a gentler bend.
static func pose_tilt(
	fraction: float, settings: RefCounted, profile: RefCounted, crouched: bool
) -> float:
	var eye: float = profile.crouching_eye_height if crouched else profile.standing_eye_height
	return body_tilt(
		fraction, settings, eye, stance_scale(eye, profile.standing_eye_height), crouched
	)


## A standing body's bend at full lean, in degrees: what the menu asks the player for.
static func bend_degrees(settings: RefCounted, profile: RefCounted) -> float:
	return rad_to_deg(pose_tilt(1.0, settings, profile, false))


## The inverse of `bend_degrees`: the `distance_units` that bends a standing body by `degrees`.
## It takes the drop off the lever exactly as `body_tilt` does, so the round trip is exact.
static func distance_for_bend(degrees: float, settings: RefCounted, profile: RefCounted) -> float:
	if not is_finite(degrees) or degrees <= 0.0:
		return 0.0
	var lever: float = (
		profile.standing_eye_height - settings.drop_metres() - settings.pivot_metres(false)
	)
	if lever <= 0.0:
		return 0.0
	var metres: float = lever * tan(deg_to_rad(minf(degrees, 89.0)))
	return metres / MovementProfile.METRES_PER_LEGACY_UNIT


## The one placement of a leaning upper body, shared by the drawn body and the hit model: a turn
## by `tilt` (positive right) about the line through `pivot` along `forward`. In any right-handed
## frame with up up, so both frames get the same body.
static func tilt_transform(tilt: float, forward: Vector3, pivot: Vector3) -> Transform3D:
	if not is_finite(tilt) or is_zero_approx(tilt) or forward.is_zero_approx():
		return Transform3D.IDENTITY
	var turn := Basis(forward.normalized(), tilt)
	return Transform3D(turn, pivot - turn * pivot)


## The turn of the upper half only, in a body's Godot frame (feet at the origin, facing -Z,
## +X right, bending `pivot` metres up). The legs take no turn, so the feet stay put.
static func upper_transform(tilt: float, pivot: float) -> Transform3D:
	return tilt_transform(tilt, Vector3.FORWARD, Vector3(0.0, pivot, 0.0))


## The whole upright box merged with its turned upper half, in the lean's plane (x across, y up,
## any unit). Not just legs plus upper half: the real waist joint moves off the configured pivot
## as the legs animate, and a tighter bound could clip a visible shoulder from a shot.
static func tilted_box_bounds(tilt: float, pivot: float, half_width: float, bottom: float, top: float) -> Rect2:
	var upright := Rect2(-half_width, bottom, 2.0 * half_width, top - bottom)
	var upper: Rect2 = upper_box_bounds(tilt, pivot, half_width, top)
	return upright if upper.size == Vector2.ZERO else upright.merge(upper)


## Empty for an upright body or a pivot at or above `top`.
static func upper_box_bounds(tilt: float, pivot: float, half_width: float, top: float) -> Rect2:
	var turn: Transform3D = upper_transform(tilt, pivot)
	if turn == Transform3D.IDENTITY or pivot >= top:
		return Rect2()
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for across: float in [-half_width, half_width]:
		for up: float in [pivot, top]:
			var corner: Vector3 = turn * Vector3(across, up, 0.0)
			low = Vector2(minf(low.x, corner.x), minf(low.y, corner.y))
			high = Vector2(maxf(high.x, corner.x), maxf(high.y, corner.y))
	return Rect2(low, high - low)


## How far sideways the body's edge reaches at `height` once hinged; below the pivot, `half_width`.
static func tilted_offset(tilt: float, pivot: float, height: float, half_width: float) -> float:
	var lever: float = height - pivot
	if lever <= 0.0:
		return half_width
	return lever * sin(tilt) + half_width * cos(tilt)
