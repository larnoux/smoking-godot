extends RefCounted
## Validated local aim input and legacy/Vanilla presentation settings. The box and
## sensitivity feed V2 player intent; the V2 shot origin, calibrated axis and recoil are
## simulation state owned by WeaponAimRuntime and the baked definitions, not tunables here.
## Smokin' Guns 1.1 has no free aim or iron sights: every value is a port deviation.

const RecoilTuning = preload("res://scripts/domain/aim/recoil_tuning.gd")
const BoundedConfig = preload("res://scripts/domain/settings/bounded_config.gd")
const PATH := "res://config/aiming.cfg"
const SECTION := "free_aim"

## key: [default, minimum, maximum, optional type (default `float`)], laid on the same-named
## `var`. The bounds turn a config typo into a warning and a default, not an unaimable gun.
const BOUNDS := {
	"box_half_width_degrees": [8.0, 0.0, 30.0],
	"box_half_height_degrees": [5.0, 0.0, 20.0],
	"gun_lead_gain": [0.5, 0.0, 2.0],
	"mouse_sensitivity_radians_per_pixel": [0.0025, 0.0001, 0.02],
	"bullet_trace_units": [24.0, 1.0, 512.0],
	"sight_settle_ms": [180.0, 0.0, 2000.0],
	"debug_level": [0.0, 0.0, 3.0, "int"],
	"iron_sight_transition_seconds": [0.13, 0.0, 2.0],
	"iron_sight_near_clip_units": [12.0, 0.1, 64.0],
	"iron_sight_lead_scale": [1.0, 0.0, 1.0],
	"show_crosshair": [1.0, 0.0, 1.0, "bool"],
	"show_aim_marker": [0.0, 0.0, 1.0, "bool"],
	"show_aim_box": [0.0, 0.0, 1.0, "bool"],
	"iron_sight_zoom_max": [8.0, 1.0, 40.0],
	"iron_sight_zoom_step": [1.25, 1.01, 4.0],
	"iron_sight_spread_scale": [0.15, 0.0, 1.0],
	"recoil_strength": [RecoilTuning.DEFAULT, RecoilTuning.STRENGTH_MIN, RecoilTuning.STRENGTH_MAX],
	"recoil_recovery": [RecoilTuning.DEFAULT, RecoilTuning.RECOVERY_MIN, RecoilTuning.RECOVERY_MAX],
}

## Overlay depths: shot ray, then sight line and points, then the authored muzzle tag axis.
## The player switches `aim_debug_views.gd` instead; `--aim-debug=` picks these by number.
const DEBUG_OFF := 0
const DEBUG_RAY := 1
const DEBUG_SIGHTS := 2
const DEBUG_TAG := 3

## For a weapon with no rendered barrel to read: camera-local start, projected muzzle depth.
const FALLBACK_MUZZLE_LOCAL := Vector3(0.31, 0.0, -1.08)
const FALLBACK_MUZZLE_DEPTH := 1.08

var box_half_width_degrees := 8.0
var box_half_height_degrees := 5.0
var gun_lead_gain := 0.5
var mouse_sensitivity_radians_per_pixel := 0.0025
## Source model units. Only the drawn length; the shot itself is unbounded.
var bullet_trace_units := 24.0
## How long the drawn sights take to walk back onto the shot once an action clip has
## played out. 0 snaps.
var sight_settle_ms := 180.0
## Off, so a match starts on a clean screen.
var debug_level := DEBUG_OFF
## Each way.
var iron_sight_transition_seconds := 0.13
## Source units, for a weapon whose record has none. Aiming drags stock and arm geometry
## authored behind the eye across the screen; a farther near plane cuts it.
var iron_sight_near_clip_units := 12.0
## Shrinking it moves the shot, not just the picture, so 1.0 (the hip box) is the default.
var iron_sight_lead_scale := 1.0
## Presentation only. The marker and box are debug indicators and start off.
var show_crosshair := true
var show_aim_marker := false
var show_aim_box := false
## The step is a multiplier per wheel notch; the maximum is on top of the weapon's own
## `fov_scale`.
var iron_sight_zoom_max := 8.0
var iron_sight_zoom_step := 1.25
## Spread multiplier with the sights fully up: the one value here that moves bullets.
var iron_sight_spread_scale := 0.15
## Solo and range only; networked matches always simulate 1.0. 1.0 is the original
## animation's full muzzle flip, which the shot follows; 0 removes recoil.
var recoil_strength := 1.0
## Solo and range only; networked matches always simulate 1.0. 0.5 settles twice as slowly.
var recoil_recovery := 1.0
var rejected: Array[String] = []

## The file is `aim_settings_loader.gd`'s to read; a `ConfigFile` parsed from text works too.
static func from_config(file: ConfigFile) -> RefCounted:
	var settings := new()
	settings.rejected = BoundedConfig.apply(file, SECTION, BOUNDS, settings)
	return settings


func spread_for_blend(spread: float, blend: float) -> float:
	var raised := clampf(blend, 0.0, 1.0) if is_finite(blend) else 0.0
	return spread * lerpf(1.0, iron_sight_spread_scale, raised)


## The shot and the aimed pose both take this number, so a narrowed box cannot leave the
## picture pointing somewhere the bullet is not.
func lead_for_blend(lead: Vector2, blend: float) -> Vector2:
	var raised := clampf(blend, 0.0, 1.0) if is_finite(blend) else 0.0
	return lead * lerpf(1.0, iron_sight_lead_scale, raised)


## `boxed_free_aim` works in radians.
func apply_to(aim: RefCounted) -> void:
	if aim == null:
		return
	aim.half_width = deg_to_rad(box_half_width_degrees)
	aim.half_height = deg_to_rad(box_half_height_degrees)
	aim.lead_ratio = gun_lead_gain


## For the labs and captures that step the ladder; the player's key does not.
static func next_debug_level(level: int) -> int:
	return (clamp_debug_level(level) + 1) % (DEBUG_TAG + 1)


static func clamp_debug_level(level: int) -> int:
	return clampi(level, DEBUG_OFF, DEBUG_TAG)
