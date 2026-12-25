# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived first-person death view: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a,
#   code/cgame/cg_players.c 4219-4257 (anim_vieworigin / anim_viewangles),
#   code/cgame/cg_view.c 873-879 (CG_CalcViewValues copies them while PM_DEAD),
#   code/cgame/cg_view.c 477-493, 552-557 (CG_OffsetFirstPersonView: view height,
#     BG_ModifyEyeAngles, duck smoothing), code/cgame/cg_playerstate.c 591-595,
#   code/game/bg_misc.c 3231-3284 (BG_ModifyEyeAngles),
#   code/game/bg_pmove.c 1653-1656 and bg_public.h:150 (DEAD_VIEWHEIGHT -16).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The first-person view of your own death: the camera rides the head of your own
## undrawn body, kept out of walls by the source's 48-unit box trace, at the dead view
## height. The local match and the network client both use it.
## `begin(camera, body_view, body_transform, options)`, `advance` once per presented step
## while dead, `end` on the respawn, a restart or leaving.

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const UNIT: float = MovementProfile.METRES_PER_LEGACY_UNIT
## cg_players.c: VectorSet(mins, -24, -24, -24) / maxs 24 for the head trace.
const HEAD_TRACE_HALF_EXTENT_UNITS: float = 24.0
## bg_public.h: DEAD_VIEWHEIGHT, set by PM_CheckDuck on a PM_DEAD player.
const DEAD_VIEWHEIGHT_UNITS: float = -16.0
## bg_public.h MINS_Z: the origin the view height is measured from is 24 units
## above the feet the port's eye height is measured from.
const ORIGIN_ABOVE_FEET_UNITS: float = 24.0
## cg_local.h DUCK_TIME: a view height change is smoothed over 100 ms.
const DUCK_TIME_MS: float = 100.0
## BG_ModifyEyeAngles: the eye rises 3 units and moves along the flat view by
## pitch / 3.5 units, traced with a (5 * 1.3)-unit box.
const EYE_PIVOT_RISE_UNITS: float = 3.0
const EYE_PIVOT_PITCH_DIVISOR: float = 3.5
const EYE_PIVOT_HALF_EXTENT_UNITS: float = 5.0 * 1.3
const WORLD_MASK: int = CollisionLayers.WORLD_MASK

var active: bool = false
## Shape casts and overlap queries since `begin`.
var trace_count: int = 0

var _camera: Camera3D = null
var _body_view: Node3D = null
var _body_transform: Transform3D = Transform3D.IDENTITY
var _owner: Node = null
## bool, or a Callable returning one.
var _pose_body: Variant = true
var _exclude: Array[RID] = []
var _mask: int = WORLD_MASK

var _saved_transform: Transform3D = Transform3D.IDENTITY
var _saved_top_level: bool = false
var _saved_fov: float = 75.0
## cg.anim_vieworigin, world space.
var _anim_origin: Vector3 = Vector3.ZERO
var _traced_head: Vector3 = Vector3.INF
var _head_forward: Vector3 = Vector3.FORWARD
## cg.duckChange in units; `_elapsed_ms` is the time since it was set.
var _duck_change_units: float = 0.0
var _elapsed_ms: float = 0.0
## The last eye-pivot trace, reused while its start and motion are unchanged.
var _pivot_from: Vector3 = Vector3.INF
var _pivot_motion: Vector3 = Vector3.INF
var _pivot_result: Vector3 = Vector3.ZERO
var _view: Transform3D = Transform3D.IDENTITY

var _head_box: BoxShape3D = null
var _pivot_box: BoxShape3D = null
var _query: PhysicsShapeQueryParameters3D = null


