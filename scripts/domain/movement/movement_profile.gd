## Scale and shape data for the movement adapters, in metres. Production builds it from
## `config/movement.cfg` (`movement_settings_loader.gd`'s `profile()`). The initialisers
## must equal the shipped file's values, so a profile built directly matches it.
extends RefCounted


const METRES_PER_LEGACY_UNIT: float = 1.0 / 32.0

# Smokin' Guns 1.1 at 633725a6: bg_pmove.c:50-67,542-592,956-970 and bg_local.h:27-45.
var run_speed: float = 200.0 * METRES_PER_LEGACY_UNIT
var walk_speed: float = 100.0 * METRES_PER_LEGACY_UNIT
var crouch_speed: float = 100.0 * METRES_PER_LEGACY_UNIT
var reload_speed: float = 150.0 * METRES_PER_LEGACY_UNIT
var gravity: float = 900.0 * METRES_PER_LEGACY_UNIT
var jump_speed: float = 270.0 * METRES_PER_LEGACY_UNIT
var ground_acceleration: float = 8.4
var air_acceleration: float = 1.0
var ground_friction: float = 6.0
var stop_speed: float = 20.0 * METRES_PER_LEGACY_UNIT
var floor_snap_length: float = 0.25 * METRES_PER_LEGACY_UNIT
var max_walkable_angle_degrees: float = rad_to_deg(acos(0.7))
var step_height: float = 22.0 * METRES_PER_LEGACY_UNIT
var standing_height: float = 52.0 * METRES_PER_LEGACY_UNIT
var crouching_height: float = 36.0 * METRES_PER_LEGACY_UNIT
var body_width: float = 28.0 * METRES_PER_LEGACY_UNIT
var standing_eye_height: float = 50.0 * METRES_PER_LEGACY_UNIT
var crouching_eye_height: float = 36.0 * METRES_PER_LEGACY_UNIT


func standing_box_size() -> Vector3:
	return Vector3(body_width, standing_height, body_width)


func airborne_crouch_clearance() -> float:
	return standing_height - crouching_height
