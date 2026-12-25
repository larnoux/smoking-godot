extends RefCounted
## The port approximates hearing by distance without wall attenuation, allowing bots
## to investigate unseen sounds. The original uses broadcast events.

const REFERENCE_DISTANCE_M: float = 10.0
const HEARING_THRESHOLD: float = 0.15

## Far past the gunshot: an explosion should turn the whole street.
const LOUDNESS_EXPLOSION: float = 2.5
const LOUDNESS_GUNSHOT: float = 1.0
const LOUDNESS_RUN_STEP: float = 0.35
## Carries far enough to betray someone reloading behind cover.
const LOUDNESS_RELOAD: float = 0.25
const LOUDNESS_WALK_STEP: float = 0.18
const LOUDNESS_SILENT: float = 0.0

## Metres of travel between footfalls: by distance, not time, so a slower actor makes fewer noises.
const STRIDE_METRES: float = 1.9
const MEMORY_MS: int = 1500


## Crouching is silent, which makes crouch a real choice rather than only a hitbox change.
static func step_loudness(crouched: bool, walking: bool) -> float:
	if crouched:
		return LOUDNESS_SILENT
	return LOUDNESS_WALK_STEP if walking else LOUDNESS_RUN_STEP


static func perceived_loudness(loudness: float, distance: float) -> float:
	if loudness <= 0.0:
		return 0.0
	var separation: float = maxf(0.0, distance)
	return loudness * REFERENCE_DISTANCE_M / (REFERENCE_DISTANCE_M + separation)


static func is_audible(loudness: float, distance: float) -> bool:
	return perceived_loudness(loudness, distance) >= HEARING_THRESHOLD


## Furthest distance at which this loudness is still noticed, 0.0 when it never is.
static func audible_radius(loudness: float) -> float:
	if loudness < HEARING_THRESHOLD:
		return 0.0
	return REFERENCE_DISTANCE_M * (loudness / HEARING_THRESHOLD - 1.0)


static func is_current(emitted_ms: int, now_ms: int) -> bool:
	return emitted_ms >= 0 and now_ms - emitted_ms <= MEMORY_MS