## Nothing moves until the first `advance`. A second `begin` while active is ignored.
func begin(camera: Camera3D, body_view: Node3D, body_transform: Transform3D, options: Dictionary = {}) -> void:
	if active or camera == null or not is_instance_valid(camera):
		return
	_camera = camera
	_body_view = body_view if is_instance_valid(body_view) else null
	_body_transform = body_transform
	var owner_value: Variant = options.get("owner")
	_owner = owner_value as Node if owner_value is Node and is_instance_valid(owner_value as Node) else null
	var pose_body: Variant = options.get("pose_body", true)
	_pose_body = pose_body if pose_body is Callable else bool(pose_body)
	_exclude.clear()
	var excluded: Variant = options.get("exclude", [])
	if excluded is Array:
		for rid: Variant in excluded:
			if rid is RID:
				_exclude.append(rid as RID)
	_mask = int(options.get("collision_mask", WORLD_MASK))
	# Read before the owner changes anything. Without an owner, the profile's standing
	# eye height (bg_public.h DEFAULT_VIEWHEIGHT).
	var alive_view_height: float = MovementSettingsLoader.profile().standing_eye_height / UNIT - ORIGIN_ABOVE_FEET_UNITS
	if _owner != null and _owner.has_method("get_eye_height"):
		alive_view_height = float(_owner.call("get_eye_height")) / UNIT - ORIGIN_ABOVE_FEET_UNITS
	# cg.anim_vieworigin still holds the last living view when the death arrives.
	_anim_origin = camera.global_position
	_traced_head = Vector3.INF
	_pivot_from = Vector3.INF
	_pivot_motion = Vector3.INF
	_head_forward = -camera.global_transform.basis.z
	_duck_change_units = DEAD_VIEWHEIGHT_UNITS - alive_view_height
	_elapsed_ms = 0.0
	trace_count = 0
	_saved_transform = camera.transform
	_saved_top_level = camera.top_level
	if _owner != null and _owner.has_method("set_death_view"):
		# Before the fov is saved: the owner drops the zoom (cg_view.c 715-717 clears
		# cg.zoomed on a dead player).
		_owner.call("set_death_view", true)
	_saved_fov = camera.fov
	if _head_box == null:
		_head_box = BoxShape3D.new()
		_head_box.size = Vector3.ONE * (2.0 * HEAD_TRACE_HALF_EXTENT_UNITS * UNIT)
		_pivot_box = BoxShape3D.new()
		_pivot_box.size = Vector3.ONE * (2.0 * EYE_PIVOT_HALF_EXTENT_UNITS * UNIT)
	active = true
	_view = camera.global_transform


## For a host whose body moves after the death.
func set_body_transform(value: Transform3D) -> void:
	_body_transform = value


func advance(elapsed_ms: int) -> void:
	if not active:
		return
	if not is_instance_valid(_camera):
		active = false
		return
	var elapsed: int = maxi(0, elapsed_ms)
	_elapsed_ms += float(elapsed)
	var pose: bool = bool((_pose_body as Callable).call()) if _pose_body is Callable else bool(_pose_body)
	if pose and is_instance_valid(_body_view) and _body_view.has_method("advance_visual"):
		_body_view.call("advance_visual", elapsed)
	if _has_head():
		var head: Transform3D = _body_transform * _head_relative_to_anchor()
		var forward: Vector3 = head.basis.x
		if forward.length_squared() > 0.0:
			_head_forward = forward.normalized()
		_follow_head(head.origin)
	_view = Transform3D(view_basis(_head_forward), _eye_origin())
	if not _camera.top_level:
		_camera.top_level = true
	_camera.global_transform = _view
	_camera.fov = _saved_fov


## Restores the camera as taken, then lets the owner re-apply its own pose.
func end() -> void:
	if not active:
		return
	active = false
	if is_instance_valid(_camera):
		_camera.top_level = _saved_top_level
		_camera.transform = _saved_transform
		_camera.fov = _saved_fov
	if is_instance_valid(_owner) and _owner.has_method("set_death_view"):
		_owner.call("set_death_view", false)
	_camera = null
	_body_view = null
	_owner = null


## World space, last step.
func view_transform() -> Transform3D:
	return _view


## cg.anim_vieworigin, world space.
func anim_origin() -> Vector3:
	return _anim_origin


## `vectoangles(head.axis[0])`: yaw and pitch of the head's forward axis, no roll.
## A vertical forward keeps yaw 0, as vectoangles does.
static func view_basis(forward: Vector3) -> Basis:
	var flat: float = Vector2(forward.x, forward.z).length()
	var yaw: float = atan2(-forward.x, -forward.z) if flat > 0.0 else 0.0
	var pitch: float = atan2(forward.y, flat)
	return Basis.from_euler(Vector3(pitch, yaw, 0.0))


## A view without `ready_original` is taken as loaded.
func _has_head() -> bool:
	if not is_instance_valid(_body_view) or not _body_view.has_method("head_tag_transform"):
		return false
	var loaded: Variant = _body_view.get("ready_original")
	return loaded == null or bool(loaded)


## In the frame the view hangs from, so the view's own transform (a lean, a fall-off
## slide) is kept.
func _head_relative_to_anchor() -> Transform3D:
	var head: Transform3D = _body_view.call("head_tag_transform") as Transform3D
	var anchor: Node3D = _body_view.get_parent_node_3d()
	if anchor == null:
		return head
	return anchor.global_transform.affine_inverse() * head


