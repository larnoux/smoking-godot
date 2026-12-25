# SPDX-License-Identifier: GPL-2.0-or-later
# Presentation only. The parts it moves and the tags it hinges at are the
# original's: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# models/wq3_players/{lower,upper,head}.md3 and their tag_torso / tag_head.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## A corpse that falls, without a skeleton: the original character's three MD3
## parts as rigid bodies, hinged where the model's own tags already are.

## `swing` and `twist` are radian limits at the tag. The waist seam shows a hole
## past about twenty degrees; the neck seam is hidden by the collar.
const PARTS: Array[Dictionary] = [
	{"part": "lower", "parent": -1, "tag": "", "swing": 0.0, "twist": 0.0},
	{"part": "upper", "parent": 0, "tag": "tag_torso", "swing": 0.35, "twist": 0.25},
	{"part": "head", "parent": 1, "tag": "tag_head", "swing": 0.6, "twist": 0.4},
]
enum { MODE_FREE, MODE_POWERED }

## Three pieces is the ceiling, because each MD3 part is one surface with no seam to cut.
enum { LAYOUT_THREE, LAYOUT_NECK, LAYOUT_WAIST, LAYOUT_ONE }

const LAYOUTS: Dictionary = {
	LAYOUT_THREE: [0, 1, 2],
	LAYOUT_NECK: [0, 2],
	LAYOUT_WAIST: [0, 1],
	LAYOUT_ONE: [0],
}

var layout: int = LAYOUT_THREE

var max_seconds: float = MAX_SECONDS

var sleeps_when_settled: bool = false

## A piece this far off the animated pose stays limp for good, because regaining authority reads as a flinch.
const DRIVE_GAP: float = 0.16
const DRIVE_TURN: float = 0.8
const DRIVE_RELEASE: float = 0.35
## Metres per second a shot must impart to overrule the clip outright.
const SHOT_THROWS: float = 6.0

const CLIP_STILL: float = 0.0015
const CLIP_STILL_SECONDS: float = 0.08
## Metres per second below which a piece is still: about 2.5 Quake units a second.
const REST_SPEED: float = 0.08
const REST_SPIN: float = 0.5
const REST_SECONDS: float = 0.25
const MAX_SECONDS: float = 3.0
## Kilograms per part; only the split matters. The head is 15 kg, not 5, because a
## lighter head across a hard joint shivers under Godot Physics and never stops.
const MASS: Array[float] = [35.0, 38.0, 15.0]

const SHRINK: float = 0.7
const LINEAR_DAMP: float = 0.4
const ANGULAR_DAMP: float = 4.0
const MAX_SPIN: float = 4.0
## The solver throws a piece started inside geometry at tens of m/s; the clamp makes that a slide.
const MAX_SPEED: float = 12.0
const MAX_SPIN_RATE: float = 12.0
const SEPARATION_MARGIN: float = 0.01
const SEPARATION_PASSES: int = 3

var collision_layer_bits: int = 1 << 7
var collision_mask_bits: int = 1

var active: bool = false
var settled: bool = false
var elapsed: float = 0.0
var last_build_us: int = 0
var last_step_us: int = 0
var settled_reason: String = ""

var _bodies: Array[RigidBody3D] = []
var _meshes: Array[Node3D] = []
var _centres: Array[Vector3] = []
var _joints: Array[Node] = []
var _joint_in_parent: Array[Basis] = []
var _joint_in_child: Array[Basis] = []
var _joint_of: Array[int] = []
var _rest_apart: Array[float] = []
var _still_for: float = 0.0
var mode: int = MODE_POWERED
## Every runtime array is indexed by build order, not by `PARTS`.
var _plan: Array[Dictionary] = []
var _slot_of_part: Array[int] = []
var _puppet: Node3D
var _puppet_ms: float = 0.0
var _sources: Array[Node3D] = []
var _skins: Array[Dictionary] = []
var _authority: Array[float] = []
var _anchor: Transform3D = Transform3D.IDENTITY
var _puppet_anchor: Transform3D = Transform3D.IDENTITY
var _last_pose: Array[Transform3D] = []
## In the root's frame, because in world space a falling corpse's clip would never read as finished.
var _last_local: Array[Transform3D] = []
var _release: float = 1.0
var _released: bool = true
var _clip_still_for: float = 0.0
var _last_tick: int = -1
var _frozen_root: Node3D

static var _frame_bounds: Dictionary = {}


## True for an original three-part MD3 body; a skinned view keeps
## `corpse_pool.gd`'s frozen copy instead.
static func can_build(view: Node) -> bool:
	if not is_instance_valid(view):
		return false
	for entry: Dictionary in PARTS:
		var part: Variant = view.get(str(entry["part"]))
		if not (part is Node3D):
			return false
	return true


static func total_mass() -> float:
	var total: float = 0.0
	for mass: float in MASS:
		total += mass
	return total


## The impulse that leaves a corpse travelling at `velocity`. In the source a dead
## player keeps their velocity, knockback included, and PM_DEAD moves them (g_client.c).
static func impulse_for(velocity: Vector3) -> Vector3:
	return velocity * total_mass()


