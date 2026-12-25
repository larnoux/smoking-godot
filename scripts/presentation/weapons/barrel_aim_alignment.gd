extends RefCounted
## V2 free-aim model posing: the aim vector drives the gun model, so the drawn barrel
## direction is the shooting direction. Rotates the authored pose about the holder's
## anchor so the weapon's forward axis lies on the free-aim vector.
##
## Presentation only. The host owns the shot ray and reads the same aim vector, so
## barrel and shot agree by construction.

## Source MD3 tags point along their local +X.
const FORWARD_AXIS := Vector3.RIGHT


## `base` is the holder's authored local basis, unscaled. `model_axis` is the
## weapon's own forward axis in model space, or the zero vector to fall back to
## the `tag_flash` axis. Returns `base` unchanged whenever the axis, holder or
## resulting rotation is not usable.
static func aligned_basis(holder: Node3D, tag: Node3D, base: Basis, offset: Vector2, model_axis: Vector3 = Vector3.ZERO) -> Basis:
	if not is_instance_valid(holder):
		return base
	if not is_finite(offset.x) or not is_finite(offset.y):
		return base
	var source := model_axis
	if not source.is_finite() or source.length_squared() < 0.000001:
		if not is_instance_valid(tag):
			return base
		var holder_basis := holder.global_basis.orthonormalized()
		var tag_relative: Basis = holder_basis.inverse() * tag.global_basis.orthonormalized()
		source = tag_relative * FORWARD_AXIS
	var current: Vector3 = (base.orthonormalized() * source).normalized()
	# The free-aim vector is relative to the view camera's forward axis.
	var parent := holder.get_parent_node_3d()
	var desired_local: Vector3 = -(Basis.from_euler(Vector3(offset.y, offset.x, 0.0))).z
	var desired: Vector3 = desired_local if parent == null else (parent.global_basis.orthonormalized().inverse() * desired_local).normalized()
	if not current.is_finite() or not desired.is_finite():
		return base
	if current.length_squared() < 0.000001 or desired.length_squared() < 0.000001:
		return base
	if current.dot(desired) > 0.9999999:
		return base
	return Basis(Quaternion(current, desired)) * base
