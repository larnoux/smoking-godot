# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed step portions retain notices from bg_slidemove.c and bg_pmove.c:
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive; 2005-2010 Smokin'
# Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## What a player body stands on, and the floor and step queries its mover asks: the ground
## the original's rules are given under the real ground plane, cached for the body's present
## transform. It moves nothing except `keep_engine_floor_in_step`'s engine floor snap.
extends RefCounted

const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const SourcePmoveBridge = preload("res://scripts/domain/movement/source_pmove_bridge.gd")
const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")

## The flat floor's normal in source axes: straight up.
const SOURCE_GROUND_NORMAL: Vector3 = Vector3(0.0, 0.0, 1.0)
## bg_pmove.c:1487: rising off the plane faster than 10 units/s is not on the ground. In m/s.
const SOURCE_KICKOFF_SPEED: float = 10.0 / 32.0
## A box Jolt has recovered into a tread by a few millimetres still has the tread's top below the ray.
const GROUND_RAY_LIFT: float = 0.02
## Along world x and z from the contact point, for the rays beside the first.
const GROUND_RAY_OFFSET: float = 0.003
const GROUND_RAY_OFFSETS: Array[Vector3] = [
	Vector3(0.0, 0.0, 0.0),
	Vector3(GROUND_RAY_OFFSET, 0.0, 0.0), Vector3(-GROUND_RAY_OFFSET, 0.0, 0.0),
	Vector3(0.0, 0.0, GROUND_RAY_OFFSET), Vector3(0.0, 0.0, -GROUND_RAY_OFFSET),
]
## Farther in height from the cast's contact, the best ray's surface is not believed.
const GROUND_RAY_HEIGHT_TOLERANCE: float = 0.008
## Two ray hits within this are the same height, and the more upright face wins.
const GROUND_RAY_TIE: float = 0.0005
## A contact facing up by no more than this is a wall: a straight trace down misses a plane
## parallel to it.
const GROUND_FACE_UP_MIN: float = 0.01
## In unit-normal y: how much more upright than the rays' face the cast's normal must be to stand.
## 1e-2 would hide any facet within about 8 degrees of upright.
const GROUND_CAST_UPRIGHT_MARGIN: float = 0.001

## As `refresh` leaves it: ground within the snap length, and its unit normal in port and
## source axes. Made once after the mover; the next command reads the same answer.
var hit: bool = false
var normal: Vector3 = Vector3.UP
var normal_src: Vector3 = SOURCE_GROUND_NORMAL
## Only the origin is compared (see the design document).
var _stamp := Transform3D()
var _stamp_floor: bool = false
var valid: bool = false
## Reused by every probe; the ray's mask and exclusion are set per probe.
var _cast := KinematicCollision3D.new()
var _ray := PhysicsRayQueryParameters3D.new()
var _probes: int = 0
var _rays_cast: int = 0
var _snaps: int = 0
var _snaps_refused: int = 0
var _floor_not_walking: int = 0
var _body: CharacterBody3D
var _box_body_frame: Callable


func bind_body(body: CharacterBody3D, box_body_frame: Callable) -> void:
	_body = body
	_box_body_frame = box_body_frame


## For suites and the cost report. `snaps`: commands that ended with the rules walking and the
## engine off its floor; `snaps_refused`: of those, the engine still off it after the snap;
## `floor_not_walking`: the engine on its floor and the rules not walking.
func stats() -> Dictionary:
	return {
		"probes": _probes, "rays": _rays_cast, "snaps": _snaps,
		"snaps_refused": _snaps_refused, "floor_not_walking": _floor_not_walking,
	}


## `SourcePmove.ground_resolve`'s three walking tests in its order (ground hit, no kick-off
## bg_pmove.c:1487, not too steep :1519), asked beforehand: `ground_resolve` has effects (a
## landing) that must happen once.
static func rules_would_walk(velocity_src: Vector3, ground_hit: bool, ground_normal_src: Vector3, params: SourcePmove.Params) -> bool:
	if not ground_hit:
		return false
	if velocity_src.z > 0.0 and velocity_src.dot(ground_normal_src) > 10.0:
		return false
	# `Vector2(x, 0.0).x` rounds to 32 bits, so this is the same comparison as `ground_resolve`'s.
	return ground_normal_src.z >= Vector2(params.min_walk_normal, 0.0).x