## `impulse` is kg m/s on `impulse_part`. False when the view cannot be built or is buried.
func begin(view: Node, world_from_view: Transform3D, impulse: Vector3 = Vector3.ZERO,
		impulse_part: String = "upper") -> bool:
	var started_us: int = Time.get_ticks_usec()
	clear_ragdoll()
	if not can_build(view) or not is_inside_tree():
		return false
	var sources: Array[Node3D] = []
	for entry: Dictionary in PARTS:
		sources.append(view.get(str(entry["part"])) as Node3D)
	var view_from_world: Transform3D = (view as Node3D).global_transform.affine_inverse()
	_build_plan()
	var drawn: Array[Node3D] = []
	for entry: Dictionary in _plan:
		drawn.append(sources[int(entry["part"])])
	for slot: int in _plan.size():
		var below: Array[Node3D] = []
		for other: int in _plan.size():
			if other != slot and _descends_from(int(_plan[other]["part"]), int(_plan[slot]["part"])):
				below.append(sources[int(_plan[other]["part"])])
		if not _build_part(slot, drawn[slot], below, view_from_world, world_from_view):
			clear_ragdoll()
			return false
	for slot: int in _plan.size():
		var parent: int = int(_plan[slot]["parent"])
		if parent < 0:
			continue
		# Hinge at the tag's owner, not the parent piece. With the waist absorbed it is still `upper`'s `tag_head`.
		if not _join(parent, slot, sources[int(_plan[slot]["tag_owner"])],
				view_from_world, world_from_view):
			clear_ragdoll()
			return false
	active = true
	settled = false
	settled_reason = ""
	elapsed = 0.0
	_still_for = 0.0
	_puppet = view as Node3D
	_puppet_ms = 0.0
	_sources = drawn
	_anchor = _bodies[0].global_transform
	_puppet_anchor = _square(drawn[0].global_transform)
	_authority.clear()
	_last_pose.clear()
	_last_local.clear()
	var root_frame: Transform3D = _square(drawn[0].global_transform).affine_inverse()
	for index: int in _bodies.size():
		_authority.append(1.0)
		_last_pose.append(_bodies[index].global_transform)
		_last_local.append(root_frame * _square(drawn[index].global_transform))
	if not _authority.is_empty():
		_authority[0] = 1.0
	_release = 1.0
	_clip_still_for = 0.0
	_released = mode == MODE_FREE
	_separate()
	if _buried():
		clear_ragdoll()
		return false
	# Push after the authorities exist, because the shot spends some of them.
	_push(impulse, _part_index(impulse_part))
	last_build_us = Time.get_ticks_usec() - started_us
	return true


## Several passes: on uneven ground the deepest piece changes after each rigid step.
func _separate() -> void:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space == null:
		return
	for pass_index: int in SEPARATION_PASSES:
		if not _step_clear(space):
			return


func _step_clear(space: PhysicsDirectSpaceState3D) -> bool:
	var step := Vector3.ZERO
	for body: RigidBody3D in _bodies:
		var shape: CollisionShape3D = null
		for child: Node in body.get_children():
			if child is CollisionShape3D:
				shape = child as CollisionShape3D
		if shape == null or shape.shape == null:
			continue
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = shape.shape
		query.transform = shape.global_transform
		query.collision_mask = collision_mask_bits
		query.margin = SEPARATION_MARGIN
		# Pairs: the point on this piece, then the point on what it is inside.
		var contacts: PackedVector3Array = space.collide_shape(query, 8)
		for pair: int in range(0, contacts.size() - 1, 2):
			var out: Vector3 = contacts[pair + 1] - contacts[pair]
			if out.length() > step.length():
				step = out
	# The whole corpse moves by one step. Stepping pieces out separately opens gaps
	# that the soft joints never close.
	if step.length() <= SEPARATION_MARGIN:
		return false
	for body: RigidBody3D in _bodies:
		body.global_position += step
	return true


## Whether a piece's centre is still inside the world. `collide_shape` reports
## nothing for a shape wholly swallowed by another; a point test does.
func _buried() -> bool:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space == null:
		return false
	for index: int in _bodies.size():
		var query := PhysicsPointQueryParameters3D.new()
		query.position = _bodies[index].global_transform * _centres[index]
		query.collision_mask = collision_mask_bits
		if not space.intersect_point(query, 1).is_empty():
			return true
	return false


