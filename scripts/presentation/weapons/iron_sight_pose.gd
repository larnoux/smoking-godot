extends RefCounted
## Blend state between a weapon hip pose and its measured iron sight pose.
##
## Presentation only: where the view model sits and which frame it holds while
## aimed. It never decides whether aiming is allowed, and changes no spread,
## damage, timing or shot query.

const Profile = preload("res://scripts/domain/weapons/iron_sight_profile.gd")
const AimSettingsLoader = preload("res://scripts/adapters/aim/aim_settings_loader.gd")

## Fallbacks; the live values come from the aim settings, and a record may override
## the near plane per weapon.
const DEFAULT_TRANSITION_SECONDS := 0.13
const DEFAULT_NEAR_CLIP := 12.0
## A reload, a draw or a holster pulls the weapon out of alignment, so the pose
## returns to the hip.
const AIMABLE_ACTIONS := ["IDLE", "FIRE", "ALT_FIRE"]

var record: Dictionary = {}
var requested := false
var blend := 0.0
var transition_seconds := float(AimSettingsLoader.shared().iron_sight_transition_seconds)
var unavailable_reason := "no iron sight record"
var current_action := "IDLE"


func set_record(value: Dictionary) -> void:
	record = value.duplicate(true) if value is Dictionary else {}
	unavailable_reason = Profile.validation_error(record)
	if not unavailable_reason.is_empty():
		record = {}
		blend = 0.0


func is_available() -> bool:
	return unavailable_reason.is_empty() and not record.is_empty()


func action_allows_aim() -> bool:
	return AIMABLE_ACTIONS.has(current_action)


func target_blend() -> float:
	return 1.0 if requested and is_available() and action_allows_aim() else 0.0


func advance(delta: float) -> void:
	if not is_finite(delta) or delta <= 0.0:
		return
	var goal := target_blend()
	if is_equal_approx(blend, goal):
		blend = goal
		return
	var step := delta / maxf(transition_seconds, 0.001)
	blend = clampf(blend + (step if goal > blend else -step), 0.0, 1.0)


func reset() -> void:
	requested = false
	blend = 0.0
	current_action = "IDLE"


## The line the two sights define, in model space; the bore runs parallel to it a
## few centimetres below. Free-aim posing lays this on the aim vector. Zero without
## a usable record.
func sight_axis() -> Vector3:
	return Profile.sight_axis(record) if is_available() else Vector3.ZERO


## Model space, directly below the sight line by the sight height. Zero without a
## usable record.
func bullet_origin() -> Vector3:
	return Profile.bullet_origin(record) if is_available() else Vector3.ZERO


## How far the bore sits below the sights, in source units.
func sight_height() -> float:
	return Profile.sight_height(record) if is_available() else 0.0


## `lead` is the free-aim box lead in radians, which the host also adds to the shot
## axis; the aimed pose carries it or the sights would sit off the shot. It pivots
## about the eye (the viewport origin), so the sights stay stacked.
func holder_transform(hip: Transform3D, lead: Vector2 = Vector2.ZERO) -> Transform3D:
	if blend <= 0.0 or not is_available():
		return hip
	var aimed := Profile.aim_transform(record)
	if is_finite(lead.x) and is_finite(lead.y) and lead != Vector2.ZERO:
		aimed = Transform3D(Basis.from_euler(Vector3(lead.y, lead.x, 0.0)), Vector3.ZERO) * aimed
	if blend >= 1.0:
		return aimed
	return hip.interpolate_with(aimed, blend)


## Source units; the record's value, else the shared setting.
func near_clip() -> float:
	var shared := float(AimSettingsLoader.shared().iron_sight_near_clip_units)
	if not is_finite(shared) or shared <= 0.0:
		shared = DEFAULT_NEAR_CLIP
	if not is_available():
		return shared
	var value := float(record.get("near_clip", shared))
	return value if is_finite(value) and value > 0.0 else shared


## Metres. Aiming pulls stock and arm geometry behind the eye onto the view axis, so
## the plane walks out to cut it. It never walks in past the hip plane: that clips
## nothing and only spends depth precision.
func near_plane(hip_metres: float, source_scale: float) -> float:
	var aimed := maxf(hip_metres, near_clip() * source_scale)
	return lerpf(hip_metres, aimed, clampf(blend, 0.0, 1.0))


## Interpolated zoom for the shared gameplay camera; 1.0 leaves the field of view.
func fov_scale() -> float:
	if not is_available():
		return 1.0
	return lerpf(1.0, Profile.fov_scale(record), clampf(blend, 0.0, 1.0))


## While aimed the idle clip is replaced by the frame the alignment was measured on:
## the original revolver idles travel several source units and would walk the sights off.
func holds_idle_frame() -> bool:
	return blend > 0.0 and is_available() and current_action == "IDLE"


func held_frame(fallback: float) -> float:
	return Profile.hold_frame(record, fallback)
