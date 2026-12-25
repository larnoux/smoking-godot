extends RefCounted
## Every tunable of how a body moves and what shape it is, in the original's units (Quake units
## and units per second), so `config/movement.cfg` compares with the source without arithmetic.
## `to_profile` converts to the port's metres; `to_source_params` feeds `source_pmove.gd`.
## Each section has its own holder because `accelerate` is a key of both `[ground]` and `[air]`.

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const WaterMovementRules = preload("res://scripts/domain/movement/water_movement_rules.gd")
const BoundedConfig = preload("res://scripts/domain/settings/bounded_config.gd")

const PATH := "res://config/movement.cfg"

const SECTIONS: Array[String] = ["ground", "air", "fall", "body", "world", "model"]

## The `[world]` defaults, the one place these numbers are written in code; the live values are
## in the config. DEFAULT_GRAVITY (bg_public.h:41) for trajectories (bg_misc.c:2604-2670), and
## the g_gravity (g_main.c:296) SP_func_pendulum reads (g_mover.c:2724).
const TRAJECTORY_GRAVITY := 900.0
const MOVER_GRAVITY := 900.0

## The `SourcePmove.Params` fields no key feeds, with the reason. The settings suite fails for a
## field that is neither here nor filled in `to_source_params`.
const SOURCE_CODE_SIDE := {
	"overclip": "OVERCLIP (bg_local.h:45), the collision response's constant, not a game number",
	"step_up_min_normal": "the literal 0.7 of bg_slidemove.c:259, a property of the step probe",
	"ground_probe": "the 0.25 u probe of PM_GroundTrace (bg_pmove.c:1467), a property of the world's contact tolerance",
	"msec_max": "the longest command PmoveSingle accepts (bg_pmove.c:3889-3896)",
	"snap": "trap_SnapVector after every command (bg_pmove.c:4035), which the original always does",
}

## key: [default, minimum, maximum, optional type]. The ranges are wide; they catch a typo, not a
## poor value. A key needs a `var` on its section's holder and a line in `to_profile` or
## `to_source_params`; the settings suite fails if one is missing.
const GROUND_BOUNDS := {
	"speed": [200.0, 1.0, 2000.0],
	"walk_speed": [100.0, 1.0, 2000.0],
	"crouch_speed": [100.0, 1.0, 2000.0],
	"reload_speed": [150.0, 1.0, 2000.0],
	"accelerate": [8.4, 0.1, 100.0],
	"friction": [6.0, 0.0, 100.0],
	"stop_speed": [20.0, 0.0, 500.0],
	# The original's rules only (to_source_params).
	"walk_axis": [64.0, 1.0, 127.0, "int"],
	"duck_scale": [0.5, 0.05, 1.0],
	"reload_scale": [0.75, 0.05, 1.0],
	"knock_factor": [0.25, 0.0, 1.0],
	"accelerate_gain_1": [1.5, 0.0, 10.0],
	"accelerate_gain_2": [1.6, 0.0, 10.0],
}

const AIR_BOUNDS := {
	"accelerate": [1.0, 0.0, 100.0],
	"gravity": [900.0, 1.0, 10000.0],
	"jump_velocity": [270.0, 0.0, 2000.0],
	"takeoff_scale": [0.75, 0.0, 1.0],
}

const FALL_BOUNDS := {
	"delta_factor": [0.00013, 0.0, 0.1],
	"duck_factor": [0.9, 0.0, 10.0],
	"land_speed": [200.0, 0.0, 2000.0],
	"land_hold_ms": [250.0, 0.0, 5000.0, "int"],
}

## Gravity of what is not a player: changing `[air] gravity` must not move a dropped gun or
## re-time a pendulum.
const WORLD_BOUNDS := {
	"trajectory_gravity": [TRAJECTORY_GRAVITY, 1.0, 10000.0],
	"mover_gravity": [MOVER_GRAVITY, 1.0, 10000.0],
}

## Whether `source_pmove.gd`'s rules or the port's own move a body.
const MODEL_BOUNDS := {
	"original": [0.0, 0.0, 1.0, "bool"],
}

const BODY_BOUNDS := {
	"width": [28.0, 4.0, 128.0],
	"standing_height": [52.0, 8.0, 256.0],
	"crouching_height": [36.0, 8.0, 256.0],
	"standing_eye_height": [50.0, 1.0, 256.0],
	"crouching_eye_height": [36.0, 1.0, 256.0],
	"step_height": [22.0, 0.0, 128.0],
	"min_walk_normal": [0.7, 0.05, 0.99],
	"floor_snap": [0.25, 0.0, 16.0],
}


class Ground extends RefCounted:
	var speed := 200.0
	var walk_speed := 100.0
	var crouch_speed := 100.0
	var reload_speed := 150.0
	var accelerate := 8.4
	var friction := 6.0
	var stop_speed := 20.0
	var walk_axis := 64
	var duck_scale := 0.5
	var reload_scale := 0.75
	var knock_factor := 0.25
	var accelerate_gain_1 := 1.5
	var accelerate_gain_2 := 1.6


class Air extends RefCounted:
	var accelerate := 1.0
	var gravity := 900.0
	var jump_velocity := 270.0
	var takeoff_scale := 0.75