## Gives the whole corpse one rigid-body motion. An impulse on the hit part alone violates
## the joints, and the solver answers with far more energy than went in.
func _push(impulse: Vector3, hit: int) -> void:
	if impulse == Vector3.ZERO or _bodies.is_empty():
		return
	var total: float = 0.0
	var centre := Vector3.ZERO
	var places: Array[Vector3] = []
	for index: int in _bodies.size():
		var place: Vector3 = _bodies[index].global_transform * _centres[index]
		places.append(place)
		centre += place * float(_plan[index]["mass"])
		total += float(_plan[index]["mass"])
	centre /= total
	var velocity: Vector3 = impulse / total
	var spin := Vector3.ZERO
	if hit >= 0:
		var lever: Vector3 = places[hit] - centre
		var momentum: Vector3 = lever.cross(impulse)
		var inertia: float = 0.0
		for index: int in places.size():
			inertia += float(_plan[index]["mass"]) * (places[index] - centre).length_squared()
		if inertia > 0.0001:
			spin = momentum / inertia
			if spin.length() > MAX_SPIN:
				spin = spin.normalized() * MAX_SPIN
	for index: int in _bodies.size():
		_bodies[index].linear_velocity = velocity + spin.cross(places[index] - centre)
		_bodies[index].angular_velocity = spin
		if index > 0 and index < _authority.size():
			_authority[index] = minf(_authority[index], clampf(
				1.0 - _bodies[index].linear_velocity.length() / SHOT_THROWS, 0.0, 1.0))


## True on the step the body settles. Steps at most once per physics tick, whoever calls it.
func advance(delta: float) -> bool:
	if not active or settled:
		return false
	# A second step in one tick would read the drive's own instruction back as an
	# obstruction and limp an untouched corpse.
	var tick: int = Engine.get_physics_frames()
	if tick == _last_tick:
		return settled
	_last_tick = tick
	var started_us: int = Time.get_ticks_usec()
	if mode == MODE_POWERED:
		_advance_puppet(delta)
		_drive(delta, _reskin())
	if _released:
		elapsed += delta
	var fastest: float = 0.0
	var spinning: float = 0.0
	for body: RigidBody3D in _bodies:
		if body.linear_velocity.length() > MAX_SPEED:
			body.linear_velocity = body.linear_velocity.normalized() * MAX_SPEED
		if body.angular_velocity.length() > MAX_SPIN_RATE:
			body.angular_velocity = body.angular_velocity.normalized() * MAX_SPIN_RATE
		fastest = maxf(fastest, body.linear_velocity.length())
		spinning = maxf(spinning, body.angular_velocity.length())
	_hold_joints(delta)
	if fastest < REST_SPEED and spinning < REST_SPIN:
		_still_for += delta
	else:
		_still_for = 0.0
	if not _released:
		last_step_us = Time.get_ticks_usec() - started_us
		return false
	if _still_for >= REST_SECONDS:
		settled = true
		settled_reason = "rest"
	elif elapsed >= max_seconds:
		settled = true
		settled_reason = "timeout"
	if settled and sleeps_when_settled:
		_sleep()
	last_step_us = Time.get_ticks_usec() - started_us
	return settled


func _hold_joints(delta: float) -> void:
	if delta <= 0.0:
		return
	for joint: int in _joint_of.size():
		var child: int = _joint_of[joint]
		var bent: Dictionary = _joint_bend_at(joint)
		if bent.is_empty():
			continue
		var twist_limit: float = float(_plan[child]["twist"])
		var swing_limit: float = float(_plan[child]["swing"])
		var twist_angle: float = float(bent["twist_angle"])
		var swing_angle: float = float(bent["swing_angle"])
		if absf(twist_angle) <= twist_limit and swing_angle <= swing_limit:
			continue
		var kept_twist := Quaternion(Vector3.RIGHT,
			clampf(twist_angle, -twist_limit, twist_limit))
		var swing: Quaternion = bent["swing"]
		var kept_swing: Quaternion = swing
		if swing_angle > swing_limit and swing_angle > 0.0001:
			kept_swing = Quaternion(swing.get_axis(), swing_limit)
		var kept: Basis = Basis((kept_swing * kept_twist).normalized())
		var fix: Vector3 = _turn_between(bent["in_child"], (bent["in_parent"] as Basis) * kept)
		var excess: float = fix.length()
		if excess < 0.0001:
			continue
		# Correct the spin and never write the transform. The solver answers a written transform as motion.
		var axis: Vector3 = fix / excess
		var along: float = _bodies[child].angular_velocity.dot(axis)
		if along < 0.0:
			_bodies[child].angular_velocity -= axis * along


## Only weighted shapes are touched, because a leg has hundreds and a clip uses two.
func _reskin() -> bool:
	var moved: bool = false
	for skin: Dictionary in _skins:
		var copy := skin["copy"] as MeshInstance3D
		var source := skin["source"] as MeshInstance3D
		var part := skin["part"] as Node3D
		if not is_instance_valid(copy) or not is_instance_valid(source) or not is_instance_valid(part):
			continue
		if not part.has_method("active_blend_shapes"):
			continue
		var count: int = copy.get_blend_shape_count()
		var playing: Array[int] = part.call("active_blend_shapes")
		# Clear only the shapes the clip left. Clearing all of them would read back as
		# a change every frame, and the drive would never let go.
		for shape: int in (skin["held"] as Array[int]):
			if shape < count and not playing.has(shape):
				copy.set_blend_shape_value(shape, 0.0)
				moved = true
		for shape: int in playing:
			if shape < count:
				var weight: float = source.get_blend_shape_value(shape)
				if not is_equal_approx(copy.get_blend_shape_value(shape), weight):
					copy.set_blend_shape_value(shape, weight)
					moved = true
		skin["held"] = playing
	return moved


