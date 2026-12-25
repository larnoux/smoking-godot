# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived behaviour: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, game/bg_pmove.c UpdateBoundingBox
# (3763-3776, 4090) and PM_CheckDuck (1647-1697), game/g_active.c (1683-1684).
# See scripts/domain/combat/shot_box.gd.
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Raises each participant's one box by the original's head room on the physics server for the
## length of a trace (`begin` to `end`); nothing moves inside the bracket, so no movement sees
## it. Calls nest; nest it inside lag compensation's rewind. A leaning body's box also grows
## to hold its bent column, and `leaning_entry` takes a hit back to the bent body.

const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const ShotBox = preload("res://scripts/domain/combat/shot_box.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")

const HEAD_ROOM_METRES: float = ShotBox.HEAD_ROOM_UNITS / SourceSpace.UNITS_PER_METRE
## Half the head room: the box's half height grows by it, and its centre rises by it.
const HALF_RISE := Vector3(0.0, HEAD_ROOM_METRES * 0.5, 0.0)

## `func(body: Node) -> Vector2`: (tilt radians, positive to the body's right;
## bend height in metres above its feet). Unset, nobody leans.
var lean_source: Callable = Callable()

var _depth: int = 0
## Parallel, one entry per raised box; reused so a bracket allocates nothing.
var _bodies: Array[RID] = []
var _shapes: Array[RID] = []
var _found_extents: PackedVector3Array = PackedVector3Array()
var _raised_extents: PackedVector3Array = PackedVector3Array()
var _found_transforms: Array[Transform3D] = []
var _raised_transforms: Array[Transform3D] = []
## Leaning bodies only: body RID -> [world to upright-box transform, its half extents,
## world to bent-column transform or null, its half extents].
var _leaning: Dictionary = {}


func begin(bodies: Array) -> void:
	_depth += 1
	if _depth > 1:
		return
	var leans: bool = lean_source.is_valid()
	for node: Variant in bodies:
		var body := node as CollisionObject3D
		if body == null or body.collision_layer == 0:
			continue
		var rid: RID = body.get_rid()
		if PhysicsServer3D.body_get_shape_count(rid) != 1:
			continue
		var shape: RID = PhysicsServer3D.body_get_shape(rid, 0)
		if PhysicsServer3D.shape_get_type(shape) != PhysicsServer3D.SHAPE_BOX or _shapes.has(shape):
			continue
		var extents: Vector3 = PhysicsServer3D.shape_get_data(shape)
		var found: Transform3D = PhysicsServer3D.body_get_shape_transform(rid, 0)
		var raised: Transform3D = found.translated_local(HALF_RISE)
		var raised_extents: Vector3 = extents + HALF_RISE
		var shootable: Transform3D = raised
		var shootable_extents: Vector3 = raised_extents
		if leans and _turns_about_vertical(found.basis):
			var lean: Vector2 = lean_source.call(body)
			if lean.x != 0.0:
				var bottom: float = raised.origin.y - raised_extents.y
				var top: float = raised.origin.y + raised_extents.y
				var body_transform: Transform3D = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM)
				# The legs' upright box and the waist-up column bent with the upper body;
				# both keep the box's own turn.
				var world: Transform3D = body_transform * raised
				var entry: Array = [world.affine_inverse(), raised_extents, null, Vector3.ZERO]
				var pivot: float = minf(lean.y, top)
				var column_local := Transform3D.IDENTITY
				var column_extents := Vector3.ZERO
				if pivot < top:
					var half: float = (top - pivot) * 0.5
					var column := Transform3D(raised.basis,
						Vector3(raised.origin.x, pivot + half, raised.origin.z))
					column_local = LeanRules.upper_transform(lean.x, pivot) * column
					column_extents = Vector3(raised_extents.x, half, raised_extents.z)
					var bent: Transform3D = body_transform * column_local
					entry[2] = bent.affine_inverse()
					entry[3] = column_extents
				_leaning[rid] = entry
				if found.basis == Basis.IDENTITY:
					# Turned with the body (the port's rules): the lean's plane is the box's
					# own x-y plane, so the bound is flat.
					var bounds: Rect2 = LeanRules.tilted_box_bounds(lean.x, lean.y, raised_extents.x, bottom, top)
					var middle: Vector2 = bounds.get_center()
					shootable_extents = Vector3(bounds.size.x * 0.5, bounds.size.y * 0.5, raised_extents.z)
					shootable = Transform3D(raised.basis, Vector3(raised.origin.x + middle.x, middle.y, raised.origin.z))
				else:
					# Counter-turned against the body's yaw (the original's rules): the lean
					# bends about the body's forward axis, not one of the box's, so the
					# bound is taken in 3D around both boxes' corners.
					var held: AABB = _box_holding(raised.basis, raised, raised_extents, column_local, column_extents)
					shootable_extents = held.size * 0.5
					shootable = Transform3D(raised.basis, raised.basis * held.get_center())
		# The offset first: the size write then refreshes the bounds with both.
		PhysicsServer3D.body_set_shape_transform(rid, 0, shootable)
		PhysicsServer3D.shape_set_data(shape, shootable_extents)
		_bodies.append(rid)
		_shapes.append(shape)
		_found_extents.append(extents)
		_raised_extents.append(shootable_extents)
		_found_transforms.append(found)
		_raised_transforms.append(shootable)


