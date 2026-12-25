extends RefCounted
## Carries a weapon's measured geometry through its animation, and projects the
## shot ray it defines into the host's screen. Shared by the first-person view
## families. Presentation only: nothing here resolves a shot.
##
## An iron sight record names its points on the hold frame. The models animate by
## morphing vertices, so the geometry rides how `tag_flash` has moved since that frame.

const Settings = preload("res://scripts/adapters/aim/aim_settings_loader.gd")

## The source forward axis of an MD3 tag, before the holder turns it onto -Z.
const FORWARD_AXIS := Vector3.RIGHT

## The tag's transform at the hold frame, in the anchor node's space.
var hold_pose := Transform3D.IDENTITY
var hold_basis := Basis.IDENTITY
## The posing axis for a weapon with no measured sight line; zero with no tag or no
## record.
var hold_axis := Vector3.ZERO

var _holder: Node3D
var _view_camera: Camera3D
var _host_camera: Camera3D
var _tag: Node3D


## `holder` is the node the source model hangs from, `view_camera` the private weapon
## viewport's camera, `host_camera` the gameplay camera the overlay is composited over
## (the same camera when there is no separate host).
func configure(holder: Node3D, view_camera: Camera3D, host_camera: Camera3D) -> void:
	_holder = holder
	_view_camera = view_camera
	_host_camera = host_camera if is_instance_valid(host_camera) else view_camera


## Samples `hold_frame` to read where `tag` sits in `anchor_node`'s space, and restores
## the frame before anything renders. `asset` has `sampled_frame` and `sample_frame()`.
## `has_record` false leaves `hold_axis` zero, so posing falls through to the live tag.
func anchor(asset: Node, tag: Node3D, anchor_node: Node3D, hold_frame: float, has_record: bool) -> Transform3D:
	_tag = tag
	hold_pose = Transform3D.IDENTITY
	hold_basis = Basis.IDENTITY
	hold_axis = Vector3.ZERO
	if asset == null or not is_instance_valid(tag) or not is_instance_valid(anchor_node):
		return hold_pose
	var previous: float = float(asset.get("sampled_frame"))
	asset.call("sample_frame", hold_frame)
	hold_pose = anchor_node.global_transform.affine_inverse() * tag.global_transform
	asset.call("sample_frame", previous)
	hold_basis = hold_pose.basis.orthonormalized()
	if has_record:
		var axis := (hold_pose.basis * FORWARD_AXIS).normalized()
		if axis.is_finite() and axis.length_squared() > 0.5:
			hold_axis = axis
	return hold_pose


## How far the animation has moved the weapon since the hold frame; identity when
## there is nothing to carry.
func carry() -> Transform3D:
	if not is_instance_valid(_tag) or not is_instance_valid(_holder) or hold_pose == Transform3D.IDENTITY:
		return Transform3D.IDENTITY
	return _live() * hold_pose.affine_inverse()


## A model-space direction rotated by that movement; zero when it cannot be carried.
func carried_axis(axis: Vector3) -> Vector3:
	if axis == Vector3.ZERO or not is_instance_valid(_tag) or not is_instance_valid(_holder):
		return Vector3.ZERO
	var carried: Vector3 = _live().basis * hold_basis.inverse() * axis
	if not carried.is_finite() or carried.length_squared() < 0.000001:
		return Vector3.ZERO
	return carried.normalized()


## The axis free-aim posing lays on the view direction: the sight line, carried by the
## animation at rest and as measured during an action clip, so a fire or reload is seen
## moving. `settle` eases between them as a clip ends: 1.0 at rest, 0.0 frozen.
func posing_axis(measured: Vector3, at_rest: bool, settle: float = 1.0) -> Vector3:
	if measured == Vector3.ZERO:
		return hold_axis
	if not at_rest:
		return measured
	var carried := carried_axis(measured)
	if carried == Vector3.ZERO:
		return measured
	var weight := clampf(settle, 0.0, 1.0) if is_finite(settle) else 1.0
	if weight >= 1.0:
		return carried
	return measured.slerp(carried, weight).normalized()