## Drives by velocity, not force, so the contact solver stops it at a wall in the same step and the gap opens.
func _drive(delta: float, frames_moved: bool) -> void:
	if _released or delta <= 0.0 or _bodies.is_empty():
		return
	if not is_instance_valid(_puppet):
		_let_go()
		return
	_anchor = _bodies[0].global_transform
	_puppet_anchor = _square(_sources[0].global_transform)
	# Where the root will be after this step, or every piece lags its own hips.
	var carry: Transform3D = _step_ahead(_bodies[0], delta)
	var moved: float = 0.0
	for index: int in range(1, _bodies.size()):
		if index >= _sources.size() or not is_instance_valid(_sources[index]):
			continue
		var local: Transform3D = _puppet_anchor.affine_inverse() * _square(
			_sources[index].global_transform)
		var raw: Transform3D = carry * local
		var target := Transform3D(raw.basis.orthonormalized(), raw.origin)
		moved = maxf(moved, local.origin.distance_to(_last_local[index].origin))
		moved = maxf(moved, _turn_between(_last_local[index].basis, local.basis).length())
		var body: RigidBody3D = _bodies[index]
		var here: Transform3D = body.global_transform
		# Authority falls by how much of last step's instruction the piece missed,
		# in the root's frame, not against the clip's new pose or the world's.
		var mine: Transform3D = _anchor.affine_inverse() * here
		_authority[index] = minf(_authority[index], minf(
			clampf(1.0 - _last_local[index].origin.distance_to(mine.origin) / DRIVE_GAP, 0.0, 1.0),
			clampf(1.0 - _turn_between(mine.basis, _last_local[index].basis).length() / DRIVE_TURN,
				0.0, 1.0)))
		_last_local[index] = local
		_last_pose[index] = target
		var gap: Vector3 = target.origin - here.origin
		var spin: Vector3 = _turn_between(here.basis, target.basis)
		var hold: float = _authority[index] * _release
		if hold <= 0.0:
			continue
		var want: Vector3 = gap / delta
		if want.length() > MAX_SPEED:
			want = want.normalized() * MAX_SPEED
		var want_spin: Vector3 = spin / delta
		if want_spin.length() > MAX_SPIN_RATE:
			want_spin = want_spin.normalized() * MAX_SPIN_RATE
		body.linear_velocity = body.linear_velocity.lerp(want, hold)
		body.angular_velocity = body.angular_velocity.lerp(want_spin, hold)
	# The clip is running if the tags turned or the frames moved, because a clip may do either alone.
	if moved < CLIP_STILL and not frames_moved:
		_clip_still_for += delta
	else:
		_clip_still_for = 0.0
	if _clip_still_for >= CLIP_STILL_SECONDS:
		_release = maxf(0.0, _release - delta / DRIVE_RELEASE)
		if _release <= 0.0:
			_let_go()


func _let_go() -> void:
	if _released:
		return
	_released = true
	_release = 0.0
	_resize_boxes()
	_separate()


func _resize_boxes() -> void:
	for index: int in _bodies.size():
		if index >= _meshes.size() or not is_instance_valid(_meshes[index]):
			continue
		var holder: Node3D = _meshes[index]
		var bounds := AABB()
		var first := true
		for child: Node in holder.get_children():
			var copy := child as MeshInstance3D
			if copy == null:
				continue
			var part_bounds: AABB = copy.transform * posed_bounds(copy)
			bounds = part_bounds if first else bounds.merge(part_bounds)
			first = false
		if first:
			continue
		var in_body: AABB = holder.transform * bounds
		for child: Node in _bodies[index].get_children():
			var shape := child as CollisionShape3D
			if shape == null or not (shape.shape is BoxShape3D):
				continue
			(shape.shape as BoxShape3D).size = (in_body.size * SHRINK).maxf(0.05)
			shape.position = in_body.get_center()
		_centres[index] = in_body.get_center()


static func _step_ahead(body: RigidBody3D, delta: float) -> Transform3D:
	var at: Transform3D = body.global_transform
	var spin: Vector3 = body.angular_velocity * delta
	var turned: Basis = at.basis
	if spin.length() > 0.0001:
		turned = Basis(spin.normalized(), spin.length()) * at.basis
	return Transform3D(turned, at.origin + body.linear_velocity * delta)


## `turn` as `{"twist", "swing"}` about `axis`, with `swing * twist == turn`: the
## terms the joint limits are written in, which Euler angles are not.
static func _swing_twist(turn: Quaternion, axis: Vector3) -> Dictionary:
	var around: Vector3 = Vector3(turn.x, turn.y, turn.z).project(axis)
	var twist := Quaternion(around.x, around.y, around.z, turn.w)
	if twist.length_squared() < 0.000001:
		twist = Quaternion.IDENTITY
	else:
		twist = twist.normalized()
	return {"twist": twist, "swing": turn * twist.inverse()}


