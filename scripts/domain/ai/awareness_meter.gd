extends RefCounted
## Accumulate awareness per observer and target on a 0–1 scale using distance, view and
## activity. Suspicion prompts investigation. Only ALERTED counts as a sighting.

const SUSPICIOUS: float = 0.35
const ALERTED: float = 1.0

## Seconds to go from nothing to alerted under ideal conditions: close, centred in
## view, target running. Everything else is slower than this.
const FASTEST_SECONDS: float = 0.12
## Seconds of continuous non-perception to fall from alerted back to nothing.
const DECAY_SECONDS: float = 2.5

## Beyond this the distance factor has bottomed out; it never reaches zero, so a
## target in the open is always eventually noticed however far away it is.
const FAR_METRES: float = 60.0
const MIN_DISTANCE_FACTOR: float = 0.12

## Angular falloff. A target dead centre is seen fastest; one at the very edge of
## the cone is caught by peripheral vision, which is slow but not blind.
const MIN_ANGLE_FACTOR: float = 0.25

const MOVING_FACTOR: float = 1.0
const WALKING_FACTOR: float = 0.65
const STILL_FACTOR: float = 0.4
const CROUCHED_MULTIPLIER: float = 0.55


## Rate in awareness units per second for a perceivable target, or 0.0 when nothing
## is perceivable. `cone_cosine` is the dot product of the observer's facing with the
## direction to the target; `cone_limit_cosine` is the edge of its view cone.
static func gain_per_second(distance: float, cone_cosine: float, cone_limit_cosine: float, moving: bool, walking: bool, crouched: bool) -> float:
	if cone_cosine < cone_limit_cosine:
		return 0.0
	var base: float = ALERTED / maxf(FASTEST_SECONDS, 0.0001)
	return base * distance_factor(distance) * angle_factor(cone_cosine, cone_limit_cosine) * motion_factor(moving, walking, crouched)


## Falls from 1.0 up close towards MIN_DISTANCE_FACTOR, never to zero.
static func distance_factor(distance: float) -> float:
	var span: float = clampf(maxf(distance, 0.0) / FAR_METRES, 0.0, 1.0)
	return lerpf(1.0, MIN_DISTANCE_FACTOR, span)


## 1.0 dead ahead, MIN_ANGLE_FACTOR at the edge of the cone.
static func angle_factor(cone_cosine: float, cone_limit_cosine: float) -> float:
	if cone_cosine >= 1.0:
		return 1.0
	var span: float = 1.0 - clampf(cone_limit_cosine, -0.999, 0.999)
	if span <= 0.0:
		return 1.0
	var into_cone: float = clampf((cone_cosine - cone_limit_cosine) / span, 0.0, 1.0)
	return lerpf(MIN_ANGLE_FACTOR, 1.0, into_cone)


static func motion_factor(moving: bool, walking: bool, crouched: bool) -> float:
	var factor: float = STILL_FACTOR
	if moving:
		factor = WALKING_FACTOR if walking else MOVING_FACTOR
	return factor * (CROUCHED_MULTIPLIER if crouched else 1.0)


## Advances one pair's awareness. `perceivable` is whether sight actually reached the
## target this step, so cover and the view cone still decide if anything accrues.
static func advance(current: float, gain: float, perceivable: bool, delta_seconds: float) -> float:
	if delta_seconds <= 0.0:
		return clampf(current, 0.0, ALERTED)
	if perceivable and gain > 0.0:
		return clampf(current + gain * delta_seconds, 0.0, ALERTED)
	return clampf(current - (ALERTED / maxf(DECAY_SECONDS, 0.0001)) * delta_seconds, 0.0, ALERTED)


## "unaware", "suspicious" or "alerted".
static func state_for(awareness: float) -> String:
	if awareness >= ALERTED:
		return "alerted"
	if awareness >= SUSPICIOUS:
		return "suspicious"
	return "unaware"


## Seconds from nothing to alerted at a steady gain, or -1.0 when never noticed.
static func seconds_to_alerted(gain: float) -> float:
	if gain <= 0.0:
		return -1.0
	return ALERTED / gain
