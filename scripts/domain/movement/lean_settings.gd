extends RefCounted
## Every tunable of leaning, in one validated record. The eye slides sideways, drops and
## rolls while the feet stay put, and the shot leaves from that moved eye.
## Smokin' Guns 1.1 has no lean: every value is an intentional port addition, and
## `enabled` turns it all off.

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")

const BoundedConfig = preload("res://scripts/domain/settings/bounded_config.gd")
const PATH := "res://config/lean.cfg"
const SECTION := "lean"

## Half the 28-unit body width, in source units: an eye that travels further could see and
## fire from outside its own hitbox. Repeats the profile's width; the lean rules suite checks
## the two agree.
const MAX_DISTANCE_UNITS: float = 14.0

## "No distance was chosen": a host leaves `config/lean.cfg` alone. The record never holds it.
const UNSET_DISTANCE: float = -1.0

## In source units; a standing body bends 20° to carry the eye this far. The angle is not
## stored because it follows from this over the waist-to-eye lever.
const DEFAULT_DISTANCE_UNITS: float = 5.1

## key: [default, minimum, maximum, optional type (default `float`)]. `bounded_config.gd` lays
## each onto the same-named `var`, so a key added here needs nothing else.
const BOUNDS := {
	"enabled": [1.0, 0.0, 1.0, "bool"],
	"distance_units": [DEFAULT_DISTANCE_UNITS, 0.0, MAX_DISTANCE_UNITS],
	"drop_units": [3.0, 0.0, 12.0],
	"roll_degrees": [14.0, 0.0, 45.0],
	"transition_seconds": [0.15, 0.0, 1.0],
	"body_pivot_units": [33.0, 0.0, 48.0],
	"crouch_pivot_units": [16.0, 0.0, 48.0],
}

## The controls catalogue keeps Q and E free for these by putting `use` on F and `last_weapon` on X.
const DEFAULT_LEFT_KEY: Key = KEY_Q
const DEFAULT_RIGHT_KEY: Key = KEY_E

var enabled := true
var lean_left_key: Key = DEFAULT_LEFT_KEY
var lean_right_key: Key = DEFAULT_RIGHT_KEY
## Sideways travel and drop of the eye at full lean, in source units.
var distance_units := DEFAULT_DISTANCE_UNITS
var drop_units := 3.0
## Zero seconds snaps.
var roll_degrees := 14.0
var transition_seconds := 0.15
## The hinge height above the feet, in source units: everything above turns, the legs stay.
## It must name the drawn model's MD3 `tag_torso` (about 32-33 standing, 15-16 crouched), or
## `body_tilt` solves the bend against the wrong place and the drawn head lands off the eye.
var body_pivot_units := 33.0
var crouch_pivot_units := 16.0
var rejected: Array[String] = []

## "" for a distance inside MAX_DISTANCE_UNITS or UNSET_DISTANCE; otherwise the error a host
## returns from `configure`.
static func distance_error(value: Variant) -> String:
	if not (value is float or value is int):
		return "invalid_lean_distance"
	var number := float(value)
	if not is_finite(number):
		return "invalid_lean_distance"
	if is_equal_approx(number, UNSET_DISTANCE):
		return ""
	return "" if number >= 0.0 and number <= MAX_DISTANCE_UNITS else "invalid_lean_distance"


## The key table comes in as callables so this stays free of the engine's `OS`:
## `find_key(name: String) -> Key` (KEY_NONE when unknown) and `key_name(code: Key) -> String`.
static func from_config(file: ConfigFile, find_key: Callable, key_name: Callable) -> RefCounted:
	var settings := new()
	settings.rejected = BoundedConfig.apply(file, SECTION, BOUNDS, settings)
	settings.lean_left_key = settings._read_key_with(file, "lean_left_key", DEFAULT_LEFT_KEY, find_key, key_name)
	settings.lean_right_key = settings._read_key_with(file, "lean_right_key", DEFAULT_RIGHT_KEY, find_key, key_name)
	# One key on both directions would silently cost the player a direction.
	if settings.lean_left_key == settings.lean_right_key:
		settings.rejected.append("lean_left_key and lean_right_key are the same key; using the defaults")
		settings.lean_left_key = DEFAULT_LEFT_KEY
		settings.lean_right_key = DEFAULT_RIGHT_KEY
	return settings


func lateral_metres() -> float:
	return distance_units * MovementProfile.METRES_PER_LEGACY_UNIT


func drop_metres() -> float:
	return drop_units * MovementProfile.METRES_PER_LEGACY_UNIT


func roll_radians() -> float:
	return deg_to_rad(roll_degrees)


func pivot_units(crouched: bool = false) -> float:
	return crouch_pivot_units if crouched else body_pivot_units


func pivot_metres(crouched: bool = false) -> float:
	return pivot_units(crouched) * MovementProfile.METRES_PER_LEGACY_UNIT


## Standing only; prefer `pivot_metres(crouched)`, as a crouched body bends much lower.
func body_pivot_metres() -> float:
	return pivot_metres(false)


func _read_key_with(file: ConfigFile, key: String, fallback: Key, find_key: Callable, key_name: Callable) -> Key:
	var value: Variant = file.get_value(SECTION, key, "")
	if not (value is String or value is StringName):
		rejected.append("%s is not a key name; using %s" % [key, key_name.call(fallback)])
		return fallback
	var name_text := String(value).strip_edges()
	if name_text.is_empty():
		return fallback
	var code: Key = find_key.call(name_text)
	if code == KEY_NONE:
		rejected.append("%s is not a key Godot knows: %s; using %s" % [key, name_text, key_name.call(fallback)])
		return fallback
	return code
