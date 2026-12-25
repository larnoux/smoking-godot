# SPDX-License-Identifier: GPL-2.0-or-later
## The aim rig a player body composes: the source eye pivot and how much of it fits, the rule
## that puts the fallback bore on the sight line's vertical plane, and the glue with the weapon
## views under the body's camera, reached by method name only. The aim itself stays the body's;
## the protected aiming contract governs both.
extends RefCounted

const AimSettings = preload("res://scripts/domain/aim/aim_settings.gd")
const EyePivot = preload("res://scripts/adapters/aim/eye_pivot.gd")

## The source eye pivot on the camera (cg_view.c:489-493): 3 units up, pitch/3.5 along the
## flat view. The shot already leaves from it; without it every gun shoots over the
## crosshair. A switch so the pattern harness can fire both ways.
var eye_pivot: bool = true
## The fraction of the pivot that fits before the eye leans into something solid. Measured
## once a tick: the pitch changes every mouse event, the clearance only as the body moves.
var eye_pivot_clearance: float = 1.0


## The pivot's offset on the body at `pitch`, cut to the clearance last measured.
func eye_pivot_offset(pitch: float) -> Vector3:
	if not eye_pivot:
		return Vector3.ZERO
	return EyePivot.local_offset(pitch) * eye_pivot_clearance


## Once a tick, before the pose is applied, from the same pre-move position the lean is
## measured at.
func refresh_eye_pivot(body: CharacterBody3D, pitch: float, eye_position: Callable) -> void:
	if not eye_pivot or not body.is_inside_tree():
		eye_pivot_clearance = 1.0
		return
	var pivot: Vector3 = body.global_transform.basis * EyePivot.local_offset(pitch)
	var exclude: Array[RID] = [body.get_rid()]
	eye_pivot_clearance = EyePivot.clearance(
		body.get_world_3d().direct_space_state, eye_position.call(), pivot, exclude
	)


## The bullet leaves parallel to the sight line and exactly below it, never beside it: a
## sideways offset never converges with range. Keeps the drop and depth, drops the side, as
## `iron_sight_profile.bullet_origin` does for the measured bore.
static func on_sight_plane(origin: Vector3, gun_basis: Basis, eye: Vector3) -> Vector3:
	var local: Vector3 = gun_basis.inverse() * (origin - eye)
	if not local.is_finite():
		return origin
	return eye + gun_basis * Vector3(0.0, local.y, local.z)


## Tells every view under `camera` whether the sights are asked for.
static func request_iron_sight(camera: Camera3D, value: bool) -> void:
	for child: Node in camera.get_children():
		if child.has_method("set_iron_sight_requested"):
			child.call("set_iron_sight_requested", value)


## How far the sights are up on the visible views under `camera`, the highest of them, from 0.
static func drawn_iron_sight_blend(camera: Camera3D) -> float:
	var blend := 0.0
	for child: Node in camera.get_children():
		if child is Node3D and not (child as Node3D).visible:
			continue
		if child.has_method("iron_sight_blend"):
			blend = maxf(blend, float(child.call("iron_sight_blend")))
	return blend


## `scale` raised to the highest a view asks for; `scale` as it is with no camera.
static func iron_sight_fov_scale(camera: Camera3D, scale: float) -> float:
	for child: Node in (camera.get_children() if camera != null else []):
		if child.has_method("iron_sight_fov_scale"):
			scale = maxf(scale, float(child.call("iron_sight_fov_scale")))
	return scale


## The V1 compatibility muzzle, for legacy lab and mounted references only: the first visible
## view's drawn muzzle projected back from the screen, else `origin` as it is.
static func projected_muzzle_origin(camera: Camera3D, origin: Vector3) -> Vector3:
	for child: Node in (camera.get_children() if camera != null else []):
		if child is Node3D and (not (child as Node3D).visible or child.is_queued_for_deletion()):
			continue
		if not child.has_method("get_free_aim_barrel_screen"):
			continue
		var barrel: Dictionary = child.call("get_free_aim_barrel_screen")
		if not bool(barrel.get("valid", false)):
			continue
		var muzzle_screen: Variant = barrel.get("muzzle", null)
		var forward_screen: Variant = barrel.get("forward", null)
		if not muzzle_screen is Vector2 or not forward_screen is Vector2:
			continue
		var muzzle_depth: float = float(barrel.get("muzzle_depth", 0.0))
		var forward_depth: float = float(barrel.get("forward_depth", 0.0))
		if not is_finite(muzzle_depth) or not is_finite(forward_depth) or muzzle_depth <= 0.01 or forward_depth <= muzzle_depth + 0.0001:
			continue
		var muzzle_pixel := muzzle_screen as Vector2
		var forward_pixel := forward_screen as Vector2
		if not muzzle_pixel.is_finite() or not forward_pixel.is_finite():
			continue
		if muzzle_pixel.x < 0.0 or muzzle_pixel.y < 0.0:
			continue
		var projected_origin: Vector3 = camera.project_position(muzzle_pixel, AimSettings.FALLBACK_MUZZLE_DEPTH)
		# The drawn barrel bobs and kicks, so it is never aimed along: the shot keeps the
		# visible muzzle and flies along the view plus the free-aim lead, as the source does.
		# The forward point, at the private camera's depth ratio, only rejects degenerate ones.
		var projected_forward: Vector3 = camera.project_position(forward_pixel, AimSettings.FALLBACK_MUZZLE_DEPTH * forward_depth / muzzle_depth)
		if projected_origin.distance_squared_to(projected_forward) > 0.000001:
			origin = projected_origin
			break
	return origin


## Shows or hides the free-aim vector on every view under `camera`, and gives each the debug depth.
static func show_aim_vector(camera: Camera3D, vector_shown: bool, debug_level: int) -> void:
	for child: Node in camera.get_children():
		if child.has_method("set_free_aim_vector_visible"):
			child.call("set_free_aim_vector_visible", vector_shown)
		if child.has_method("set_free_aim_debug_level"):
			child.call("set_free_aim_debug_level", debug_level)


## Each view is switched to the authoritative pose, and given `presented.call()` once `pose`
## holds one.
static func pose_authoritative(camera: Camera3D, pose: Dictionary, presented: Callable) -> void:
	for child: Node in camera.get_children():
		if child.has_method("set_authoritative_aim_enabled"):
			child.call("set_authoritative_aim_enabled", true)
		if not pose.is_empty() and child.has_method("apply_authoritative_aim_pose"):
			child.call("apply_authoritative_aim_pose", presented.call())


## Free aim (or vanilla) on every view: off the authoritative pose; `boxed` is whether free
## aim aligns the gun.
static func pose_free_aim(
	camera: Camera3D, offset: Vector2, boxed: bool, barrel_markers: bool, debug_level: int, iron_sight_held: bool
) -> void:
	for child: Node in camera.get_children():
		if child.has_method("set_authoritative_aim_enabled"):
			child.call("set_authoritative_aim_enabled", false)
		if child.has_method("set_free_aim_offset"):
			child.call("set_free_aim_offset", offset)
		# V2: under free aim the aim vector poses the gun, so the drawn barrel is the
		# shot direction. Vanilla keeps the authored source pose untouched.
		if child.has_method("set_free_aim_aligned"):
			child.call("set_free_aim_aligned", boxed)
		if child.has_method("set_free_aim_vector_visible"):
			child.call("set_free_aim_vector_visible", boxed and barrel_markers)
		if child.has_method("set_free_aim_debug_level"):
			child.call("set_free_aim_debug_level", debug_level)
		if child.has_method("set_iron_sight_requested"):
			child.call("set_iron_sight_requested", iron_sight_held)