## After the mover. `move_and_slide` snaps only a velocity that does not face up, so a body
## walking uphill reads off the floor every other command; PM_GroundTrace reaches 0.25 units
## down (bg_pmove.c:1467). Rules not walking with the engine on its floor are only counted.
func keep_engine_floor_in_step(src: SourcePmove.State, params: SourcePmove.Params) -> void:
	refresh()
	var walking: bool = rules_would_walk(src.velocity, hit, normal_src, params)
	if walking and not _body.is_on_floor():
		_snaps += 1
		_body.apply_floor_snap()
		if not _body.is_on_floor():
			_snaps_refused += 1
		refresh()
	elif _body.is_on_floor() and not walking:
		_floor_not_walking += 1


## `hit` is only "a surface within 0.25 units below"; walkability is `ground_resolve`'s. When the
## cast misses but the engine says grounded, the plane is flat: the engine's normal there blends
## tread and riser. Keyed on position and the floor flag, which the fallback reads; not on yaw.
func refresh() -> void:
	var at := _body.global_transform
	var engine_floor: bool = _body.is_on_floor()
	if valid and _stamp.origin == at.origin and _stamp_floor == engine_floor:
		return
	var found: Dictionary = probe(at)
	if bool(found["hit"]):
		hit = true
		normal = found["normal"]
	else:
		hit = engine_floor
		normal = Vector3.UP
	normal_src = SourcePmoveBridge.to_source(normal) / SourcePmoveBridge.UNITS_PER_METRE
	_stamp = at
	_stamp_floor = engine_floor
	valid = true


## {hit, normal, cast_normal, point, travel, ray_gap, rays, answer}; `answer` is &"cast", &"rays" or
## &"cast_upright". Jolt rounds a convex lip's cast normal, so rays down round the contact read the
## face; a more upright cast still wins, as the original's trace clips the top plane (cm_trace.c:548-569).
func probe(at: Transform3D) -> Dictionary:
	var result := {
		"hit": false, "normal": Vector3.ZERO, "cast_normal": Vector3.ZERO, "point": Vector3.ZERO,
		"travel": 0.0, "ray_gap": -1.0, "rays": false, "answer": &"cast",
	}
	_probes += 1
	FrameProfiler.count(&"space queries")
	if not _body.test_move(_box_body_frame.call(at), Vector3.DOWN * _body.floor_snap_length, _cast, _body.safe_margin, true):
		return result
	var cast_normal: Vector3 = _cast.get_normal()
	result["cast_normal"] = cast_normal
	if cast_normal.y <= GROUND_FACE_UP_MIN:
		return result
	var point: Vector3 = _cast.get_position()
	result["hit"] = true
	result["normal"] = cast_normal
	result["point"] = point
	result["travel"] = _cast.get_travel().length()
	var space := _body.get_world_3d().direct_space_state
	if _ray.exclude.is_empty():
		var excluded: Array[RID] = [_body.get_rid()]
		_ray.exclude = excluded
	_ray.collision_mask = _body.collision_mask
	var start: Vector3 = point + Vector3.UP * GROUND_RAY_LIFT
	var depth: float = GROUND_RAY_LIFT + _body.floor_snap_length
	var found: bool = false
	var best_y: float = 0.0
	var best_normal: Vector3 = Vector3.ZERO
	for offset: Vector3 in GROUND_RAY_OFFSETS:
		var origin: Vector3 = start + offset
		_ray.from = origin
		_ray.to = origin + Vector3.DOWN * depth
		_rays_cast += 1
		FrameProfiler.count(&"ground rays")
		var ray: Dictionary = space.intersect_ray(_ray)
		if ray.is_empty():
			continue
		var ray_normal: Vector3 = ray["normal"]
		if ray_normal.y <= 0.0:
			continue
		var height: float = (ray["position"] as Vector3).y
		if not found or height > best_y + GROUND_RAY_TIE \
				or (absf(height - best_y) <= GROUND_RAY_TIE and ray_normal.y > best_normal.y):
			found = true
			best_y = height
			best_normal = ray_normal
	if found:
		var gap: float = absf(best_y - point.y)
		result["ray_gap"] = gap
		if gap <= GROUND_RAY_HEIGHT_TOLERANCE:
			if cast_normal.y > best_normal.y + GROUND_CAST_UPRIGHT_MARGIN:
				result["answer"] = &"cast_upright"
			else:
				result["normal"] = best_normal
				result["rays"] = true
				result["answer"] = &"rays"
	return result