static func _signed_angle(turn: Quaternion, axis: Vector3) -> float:
	var short: Quaternion = turn if turn.w >= 0.0 else Quaternion(
		-turn.x, -turn.y, -turn.z, -turn.w)
	return short.get_angle() * signf(Vector3(short.x, short.y, short.z).dot(axis))


## The character is drawn at 1/32, and that scale left in a frame does not cancel:
## the waist offset would come out tens of metres long.
static func _square(at: Transform3D) -> Transform3D:
	return Transform3D(at.basis.orthonormalized(), at.origin)


static func _turn_between(from_basis: Basis, to_basis: Basis) -> Vector3:
	var turn: Quaternion = (Quaternion(to_basis.orthonormalized())
		* Quaternion(from_basis.orthonormalized()).inverse()).normalized()
	if turn.w < 0.0:
		turn = Quaternion(-turn.x, -turn.y, -turn.z, -turn.w)
	var angle: float = turn.get_angle()
	if angle < 0.0001:
		return Vector3.ZERO
	return turn.get_axis() * angle


func _physics_process(delta: float) -> void:
	advance(delta)


func is_settled() -> bool:
	return settled


func fastest_piece() -> float:
	var fastest: float = 0.0
	for body: RigidBody3D in _bodies:
		fastest = maxf(fastest, body.linear_velocity.length())
	return fastest


func freeze() -> void:
	if not active or _frozen_root != null:
		return
	var root := Node3D.new()
	root.name = "FrozenCorpse"
	add_child(root)
	root.global_transform = global_transform
	for index: int in _meshes.size():
		var mesh: Node3D = _meshes[index]
		var at: Transform3D = mesh.global_transform
		mesh.get_parent().remove_child(mesh)
		root.add_child(mesh)
		mesh.global_transform = at
	_meshes.clear()
	_free_physics()
	_frozen_root = root
	settled = true
	if settled_reason.is_empty():
		settled_reason = "frozen"


func take_frozen() -> Node3D:
	freeze()
	var root: Node3D = _frozen_root
	_frozen_root = null
	if root != null:
		remove_child(root)
	active = false
	return root


func _sleep() -> void:
	for body: RigidBody3D in _bodies:
		if is_instance_valid(body):
			body.sleeping = true


## Shoves a corpse at rest, kg m/s on `part`. The caller must permit this deviation,
## because in the source a queued body absorbs a shot without moving. False once frozen.
func nudge(impulse: Vector3, part: String = "upper") -> bool:
	if not active or _bodies.is_empty() or impulse == Vector3.ZERO:
		return false
	for body: RigidBody3D in _bodies:
		if is_instance_valid(body):
			body.sleeping = false
	_push(impulse, _part_index(part))
	settled = false
	settled_reason = ""
	elapsed = 0.0
	_still_for = 0.0
	return true


func resting_transform() -> Transform3D:
	if _frozen_root != null:
		return _frozen_root.global_transform
	if _bodies.is_empty():
		return Transform3D.IDENTITY
	return _bodies[0].global_transform


func get_diagnostics() -> Dictionary:
	return {
		"active": active,
		"settled": settled,
		"reason": settled_reason,
		"elapsed": elapsed,
		"fastest": fastest_piece(),
		"bodies": _bodies.size(),
		"build_us": last_build_us,
		"step_us": last_step_us,
		"mode": "powered" if mode == MODE_POWERED else "free",
		"driving": not _released,
		"release": _release,
		"authority": weakest_authority(),
	}


## Radians: x is the absolute twist and y the swing. Compare with `joint_limits`, not the parts' angle.
func joint_excursions() -> Array[Vector2]:
	var out: Array[Vector2] = []
	for joint: int in _joint_of.size():
		var bent: Dictionary = _joint_bend_at(joint)
		if bent.is_empty():
			continue
		out.append(Vector2(absf(float(bent["twist_angle"])), absf(float(bent["swing_angle"]))))
	return out


func joint_limits() -> Array[Vector2]:
	var out: Array[Vector2] = []
	for joint: int in _joint_of.size():
		var child: int = _joint_of[joint]
		out.append(Vector2(float(_plan[child]["twist"]), float(_plan[child]["swing"])))
	return out


## The linear axes are locked, so anything above zero is the solver failing.
func joint_stretch() -> Array[float]:
	var out: Array[float] = []
	for joint: int in _joint_of.size():
		var child: int = _joint_of[joint]
		var parent: int = int(_plan[child]["parent"])
		if parent < 0 or child >= _bodies.size() or parent >= _bodies.size():
			continue
		out.append(absf(_bodies[parent].global_position.distance_to(
			_bodies[child].global_position) - _rest_apart[joint]))
	return out