## The model-space bullet origin: it follows the model while a clip plays, and once the
## clip has played out settles back onto the hold pose (`origin_model`), or the ray
## slides sideways from the marker after the first shot.
func posing_origin(origin_model: Vector3, at_rest: bool, settle: float = 1.0) -> Vector3:
	var carried: Vector3 = carry() * origin_model
	if not at_rest or not carried.is_finite():
		return carried if carried.is_finite() else origin_model
	var weight := clampf(settle, 0.0, 1.0) if is_finite(settle) else 1.0
	return carried.lerp(origin_model, weight)


## The shot ray from `origin_model` along `axis`. The host projects the two points
## returned here to place the shot, which makes the traced ray and the bullet the same.
func bullet_path(axis: Vector3, origin_model: Vector3, at_rest: bool = false, settle: float = 1.0) -> Dictionary:
	if axis == Vector3.ZERO or not is_instance_valid(_holder) or not is_instance_valid(_view_camera):
		return invalid_path()
	var origin: Vector3 = posing_origin(origin_model, at_rest, settle)
	var reach: float = Settings.shared().bullet_trace_units
	return screen_points(
		_holder.global_transform * origin,
		_holder.global_transform * (origin + axis * reach))


## Two points of the private weapon world, as pixels in the host's frame. The private
## viewport may render at window pixels while the host works in content space, so the
## points are carried camera-local (both cameras look down -Z with the same field of
## view) and unprojected by the host camera. Depth stays in the private camera.
func screen_points(muzzle_world: Vector3, forward_world: Vector3) -> Dictionary:
	if not is_instance_valid(_view_camera) or not is_instance_valid(_host_camera):
		return invalid_path()
	var muzzle_local: Vector3 = _view_camera.to_local(muzzle_world)
	var forward_local: Vector3 = _view_camera.to_local(forward_world)
	var muzzle: Vector2 = _host_camera.unproject_position(_host_camera.to_global(muzzle_local))
	var forward: Vector2 = _host_camera.unproject_position(_host_camera.to_global(forward_local))
	var muzzle_depth := -muzzle_local.z
	var forward_depth := -forward_local.z
	var valid := muzzle.is_finite() and forward.is_finite() \
		and is_finite(muzzle_depth) and is_finite(forward_depth) \
		and muzzle_depth > 0.0 and forward_depth > muzzle_depth
	return {"valid": valid, "muzzle": muzzle, "forward": forward, "muzzle_depth": muzzle_depth, "forward_depth": forward_depth}


## Real pixels a full-screen weapon overlay covers, for sizing a private viewport.
## `get_visible_rect()` reports the stretch size, which would draw a pixelated gun on
## any larger window.
static func overlay_pixel_size(host: Viewport) -> Vector2i:
	if host == null:
		return Vector2i.ZERO
	if host is Window:
		return (host as Window).size
	if host is SubViewport:
		return (host as SubViewport).size
	return Vector2i(host.get_visible_rect().size)


## The sentinel every barrel-screen caller already tests for.
static func invalid_path() -> Dictionary:
	return {"valid": false, "muzzle": Vector2.ZERO, "forward": Vector2.ZERO, "muzzle_depth": 0.0, "forward_depth": 0.0}


## `holding`: held rather than animating; the settle resets to 0 the moment it is not.
static func advance_settle(settle: float, elapsed_ms: int, holding: bool) -> float:
	if not holding:
		return 0.0
	var span: float = Settings.shared().sight_settle_ms
	if span <= 0.0:
		return 1.0
	return minf(settle + float(maxi(elapsed_ms, 0)) / span, 1.0)


func _live() -> Transform3D:
	return _holder.global_transform.affine_inverse() * _tag.global_transform