## Whether the slide just run was stopped by something a step could clear: a wall or riser among
## the slide's own contacts. "Rising" is against the ground plane when there is one, so a velocity
## along an uphill plane may still step (the kick-off rule, bg_pmove.c:1487).
func step_is_worth_trying(
	was_grounded: bool, start_velocity: Vector3, delta: float, start_normal: Vector3,
	start_position: Vector3, original_rules: bool, profile: MovementProfile, source_slide: int,
	end_velocity: Vector3, params: SourcePmove.Params
) -> bool:
	var rising: bool = start_velocity.y > 0.0
	if start_normal != Vector3.ZERO:
		rising = start_velocity.dot(start_normal) > SOURCE_KICKOFF_SPEED
	if original_rules:
		# The original steps in the air too (PM_AirMove ends in PM_StepSlideMove, bg_pmove.c:857).
		if source_refuses_the_step(was_grounded, start_position, profile, source_slide, end_velocity, params):
			FrameProfiler.count(&"step_probe not_grounded_or_rising")
			return false
	elif not was_grounded or rising:
		FrameProfiler.count(&"step_probe not_grounded_or_rising")
		return false
	var horizontal := Vector3(start_velocity.x, 0.0, start_velocity.z) * delta
	if horizontal.length_squared() <= 0.00000001:
		FrameProfiler.count(&"step_probe no_horizontal_motion")
		return false
	var walkable_y := cos(deg_to_rad(profile.max_walkable_angle_degrees))
	for index in _body.get_slide_collision_count():
		if _body.get_slide_collision(index).get_normal(0).y < walkable_y:
			return true
	FrameProfiler.count(&"step_probe nothing_to_climb")
	return false


## PM_StepSlideMove refuses a step only when the velocity the first slide left still rises and no
## walkable floor lies within STEPSIZE below the start (bg_slidemove.c:253-261). That velocity is
## the end velocity under gravity (:217-224) clipped here, locally, by the slide's contacts (:164).
func source_refuses_the_step(
	was_grounded: bool, start_position: Vector3, profile: MovementProfile, source_slide: int,
	end_velocity: Vector3, params: SourcePmove.Params
) -> bool:
	var rising_z: float = _body.velocity.y
	if source_slide == SourcePmove.SLIDE_AIR:
		var end: Vector3 = end_velocity
		for index in _body.get_slide_collision_count():
			var contact_normal: Vector3 = (
				SourcePmoveBridge.to_source(_body.get_slide_collision(index).get_normal(0)) / SourcePmoveBridge.UNITS_PER_METRE
			)
			if end.dot(contact_normal) < 0.0:
				end = SourcePmove.clip_velocity(end, contact_normal, params.overclip)
		rising_z = end.z
	if rising_z <= 0.0 or was_grounded:
		return false
	var transform := _body.global_transform
	transform.origin = start_position
	var below := KinematicCollision3D.new()
	if not _body.test_move(_box_body_frame.call(transform), Vector3.DOWN * profile.step_height, below):
		return true
	return below.get_normal().y < params.step_up_min_normal


## How much of `wanted` a straight lift has room for: all, the sweep's travel, or zero when
## already against something (the source's `allsolid`).
func clear_lift(from: Vector3, wanted: float) -> float:
	var transform := _body.global_transform
	transform.origin = from
	var above := KinematicCollision3D.new()
	if not _body.test_move(_box_body_frame.call(transform), Vector3.UP * wanted, above):
		return wanted
	return maxf(0.0, above.get_travel().y)


static func horizontal_gain(from: Vector3, to: Vector3) -> float:
	return Vector2(to.x - from.x, to.z - from.z).length()