func _joint_bend_at(joint: int) -> Dictionary:
	var child: int = _joint_of[joint]
	var parent: int = int(_plan[child]["parent"])
	if parent < 0 or child >= _bodies.size() or parent >= _bodies.size():
		return {}
	var in_parent: Basis = _bodies[parent].global_transform.basis.orthonormalized() \
		* _joint_in_parent[joint]
	var in_child: Basis = _bodies[child].global_transform.basis.orthonormalized() \
		* _joint_in_child[joint]
	var split: Dictionary = _swing_twist(
		Quaternion(in_parent.inverse() * in_child).normalized(), Vector3.RIGHT)
	return {
		"in_parent": in_parent,
		"in_child": in_child,
		"twist": split["twist"],
		"swing": split["swing"],
		"twist_angle": _signed_angle(split["twist"], Vector3.RIGHT),
		"swing_angle": (split["swing"] as Quaternion).get_angle(),
	}


## An MD3 part's origin sits on its tag, so `upper` is the waist and `head` the neck.
func key_points() -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	for index: int in _bodies.size():
		out.append(_bodies[index].global_transform)
	return out


func pose_error() -> float:
	if _released or _bodies.is_empty():
		return 0.0
	var worst: float = 0.0
	# Not `_anchor`, which predates the last step and would count the root's fall.
	var root_frame: Transform3D = _bodies[0].global_transform.affine_inverse()
	for index: int in range(1, mini(_bodies.size(), _last_local.size())):
		worst = maxf(worst, _last_local[index].origin.distance_to(
			(root_frame * _bodies[index].global_transform).origin))
	return worst


func authorities() -> Array[float]:
	var out: Array[float] = []
	for hold: float in _authority:
		out.append(hold * _release)
	return out


func weakest_authority() -> float:
	if _authority.size() < 2 or _released:
		return 0.0
	var weakest: float = 1.0
	for index: int in range(1, _authority.size()):
		weakest = minf(weakest, _authority[index])
	return weakest * _release


func clear_ragdoll() -> void:
	_free_physics()
	for mesh: Node3D in _meshes:
		if is_instance_valid(mesh):
			mesh.get_parent().remove_child(mesh)
			mesh.queue_free()
	_meshes.clear()
	if is_instance_valid(_frozen_root):
		remove_child(_frozen_root)
		_frozen_root.queue_free()
	_frozen_root = null
	active = false
	settled = false
	settled_reason = ""
	elapsed = 0.0
	_still_for = 0.0
	_clip_still_for = 0.0
	_last_tick = -1


func _free_physics() -> void:
	for joint: Node in _joints:
		if is_instance_valid(joint):
			joint.get_parent().remove_child(joint)
			joint.queue_free()
	_joints.clear()
	_joint_in_parent.clear()
	_joint_in_child.clear()
	_joint_of.clear()
	_rest_apart.clear()
	_plan.clear()
	_slot_of_part.clear()
	for body: RigidBody3D in _bodies:
		if is_instance_valid(body):
			body.get_parent().remove_child(body)
			body.queue_free()
	_bodies.clear()
	_centres.clear()
	_sources.clear()
	_authority.clear()
	_last_pose.clear()
	_last_local.clear()
	_skins.clear()
	_puppet = null
	_puppet_ms = 0.0
	_released = true
	_release = 0.0


## The physics clock drives the clip; the caller must not advance the puppet as well.
func _advance_puppet(delta: float) -> void:
	if not is_instance_valid(_puppet) or not _puppet.has_method("advance_visual"):
		return
	_puppet_ms += delta * 1000.0
	var whole: int = int(_puppet_ms)
	if whole <= 0:
		return
	_puppet_ms -= float(whole)
	_puppet.call("advance_visual", whole)


func _build_part(index: int, source: Node3D, below: Array[Node3D],
		view_from_world: Transform3D, world_from_view: Transform3D) -> bool:
	var meshes: Array[MeshInstance3D] = _visible_meshes(source, below)
	if meshes.is_empty():
		return false
	var holder := Node3D.new()
	holder.name = str(PARTS[int(_plan[index]["part"])]["part"]).capitalize()
	var at: Transform3D = world_from_view * view_from_world * source.global_transform
	var body := RigidBody3D.new()
	body.name = "Body" + holder.name
	body.mass = float(_plan[index]["mass"])
	body.linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	body.linear_damp = LINEAR_DAMP
	body.angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	body.angular_damp = ANGULAR_DAMP
	body.collision_layer = collision_layer_bits
	body.collision_mask = collision_mask_bits
	body.continuous_cd = true
	add_child(body)
	# Never the 1/32 draw scale (`original_character_view.LEGACY_SCALE`) on the
	# body: a scaled body's shape and inertia disagree. The holder carries it.
	body.global_transform = Transform3D(at.basis.orthonormalized(), at.origin)
	body.add_child(holder)
	holder.transform = Transform3D(Basis.IDENTITY.scaled(at.basis.get_scale()), Vector3.ZERO)
	var bounds := AABB()
	var first := true
	for source_mesh: MeshInstance3D in meshes:
		var copy := MeshInstance3D.new()
		copy.mesh = source_mesh.mesh
		copy.cast_shadow = source_mesh.cast_shadow
		copy.layers = source_mesh.layers
		copy.material_override = source_mesh.material_override
		for surface: int in source_mesh.mesh.get_surface_count():
			var material: Material = source_mesh.get_surface_override_material(surface)
			if material != null:
				copy.set_surface_override_material(surface, material)
		holder.add_child(copy)
		copy.transform = source.global_transform.affine_inverse() * source_mesh.global_transform
		_skins.append({"copy": copy, "source": source_mesh, "part": source, "held": [] as Array[int]})
		for shape: int in source_mesh.get_blend_shape_count():
			var weight: float = source_mesh.get_blend_shape_value(shape)
			if weight != 0.0:
				copy.set_blend_shape_value(shape, weight)
		var part_bounds: AABB = copy.transform * posed_bounds(source_mesh)
		bounds = part_bounds if first else bounds.merge(part_bounds)
		first = false
	var in_body: AABB = holder.transform * bounds
	var shape := CollisionShape3D.new()
	# A box, not a capsule: a capsule rolls.
	var box := BoxShape3D.new()
	box.size = (in_body.size * SHRINK).maxf(0.05)
	shape.shape = box
	shape.position = in_body.get_center()
	body.add_child(shape)
	_bodies.append(body)
	_meshes.append(holder)
	_centres.append(in_body.get_center())
	return true


