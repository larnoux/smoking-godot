extends RefCounted
## The one conversion between Godot space (metres, Y up) and the original's source space (Quake
## units, Z up, +X forward at yaw 0, +Y left; (PITCH, YAW, ROLL) in degrees, yaw counter-clockwise
## from above, pitch positive DOWN). Points use the map loader's convention, godot = (-x, z, y) / 32,
## so a converted point lands on the wall the original's trace hit. An actor's `rotation.y` of
## `yaw` is a source yaw of `yaw - 90` degrees. An actor's `global_position` is its feet; the
## source player origin (`trBase`) is the box's middle, 24 units higher (bg_public.h:142).

const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

const UNITS_PER_METRE: float = 32.0
## bg_public.h MINS_Z.
const ORIGIN_ABOVE_FEET_UNITS: float = 24.0
const ORIGIN_ABOVE_FEET_METRES: float = ORIGIN_ABOVE_FEET_UNITS / UNITS_PER_METRE


static func point(godot_point: Vector3) -> Vector3:
	return MapEntityBody.to_source(godot_point)


static func godot_point(source_point: Vector3) -> Vector3:
	return MapEntityBody.to_godot(source_point)


## A velocity or direction: the axes of `point`, no offset.
static func vector(godot_vector: Vector3) -> Vector3:
	return SourceAxes.to_source(godot_vector, UNITS_PER_METRE)


static func godot_vector(source_vector: Vector3) -> Vector3:
	return SourceAxes.to_port(source_vector, UNITS_PER_METRE)


static func actor_origin(feet: Vector3) -> Vector3:
	# `point` written out: this runs for every participant every turn.
	return Vector3(-feet.x * UNITS_PER_METRE, feet.z * UNITS_PER_METRE, feet.y * UNITS_PER_METRE + ORIGIN_ABOVE_FEET_UNITS)


static func feet_of_origin(source_origin: Vector3) -> Vector3:
	return godot_point(source_origin) - Vector3.UP * (ORIGIN_ABOVE_FEET_UNITS / UNITS_PER_METRE)


## Degrees in [0, 360).
static func yaw(godot_yaw: float) -> float:
	return fposmod(rad_to_deg(godot_yaw) - 90.0, 360.0)


static func godot_yaw(source_yaw: float) -> float:
	return deg_to_rad(source_yaw + 90.0)


static func pitch(godot_pitch: float) -> float:
	return -rad_to_deg(godot_pitch)


static func godot_pitch(source_pitch: float) -> float:
	return -deg_to_rad(source_pitch)