## The `[fall]` section: PM_CrashLand's scale and the hold after a hard landing.
class Fall extends RefCounted:
	var delta_factor := 0.00013
	var duck_factor := 0.9
	var land_speed := 200.0
	var land_hold_ms := 250


class World extends RefCounted:
	var trajectory_gravity := TRAJECTORY_GRAVITY
	var mover_gravity := MOVER_GRAVITY


class Model extends RefCounted:
	var original := false


class Body extends RefCounted:
	var width := 28.0
	var standing_height := 52.0
	var crouching_height := 36.0
	var standing_eye_height := 50.0
	var crouching_eye_height := 36.0
	var step_height := 22.0
	var min_walk_normal := 0.7
	var floor_snap := 0.25


var ground := Ground.new()
var air := Air.new()
var fall := Fall.new()
var body := Body.new()
var world := World.new()
var model := Model.new()
## Each line starts with its section, since `accelerate` exists in two.
var rejected: Array[String] = []


## Empty for an undeclared section.
static func bounds_of(section: String) -> Dictionary:
	match section:
		"ground":
			return GROUND_BOUNDS
		"air":
			return AIR_BOUNDS
		"fall":
			return FALL_BOUNDS
		"body":
			return BODY_BOUNDS
		"world":
			return WORLD_BOUNDS
		"model":
			return MODEL_BOUNDS
	return {}


static func from_config(file: ConfigFile) -> RefCounted:
	var settings := new()
	for section: String in SECTIONS:
		for problem: String in BoundedConfig.apply(file, section, bounds_of(section), settings.holder(section)):
			settings.rejected.append("[%s] %s" % [section, problem])
	return settings


## Null for an undeclared section.
func holder(section: String) -> Object:
	match section:
		"ground":
			return ground
		"air":
			return air
		"fall":
			return fall
		"body":
			return body
		"world":
			return world
		"model":
			return model
	return null


## A fresh profile every call, since suites adjust theirs. Uses the same expressions as the
## profile's own initialisers, so the defaults give the same bits.
func to_profile() -> MovementProfile:
	var profile := MovementProfile.new()
	var metres: float = MovementProfile.METRES_PER_LEGACY_UNIT
	profile.run_speed = ground.speed * metres
	profile.walk_speed = ground.walk_speed * metres
	profile.crouch_speed = ground.crouch_speed * metres
	profile.reload_speed = ground.reload_speed * metres
	profile.gravity = air.gravity * metres
	profile.jump_speed = air.jump_velocity * metres
	profile.ground_acceleration = ground.accelerate
	profile.air_acceleration = air.accelerate
	profile.ground_friction = ground.friction
	profile.stop_speed = ground.stop_speed * metres
	profile.floor_snap_length = body.floor_snap * metres
	profile.max_walkable_angle_degrees = rad_to_deg(acos(body.min_walk_normal))
	profile.step_height = body.step_height * metres
	profile.standing_height = body.standing_height * metres
	profile.crouching_height = body.crouching_height * metres
	profile.body_width = body.width * metres
	profile.standing_eye_height = body.standing_eye_height * metres
	profile.crouching_eye_height = body.crouching_eye_height * metres
	return profile


## A fresh `Params` every call, in the original's units; fields in `SOURCE_CODE_SIDE` keep
## `source_pmove.gd`'s defaults. The water scale and friction come from `WaterMovementRules`,
## the one copy of them. `floor_snap` is the engine's floor hold and feeds nothing here.
func to_source_params() -> SourcePmove.Params:
	var params := SourcePmove.Params.new()
	params.speed = ground.speed
	params.pm_accelerate = ground.accelerate
	params.pm_friction = ground.friction
	params.pm_stopspeed = ground.stop_speed
	params.pm_duck_scale = ground.duck_scale
	params.pm_reload_scale = ground.reload_scale
	params.walk_axis = ground.walk_axis
	params.knock_factor = ground.knock_factor
	params.accel_gain_1 = ground.accelerate_gain_1
	params.accel_gain_2 = ground.accelerate_gain_2
	params.pm_airaccelerate = air.accelerate
	params.gravity = air.gravity
	params.jump_velocity = air.jump_velocity
	params.jump_scale = air.takeoff_scale
	params.fall_scale = fall.delta_factor
	params.fall_duck_factor = fall.duck_factor
	params.land_time_ms = fall.land_hold_ms
	params.land_speed_threshold = -fall.land_speed
	params.pm_swim_scale = WaterMovementRules.SOURCE_SWIM_SCALE
	params.pm_water_friction = WaterMovementRules.SOURCE_WATER_FRICTION
	params.step_size = body.step_height
	params.min_walk_normal = body.min_walk_normal
	# The soles are 24 units under the original's origin (bg_public.h:142-146, bg_pmove.c:1682);
	# the heights are measured from the soles.
	var below: float = params.box_mins.z
	var half := body.width * 0.5
	params.box_mins = Vector3(-half, -half, below)
	params.box_maxs_standing = Vector3(half, half, body.standing_height + below)
	params.box_maxs_ducked = Vector3(half, half, body.crouching_height + below)
	return params