## A 6DOF joint, not a cone-twist: two chained cone-twists blow up under Godot Physics.
func _join(parent: int, child: int, parent_source: Node3D, view_from_world: Transform3D,
		world_from_view: Transform3D) -> bool:
	var tag_name: String = str(_plan[child]["tag"])
	var tag: Node3D = parent_source.call("get_tag_node", tag_name) as Node3D
	if tag == null:
		return false
	var pivot: Vector3 = (world_from_view * view_from_world * tag.global_transform).origin
	var joint := Generic6DOFJoint3D.new()
	joint.name = "Joint_" + tag_name
	add_child(joint)
	# X along the bone puts the death pose mid-limit. The tag's own X is the way
	# the part faces, which would start the corpse against its limit.
	joint.global_transform = Transform3D(_bone_basis(pivot, child), pivot)
	joint.node_a = joint.get_path_to(_bodies[parent])
	joint.node_b = joint.get_path_to(_bodies[child])
	_joint_in_parent.append(_bodies[parent].global_transform.basis.orthonormalized()
		.inverse() * joint.global_transform.basis)
	_joint_in_child.append(_bodies[child].global_transform.basis.orthonormalized()
		.inverse() * joint.global_transform.basis)
	_joint_of.append(child)
	_rest_apart.append(_bodies[parent].global_position.distance_to(
		_bodies[child].global_position))
	joint.set_flag_x(Generic6DOFJoint3D.FLAG_ENABLE_LINEAR_LIMIT, true)
	joint.set_flag_y(Generic6DOFJoint3D.FLAG_ENABLE_LINEAR_LIMIT, true)
	joint.set_flag_z(Generic6DOFJoint3D.FLAG_ENABLE_LINEAR_LIMIT, true)
	var twist: float = float(_plan[child]["twist"])
	var swing: float = float(_plan[child]["swing"])
	joint.set_flag_x(Generic6DOFJoint3D.FLAG_ENABLE_ANGULAR_LIMIT, true)
	joint.set_param_x(Generic6DOFJoint3D.PARAM_ANGULAR_LOWER_LIMIT, -twist)
	joint.set_param_x(Generic6DOFJoint3D.PARAM_ANGULAR_UPPER_LIMIT, twist)
	joint.set_flag_y(Generic6DOFJoint3D.FLAG_ENABLE_ANGULAR_LIMIT, true)
	joint.set_param_y(Generic6DOFJoint3D.PARAM_ANGULAR_LOWER_LIMIT, -swing)
	joint.set_param_y(Generic6DOFJoint3D.PARAM_ANGULAR_UPPER_LIMIT, swing)
	joint.set_flag_z(Generic6DOFJoint3D.FLAG_ENABLE_ANGULAR_LIMIT, true)
	joint.set_param_z(Generic6DOFJoint3D.PARAM_ANGULAR_LOWER_LIMIT, -swing)
	joint.set_param_z(Generic6DOFJoint3D.PARAM_ANGULAR_UPPER_LIMIT, swing)
	_joints.append(joint)
	return true


