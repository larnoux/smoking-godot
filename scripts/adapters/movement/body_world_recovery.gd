# SPDX-License-Identifier: GPL-2.0-or-later
## Gets a player body out of world solids its box is found inside: the escape, the lift out
## of a floor, and one recovery's bookkeeping. When the check runs stays the body's.
extends RefCounted

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const MovementState = preload("res://scripts/domain/movement/movement_state.gd")

## Only the world pushes a body out. Another player's box is a prediction, led up to 200 ms
## ahead on a client: overlapping one is ordinary, and shoving them apart would let each
## client's guess move the other's body.
const WORLD_SOLID_MASK: int = 1
## Deeper is inside the world, not the slop a resting box keeps against the floor (a standing
## body reports up to about 0.02 m on brush).
const PENETRATION_TOLERANCE: float = 0.03
## So a body deep inside a rock walks out over several ticks instead of teleporting.
const MAX_RECOVERY_PER_STEP: float = 0.5
## In source units: fine enough to leave the body on the floor rather than above it.
const RECOVERY_LIFT_STEP: float = 2.0 / 32.0

## Ticks spent being pushed out, for a host or a report.
var ticks: int = 0
## Bounds this recovery's climb out of the ground however long it takes.
var lifted: float = 0.0
var _body: CharacterBody3D
var _box_basis: Callable
var _snap_view: Callable


func bind_body(body: CharacterBody3D, box_basis: Callable, snap_view: Callable) -> void:
	_body = body
	_box_basis = box_basis
	_snap_view = snap_view


## True when it had to move. Godot's `move_and_collide` projects depenetration onto the
## motion, so a walking body inside a solid stays inside it without this.
func recover(state: MovementState, profile: MovementProfile, collider: CollisionShape3D) -> bool:
	var escape: Vector3 = escape_at(_body.global_position, collider)
	if escape == Vector3.ZERO:
		ticks = 0
		lifted = 0.0
		return false
	# A head inside a low ceiling is left to the stance rules, which duck it: lifting
	# would put it through.
	var in_the_ground: bool = feet_inside_world(profile, collider)
	# Never out through the underside: the shortest way out of a deep brush points down,
	# through the map.
	escape.y = maxf(escape.y, 0.0)
	if escape.length() > MAX_RECOVERY_PER_STEP:
		escape = escape.normalized() * MAX_RECOVERY_PER_STEP
	ticks += 1
	if escape != Vector3.ZERO and escape_at(_body.global_position + escape, collider) == Vector3.ZERO:
		_place_recovered(_body.global_position + escape, escape.y > 0.0, state)
		return true
	# Lift out of the ground until the box is clear: by the body's height and a step at
	# most, so a body wedged in a wall cannot be walked up it.
	var lift_budget: float = profile.standing_height + profile.step_height
	if in_the_ground and lifted < lift_budget:
		var lift: float = _free_lift(profile, collider)
		if lift > 0.0:
			lifted += lift
			_place_recovered(_body.global_position + Vector3.UP * lift, true, state)
			return true
		# No clear height at all: spend the budget rather than repeat the expensive
		# search next tick, which cannot help either. Leaving the world clears it.
		lifted = lift_budget
	if escape == Vector3.ZERO:
		# Straight down only, nothing above either: leave it rather than push it deeper.
		return false
	_place_recovered(_body.global_position + escape, escape.y > 0.0, state)
	return true


## A box the body's width less the slop each side, one search step tall, just above the
## feet: empty for a body standing on a floor, not for one driven into it.
func feet_inside_world(profile: MovementProfile, collider: CollisionShape3D) -> bool:
	if not _body.is_inside_tree() or collider == null:
		return false
	var mask: int = _body.collision_mask & WORLD_SOLID_MASK
	if mask == 0:
		return false
	var probe := BoxShape3D.new()
	probe.size = Vector3(
		maxf(profile.body_width - PENETRATION_TOLERANCE * 2.0, 0.01),
		RECOVERY_LIFT_STEP,
		maxf(profile.body_width - PENETRATION_TOLERANCE * 2.0, 0.01)
	)
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = probe
	query.collision_mask = mask
	query.exclude = [_body.get_rid()]
	query.transform = Transform3D(
		_box_basis.call(),
		_body.global_position + Vector3.UP * (PENETRATION_TOLERANCE + RECOVERY_LIFT_STEP * 0.5)
	)
	FrameProfiler.count(&"space queries")
	return not _body.get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty()


## The shortest way out of every world solid the body's box is inside at `at`,
## or `Vector3.ZERO` when it is only resting against them.
func escape_at(at: Vector3, collider: CollisionShape3D) -> Vector3:
	if not _body.is_inside_tree() or collider == null or collider.shape == null:
		return Vector3.ZERO
	var mask: int = _body.collision_mask & WORLD_SOLID_MASK
	if mask == 0:
		return Vector3.ZERO
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = collider.shape
	query.collision_mask = mask
	query.exclude = [_body.get_rid()]
	query.transform = Transform3D(_box_basis.call(), at + _body.global_transform.basis * collider.position)
	FrameProfiler.count(&"space queries")
	var contacts: PackedVector3Array = _body.get_world_3d().direct_space_state.collide_shape(query, 8)
	var escape := Vector3.ZERO
	for index: int in range(0, contacts.size() - 1, 2):
		# The pair is the point on this box and the point on what it is inside;
		# the second minus the first is the way out of that one solid.
		var separation: Vector3 = contacts[index + 1] - contacts[index]
		var depth: float = separation.length()
		if depth <= PENETRATION_TOLERANCE:
			continue
		var direction: Vector3 = separation / depth
		var already: float = escape.dot(direction)
		if depth > already:
			escape += direction * (depth - already)
	return escape


## The smallest rise that puts the whole box in the clear, or 0 when nothing
## within a body's height and a step does.
func _free_lift(profile: MovementProfile, collider: CollisionShape3D) -> float:
	var limit: float = profile.standing_height + profile.step_height
	var rise: float = 0.0
	while rise < limit:
		rise = minf(rise + RECOVERY_LIFT_STEP, limit)
		if escape_at(_body.global_position + Vector3.UP * rise, collider) == Vector3.ZERO:
			# The whole way, not a step of it: the place has just been checked, and a
			# body that climbs out slowly is pushed back in faster than it rises.
			return rise
	return 0.0


## By hand, not a sweep, with the view snapped. A lifted body has spent the downward speed
## that drove it into the ground.
func _place_recovered(to: Vector3, was_lifted: bool, state: MovementState) -> void:
	_snap_view.call()
	_body.global_position = to
	state.position = to
	if was_lifted and state.velocity.y < 0.0:
		state.velocity.y = 0.0
		_body.velocity.y = 0.0