## cg_players.c 4228-4254: the view moves to the head only if a 48-unit box can
## travel from the head to where the view is; otherwise only down or up to the
## head's height, if that is clear; otherwise it stays.
func _follow_head(head: Vector3) -> void:
	if head.is_equal_approx(_traced_head) or head.is_equal_approx(_anim_origin):
		_traced_head = head
		return
	_traced_head = head
	if _clear(_head_box, head, _anim_origin - head):
		_anim_origin = head
		return
	var level: Vector3 = Vector3(_anim_origin.x, head.y, _anim_origin.z)
	if not level.is_equal_approx(_anim_origin) and _clear(_head_box, level, _anim_origin - level):
		_anim_origin = level


## CG_OffsetFirstPersonView for a dead player: the dead view height with the
## 100 ms duck smoothing from the living one, then BG_ModifyEyeAngles.
func _eye_origin() -> Vector3:
	var height: float = DEAD_VIEWHEIGHT_UNITS
	if _elapsed_ms < DUCK_TIME_MS:
		height -= _duck_change_units * (DUCK_TIME_MS - _elapsed_ms) / DUCK_TIME_MS
	var origin: Vector3 = _anim_origin + Vector3.UP * (height * UNIT)
	return _eye_pivot(origin)


## BG_ModifyEyeAngles: +3 units up and pitch / 3.5 units along the flat view
## (source pitch, positive looking down, normalised to +-180), traced from the
## unmoved origin with a 13-unit box; a blocked trace stops at its end point.
func _eye_pivot(origin: Vector3) -> Vector3:
	var flat: Vector3 = Vector3(_head_forward.x, 0.0, _head_forward.z)
	var source_pitch: float = -rad_to_deg(asin(clampf(_head_forward.y, -1.0, 1.0)))
	var flat_forward: Vector3 = flat.normalized() if flat.length_squared() > 0.0 else Vector3.FORWARD
	var motion: Vector3 = (Vector3.UP * EYE_PIVOT_RISE_UNITS + flat_forward * (source_pitch / EYE_PIVOT_PITCH_DIVISOR)) * UNIT
	if origin.is_equal_approx(_pivot_from) and motion.is_equal_approx(_pivot_motion):
		return _pivot_result
	_pivot_from = origin
	_pivot_motion = motion
	_pivot_result = origin + motion * _travel(_pivot_box, origin, motion)
	return _pivot_result


func _clear(box: BoxShape3D, from: Vector3, motion: Vector3) -> bool:
	return _travel(box, from, motion) >= 1.0


## Quake 3's start-inside rules (cm_trace.c CM_TraceThroughBrush): a brush the box starts
## in and leaves does not stop it; one it starts and ends in gives 0. Godot's cast already
## ignores a shape it starts in, so only the all-solid case needs the overlap queries.
func _travel(box: BoxShape3D, from: Vector3, motion: Vector3) -> float:
	if motion.length_squared() <= 0.0 or not is_instance_valid(_camera) or not _camera.is_inside_tree():
		return 1.0
	var world: World3D = _camera.get_world_3d()
	if world == null:
		return 1.0
	var space: PhysicsDirectSpaceState3D = world.direct_space_state
	if _query == null:
		_query = PhysicsShapeQueryParameters3D.new()
		_query.margin = 0.0
	var query: PhysicsShapeQueryParameters3D = _query
	query.shape = box
	query.transform = Transform3D(Basis.IDENTITY, from)
	query.motion = motion
	query.collision_mask = _mask
	query.exclude = _exclude
	trace_count += 1
	var result: PackedFloat32Array = space.cast_motion(query)
	var fraction: float = clampf(result[0], 0.0, 1.0) if result.size() > 0 else 1.0
	if fraction < 1.0:
		return fraction
	query.motion = Vector3.ZERO
	trace_count += 1
	var at_start: Array[Dictionary] = space.intersect_shape(query, 8)
	if at_start.is_empty():
		return 1.0
	query.transform = Transform3D(Basis.IDENTITY, from + motion)
	trace_count += 1
	var at_end: Array[Dictionary] = space.intersect_shape(query, 8)
	for start_hit: Dictionary in at_start:
		for end_hit: Dictionary in at_end:
			if start_hit.get("rid") == end_hit.get("rid") and start_hit.get("shape") == end_hit.get("shape"):
				return 0.0
	return 1.0