func _bone_basis(pivot: Vector3, child: int) -> Basis:
	var centre: Vector3 = _bodies[child].global_transform * _centres[child]
	var along: Vector3 = centre - pivot
	if not along.is_finite() or along.length() < 0.0001:
		along = Vector3.UP
	var forward: Vector3 = along.normalized()
	var helper: Vector3 = Vector3.UP if absf(forward.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT
	var side: Vector3 = forward.cross(helper).normalized()
	return Basis(forward, side.cross(forward).normalized(), side)


func _part_index(part: String) -> int:
	for index: int in PARTS.size():
		if str(PARTS[index]["part"]) == part:
			return _slot_of_part[index] if index < _slot_of_part.size() else -1
	return -1


func _build_plan() -> void:
	_plan.clear()
	_slot_of_part.clear()
	var active: Array = LAYOUTS.get(layout, LAYOUTS[LAYOUT_THREE])
	for part: int in PARTS.size():
		_slot_of_part.append(active.find(_kept_above(part, active)))
	for slot: int in active.size():
		var part: int = int(active[slot])
		var above: int = int(PARTS[part]["parent"])
		var mass: float = 0.0
		for other: int in PARTS.size():
			if _slot_of_part[other] == slot:
				mass += MASS[other]
		_plan.append({
			"part": part,
			"parent": active.find(_kept_above(above, active)) if above >= 0 else -1,
			"tag": str(PARTS[part]["tag"]),
			"tag_owner": above,
			"twist": float(PARTS[part]["twist"]),
			"swing": float(PARTS[part]["swing"]),
			"mass": mass,
		})


static func _kept_above(part: int, active: Array) -> int:
	var at: int = part
	while at >= 0 and not active.has(at):
		at = int(PARTS[at]["parent"])
	return at


static func _descends_from(part: int, ancestor: int) -> bool:
	var at: int = int(PARTS[part]["parent"])
	while at >= 0:
		if at == ancestor:
			return true
		at = int(PARTS[at]["parent"])
	return false


## Once per character at map load, so the first death does not hitch.
static func warm_bounds(view: Node) -> int:
	if not can_build(view):
		return 0
	var read: int = 0
	for entry: Dictionary in PARTS:
		var part := view.get(str(entry["part"])) as Node3D
		for node: Node in part.find_children("*", "MeshInstance3D", true, false):
			var mesh := (node as MeshInstance3D).mesh as ArrayMesh
			if mesh == null or _frame_bounds.has(mesh.get_instance_id()):
				continue
			_bounds_table(mesh)
			read += 1
	return read


## `Mesh.get_aabb()` is the union of every MD3 frame, far larger than one pose.
static func posed_bounds(mesh_instance: MeshInstance3D) -> AABB:
	var mesh := mesh_instance.mesh as ArrayMesh
	if mesh == null:
		return mesh_instance.mesh.get_aabb() if mesh_instance.mesh != null else AABB()
	var table: Array = _bounds_table(mesh)
	if table.is_empty():
		return mesh.get_aabb()
	var bounds := AABB()
	var weight_sum: float = 0.0
	var first := true
	for shape: int in mesh_instance.get_blend_shape_count():
		var weight: float = mesh_instance.get_blend_shape_value(shape)
		if absf(weight) <= 0.0001 or shape + 1 >= table.size():
			continue
		weight_sum += weight
		# Merge rather than blend. That is conservative mid-lerp and exact on a held frame.
		bounds = table[shape + 1] if first else bounds.merge(table[shape + 1])
		first = false
	# NORMALIZED blending: the base pose counts only when the weights sum below one.
	if first or weight_sum < 0.999:
		bounds = table[0] if first else bounds.merge(table[0])
	return bounds


static func _bounds_table(mesh: ArrayMesh) -> Array:
	var key: int = mesh.get_instance_id()
	if _frame_bounds.has(key):
		return _frame_bounds[key]
	var table: Array = []
	if mesh.get_surface_count() > 0:
		var base: Array = mesh.surface_get_arrays(0)
		table.append(_bounds_of(base[Mesh.ARRAY_VERTEX]))
		for shape: Array in mesh.surface_get_blend_shape_arrays(0):
			table.append(_bounds_of(shape[Mesh.ARRAY_VERTEX]))
	_frame_bounds[key] = table
	return table


static func _bounds_of(points: PackedVector3Array) -> AABB:
	if points.is_empty():
		return AABB()
	var bounds := AABB(points[0], Vector3.ZERO)
	for point: Vector3 in points:
		bounds = bounds.expand(point)
	return bounds


## Only visible meshes, because a dead body's weapon is hidden (`original_character_view.show_death`).
static func _visible_meshes(source: Node3D, below: Array[Node3D] = []) -> Array[MeshInstance3D]:
	var found: Array[MeshInstance3D] = []
	for node: Node in source.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		if mesh_instance.mesh == null or not _drawn_under(mesh_instance, source):
			continue
		var nested := false
		for part: Node3D in below:
			if part != null and _is_under(mesh_instance, part):
				nested = true
				break
		if not nested:
			found.append(mesh_instance)
	return found


## `root` itself is excluded: the view may be hidden (one's own body in first person).
static func _drawn_under(node: Node3D, root: Node3D) -> bool:
	var at: Node = node
	while at != null and at != root:
		if at is Node3D and not (at as Node3D).visible:
			return false
		at = at.get_parent()
	return at == root


static func _is_under(node: Node, ancestor: Node) -> bool:
	var at: Node = node
	while at != null:
		if at == ancestor:
			return true
		at = at.get_parent()
	return false
