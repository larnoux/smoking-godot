extends RefCounted
## Use the match half-angle in degrees before raycasts or awareness. Noise prompts
## investigation only, unlike InFieldOfVision (ai_dmq3.c:3022-3064).

## The source's close-range acquisition angle (`BotFindEnemy`, ai_dmq3.c:3386-3393).
const DEFAULT_DEGREES: float = 100.0
## The arc the player's screen shows: Godot's 75 degree vertical field of view at 16:9.
const SCREEN_DEGREES: float = 53.75
const MIN_DEGREES: float = 10.0
## 180 either side is all round: nothing is ever culled by angle.
const MAX_DEGREES: float = 180.0

## What the menu offers, narrowest first. Degrees either side.
const CHOICES: Array[float] = [SCREEN_DEGREES, 75.0, DEFAULT_DEGREES, 135.0, MAX_DEGREES]


## The dot product a direction must reach to be inside the cone. Falls through zero
## at 90 degrees and reaches -1 at 180, where every direction is inside.
static func cosine(degrees: float) -> float:
	return cos(deg_to_rad(clamp_degrees(degrees)))


static func clamp_degrees(degrees: float) -> float:
	if not is_finite(degrees):
		return DEFAULT_DEGREES
	return clampf(degrees, MIN_DEGREES, MAX_DEGREES)


## "" when the value may be used as supplied, otherwise why it may not. Hosts
## validate rather than silently clamp, so a typo in a config is visible.
static func error(value: Variant) -> String:
	if value is int:
		value = float(value)
	if not value is float or not is_finite(value):
		return "invalid_sight_cone_degrees"
	if float(value) < MIN_DEGREES or float(value) > MAX_DEGREES:
		return "invalid_sight_cone_degrees"
	return ""


## Both numbers appear because "the cone" is said both ways.
static func label(degrees: float) -> String:
	var each_side: float = clamp_degrees(degrees)
	if is_equal_approx(each_side, MAX_DEGREES):
		return "All round (180° each side)"
	var suffix: String = ""
	if is_equal_approx(each_side, SCREEN_DEGREES):
		suffix = "  (what the screen shows)"
	elif is_equal_approx(each_side, DEFAULT_DEGREES):
		suffix = "  (the original's own arc)"
	return "%.0f° each side — %.0f° across%s" % [each_side, each_side * 2.0, suffix]
