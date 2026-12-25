# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed portions retain notices from bg_pmove.c and bg_slidemove.c:
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive; 2005-2010 Smokin'
# Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## The velocity's bookkeeping between the original's rules and the engine's mover: the
## velocity split (each 60 Hz command run as the `pmove_fixed` commands it holds, the body
## moved once by their summed displacement) and PM_SlideMove's closing clips.
extends RefCounted

const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const SourcePmoveBridge = preload("res://scripts/domain/movement/source_pmove_bridge.gd")
const MovementState = preload("res://scripts/domain/movement/movement_state.gd")
const GroundProbe = preload("res://scripts/adapters/movement/body_ground_probe.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

## 0 is off: one command of the tick's length, bit for bit the path without the split. Read once
## when the body is built; 1 to 16, so a 60 Hz tick always holds a command.
var step_msec: int = velocity_step_msec_from(DevSwitches.text(DevSwitches.VELOCITY_STEP_MSEC))
## The tick in flight: its sub-steps (0 unsplit or closed), whether the body walked at its start
## and stood on a plane it could not walk, its start (source units), the summed displacement,
## and the origin and velocity the closing PM_CrashLand reads as `previous_*`.
var steps: int = 0
var walking: bool = false
var on_plane: bool = false
var blocked: bool = false
var start_origin: Vector3 = Vector3.ZERO
var disp: Vector3 = Vector3.ZERO
var prev_origin: Vector3 = Vector3.ZERO
var prev_velocity: Vector3 = Vector3.ZERO
## Gathered for `last_source_events`.
var events: Array = []
var land_delta: float = 0.0
## Of the slide the mover kept (the first, or a kept step's raised one): what the closing clips
## the last sub-step's velocity against.
var contacts := PackedVector3Array()
var _cast := KinematicCollision3D.new()
## Per sub-step: the origin and velocity before it and what it left, for a landing inside the tick.
var sub_before_origin := PackedVector3Array()
var sub_before_velocity := PackedVector3Array()
var sub_after_origin := PackedVector3Array()
var sub_after_velocity := PackedVector3Array()
var sub_after_ground := PackedByteArray()
var sub_after_flags := PackedInt32Array()
var sub_after_time := PackedInt32Array()
var sub_after_knock := PackedInt32Array()
## Since the body was built: ticks split, landings found inside a tick, and of those the ones
## with sub-steps left to run on the floor.
var ticks: int = 0
var landings: int = 0
var landings_rest: int = 0
var _body: CharacterBody3D
var _box_body_frame: Callable


func bind_body(body: CharacterBody3D, box_body_frame: Callable) -> void:
	_body = body
	_box_body_frame = box_body_frame


## A whole 1 to 16 ms, else 0 (off), the empty string included.
static func velocity_step_msec_from(text: String) -> int:
	var trimmed := text.strip_edges()
	if not trimmed.is_valid_int():
		return 0
	var value: int = trimmed.to_int()
	return value if value >= 1 and value <= 16 else 0


## The `pmove_fixed` commands (bg_pmove.c:4063-4084) ending inside tick `sequence`. 0 when a
## step is longer than the tick, which leaves it unsplit. A function of the sequence alone, so
## the server, the client and its replay cut a command alike.
@warning_ignore("integer_division")
static func velocity_split_steps(sequence: int, tick_rate: int, step_msec: int) -> int:
	var slice: int = tick_rate * step_msec
	if step_msec <= 0 or slice <= 0 or slice > 1000:
		return 0
	var tick: int = maxi(0, sequence)
	return ((tick + 1) * 1000) / slice - (tick * 1000) / slice


func stats() -> Dictionary:
	return {"ticks": ticks, "landings": landings, "landings_rest": landings_rest}


func steps_for(original_rules: bool, sequence: int, delta: float) -> int:
	if not original_rules or step_msec <= 0 or delta <= 0.0:
		return 0
	return velocity_split_steps(sequence, roundi(1.0 / delta), step_msec)


## In port axes, from a source-unit `displacement`. A walking body's overclip residue upward is
## not handed to the mover on the flat floor, as the unsplit path does not hand it.
func handed_velocity(displacement: Vector3, delta: float, plane_on: bool, src: SourcePmove.State) -> Vector3:
	var handed: Vector3 = displacement
	if not plane_on and src.frame.walking and handed.z > 0.0:
		handed.z = 0.0
	return SourcePmoveBridge.to_port(handed) / delta


## The sub-step a falling body lands in, or -1: the first whose end lies within the ground probe
## of the floor a cast along the displacement finds. A wall met first, or a face too steep to
## walk, is no landing: the closing then reads the ground at the tick's end.
func contact_step(params: SourcePmove.Params) -> int:
	var probe: float = Vector2(params.ground_probe, 0.0).x
	var motion: Vector3 = SourcePmoveBridge.to_port(disp - Vector3(0.0, 0.0, probe))
	FrameProfiler.count(&"space queries")
	if not _body.test_move(_box_body_frame.call(_body.global_transform), motion, _cast, _body.safe_margin):
		return -1
	if _cast.get_normal().y < params.min_walk_normal:
		return -1
	var floor_z: float = start_origin.z + SourcePmoveBridge.to_source(_cast.get_travel()).z
	for index: int in steps:
		if sub_after_origin[index].z <= floor_z + probe:
			return index
	return -1


func capture_contacts() -> void:
	contacts.clear()
	for index: int in _body.get_slide_collision_count():
		contacts.append(_body.get_slide_collision(index).get_normal(0))


## PM_SlideMove's end clip (bg_slidemove.c:149-213) for a split tick: the last sub-step's velocity
## against each kept contact it moves into, then the floor the rules know, both ways after a kept
## step (:306-308). A running pm_time (:222-224) or the water jump's arc is not clipped.
func close_slide(
	src: SourcePmove.State, source_slide: int, state: MovementState, params: SourcePmove.Params,
	plane_on: bool, ground: GroundProbe, step_kept_on_plane: bool
) -> void:
	if source_slide == SourcePmove.SLIDE_NONE or src.pm_time != 0 or state.water_jump_time_ms > 0:
		return
	var overclip: float = params.overclip
	var v: Vector3 = src.velocity
	var floor_known: bool = false
	var floor_normal: Vector3 = GroundProbe.SOURCE_GROUND_NORMAL
	if plane_on:
		ground.refresh()
		floor_known = ground.hit
		floor_normal = ground.normal_src
	else:
		floor_known = _body.is_on_floor()
	for contact: Vector3 in contacts:
		if floor_known and contact.angle_to(_body.up_direction) <= _body.floor_max_angle + 0.001:
			continue
		var normal: Vector3 = SourcePmoveBridge.to_source(contact) / SourcePmoveBridge.UNITS_PER_METRE
		if v.dot(normal) < 0.0:
			v = SourcePmove.clip_velocity(v, normal, overclip)
	if floor_known and (step_kept_on_plane or v.dot(floor_normal) < 0.0):
		v = SourcePmove.clip_velocity(v, floor_normal, overclip)
	src.velocity = v


## PM_SlideMove's clip of `endVelocity` (bg_slidemove.c:161-164); the engine clipped the other.
## With `floor_is_fiction` a floor contact is skipped: a ramp's normal would leave a downward part
## the next walk move rescales into speed.
func clip_end_velocity_by_the_slide(frame: SourcePmove.Frame, overclip: float, floor_is_fiction: bool) -> void:
	var end: Vector3 = frame.end_velocity
	for index in _body.get_slide_collision_count():
		var contact_normal: Vector3 = _body.get_slide_collision(index).get_normal(0)
		if floor_is_fiction and contact_normal.angle_to(_body.up_direction) <= _body.floor_max_angle + 0.001:
			continue
		var normal: Vector3 = SourcePmoveBridge.to_source(contact_normal) / SourcePmoveBridge.UNITS_PER_METRE
		if end.dot(normal) < 0.0:
			end = SourcePmove.clip_velocity(end, normal, overclip)
	frame.end_velocity = end


## For a body that ended on the floor under flat-floor rules: clips the engine's velocity and the
## end velocity against `SOURCE_GROUND_NORMAL` when they move into it, keeping a ramp's fall out
## of the rules' velocity.
static func clip_into_the_fiction_floor(src: SourcePmove.State, gravity: bool, overclip: float, step_kept_on_plane: bool) -> void:
	if src.velocity.dot(GroundProbe.SOURCE_GROUND_NORMAL) < 0.0:
		src.velocity = SourcePmove.clip_velocity(src.velocity, GroundProbe.SOURCE_GROUND_NORMAL, overclip)
	# An air step that landed clips both ways (`_step_kept_on_plane`, never set with this floor otherwise).
	if gravity and (step_kept_on_plane or src.frame.end_velocity.dot(GroundProbe.SOURCE_GROUND_NORMAL) < 0.0):
		src.frame.end_velocity = SourcePmove.clip_velocity(src.frame.end_velocity, GroundProbe.SOURCE_GROUND_NORMAL, overclip)


## The slide's second half against the probed ground plane (bg_slidemove.c:81-87), never a
## contact's normal, which on a convex lip blends two faces. `move_and_slide` zeroes a non-upward
## y on the floor; PM_SlideMove keeps it (:155-164), so the handed y is put back.
func close_slide_on_ground_plane(
	src: SourcePmove.State, gravity: bool, overclip: float, state: MovementState, ground: GroundProbe,
	step_kept_on_plane: bool
) -> void:
	var handed_y: float = state.velocity.y
	if _body.is_on_floor() and handed_y <= 0.0:
		_body.velocity.y = handed_y
	src.velocity = SourcePmoveBridge.to_source(_body.velocity)
	ground.refresh()
	if gravity:
		# Floor contacts are left to the probed plane below.
		clip_end_velocity_by_the_slide(src.frame, overclip, ground.hit)
	if ground.hit:
		# After a kept step the clip acts whatever the sign (bg_pmove.c:268-285), so the next
		# ground trace does not kick the body off the top (bg_slidemove.c:306-308). Otherwise
		# only a velocity into the plane clips (:155-164).
		var clip_both_ways: bool = step_kept_on_plane
		if clip_both_ways or src.velocity.dot(ground.normal_src) < 0.0:
			src.velocity = SourcePmove.clip_velocity(src.velocity, ground.normal_src, overclip)
		if gravity and (clip_both_ways or src.frame.end_velocity.dot(ground.normal_src) < 0.0):
			src.frame.end_velocity = SourcePmove.clip_velocity(src.frame.end_velocity, ground.normal_src, overclip)
	SourcePmove.slide_end(src, gravity)