func end() -> void:
	if _depth == 0:
		return
	_depth -= 1
	if _depth > 0:
		return
	for index: int in range(_bodies.size() - 1, -1, -1):
		var shape: RID = _shapes[index]
		var rid: RID = _bodies[index]
		if PhysicsServer3D.body_get_shape_transform(rid, 0) == _raised_transforms[index]:
			PhysicsServer3D.body_set_shape_transform(rid, 0, _found_transforms[index])
		if PhysicsServer3D.shape_get_data(shape) == _raised_extents[index]:
			PhysicsServer3D.shape_set_data(shape, _found_extents[index])
	_bodies.clear()
	_shapes.clear()
	_found_extents.clear()
	_raised_extents.clear()
	_found_transforms.clear()
	_raised_transforms.clear()
	if not _leaning.is_empty():
		_leaning.clear()


func is_raised() -> bool:
	return _depth > 0


## Where the line from `from` through `through` (where a trace met the shootable box) enters
## the nearer of the leg box and the bent column; null when it only crossed the widening's
## corners. `through` unchanged for a body not leaning, or outside a bracket.
func leaning_entry(body: Object, from: Vector3, through: Vector3) -> Variant:
	if _leaning.is_empty() or not body is CollisionObject3D:
		return through
	var entry: Variant = _leaning.get((body as CollisionObject3D).get_rid())
	if entry == null:
		return through
	var best: float = _box_entry(entry[0], entry[1], from, through)
	if entry[2] != null:
		var bent: float = _box_entry(entry[2], entry[3], from, through)
		if not is_nan(bent) and (is_nan(best) or bent < best):
			best = bent
	if is_nan(best):
		return null
	return from + (through - from) * best


## A player's box turns with the body (identity) or against its yaw (the original's rules);
## anything tipped or scaled is not a player's box and gets the head room only.
static func _turns_about_vertical(turn: Basis) -> bool:
	return turn.y.is_equal_approx(Vector3.UP) and is_zero_approx(turn.x.y) \
		and is_equal_approx(turn.x.length_squared(), 1.0) and turn.z.is_equal_approx(turn.x.cross(Vector3.UP))


## The box in `axes` holding boxes `a` and `b` (body frame; a zero `b_extents` leaves `b`
## out). Its position is in `axes`: the body-frame centre is `axes * answer.get_center()`.
static func _box_holding(axes: Basis, a: Transform3D, a_extents: Vector3, b: Transform3D, b_extents: Vector3) -> AABB:
	var to_axes: Basis = axes.inverse()
	var held := AABB(to_axes * a.origin, Vector3.ZERO)
	for box: int in range(2):
		var frame: Transform3D = a if box == 0 else b
		var extents: Vector3 = a_extents if box == 0 else b_extents
		if box == 1 and extents == Vector3.ZERO:
			break
		for corner: int in range(8):
			var local := Vector3(
				extents.x if (corner & 1) != 0 else -extents.x,
				extents.y if (corner & 2) != 0 else -extents.y,
				extents.z if (corner & 4) != 0 else -extents.z)
			held = held.expand(to_axes * (frame * local))
	return held


## The entry fraction along `from`-`through`, 0 for a start inside, NAN for a miss.
## `to_box` maps world into the box's frame, where it runs to `extents`.
func _box_entry(to_box: Transform3D, extents: Vector3, from: Vector3, through: Vector3) -> float:
	var start: Vector3 = to_box * from
	var direction: Vector3 = to_box.basis * (through - from)
	var t_near: float = -INF
	var t_far: float = INF
	for axis: int in range(3):
		if absf(direction[axis]) < 1e-12:
			if absf(start[axis]) > extents[axis]:
				return NAN
			continue
		var t1: float = (-extents[axis] - start[axis]) / direction[axis]
		var t2: float = (extents[axis] - start[axis]) / direction[axis]
		t_near = maxf(t_near, minf(t1, t2))
		t_far = minf(t_far, maxf(t1, t2))
	if t_near > t_far or t_far < 0.0:
		return NAN
	return maxf(t_near, 0.0)
