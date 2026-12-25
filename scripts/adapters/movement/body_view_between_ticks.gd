# SPDX-License-Identifier: GPL-2.0-or-later
## A player body's camera drawn between physics ticks. The body, the eye and everything a shot
## or trace reads stay on the tick: the camera moves only for the rendered frame (`present`)
## and returns to rest at the start of every physics frame (`restore`), before any node's
## `_physics_process`. When to present, restore and snap stays the body's.
extends RefCounted

const EyePose = preload("res://scripts/adapters/movement/body_eye_pose.gd")

## Made by the view, driven by the body; null unless a host asked and a view is attached.
var smoothing: RefCounted = null
## Said by the session at construction, before any view exists; a later view starts from it.
var wanted: bool = false
## The physics frame of a `snap` that found smoothing asked for and no view to do it
## yet, handed to the view's smoothing when it starts; -1 when there is none.
var snap_before_view: int = -1
## Whether the camera is off its rest pose for the rendered frame, so the next
## physics frame puts it back before anything simulated reads it.
var offset_applied: bool = false
## Whether that rendered frame also rolled the camera by the landing's roll, and the roll it
## had before (the lean's), which the next physics frame puts back.
var rolled: bool = false
var rest_roll: float = 0.0
var _body: CharacterBody3D
var _rest_position: Callable


func bind_body(body: CharacterBody3D, rest_position: Callable) -> void:
	_body = body
	_rest_position = rest_position


static func seconds_per_tick() -> float:
	var rate: int = Engine.physics_ticks_per_second
	return 1.0 / float(rate) if rate > 0 else 0.0


## Hands the new smoothing any snap that came before the view did (a spawn). True when there
## is a smoothing now, so the body connects the restore.
func start(view: Object) -> bool:
	if view == null or not view.has_method(&"make_view_smoothing"):
		return false
	smoothing = view.call(&"make_view_smoothing") as RefCounted
	if smoothing == null:
		return false
	if snap_before_view >= 0:
		smoothing.snap(snap_before_view)
		snap_before_view = -1
	return true


## The body jumped this physics frame (a respawn, a teleport, a server
## correction): its step is drawn at once rather than swept across the jump.
func snap() -> void:
	if smoothing != null:
		smoothing.snap(Engine.get_physics_frames())
	elif wanted:
		snap_before_view = Engine.get_physics_frames()


## `fraction` of a tick past the last physics step: the engine's interpolation fraction.
func present(fraction: float, camera: Camera3D, death_view: bool, view: Object, eye: EyePose) -> void:
	if smoothing == null or camera == null or death_view or camera.top_level:
		return
	var rest: Vector3 = _rest_position.call()
	var drawn: Vector3 = smoothing.camera_local(Engine.get_physics_frames(), fraction, _body.global_position, _body.global_basis, rest)
	# CG_StepOffset is the last thing the source does to the view origin, after the
	# interpolation and everything else, and it is the last thing done here.
	drawn.y -= smoothing.step_offset(
		Engine.get_physics_frames(), fraction, seconds_per_tick()
	)
	# A stance change's eye height arrives over DUCK_TIME, `vieworg[2] -= cg.duckChange * ...`
	# (`cg_view.c:553-556`); the legs below go with it like the rest.
	drawn.y -= smoothing.duck_offset(
		Engine.get_physics_frames(), fraction, seconds_per_tick()
	)
	# The landing dip comes just before it there (`cg_view.c:574-600`); both only add. The
	# legs below go down with it, as the source hangs them off `vieworg` (`cg_players.c:3846`).
	drawn.y += smoothing.land_offset(
		Engine.get_physics_frames(), fraction, seconds_per_tick()
	)
	if camera.position != drawn:
		camera.position = drawn
		eye.origin = drawn
	# The legs belong to the view, not the body: whatever moves the eye off the body
	# for a frame moves them too, or they leap up the screen as a stair sweep holds
	# the eye back by the whole rise.
	if view != null:
		view.call(&"offset_legs", drawn - rest)
	# The landing's or a bullet hit's roll, `refdefViewAngles[ROLL] += cg.landAngleChange * f`
	# (`cg_view.c:589-599`), on top of the lean's roll, for this rendered frame only. The eye's
	# angles are not touched: the source rolls `refdef`, and the shot reads `ps.viewangles`.
	var roll: float = smoothing.land_roll(Engine.get_physics_frames(), fraction, seconds_per_tick())
	# Still rolled by an earlier rendered frame of this physics frame (a lean pose since would
	# have put the lean's roll back and cleared `offset_applied`).
	var still_rolled: bool = offset_applied and rolled
	if roll != 0.0 or still_rolled:
		if not still_rolled:
			rest_roll = camera.rotation.z
		camera.rotation.z = rest_roll + roll
	rolled = roll != 0.0
	offset_applied = drawn != rest or rolled


## A bullet hit's shake, from the current physics frame.
func shake(angle_degrees: float) -> void:
	if smoothing != null:
		smoothing.shake(Engine.get_physics_frames(), angle_degrees)


## The newest landing or shake, or `{}` without smoothing.
func land_state() -> Dictionary:
	if smoothing == null:
		return {}
	return smoothing.land_state()


## While a network correction replays commands the view already drew, their landings and
## snap leave the view's landing alone.
func set_replaying(replaying: bool) -> void:
	if smoothing != null:
		smoothing.replaying = replaying


## Metres along world up the first-person weapon is drawn above where it hangs
## (cg_weapons.c:1093-1100). Presentation only; 0.0 wherever `present` draws nothing.
func weapon_land_offset(camera: Camera3D, death_view: bool) -> float:
	if smoothing == null or camera == null or death_view or camera.top_level:
		return 0.0
	return smoothing.weapon_land_offset(
		Engine.get_physics_frames(), Engine.get_physics_interpolation_fraction(), seconds_per_tick()
	)


## Called on SceneTree's `physics_frame`, emitted ahead of every `_physics_process`, so the
## camera is back on the tick before anything simulated reads it.
func restore(camera: Camera3D, death_view: bool, view: Object, eye: EyePose) -> void:
	if not offset_applied:
		return
	offset_applied = false
	if camera != null and not death_view and not camera.top_level:
		var rest: Vector3 = _rest_position.call()
		camera.position = rest
		eye.origin = rest
		if rolled:
			camera.rotation.z = rest_roll
	rolled = false
	if view != null:
		view.call(&"offset_legs", Vector3.ZERO)


## The view sweeps a step's rise out over the source's 200 ms. Only the local player has
## smoothing, so a bot pays a null test and no more.
func sweep_step(rise: float) -> void:
	if smoothing == null or rise <= 0.0:
		return
	smoothing.step(Engine.get_physics_frames(), rise, seconds_per_tick())
