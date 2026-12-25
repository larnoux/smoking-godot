# SPDX-License-Identifier: GPL-2.0-or-later
## The pose of the eye a player body owns, kept the way a `Node3D` keeps one, because the
## bits depend on it. A dirty basis has fresh angles; stale angles have a built basis.
extends RefCounted

var origin: Vector3 = Vector3.ZERO
var basis: Basis = Basis.IDENTITY
var basis_dirty: bool = false
var angles: Vector3 = Vector3.ZERO
var scale: Vector3 = Vector3.ONE
var angles_stale: bool = false


## At the first read after an angle write, as `Node3D._update_local_transform` does
## (`Basis.set_euler_scale`: the rotation applied to the scale).
func rebuild_basis() -> void:
	basis = Basis.from_euler(angles) * Basis.from_scale(scale)
	basis_dirty = false


## `Node3D.get_rotation` on a stale node (`Basis.get_euler_normalized`), less its negation
## of a mirrored basis: every eye pose is a camera's, from angles and a positive scale.
func refresh_angles() -> void:
	scale = basis.get_scale()
	angles = basis.orthonormalized().get_euler()
	angles_stale = false


## All three angles at once (`Node3D.set_rotation`).
func set_rotation(new_angles: Vector3) -> void:
	if angles_stale:
		# Only the scale: the angles are about to be replaced.
		scale = basis.get_scale()
		angles_stale = false
	angles = new_angles
	basis_dirty = true


func set_transform(pose: Transform3D) -> void:
	origin = pose.origin
	basis = pose.basis
	basis_dirty = false
	angles_stale = true


## The eye's pose on the body (`Node3D.get_transform`).
func transform() -> Transform3D:
	if basis_dirty:
		rebuild_basis()
	return Transform3D(basis, origin)
