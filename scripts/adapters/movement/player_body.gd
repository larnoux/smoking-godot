# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed step portions retain notices from bg_slidemove.c:
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive; 2005-2010 Smokin'
# Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## A player's body: node-free movement rules, moved through CharacterBody3D's slide solver.
extends CharacterBody3D

signal aim_visuals_changed(shown: bool)

const MovementCommand = preload("res://scripts/domain/movement/movement_command.gd")
const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const MovementRules = preload("res://scripts/domain/movement/movement_rules.gd")
const MovementState = preload("res://scripts/domain/movement/movement_state.gd")
const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const SourcePmoveBridge = preload("res://scripts/domain/movement/source_pmove_bridge.gd")
const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")
const WaterPresence = preload("res://scripts/adapters/movement/water_presence.gd")
const LadderPresence = preload("res://scripts/adapters/movement/ladder_presence.gd")
const BoxedFreeAim = preload("res://scripts/domain/aim/boxed_free_aim.gd")
const AimSettings = preload("res://scripts/domain/aim/aim_settings.gd")
const AimSettingsLoader = preload("res://scripts/adapters/aim/aim_settings_loader.gd")
const ScopeOptics = preload("res://scripts/domain/weapons/scope_optics.gd")
const AimDebugViews = preload("res://scripts/domain/aim/aim_debug_views.gd")
const GroundProbe = preload("res://scripts/adapters/movement/body_ground_probe.gd")
const WorldRecovery = preload("res://scripts/adapters/movement/body_world_recovery.gd")
const VelocityBookkeeping = preload("res://scripts/adapters/movement/body_velocity_bookkeeping.gd")
const EyePose = preload("res://scripts/adapters/movement/body_eye_pose.gd")
const AimRig = preload("res://scripts/adapters/movement/body_aim_rig.gd")
const ViewBetweenTicks = preload("res://scripts/adapters/movement/body_view_between_ticks.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

const COLLIDER_NODE_NAME := &"PlayerCollider"
const LOOK_SENSITIVITY: float = 0.0025
## Fallback for a weapon without a rendered barrel vector.
const BOXED_MUZZLE_LOCAL: Vector3 = AimSettings.FALLBACK_MUZZLE_LOCAL
const BOXED_MUZZLE_DEPTH: float = AimSettings.FALLBACK_MUZZLE_DEPTH
const STEP_QUERY_CLEARANCE: float = 0.002
## A sweep that starts inside the physics margin of the surface it must clear collides with it.
const STEP_SWEEP_MARGIN: float = 1.0 / 32.0
const WORLD_SOLID_MASK: int = WorldRecovery.WORLD_SOLID_MASK
const PENETRATION_TOLERANCE: float = WorldRecovery.PENETRATION_TOLERANCE
## Jolt rounds a box's edges by its margin, and at the default 0.04 m every stair lip reads as a wall.
const BODY_COLLISION_MARGIN: float = 0.01
## SURFACE_CLIP_EPSILON (cm_local.h:135, cm_trace.c:592-634), under the feet only.
const FLOOR_CLIP_EPSILON: float = 0.125 * MovementProfile.METRES_PER_LEGACY_UNIT
## Past Jolt's rounded lip: contact distance 0.02 + body margin 0.01 + 5 mm. Spent once per riser.
const STEP_LANDING_CLEARANCE: float = 0.035
## bg_slidemove.c:326's step threshold (`delta > 2`); below it a step earns no landing reach.
const STEP_MIN_RISE: float = 2.0 / 32.0
const PENETRATION_SCAN_TICKS: int = 6
const REST_VELOCITY_EPSILON_SQ: float = 0.0025
## Four source units, in metres.
const LEAN_WALL_MARGIN: float = 4.0 / 32.0
## The original client's cheat-protected `r_znear` default (SG 1.1 code/renderer/tr_init.c).
const CAMERA_NEAR_UNITS: float = 4.0
const AIM_MODE_KEY: Key = KEY_F1
const AIM_DEBUG_CYCLE_KEY: Key = KEY_F8
const AIM_VISUALS_KEY: Key = KEY_F7
const IRON_SIGHT_BUTTON: MouseButton = MOUSE_BUTTON_RIGHT
const IRON_SIGHT_KEY: Key = KEY_V

## bg_public.h:142 (MINS_Z -24) and DEAD_VIEWHEIGHT, bg_pmove.c:1653-1657, bg_public.h:150.
const ORIGIN_ABOVE_FEET_UNITS: float = 24.0
const DEAD_VIEWHEIGHT_UNITS: float = -16.0
const DEAD_EYE_HEIGHT_METRES: float = (ORIGIN_ABOVE_FEET_UNITS + DEAD_VIEWHEIGHT_UNITS) * MovementProfile.METRES_PER_LEGACY_UNIT
const DEAD_EYE_LOCAL: Vector3 = Vector3(0.0, DEAD_EYE_HEIGHT_METRES, 0.0)

var _profile := MovementSettingsLoader.profile()
var _rules := MovementRules.new()
var _state := MovementState.new()
## Read once, when the body is built; water, ladders, lean and view are the same under either.
var _original_rules: bool = MovementSettingsLoader.original_rules()
## 0 under the original's rules: PM_SlideMove clips against every plane (bg_slidemove.c:149-213).
var _engine_wall_min_slide_angle: float = wall_min_slide_angle
## Only pm_flags and pm_time persist here; the rest is copied in from `_state` per command.
var _source := SourcePmove.State.new()
var _source_command := SourcePmove.Command.new()
var _source_params: SourcePmove.Params = MovementSettingsLoader.source_params()
var _source_slide: int = SourcePmove.SLIDE_NONE
var _source_dry: bool = false
var _last_source_events: Array = SourcePmove.NO_EVENTS
var _last_land_delta: float = 0.0
const SOURCE_GROUND_NORMAL: Vector3 = GroundProbe.SOURCE_GROUND_NORMAL
const SOURCE_KICKOFF_SPEED: float = GroundProbe.SOURCE_KICKOFF_SPEED
## Effective only with `_original_rules`; `SMOKING_GROUND_PLANE` overrides it.
var _source_ground_plane: bool = DevSwitches.flag(DevSwitches.GROUND_PLANE)
var _ground := GroundProbe.new()
## The slide's closing then clips against the plane the step landed on (bg_slidemove.c:306-308).
var _step_kept_on_plane: bool = false
var _split := VelocityBookkeeping.new()
## Built by a host's view rig; null on a body nobody looks through. Nothing simulated reads it.
var _camera: Camera3D
var _eye_fov: float = 75.0
var _eye_near: float = 0.05
var _looked_through: bool = true
var _looked_through_told: bool = false
## Given every pose write the camera is given, in the same order, so the two hold the same bits.
var _eye := EyePose.new()
var _eye_posed: bool = false
var _eye_before_death_view: Transform3D = Transform3D.IDENTITY
var _eye_before_spectating: Transform3D = Transform3D.IDENTITY
var _collider: CollisionShape3D
var _box_counter_turned: bool = false
var _box_seen_basis: Basis = Basis.IDENTITY
var _box_squared_against: Basis = Basis.IDENTITY
var _box_squared_valid: bool = false
var _controls_enabled: bool = true
## Asked by name, because loading the input state's script would put it in the map bake's key closure.
var _input_state: RefCounted = null
var _external_driver: bool = false
## Only the STAT_KNOCKTIME counter reads it (`ps.stats[STAT_HEALTH] <= 0`, g_active.c:1515).
var _alive: bool = true
var _reload_active: bool = false
var _command_sequence: int = 0
var _last_command: RefCounted
var _yaw: float = 0.0
var _pitch: float = 0.0
## A host narrows the pitch when its rules do, as for a Gatling gunner (bg_pmove.c:3515-3530).
const DEFAULT_PITCH_LIMIT: float = 1.45
var _pitch_limit: float = DEFAULT_PITCH_LIMIT
var _aim_rig := AimRig.new()
var _boxed_aim: RefCounted = BoxedFreeAim.new()
var _boxed_enabled: bool = false
## Presentation only: the intent, the command and every shot are free aim's.
var _dynamic_aim: bool = false
var _dynamic_turn: Vector2 = Vector2.ZERO
var _show_aim_line: bool = false
var _show_aim_box: bool = false
var _show_barrel_markers: bool = false
var _show_aim_marker: bool = false
var _aim_debug_level: int = AimSettings.DEBUG_OFF
## Polled, so losing window focus with the key down cannot leave the sights stuck up.
var _iron_sight_held: bool = false
var _iron_sight_allowed: bool = true
var _iron_sight_driven: bool = false
var _iron_sight_blend: float = 0.0
## Wheel magnification on top of the record's own `fov_scale`.
var _iron_sight_zoom: float = 1.0
## Before the pull onto the shot's vertical plane, so the debug ray keeps a visible length.
var _drawn_muzzle_origin: Vector3 = Vector3.ZERO
var _hip_camera_fov: float = 0.0
## The eye is at the Sharps scope's glass, with the original's fixed 22.5 degrees and the mouse slowed to match.
var _scope_zoom: bool = false
var _look_sensitivity: float = LOOK_SENSITIVITY
var _aim_visuals_visible: bool = true
## The aim visuals draw in the world and would show through a menu.
var _menu_open: bool = false
var _boxed_world_barrel_provider: Node3D
var _authoritative_aim_enabled := false
var _authoritative_aim_pose: Dictionary = {}
## A plain object because an adapter may not name presentation.
var _view: Object = null
var _view_expects_word: bool = false
var _air_crouch_tucked: bool = false
var _lean_settings: RefCounted = null
var _water := WaterPresence.new()
var _ladder := LadderPresence.new()
var _death_view: bool = false
## Ends at the spawn, not at the view's `end`, because the session resets a player before the host ends the view.
var _dead_by_death_view: bool = false
var _spectating: bool = false
var _between := ViewBetweenTicks.new()
var _view_smoothing: RefCounted:
	get:
		return _between.smoothing
	set(value):
		_between.smoothing = value
var _penetration_scan: int = 0
var _recovering_from_world: bool = false
var _recovery := WorldRecovery.new()
## Set by a teleport, so the next step checks the new place before moving the player out of it.
var _penetration_forced: bool = false


func _init() -> void:
	_ground.bind_body(self, _box_body_frame)
	_recovery.bind_body(self, _box_basis, snap_view)
	_split.bind_body(self, _box_body_frame)
	_between.bind_body(self, _camera_rest_position)


func _ready() -> void:
	collision_layer = 1
	collision_mask = 1
	_ensure_body_nodes()
	_load_aim_settings()
	if _view_smoothing != null:
		_connect_view_restore()


func _enter_tree() -> void:
	_keep_the_box_square()


## Here, not in the input state, so the dispatch order and the handled-in viewport are this body's.
func _unhandled_input(event: InputEvent) -> void:
	if _input_state != null:
		var pointer: int = _input_state.pointer_event(event, _controls_enabled)
		if pointer == _input_state.EVENT_TAKEN:
			get_viewport().set_input_as_handled()
		if pointer != _input_state.EVENT_PASSED:
			return
	if event is InputEventKey and event.pressed and not event.echo and _controls_enabled:
		var code: int = event.physical_keycode if event.physical_keycode != 0 else event.keycode
		if code == AIM_MODE_KEY:
			cycle_aim_mode()
			get_viewport().set_input_as_handled()
			return
		if code == AIM_DEBUG_CYCLE_KEY:
			AimDebugViews.cycle()
			refresh_aim_debug_views()
			get_viewport().set_input_as_handled()
			return
		if code == AIM_VISUALS_KEY:
			set_aim_visuals_visible(not _aim_visuals_visible)
			get_viewport().set_input_as_handled()
			return
	if _input_state == null or not _controls_enabled or _death_view or not _input_state.pointer_captured():
		return
	if _input_state.is_turn(event):
		# cg.zoomSensitivity (cg_view.c:760-765).
		var turn: Vector2 = _input_state.turn_of(event) * _look_sensitivity * scope_sensitivity()
		apply_mouse_turn(turn)


## Not gated on `_external_driver`: a host supplying the command does not silence local input.
func _process(_delta: float) -> void:
	_apply_iron_sight_held(iron_sight_input_active())
	_follow_iron_sight_blend()
	if _dynamic_aim and _boxed_enabled and _view != null and not _authoritative_aim_pose.is_empty():
		_view.call(&"dynamic_aim_advance", _dynamic_turn, _delta, _iron_sight_blend)
		_dynamic_turn = Vector2.ZERO
		_sync_weapon_pose()
	if _view_smoothing != null:
		present_view(Engine.get_physics_interpolation_fraction())


func _physics_process(delta: float) -> void:
	if _external_driver:
		return
	_command_sequence += 1
	advance_command(get_current_command(), delta)


func advance_command(command: RefCounted, delta: float) -> void:
	var eye_before: float = get_eye_height()
	_keep_the_box_square()
	# Recover before the step, or a player dropped under the street falls on through it on the next step.
	if _penetration_forced or _recovering_from_world:
		_penetration_forced = false
		_recovering_from_world = recover_from_world()
	FrameProfiler.begin(&"movement/rules")
	if _last_command == null:
		_last_command = command.duplicate_command()
	else:
		_last_command.copy_from(command)
	# STAT_KNOCKTIME counts down before Pmove (g_active.c:1511), pm_time before the move (bg_pmove.c:3978).
	var msec: int = int(round(delta * 1000.0))
	# The sub-step count follows the command's sequence, so server, client and replay cut it alike.
	_split.steps = 0
	var split_steps: int = _split.steps_for(_original_rules, int(command.sequence), delta)
	if split_steps > 0:
		msec = split_steps * _split.step_msec
	else:
		MovementRules.count_knock_time(_state, msec, _alive)
	if _original_rules:
		# pm_time is dropped once, inside the command, where PmoveSingle drops it.
		_source_dry = false
		_sync_source_timers()
	else:
		MovementRules.drop_knockback_timer(_state, msec)
	# PmoveSingle sets the water level before the stance and ground; PM_WaterMove goes ahead of the ladder.
	_water.sample(self, _state, get_eye_height())
	var swimming := _water.update_swimming(_state)
	var climbing := _ladder.begin_step(swimming, _last_command)
	if FrameProfiler.enabled:
		_count_rest_state(swimming, climbing)
	var air_delta: float = delta if split_steps == 0 else float(msec) / 1000.0
	if swimming:
		if split_steps > 0:
			MovementRules.count_knock_time(_state, msec, _alive)
		_update_held_stance(_last_command)
		_water.advance(self, _state, _last_command, _profile, _view_forward(), _view_right(), delta)
	elif climbing:
		if split_steps > 0:
			MovementRules.count_knock_time(_state, msec, _alive)
		_update_held_stance(_last_command)
		_state.velocity = _ladder.advance(
			_state.velocity, _last_command, _profile, _ladder_forward(), _ladder_right(), delta
		)
		_water.advance_air(_state, air_delta)
	else:
		if split_steps > 0:
			_advance_source_rules_split(delta, split_steps)
		elif _original_rules:
			_advance_source_rules(delta, msec)
		else:
			_rules.advance(
				_state,
				_last_command,
				_profile,
				_desired_world_direction(_last_command.move),
				is_on_floor(),
				_has_standing_headroom(),
				delta
			)
		_water.advance_air(_state, air_delta)
	_advance_lean(_last_command, delta)
	_aim_rig.refresh_eye_pivot(self, _pitch, eye_position)
	_apply_stance()
	velocity = _state.velocity
	FrameProfiler.end(&"movement/rules")
	FrameProfiler.begin(&"movement/collide")
	var water_jumping := _state.water_jump_time_ms > 0
	var before_y: float = global_position.y
	# A drop further than the player's fall, the snap and the slop means something shoved them, so query at once.
	var fall_allowance: float = (
		maxf(0.0, -velocity.y) * delta + _profile.floor_snap_length + PENETRATION_TOLERANCE
	)
	if _ladder.active or _water.swimming:  # PM_LadderMove and PM_WaterMove slide directly, no step probe
		move_and_slide()
	else:
		FrameProfiler.begin(&"movement/step_probe")
		if _split.steps > 0:
			_move_split(delta)
		else:
			_slide_with_step(delta)
		FrameProfiler.end(&"movement/step_probe")
	if water_jumping:
		# PM_SlideMove restores the pre-collision velocity while a pm_time timer runs.
		velocity = _state.velocity
	_finish_air_tuck_after_landing()
	# Recover after the move. Undoing `move_and_slide`'s push first only drives the player further into the floor.
	_penetration_scan -= 1
	var shoved_down: bool = before_y - global_position.y > fall_allowance
	if _recovering_from_world or shoved_down or _penetration_scan <= 0:
		_penetration_scan = PENETRATION_SCAN_TICKS
		_recovering_from_world = recover_from_world()
	if _split.steps > 0:
		_finish_split_command()
	elif _original_rules:
		_finish_source_command(msec)
	_state.velocity = velocity
	_state.position = global_position
	_state.grounded = is_on_floor()
	FrameProfiler.end(&"movement/collide")
	FrameProfiler.begin(&"movement/legs")
	if _view != null:
		var looked_through: bool = (
			_controls_enabled and not _death_view and not _spectating and _camera != null and _camera.current
		)
		# A body nobody looks through says so once and is then silent until told.
		if looked_through or _view_expects_word:
			_view_expects_word = looked_through
			_view.call(&"tick_advanced", delta, looked_through,
				global_basis, velocity, _state.crouched, bool(_last_command.walk_held), _pitch, not _aim_rig.eye_pivot)
	FrameProfiler.end(&"movement/legs")
	_between.offset_applied = false
	if _view_smoothing != null:
		# The view follows the eye height over DUCK_TIME (cg_playerstate.c:591-595, cg_view.c:553-556).
		var eye_change: float = get_eye_height() - eye_before
		if eye_change != 0.0:
			_view_smoothing.duck(Engine.get_physics_frames(), eye_change)
		_view_smoothing.record(Engine.get_physics_frames(), global_position, _camera_rest_position())


func get_current_command() -> RefCounted:
	return _sample_physical_movement()


func sample_local_movement() -> RefCounted:
	_command_sequence += 1
	return _sample_physical_movement()


func _sample_physical_movement() -> RefCounted:
	var command := MovementCommand.new()
	if _input_state != null and _controls_enabled and _input_state.pointer_captured():
		# Conventional input space: negative Y is forward (W).
		command.move = _input_state.move()
		command.jump_held = _input_state.jump_held()
		command.crouch_held = _input_state.crouch_held()
		command.walk_held = _input_state.walk_held()
		command.lean = _sampled_lean()
		command.reload_active = _reload_active
	command.sequence = _command_sequence
	return command


## Holds for exactly one command step: the ladder contact and the 20-unit-down ground observation.
func set_ladder_observation(observation: Dictionary) -> void:
	_ladder.set_observation(observation)


func get_camera() -> Camera3D:
	return _camera


func set_looked_through(value: bool) -> void:
	_looked_through = value
	_looked_through_told = true
	if _camera != null:
		_camera.current = value


func is_looked_through() -> bool:
	return _looked_through


## The camera's transform to the bit. Watching, the held camera (bg_pmove.c:3929-3934, g_active.c:1905-1925);
## dead, the body's dead eye (bg_pmove.c:3495-3497), never the death camera (cg_view.c:873-880).
func eye_global_transform() -> Transform3D:
	if _spectating and _camera != null:
		return _camera.global_transform
	if _eye.basis_dirty:
		_eye.rebuild_basis()
	var body: Transform3D = global_transform
	if _has_dead_eye():
		return Transform3D((body.basis * _eye.basis).orthonormalized(), body * DEAD_EYE_LOCAL)
	return Transform3D((body.basis * _eye.basis).orthonormalized(), body * _eye.origin)


## The origin of `eye_global_transform()` to the bit, without building a basis.
func eye_global_origin() -> Vector3:
	if _spectating and _camera != null:
		return _camera.global_position
	if _has_dead_eye():
		return global_transform * DEAD_EYE_LOCAL
	return global_transform * _eye.origin


## The basis of `eye_global_transform()` to the bit. For the shot eye ask `_own_eye_basis`.
func _eye_global_basis() -> Basis:
	if _spectating and _camera != null:
		return _camera.global_basis
	return _own_eye_basis()


## `ps.viewangles`, the direction a shot starts along, whatever camera a view holds.
func _own_eye_basis() -> Basis:
	if _eye.basis_dirty:
		_eye.rebuild_basis()
	return (global_basis * _eye.basis).orthonormalized()


## Not `_death_view`, because `ClientSpawn` gives the living eye while the view still holds the
## camera. Readers ask `_spectating` first, since a dead player who went to watch has flown their `ps.origin` away.
func _has_dead_eye() -> bool:
	return not _alive or _dead_by_death_view


func has_eye() -> bool:
	return _eye_posed


func get_eye_height() -> float:
	return _profile.crouching_eye_height if _state.crouched else _profile.standing_eye_height


## Includes the lean, so a shot, throw or line of sight from here leaves the head past the corner.
func eye_position() -> Vector3:
	return (
		global_position
		+ Vector3.UP * get_eye_height()
		+ global_transform.basis * LeanRules.eye_offset(
			_state.lean, _lean_record(), _lean_stance_scale()
		)
	)


## -1 fully left, +1 fully right.
func get_lean() -> float:
	return _state.lean


func set_lean_settings(settings: RefCounted) -> void:
	_lean_settings = settings
	_apply_lean_pose()


## A lean is an angle, so a crouched body travels less far than a standing one.
func _lean_stance_scale() -> float:
	return LeanRules.stance_scale(get_eye_height(), _profile.standing_eye_height)


func _lean_record() -> RefCounted:
	if _lean_settings == null:
		_lean_settings = LeanSettingsLoader.shared()
	return _lean_settings


func get_aim() -> Vector2:
	return Vector2(_yaw, _pitch)


func is_boxed_aim_enabled() -> bool:
	return _boxed_enabled


## The only place the settings narrow the lead as the sights come up: the shot axis and the
## posed model both read it here, so the picture cannot point where the bullet does not go.
func get_boxed_aim_offset() -> Vector2:
	if not _boxed_enabled:
		return Vector2.ZERO
	if _authoritative_aim_enabled:
		return _boxed_aim.weapon_offset
	return AimSettingsLoader.shared().lead_for_blend(_boxed_aim.weapon_offset, _iron_sight_blend)


## Local intent is sampled once by the host's simulation tick. It contains no
## projected muzzle coordinates, animation frame, FOV, or view-derived blend.
func authoritative_aim_intent(sight_hand: String = "single") -> Dictionary:
	return {"mode": 1 if _boxed_enabled else 0, "lead": _boxed_aim.weapon_offset if _boxed_enabled else Vector2.ZERO, "ads_held": iron_sight_input_active(), "sight_hand": sight_hand}


func authoritative_eye_world() -> Transform3D:
	# A shot leaves the body's own eye, never a held camera (CalcMuzzlePoint reads only `ps`).
	var basis: Basis = _own_eye_basis() if _eye_posed else Basis.from_euler(Vector3(_pitch, _yaw, 0.0))
	# The pivoted eye: the bore starts where the sight being looked through starts, or V2
	# inherits vanilla's parallax.
	return Transform3D(basis.orthonormalized(), pivoted_eye_position())


func set_authoritative_aim_enabled(enabled: bool) -> void:
	if _authoritative_aim_enabled == enabled:
		return
	_authoritative_aim_enabled = enabled
	if not enabled:
		_authoritative_aim_pose.clear()
	_sync_weapon_pose()
	_sync_aim_debug_view()


func set_authoritative_aim_pose(pose: Dictionary) -> bool:
	if not _authoritative_aim_enabled or not bool(pose.get("ok", false)) or not pose.get("bores_eye") is Array:
		push_warning("Authoritative aim pose rejected: missing or invalid binding")
		return false
	_authoritative_aim_pose = pose.duplicate(true)
	_iron_sight_blend = float(pose.get("ads_blend", 0.0))
	_apply_iron_sight_zoom()
	_sync_weapon_pose()
	return true


func authoritative_aim_pose() -> Dictionary:
	return _authoritative_aim_pose.duplicate(true)


## In dynamic aim, the rig's drawn pose of the authoritative one; bores and shots unchanged.
func _presented_aim_pose() -> Dictionary:
	if not _dynamic_aim or not _boxed_enabled or _view == null:
		return _authoritative_aim_pose
	return _view.call(&"dynamic_aim_pose", _authoritative_aim_pose, _boxed_aim.weapon_offset) as Dictionary


func is_authoritative_aim_bound() -> bool:
	return _authoritative_aim_enabled and bool(_authoritative_aim_pose.get("ok", false))


## Decides whether a HUD draws the crosshair; every host asks here.
func hud_aim_mode() -> String:
	if is_authoritative_aim_bound():
		return "boxed_v2"
	return "boxed_unsupported" if _boxed_enabled else "vanilla"


func is_authoritative_aim_enabled() -> bool:
	return _authoritative_aim_enabled


func get_boxed_aim_half_width() -> float:
	return _boxed_aim.half_width


func get_boxed_aim_half_height() -> float:
	return _boxed_aim.half_height


func refresh_boxed_aim_weapon_view() -> void:
	_sync_weapon_pose()


func set_boxed_world_barrel_provider(provider: Node3D) -> void:
	if _boxed_world_barrel_provider == provider:
		return
	if is_instance_valid(_boxed_world_barrel_provider) and _boxed_world_barrel_provider.has_method("set_free_aim_vector_visible"):
		_boxed_world_barrel_provider.call("set_free_aim_vector_visible", false)
	_boxed_world_barrel_provider = provider
	_sync_aim_debug_view()


func get_boxed_muzzle_transform() -> Transform3D:
	if _authoritative_aim_enabled:
		var bores: Array = _authoritative_aim_pose.get("bores_eye", [])
		if not bores.is_empty() and bores[0] is Transform3D:
			return authoritative_eye_world() * (bores[0] as Transform3D)
		push_warning("No authoritative bore is bound")
		return Transform3D.IDENTITY
	if is_instance_valid(_boxed_world_barrel_provider) and not _boxed_world_barrel_provider.is_queued_for_deletion() and _boxed_world_barrel_provider.has_method("get_free_aim_world_barrel_transform"):
		if _boxed_enabled and _boxed_world_barrel_provider.has_method("sync_free_aim_pose"):
			_boxed_world_barrel_provider.call("sync_free_aim_pose", get_aim(), get_boxed_aim_offset())
		var world_barrel: Transform3D = _boxed_world_barrel_provider.call("get_free_aim_world_barrel_transform")
		if world_barrel != Transform3D.IDENTITY:
			return world_barrel
	var offset: Vector2 = get_boxed_aim_offset()
	var local_basis := Basis.from_euler(Vector3(offset.y, offset.x, 0.0))
	var eye: Transform3D = eye_global_transform()
	var gun_basis: Basis = eye.basis * local_basis
	var origin: Vector3 = eye.origin + gun_basis * BOXED_MUZZLE_LOCAL
	# The V1 compatibility projection of the drawn muzzle, where a weapon view reports one.
	origin = AimRig.projected_muzzle_origin(_camera, origin)
	_drawn_muzzle_origin = origin
	return Transform3D(gun_basis, _on_sight_plane(origin, gun_basis))


## For drawing only: the overlay's ray starts here, parallel to the shot, because a ray from the
## true origin (on the sight line's vertical plane) projects to a stub.
func get_boxed_drawn_muzzle_origin() -> Vector3:
	return _drawn_muzzle_origin


func _on_sight_plane(origin: Vector3, gun_basis: Basis) -> Vector3:
	if not _eye_posed:
		return origin
	return AimRig.on_sight_plane(origin, gun_basis, eye_global_origin())


## Separate from `_process` so a headless suite can check what switches the sights off.
func iron_sight_input_active() -> bool:
	if not _iron_sight_allowed or _death_view:
		return false
	if not accepts_local_input():
		# This drops the sights when the player alt-tabs or opens a menu with the button down.
		return _iron_sight_driven
	return _input_state.sight_held(IRON_SIGHT_BUTTON, IRON_SIGHT_KEY)


## The host disables sight input for a two-pistol selection. RMB still reaches
## the participant command, where it fires the right physical hand.
func set_iron_sight_allowed(allowed: bool) -> void:
	if _iron_sight_allowed == allowed:
		return
	_iron_sight_allowed = allowed
	_apply_iron_sight_held(iron_sight_input_active())


## For a test, replay, network peer or bot; local input overrides it while this actor takes it.
func set_iron_sight_held(value: bool) -> void:
	_iron_sight_driven = value
	_apply_iron_sight_held(iron_sight_input_active())


func _apply_iron_sight_held(value: bool) -> void:
	if _iron_sight_held == value:
		return
	_iron_sight_held = value
	if _camera == null:
		return
	AimRig.request_iron_sight(_camera, value)


func is_iron_sight_held() -> bool:
	return _iron_sight_held


## 0 at the hip, 1 aligned. Always 0 for a weapon with no measured record.
func iron_sight_blend() -> float:
	return _iron_sight_blend


## The weapon view owns the travel; the zoom and the lead the shot and pose share follow it.
func _follow_iron_sight_blend() -> void:
	if _authoritative_aim_enabled:
		return
	var blend := 0.0
	if _camera != null:
		blend = AimRig.drawn_iron_sight_blend(_camera)
	if is_equal_approx(blend, _iron_sight_blend):
		return
	_iron_sight_blend = blend
	_apply_iron_sight_zoom()
	_sync_weapon_pose()


## Meaningful only while the sights are up; the host sends wheel notches here then.
func adjust_iron_sight_zoom(steps: int) -> void:
	var settings: RefCounted = AimSettingsLoader.shared()
	var wanted: float = _iron_sight_zoom * pow(float(settings.iron_sight_zoom_step), float(steps))
	_iron_sight_zoom = clampf(wanted, 1.0, float(settings.iron_sight_zoom_max))
	_apply_iron_sight_zoom()


func iron_sight_zoom() -> float:
	return _iron_sight_zoom


func reset_iron_sight_zoom() -> void:
	_iron_sight_zoom = 1.0
	_apply_iron_sight_zoom()


## At a death view's `begin` and `end`. The original draws no crosshair or weapon for a dead
## player and clears `cg.zoomed` (cg_view.c 715-717).
func set_death_view(active: bool) -> void:
	if _death_view == active:
		return
	_death_view = active
	_dead_by_death_view = active
	if active:
		# The view saved the camera's transform just before it called this.
		_eye_before_death_view = _eye.transform()
		_iron_sight_driven = false
		_iron_sight_zoom = 1.0
		_apply_iron_sight_held(false)
		_iron_sight_blend = 0.0
		_apply_iron_sight_zoom()
		if _view != null:
			_view.call(&"hide_legs")
	elif _camera != null:
		# The view put the camera's saved transform back just before it called this.
		_eye.set_transform(_eye_before_death_view)
		_camera.rotation = Vector3(_pitch, 0.0, 0.0)
		_eye.set_rotation(Vector3(_pitch, 0.0, 0.0))
		_apply_lean_pose()
	_tell_aim_debug_view(true)


func is_death_view() -> bool:
	return _death_view


## At a spectator view's `begin` and `end`. A watcher has no body (`SpectatorThink` unlinks it),
## so the legs go; the zoom is left.
func set_spectating(value: bool) -> void:
	if _spectating == value:
		return
	_spectating = value
	if value:
		_eye_before_spectating = _eye.transform()
	else:
		_eye.set_transform(_eye_before_spectating)
	if value and _view != null:
		_view.call(&"hide_legs")
	_tell_aim_debug_view(true)


func is_spectating() -> bool:
	return _spectating


func set_scope_zoom(enabled: bool) -> void:
	_scope_zoom = enabled
	# cg.zoomed is also what the map's far clip reads (cg_ents.c:936), so the map's culler is told.
	if is_inside_tree():
		get_tree().call_group(&"map_vis_culler", &"set_zoomed", enabled)
	_apply_iron_sight_zoom()


## Vertical, as a Godot camera takes it.
func scope_fov() -> float:
	var viewport: Viewport = get_viewport()
	var size: Vector2 = Vector2(viewport.get_visible_rect().size) if viewport != null else Vector2.ZERO
	return ScopeOptics.fov_y_degrees(size)


## cg.zoomSensitivity: 1 off the glass, the narrowed picture's share of the ordinary one on it.
func scope_sensitivity() -> float:
	return ScopeOptics.sensitivity(_fov()) if _scope_zoom and _eye_posed else 1.0


func _fov() -> float:
	return _camera.fov if _camera != null else _eye_fov


## Stores the value as a camera does, in single precision and only within 1..179 degrees.
func _set_fov(value: float) -> void:
	if _camera != null:
		_camera.fov = value
		_eye_fov = _camera.fov
	elif value >= 1.0 and value <= 179.0:
		_eye_fov = Vector2(value, 0.0).x


func _near() -> float:
	return _camera.near if _camera != null else _eye_near


func _apply_iron_sight_zoom() -> void:
	if not _eye_posed:
		return
	if _scope_zoom:
		# No blend: `cg.zoomTime = -1` overshoots CG_CalcFov's factor at once (cg_view.c:634-655, 719-731).
		if _hip_camera_fov <= 0.0:
			_hip_camera_fov = _fov()
		_set_fov(scope_fov())
		return
	if _iron_sight_blend <= 0.0:
		if _hip_camera_fov > 0.0:
			_set_fov(_hip_camera_fov)
		_hip_camera_fov = 0.0
		return
	if _hip_camera_fov <= 0.0:
		_hip_camera_fov = _fov()
	var scale := 1.0
	if _authoritative_aim_enabled:
		scale = maxf(1.0, float(_authoritative_aim_pose.get("fov_scale", 1.0)))
	else:
		scale = AimRig.iron_sight_fov_scale(_camera, scale)
	# The dialled magnification follows the blend too, so raising the sights does not snap to it.
	scale *= lerpf(1.0, _iron_sight_zoom, clampf(_iron_sight_blend, 0.0, 1.0))
	if is_finite(scale) and scale > 0.0:
		_set_fov(_hip_camera_fov / scale)


func apply_mouse_turn(turn: Vector2) -> void:
	if _boxed_enabled:
		_boxed_aim.advance(turn)
	if _dynamic_aim:
		_dynamic_turn += turn
	apply_aim(_yaw + turn.x, _pitch + turn.y)
	_sync_weapon_pose()


func aim_mode_name() -> String:
	if not _boxed_enabled:
		return "original"
	return "dynamic" if _dynamic_aim else "free_aim"


func cycle_aim_mode() -> void:
	var next: String = "original" if _boxed_enabled else "free_aim"
	if _view != null and _view.has_method(&"next_aim_mode"):
		next = str(_view.call(&"next_aim_mode", aim_mode_name()))
	set_aim_mode_name(next)
	if _view != null and _view.has_method(&"aim_mode_changed"):
		_view.call(&"aim_mode_changed", aim_mode_name())


## Dynamic needs a view rig that draws it; without one it is free aim.
func set_aim_mode_name(mode: String) -> void:
	var dynamic: bool = mode == "dynamic" and _view != null and _view.has_method(&"dynamic_aim_pose")
	var was_boxed: bool = _boxed_enabled
	var redraw: bool = dynamic != _dynamic_aim
	if redraw:
		_dynamic_aim = dynamic
		_dynamic_turn = Vector2.ZERO
		if _view != null and _view.has_method(&"dynamic_aim_reset"):
			_view.call(&"dynamic_aim_reset")
	set_boxed_aim_enabled(mode != "original")
	if redraw and _boxed_enabled == was_boxed:
		_sync_weapon_pose()


func set_boxed_aim_enabled(enabled: bool) -> void:
	if _boxed_enabled == enabled:
		return
	_boxed_enabled = enabled
	_boxed_aim.reset()
	_sync_weapon_pose()
	_sync_aim_debug_view()


## A bad or missing config file is not an error; a rejected key is reported once.
func _load_aim_settings() -> void:
	var settings := AimSettingsLoader.shared()
	AimDebugViews.bind_settings_source(AimSettingsLoader.shared)
	settings.apply_to(_boxed_aim)
	_look_sensitivity = settings.mouse_sensitivity_radians_per_pixel
	_show_aim_marker = settings.show_aim_marker
	_aim_visuals_visible = AimDebugViews.overlay_shown()
	_read_aim_debug_views()
	for rejection: String in settings.rejected:
		push_warning("Aim setting " + rejection)


func refresh_aim_debug_views() -> void:
	_read_aim_debug_views()
	set_aim_visuals_visible(AimDebugViews.overlay_shown())
	_sync_aim_debug_view()


func _read_aim_debug_views() -> void:
	_show_aim_box = AimDebugViews.shown(AimDebugViews.BOX)
	_show_aim_line = AimDebugViews.shown(AimDebugViews.LINE)
	_show_barrel_markers = AimDebugViews.shown(AimDebugViews.BARREL)
	_aim_debug_level = AimDebugViews.debug_level()


## For a launcher or capture. The player's switches follow it, so menu and screen agree.
func set_aim_debug_level(value: int) -> void:
	AimDebugViews.apply_level(value)
	_read_aim_debug_views()
	# Exactly the step asked for: step 2 is the sight line without the barrel switch's muzzle tag.
	_aim_debug_level = AimSettings.clamp_debug_level(value)
	_sync_aim_debug_view()


## Presentation only: the shot is unchanged.
func set_aim_visuals_visible(value: bool) -> void:
	AimDebugViews.set_overlay_shown(value)
	if _aim_visuals_visible == value:
		return
	_aim_visuals_visible = value
	_tell_aim_debug_view(true)
	aim_visuals_changed.emit(value)


func _visuals_shown() -> bool:
	return _aim_visuals_visible and not _death_view and not _spectating and not _menu_open


func set_menu_open(value: bool) -> void:
	if _menu_open == value:
		return
	_menu_open = value
	_tell_aim_debug_view(true)


func aim_visuals_visible() -> bool:
	return _aim_visuals_visible


func aim_debug_snapshot() -> Dictionary:
	return {
		AimDebugViews.BOX: _show_aim_box,
		AimDebugViews.LINE: _show_aim_line,
		AimDebugViews.BARREL: _show_barrel_markers,
		"marker": _show_aim_marker,
		"overlay": _aim_visuals_visible,
		"level": _aim_debug_level,
	}


func aim_debug_facts() -> Dictionary:
	return {
		"boxed": _boxed_enabled,
		"line": _show_aim_line,
		"box": _show_aim_box,
		"marker": _show_aim_marker,
		"shown": _visuals_shown(),
	}


## `visuals_only` for a change of what may be drawn (death view, spectating, a menu, F7).
func _tell_aim_debug_view(visuals_only: bool) -> void:
	if _view != null and _view.has_method(&"aim_debug_changed"):
		_view.call(&"aim_debug_changed", visuals_only)


func _sync_aim_debug_view() -> void:
	_tell_aim_debug_view(false)
	var vector_shown: bool = _boxed_enabled and _show_barrel_markers and not _authoritative_aim_enabled
	if is_instance_valid(_boxed_world_barrel_provider) and _boxed_world_barrel_provider.has_method("set_free_aim_vector_visible"):
		_boxed_world_barrel_provider.call("set_free_aim_vector_visible", vector_shown)
	if _camera != null:
		AimRig.show_aim_vector(_camera, vector_shown, _aim_debug_level if _boxed_enabled else 0)


func _sync_weapon_pose() -> void:
	if _camera == null:
		return
	if _authoritative_aim_enabled:
		AimRig.pose_authoritative(_camera, _authoritative_aim_pose, _presented_aim_pose)
		return
	var offset: Vector2 = get_boxed_aim_offset()
	AimRig.pose_free_aim(
		_camera, offset, _boxed_enabled, _show_barrel_markers, _aim_debug_level if _boxed_enabled else 0, _iron_sight_held
	)


func set_pitch_limit(limit: float) -> void:
	_pitch_limit = clampf(limit, 0.0, DEFAULT_PITCH_LIMIT) if is_finite(limit) else DEFAULT_PITCH_LIMIT
	apply_aim(_yaw, _pitch)


func get_pitch_limit() -> float:
	return _pitch_limit


func set_eye_pivot(enabled: bool) -> void:
	if _aim_rig.eye_pivot == enabled:
		return
	_aim_rig.eye_pivot = enabled
	_apply_lean_pose()


func has_eye_pivot() -> bool:
	return _aim_rig.eye_pivot


## Where the camera sits and a shot leaves: anything that must agree with the crosshair asks
## this. A line of sight, a pickup reach and a bot's view use `eye_position()`.
func pivoted_eye_position() -> Vector3:
	if not _aim_rig.eye_pivot:
		return eye_position()
	return eye_position() + global_transform.basis * _aim_rig.eye_pivot_offset(_pitch)


func apply_aim(yaw: float, pitch: float) -> void:
	_yaw = yaw
	_pitch = clampf(pitch, -_pitch_limit, _pitch_limit)
	rotation.y = _yaw
	_keep_the_box_square()
	if _camera != null:
		_camera.rotation.x = _pitch
	if _eye_posed:
		if _eye.angles_stale:
			_eye.refresh_angles()
		_eye.angles.x = _pitch
		_eye.basis_dirty = true
		if _aim_rig.eye_pivot:
			_apply_lean_pose()


func reset_player(spawn: Vector3) -> void:
	snap_view()
	set_boxed_world_barrel_provider(null)
	_pitch_limit = DEFAULT_PITCH_LIMIT
	_aim_rig.eye_pivot = true
	_aim_rig.eye_pivot_clearance = 1.0
	global_position = spawn
	velocity = Vector3.ZERO
	apply_aim(0.0, 0.0)
	_boxed_aim.reset()
	_sync_weapon_pose()
	_state = MovementState.new()
	_state.position = spawn
	# ClientSpawn memsets the client, so the original's pm_flags, pm_time and the rest are cleared too.
	_reset_source_state()
	_ground.valid = false
	_penetration_scan = 0
	_penetration_forced = true
	_recovery.ticks = 0
	_recovery.lifted = 0.0
	_alive = true
	_dead_by_death_view = false
	_last_command = null
	_air_crouch_tucked = false
	_ladder.reset()
	_water.reset()
	_apply_collider_bounds(_profile.standing_height, _profile.standing_height * 0.5)
	if _camera != null:
		_camera.position = Vector3(0.0, _profile.standing_eye_height, 0.0)
		_camera.rotation.z = 0.0
	if _eye_posed:
		_eye.origin = Vector3(0.0, _profile.standing_eye_height, 0.0)
		if _eye.angles_stale:
			_eye.refresh_angles()
		_eye.angles.z = 0.0
		_eye.basis_dirty = true
	if _view != null:
		_view.call(&"reset_legs")


## Keeps the local aim; a predicting client calls it before replaying unacknowledged commands.
func set_authoritative_state(position: Vector3, body_velocity: Vector3, crouched: bool) -> void:
	snap_view()
	global_position = position
	_keep_the_box_square()
	velocity = body_velocity
	_state.position = position
	_state.velocity = body_velocity
	_state.crouched = crouched
	_ground.valid = false
	if _original_rules:
		# The correction carries no timers, so pm_time is kept (see the design document).
		_restore_source_velocity_and_stance(body_velocity, crouched)
	_air_crouch_tucked = false
	_penetration_scan = 0
	_penetration_forced = true
	_apply_stance()


func get_snapshot() -> Dictionary:
	var command := _last_command if _last_command != null else get_current_command()
	return {
		"speed": velocity.length(),
		"grounded": is_on_floor(),
		"crouched": _state.crouched,
		"lean": _state.lean,
		"position": global_position,
		"movement_input": command.move,
		"crouch_input": command.crouch_held,
		"ladder_active": _ladder.active,
		"water_level": _state.water_level,
		"swimming": _water.swimming,
		"air_remaining_ms": _state.air_remaining_ms,
	}


func accepts_local_input() -> bool:
	return _input_state != null and _controls_enabled and _input_state.pointer_captured()


func set_controls_enabled(enabled: bool) -> void:
	_controls_enabled = enabled


func set_input_state(state: RefCounted) -> void:
	_input_state = state


func input_state() -> RefCounted:
	return _input_state


func set_external_driver(enabled: bool) -> void:
	_external_driver = enabled


func set_reload_active(active: bool) -> void:
	_reload_active = active


func _ensure_body_nodes() -> void:
	_collider = get_node_or_null(NodePath(COLLIDER_NODE_NAME)) as CollisionShape3D
	if _collider == null:
		_collider = CollisionShape3D.new()
		_collider.name = COLLIDER_NODE_NAME
		add_child(_collider)
	var body_shape := BoxShape3D.new()
	body_shape.margin = BODY_COLLISION_MARGIN
	_collider.shape = body_shape
	_apply_collider_bounds(_profile.standing_height, _profile.standing_height * 0.5)
	_box_squared_valid = false
	_keep_the_box_square()

	# A camera a view attached before this ran is written here too.
	_eye.origin.y = _profile.standing_eye_height
	_eye_posed = true
	_eye_near = Vector2(CAMERA_NEAR_UNITS * MovementProfile.METRES_PER_LEGACY_UNIT, 0.0).x
	if _camera != null:
		_camera.position.y = _profile.standing_eye_height
		_camera.near = CAMERA_NEAR_UNITS * MovementProfile.METRES_PER_LEGACY_UNIT
	floor_snap_length = _profile.floor_snap_length
	floor_max_angle = deg_to_rad(_profile.max_walkable_angle_degrees)
	_apply_wall_slide_angle()


func _apply_wall_slide_angle() -> void:
	wall_min_slide_angle = 0.0 if _original_rules else _engine_wall_min_slide_angle


## One view at a time. A second replaces the first, which keeps whatever it built.
func attach_view(view: Object) -> void:
	# A view that goes while a rendered frame has the eye off the body leaves it on the tick.
	_restore_view()
	_view = view
	_view_expects_word = view != null
	_camera = null
	_view_smoothing = null
	if view == null:
		return
	if view.has_method(&"camera"):
		_camera = view.call(&"camera") as Camera3D
	if _camera != null:
		if _eye.angles_stale:
			_camera.transform = _eye.transform()
		else:
			_camera.position = _eye.origin
			_camera.rotation = _eye.angles
			if _eye.scale != Vector3.ONE:
				_camera.scale = _eye.scale
		_camera.near = CAMERA_NEAR_UNITS * MovementProfile.METRES_PER_LEGACY_UNIT
		_camera.fov = _eye_fov
		# Both writes, in this order, because a camera giving up the screen hands it to the viewport's oldest other camera.
		_camera.current = true
		if _looked_through_told:
			_camera.current = _looked_through
	if _between.wanted:
		_start_view_smoothing()
	_tell_aim_debug_view(false)


func detach_view() -> void:
	_restore_view()
	_view = null
	_camera = null
	_view_smoothing = null


func attached_view() -> Object:
	return _view


func has_view() -> bool:
	return _view != null


func _apply_stance() -> void:
	var height := _profile.crouching_height if _state.crouched else _profile.standing_height
	var eye_height: float = get_eye_height()
	var collider_center := height * 0.5
	# The airborne leg tuck is a port addition; swimming up is not a jump.
	var launching_or_rising := _state.velocity.y > 0.0 and not _water.swimming
	if launching_or_rising and _ground_plane_on() and not _ladder.active:
		# Launching is leaving the plane at the kick-off speed (bg_pmove.c:1487). The ground is asked
		# here because `set_authoritative_state` applies the stance outside a command.
		_refresh_source_ground()
		if _ground.hit:
			launching_or_rising = _state.velocity.dot(_ground.normal) > SOURCE_KICKOFF_SPEED
	if _state.crouched and launching_or_rising:
		var tucked_center := _profile.standing_height - _profile.crouching_height * 0.5
		if _air_crouch_tucked or _can_place_collider(_profile.crouching_height, tucked_center):
			collider_center = tucked_center
			_air_crouch_tucked = true
	elif _air_crouch_tucked:
		if _state.crouched and not _can_place_collider(_profile.crouching_height, collider_center):
			collider_center = _profile.standing_height - _profile.crouching_height * 0.5
		else:
			_air_crouch_tucked = false
	_apply_collider_bounds(height, collider_center)
	if _camera != null:
		_camera.position.y = eye_height
	# The eye takes no write here: `_apply_lean_pose` replaces its whole origin next.
	_apply_lean_pose()


## PM_CheckDuck for the ladder and water paths, because the original ducks before it chooses a move at all.
func _update_held_stance(command: RefCounted) -> void:
	if command.crouch_held:
		_state.crouched = true
	elif _has_standing_headroom():
		_state.crouched = false


func _sampled_lean() -> float:
	var settings := _lean_record()
	if not settings.enabled:
		return 0.0
	return LeanRules.axis(
		_input_state.key_held(settings.lean_left_key),
		_input_state.key_held(settings.lean_right_key)
	)


## Swimming and ladders refuse a lean, which walks back upright there.
func _advance_lean(command: RefCounted, delta: float) -> void:
	var settings := _lean_record()
	var requested: float = float(command.lean) if command != null else 0.0
	if is_zero_approx(requested) and is_zero_approx(_state.lean):
		_state.lean = 0.0
		return
	var allowed: bool = settings.enabled and not _water.swimming and not _ladder.active
	var intent: float = LeanRules.advance(
		_state.lean, requested, allowed, settings.transition_seconds, delta
	)
	_state.lean = LeanRules.limited_by_clearance(intent, _lean_clearance(intent))


## Checks world solids only, so leaning through another player is allowed.
func _lean_clearance(fraction: float) -> float:
	if not is_inside_tree() or is_zero_approx(fraction):
		return 1.0
	var offset: Vector3 = LeanRules.eye_offset(fraction, _lean_record(), _lean_stance_scale())
	var span: float = offset.length()
	var margin: float = _lean_wall_margin()
	if span <= LEAN_WALL_MARGIN:
		return 1.0
	var from: Vector3 = global_position + Vector3.UP * get_eye_height()
	var direction: Vector3 = (global_transform.basis * offset).normalized()
	var to: Vector3 = from + direction * (span + margin)
	FrameProfiler.count(&"space queries")
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(
		PhysicsRayQueryParameters3D.create(from, to, 1, [get_rid()])
	)
	if hit.is_empty():
		return 1.0
	var reached: float = from.distance_to(hit.get("position", to) as Vector3)
	# The leaning eye drops, so the ray meets the wall at a slant. The margin is measured along the normal.
	var facing: float = maxf(0.25, -direction.dot(hit.get("normal", -direction) as Vector3))
	return clampf((reached - margin / facing) / span, 0.0, 1.0)


## Enough that no corner of the near plane reaches through the wall, whatever the roll or zoom.
func _lean_wall_margin() -> float:
	if not _eye_posed:
		return LEAN_WALL_MARGIN
	var tan_half_vertical: float = tan(deg_to_rad(_fov()) * 0.5)
	var size: Vector2 = get_viewport().get_visible_rect().size if is_inside_tree() else Vector2(4.0, 3.0)
	var aspect: float = size.x / size.y if size.y > 0.0 else 4.0 / 3.0
	var tan_half_horizontal: float = tan_half_vertical * aspect
	var corner: float = _near() * sqrt(1.0 + tan_half_vertical * tan_half_vertical + tan_half_horizontal * tan_half_horizontal)
	return maxf(LEAN_WALL_MARGIN, corner)


## The weapon views under the camera follow; the legs and the body box do not.
func _apply_lean_pose() -> void:
	if not _eye_posed:
		return
	var rest: Vector3 = _camera_rest_position()
	var roll: float = LeanRules.camera_roll(_state.lean, _lean_record())
	if _camera != null:
		_camera.position = rest
		_camera.rotation.z = roll
	_eye.origin = rest
	if _eye.angles_stale:
		_eye.refresh_angles()
	_eye.angles.z = roll
	_eye.basis_dirty = true
	_between.offset_applied = false


## As of the last tick, lean and eye pivot included; a smoothed frame only draws it elsewhere.
func _camera_rest_position() -> Vector3:
	var offset: Vector3 = LeanRules.eye_offset(_state.lean, _lean_record(), _lean_stance_scale())
	return Vector3(offset.x, get_eye_height() + offset.y, offset.z) + _aim_rig.eye_pivot_offset(_pitch)


## The camera moves only for the rendered frame and is back before any `_physics_process`, so
## the body, the eye and every shot or trace stay on the tick.
func set_view_smoothing_enabled(enabled: bool) -> void:
	if enabled == _between.wanted:
		return
	_between.wanted = enabled
	if enabled:
		_start_view_smoothing()
	else:
		_between.snap_before_view = -1
		_view_smoothing = null
		_restore_view()


func _start_view_smoothing() -> void:
	if _between.start(_view):
		_connect_view_restore()


func is_view_smoothing_enabled() -> bool:
	return _between.wanted


## For a body that jumped this physics frame. Its step is drawn at once, not swept across the jump.
func snap_view() -> void:
	_between.snap()


func present_view(fraction: float) -> void:
	_between.present(fraction, _camera, _death_view, _view, _eye)


func shake_view(angle_degrees: float) -> void:
	_between.shake(angle_degrees)


func view_land_state() -> Dictionary:
	return _between.land_state()


## A correction replays commands the view already drew; their landings leave the view's alone.
func set_view_replaying(replaying: bool) -> void:
	_between.set_replaying(replaying)


## Metres along world up, for the frame being drawn; 0.0 when `present_view` draws nothing.
func view_weapon_land_offset() -> float:
	return _between.weapon_land_offset(_camera, _death_view)


func simulated_camera_position() -> Vector3:
	if not _eye_posed:
		return eye_position()
	return global_transform * _camera_rest_position()


func _connect_view_restore() -> void:
	if not is_inside_tree():
		return
	var tree: SceneTree = get_tree()
	if not tree.physics_frame.is_connected(_restore_view):
		tree.physics_frame.connect(_restore_view)


## SceneTree emits `physics_frame` ahead of every `_physics_process`.
func _restore_view() -> void:
	_between.restore(_camera, _death_view, _view, _eye)


## `height` and `center_y` are the original's box; `FLOOR_CLIP_EPSILON` is added under it.
func _apply_collider_bounds(height: float, center_y: float) -> void:
	if _collider == null or not (_collider.shape is BoxShape3D):
		return
	var body_shape := _collider.shape as BoxShape3D
	body_shape.size = _collider_size(height)
	_collider.position.y = _collider_centre(center_y)


func _collider_size(height: float) -> Vector3:
	return Vector3(_profile.body_width, height + FLOOR_CLIP_EPSILON, _profile.body_width)


func _collider_centre(center_y: float) -> float:
	return center_y - FLOOR_CLIP_EPSILON * 0.5


## The original's box never turns with the view (bg_misc.c:31-32; cm_trace.c sweeps an AABB),
## so under its rules the collider carries the counter-turn. Called wherever orientation can change.
func _keep_the_box_square() -> void:
	if _collider == null:
		return
	if not _original_rules:
		if _box_counter_turned:
			_collider.rotation = Vector3.ZERO
			_box_counter_turned = false
		_box_squared_valid = false
		return
	if not is_inside_tree():
		_box_squared_valid = false
		return
	var seen: Basis = global_transform.basis
	if _box_squared_valid and seen == _box_seen_basis:
		return
	_box_seen_basis = seen
	_box_squared_against = seen.orthonormalized()
	_box_squared_valid = true
	_collider.basis = _box_squared_against.transposed()
	_box_counter_turned = true


func _box_basis() -> Basis:
	return Basis.IDENTITY if _original_rules else global_transform.basis


func box_basis() -> Basis:
	return _box_basis()


## The frame a `test_move` must be given, because the engine puts the collider's own turn on top of it.
func _box_body_frame(at: Transform3D) -> Transform3D:
	if not _original_rules or not _box_squared_valid:
		return at
	return Transform3D(_box_squared_against, at.origin)


func _can_place_collider(height: float, center_y: float) -> bool:
	if not is_inside_tree():
		return true
	var query := PhysicsShapeQueryParameters3D.new()
	var target_shape := BoxShape3D.new()
	target_shape.size = _collider_size(height)
	query.shape = target_shape
	query.collision_mask = collision_mask
	query.exclude = [get_rid()]
	query.transform = Transform3D(_box_basis(), global_position + Vector3.UP * _collider_centre(center_y))
	FrameProfiler.count(&"space queries")
	return get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty()


func _finish_air_tuck_after_landing() -> void:
	if not _air_crouch_tucked or not is_on_floor():
		return
	# Origin and collider move by opposite amounts, so the shape stays put and the origin returns to the feet.
	var clearance: float = _profile.airborne_crouch_clearance()
	global_position.y += clearance
	_air_crouch_tucked = false
	_apply_collider_bounds(_profile.crouching_height, _profile.crouching_height * 0.5)


func recover_from_world() -> bool: return _recovery.recover(_state, _profile, _collider)


func recovery_ticks() -> int: return _recovery.ticks


func _feet_inside_world() -> bool: return _recovery.feet_inside_world(_profile, _collider)


func _world_escape_at(at: Vector3) -> Vector3: return _recovery.escape_at(at, _collider)


## PM_StepSlideMove (bg_slidemove.c:172-234) in the original's order: only a blocked slide is
## retried a step higher. Probing ahead first refuses a stair climbed with a shoulder on the wall.
func _slide_with_step(delta: float) -> void:
	var start_position := global_position
	var start_velocity := velocity
	var was_grounded: bool = is_on_floor()
	# The cached probe is the plane the command began on; zero means the horizontal.
	var start_normal := Vector3.ZERO
	if _source_dry and _ground_plane_on() and _ground.hit:
		start_normal = _ground.normal
	_step_kept_on_plane = false
	move_and_slide()
	if _split.steps > 0:
		_split.capture_contacts()
	if not _ground.step_is_worth_trying(
		was_grounded, start_velocity, delta, start_normal, start_position, _original_rules, _profile,
		_source_slide, _source.frame.end_velocity, _source_params
	):
		return
	var slid_position := global_position
	var slid_velocity := velocity
	# Lift to the up trace's own end point, so a lintel lowers the lift instead of refusing the step.
	var lift: float = _clear_lift(start_position, _profile.step_height + STEP_SWEEP_MARGIN)
	if lift <= STEP_SWEEP_MARGIN:
		FrameProfiler.count(&"step_probe up_blocked")
		return
	# With the tick's starting velocity (`start_v`), not the one the blocked slide left.
	global_position = start_position + Vector3.UP * lift
	velocity = start_velocity
	move_and_slide()
	var raised_velocity := velocity
	var raised_position := global_position
	# Push down by the lift achieved, not STEPSIZE (bg_slidemove.c:295-301), and as a trace, because a
	# slide reads Jolt's blended lip normal as a wall. On real ground it adds what `floor_block_on_wall` dropped.
	var push: float = lift
	if start_normal != Vector3.ZERO:
		var descent: float = maxf(0.0, -start_velocity.y) * delta
		var carried: float = maxf(0.0, start_position.y + lift - raised_position.y)
		push = lift + maxf(0.0, descent - carried)
	var landed := move_and_collide(Vector3.DOWN * push)
	# An air step landing below its start still climbed past the blocked slide, onto the same lip.
	var air_step: bool = _original_rules and not was_grounded
	if global_position.y - start_position.y > STEP_MIN_RISE or \
			(air_step and landed != null and global_position.y - slid_position.y > STEP_QUERY_CLEARANCE):
		landed = _reach_onto_the_tread(
			start_position, slid_position, raised_position, start_velocity, lift, landed
		)
	velocity = raised_velocity
	# On real ground the vertical stays, because the slide's closing clips it once (bg_slidemove.c:306-308).
	# `landed` cannot decide it, since at the contact margin it depends on float rounding.
	if landed != null and start_normal == Vector3.ZERO:
		velocity.y = 0.0
	# Only `move_and_slide` decides `is_on_floor()`, and the raised one ran above the ground.
	apply_floor_snap()
	# The sweeps were given a unit more than the 22-unit bound; here it is kept exact.
	if global_position.y - start_position.y > _profile.step_height + STEP_QUERY_CLEARANCE:
		FrameProfiler.count(&"step_probe rise_too_high")
		_restore_slide(slid_position, slid_velocity)
		return
	# The raised slide can meet something the lower one did not; it must not lose ground.
	if GroundProbe.horizontal_gain(start_position, global_position) + STEP_QUERY_CLEARANCE < \
			GroundProbe.horizontal_gain(start_position, slid_position):
		FrameProfiler.count(&"step_probe worse_than_slide")
		_restore_slide(slid_position, slid_velocity)
		return
	FrameProfiler.count(&"step_probe success")
	# Under gravity the push-down clips the raised slide's end velocity (bg_slidemove.c:217-224, 306-308).
	var air_clip: bool = _original_rules and _source_slide == SourcePmove.SLIDE_AIR and landed != null
	_step_kept_on_plane = start_normal != Vector3.ZERO or air_clip
	if _split.steps > 0:
		# The raised slide is the one kept, so its contacts are what the split's closing clips against.
		_split.capture_contacts()
	# The view sweeps the rise out over the original's 200 ms.
	_between.sweep_step(global_position.y - start_position.y)


func _clear_lift(from: Vector3, wanted: float) -> float: return _ground.clear_lift(from, wanted)


## The snap resets `is_on_floor()`, which Godot otherwise reports from the raised slide.
func _restore_slide(position: Vector3, slid_velocity: Vector3) -> void:
	global_position = position
	velocity = slid_velocity
	apply_floor_snap()


## Lands a step that came down on its tread's lip again from further along; returns the kept
## descent's collision. A tread too narrow stops the reach.
func _reach_onto_the_tread(
	start_position: Vector3,
	slid_position: Vector3,
	raised_position: Vector3,
	start_velocity: Vector3,
	lift: float,
	landed: KinematicCollision3D
) -> KinematicCollision3D:
	var wanted: float = (
		GroundProbe.horizontal_gain(start_position, slid_position)
		+ STEP_LANDING_CLEARANCE
		- GroundProbe.horizontal_gain(start_position, global_position)
	)
	if wanted <= 0.0:
		return landed
	var heading := Vector3(start_velocity.x, 0.0, start_velocity.z)
	if heading.length_squared() <= 0.0:
		return landed
	FrameProfiler.count(&"step_probe landing_extended")
	# From the raised end point, where the lip is not in the way.
	global_position = raised_position
	move_and_collide(heading.normalized() * wanted)
	var deeper := move_and_collide(Vector3.DOWN * lift)
	return deeper if deeper != null else landed


## Measurement only: each counter is a subset of the one before.
func _count_rest_state(swimming: bool, climbing: bool) -> void:
	if not _last_command.move.is_zero_approx():
		return
	FrameProfiler.count(&"at_rest no_input")
	if _state.velocity.length_squared() > REST_VELOCITY_EPSILON_SQ:
		return
	FrameProfiler.count(&"at_rest no_input_no_velocity")
	if not is_on_floor():
		return
	FrameProfiler.count(&"at_rest no_input_no_velocity_grounded")
	if swimming or climbing:
		return
	FrameProfiler.count(&"at_rest fully")


## PM_CheckDuck's stand-up test (bg_pmove.c:1666-1676); with `FLOOR_CLIP_EPSILON` the player could never stand.
func _has_standing_headroom() -> bool:
	if _state.crouched == false:
		return true
	var query := PhysicsShapeQueryParameters3D.new()
	var standing_shape := BoxShape3D.new()
	standing_shape.size = _profile.standing_box_size()
	query.shape = standing_shape
	query.collision_mask = collision_mask
	query.exclude = [get_rid()]
	query.transform = Transform3D(_box_basis(), global_position + Vector3.UP * (_profile.standing_height * 0.5))
	FrameProfiler.count(&"space queries")
	return get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty()


func _desired_world_direction(move: Vector2) -> Vector3:
	var forward := -global_transform.basis.z
	var right := global_transform.basis.x
	forward.y = 0.0
	right.y = 0.0
	return right * move.x - forward * move.y


func _ladder_forward() -> Vector3:
	return -global_transform.basis.z


func _ladder_right() -> Vector3:
	return global_transform.basis.x


## Pitched, because PM_WaterMove uses AngleVectors and a swimmer dives by looking down.
func _view_forward() -> Vector3:
	if not _eye_posed:
		return _ladder_forward()
	return -_eye_global_basis().z


func _view_right() -> Vector3:
	if not _eye_posed:
		return _ladder_right()
	return _eye_global_basis().x


func consume_water_events() -> Array[Dictionary]:
	return _water.consume_events()


func get_water_level() -> int:
	return _state.water_level


## G_Damage's knock (g_combat.c:1817-1888); `direction` normalised (g_combat.c:1634), `speed_units` in units/s.
func apply_knock(direction: Vector3, speed_units: float, knock: int, knockback_time_ms: int) -> void:
	_state.velocity = velocity
	MovementRules.apply_knock(
		_state, direction, speed_units * MovementProfile.METRES_PER_LEGACY_UNIT, knock, knockback_time_ms
	)
	velocity = _state.velocity


## ps.stats[STAT_KNOCKTIME]: negative after a lower-body hit, else positive; half-speed legs read it (g_active.c:1657).
func knock_time_ms() -> int:
	return _state.knock_time_ms


## ps.pm_time while PMF_TIME_KNOCKBACK is set.
func knockback_time_ms() -> int:
	return _state.knockback_time_ms


## What ClientSpawn's memset leaves (g_client.c:1902/1918); `reset_player` needs no call.
func clear_knock() -> void:
	_state.knock_time_ms = 0
	_state.knockback_time_ms = 0


## Only STAT_KNOCKTIME, which a dead client loses next think (g_active.c:1515); PM_DropTimers
## runs on through PM_DEAD and nothing clears PMF_TIME_KNOCKBACK on death.
func clear_knock_time() -> void:
	_state.knock_time_ms = 0


func set_alive(alive: bool) -> void:
	_alive = alive


func is_crouched() -> bool:
	return _state.crouched


func is_on_ladder() -> bool:
	return _ladder.active


func is_swimming() -> bool:
	return _water.swimming


func get_air_remaining_ms() -> int:
	return _state.air_remaining_ms


func uses_original_rules() -> bool:
	return _original_rules


## For a suite or a tool; a knock-back time the port's state holds is taken over next command.
func set_original_rules(enabled: bool) -> void:
	_original_rules = enabled
	_apply_wall_slide_angle()
	_source_params = MovementSettingsLoader.source_params()
	_reset_source_state()
	_source.on_ground = is_on_floor()
	if _state.crouched:
		_source.pm_flags |= SourcePmove.PMF_DUCKED
	_ground.valid = false
	_box_squared_valid = false
	_keep_the_box_square()


func uses_source_ground_plane() -> bool:
	return _ground_plane_on()


func _ground_plane_on() -> bool:
	return _original_rules and _source_ground_plane


func velocity_step_msec() -> int:
	return _split.step_msec


func uses_velocity_split() -> bool:
	return _original_rules and _split.step_msec > 0


## For a suite or a tool: 1 to 16 milliseconds are taken, any other value is off.
func set_velocity_step_msec(milliseconds: int) -> void:
	_split.step_msec = milliseconds if milliseconds >= 1 and milliseconds <= 16 else 0


static func velocity_step_msec_from(text: String) -> int: return VelocityBookkeeping.velocity_step_msec_from(text)


static func velocity_split_steps(sequence: int, tick_rate: int, step_msec: int) -> int: return VelocityBookkeeping.velocity_split_steps(sequence, tick_rate, step_msec)


func velocity_split_stats() -> Dictionary: return _split.stats()


## `pml.walking` at the end of the last command; on the flat floor, the engine's floor flag.
func source_ground_walking() -> bool:
	return _source.frame.walking


## In the original's axes; straight up whenever the plane is off.
func source_ground_normal() -> Vector3:
	return _ground.normal_src if _ground_plane_on() else SOURCE_GROUND_NORMAL


func source_ground_stats() -> Dictionary: return _ground.stats()


## Empty for a command that raised none, for a swimmer or a climber, and under the port's rules.
func last_source_events() -> Array:
	return _last_source_events


## PM_CrashLand's delta, set even below the 1.0 that raises an event; 0 for no landing.
func last_land_delta() -> float:
	return _last_land_delta


func _reset_source_state() -> void:
	_source = SourcePmove.State.new()
	_source_slide = SourcePmove.SLIDE_NONE
	_source_dry = false
	_split.steps = 0
	_last_source_events = SourcePmove.NO_EVENTS
	_last_land_delta = 0.0


## pm_time and its flags are left as they are.
func _restore_source_velocity_and_stance(body_velocity: Vector3, crouched: bool) -> void:
	_source.velocity = SourcePmoveBridge.to_source(body_velocity)
	if crouched:
		_source.pm_flags |= SourcePmove.PMF_DUCKED
	else:
		_source.pm_flags &= ~SourcePmove.PMF_DUCKED


## 24 units above the soles, in the original's axes; the body's own origin is at the feet.
func _source_origin() -> Vector3:
	return SourcePmoveBridge.to_source(global_position) + Vector3(0.0, 0.0, -_source_params.box_mins.z)


## G_Damage starts a knock-back only when no pm_time runs (g_combat.c:1874); the port's field mirrors pm_time.
func _sync_source_timers() -> void:
	var running: bool = (_source.pm_flags & SourcePmove.PMF_TIME_KNOCKBACK) != 0
	if _state.knockback_time_ms > 0 and not running:
		if _source.pm_time == 0:
			_source.pm_time = _state.knockback_time_ms
			_source.pm_flags |= SourcePmove.PMF_TIME_KNOCKBACK
		else:
			_state.knockback_time_ms = 0
	elif _state.knockback_time_ms <= 0 and running:
		_source.pm_flags &= ~SourcePmove.PMF_TIME_KNOCKBACK
		if (_source.pm_flags & SourcePmove.PMF_TIME_LAND) == 0:
			_source.pm_time = 0


func _mirror_source_timers() -> void:
	_state.knockback_time_ms = _source.pm_time if (_source.pm_flags & SourcePmove.PMF_TIME_KNOCKBACK) != 0 else 0


## The first half of one original command (bg_pmove.c:3788-4014). The velocity uses `delta` as a
## 32-bit float, the step the engine then moves the body by; the timers count `msec`.
func _advance_source_rules(delta: float, msec: int) -> void:
	var command := _last_command
	var params := _source_params
	var rules_command := _source_command
	var walk_axis: int = params.walk_axis
	# The global yaw, so a body under a turned parent walks the way it faces in the world.
	SourcePmoveBridge.fill_command(
		rules_command, command.move, command.jump_held, command.crouch_held, command.walk_held, global_rotation.y, walk_axis
	)
	if command.jump_held and command.crouch_held:
		# The original cancels the two keys (upmove 0). The port keeps its air tuck, with the jump here and the crouch below.
		rules_command.upmove = walk_axis if command.walk_held else SourcePmoveBridge.RUN_AXIS
	var src := _source
	src.origin = _source_origin()
	src.velocity = SourcePmoveBridge.to_source(_state.velocity)
	src.knock_time = _state.knock_time_ms
	src.water_level = _state.water_level
	src.reloading = command.reload_active
	if _state.crouched:
		src.pm_flags |= SourcePmove.PMF_DUCKED
	else:
		src.pm_flags &= ~SourcePmove.PMF_DUCKED
	if _state.jump_latched:
		src.pm_flags |= SourcePmove.PMF_JUMP_HELD
	else:
		src.pm_flags &= ~SourcePmove.PMF_JUMP_HELD
	SourcePmove.begin(src, rules_command, msec, params)
	var frame: SourcePmove.Frame = src.frame
	frame.frametime = Vector2(delta, 0.0).x
	# check_duck sees the crouch key as upmove < 0, so a jump with crouch still holds the crouch.
	var blocked: bool = not _has_standing_headroom()
	var jump_axis: int = frame.upmove
	if command.crouch_held:
		frame.upmove = -1
	SourcePmove.check_duck(src, params, blocked)
	frame.upmove = jump_axis
	var plane: bool = _ground_plane_on()
	if plane:
		# The probe the last command's end made at this very place, or a fresh one after a teleport.
		_refresh_source_ground()
		SourcePmove.ground_resolve(src, params, _ground.hit, _ground.normal_src)
	else:
		SourcePmove.ground_resolve(src, params, is_on_floor(), SOURCE_GROUND_NORMAL)
	SourcePmove.drop_timers(src)
	_source_slide = SourcePmove.velocity_move(src, params)
	if _source_slide != SourcePmove.SLIDE_NONE:
		SourcePmove.slide_begin(src, params, _source_slide == SourcePmove.SLIDE_AIR)
	# PM_WalkMove's 1.001 overclip leaves a few hundredths of a unit/s up, and the engine skips
	# its floor snap for that, so on the flat floor the mover alone is given zero.
	var handed: Vector3 = src.velocity
	if not plane and src.frame.walking and handed.z > 0.0:
		handed.z = 0.0
	_state.velocity = SourcePmoveBridge.to_port(handed)
	_state.crouched = src.is_ducked()
	_state.jump_latched = (src.pm_flags & SourcePmove.PMF_JUMP_HELD) != 0
	_source_dry = true


## For a swimmer or a climber, where the dry arm did not run, it only drops the timer.
func _finish_source_command(msec: int) -> void:
	var src := _source
	if not _source_dry:
		src.frame.msec = msec
		SourcePmove.drop_timers(src)
		_last_source_events = SourcePmove.NO_EVENTS
		_last_land_delta = 0.0
		_mirror_source_timers()
		return
	_source_dry = false
	var params := _source_params
	var plane: bool = _ground_plane_on()
	if _source_slide != SourcePmove.SLIDE_NONE:
		var gravity: bool = _source_slide == SourcePmove.SLIDE_AIR
		if plane:
			_split.close_slide_on_ground_plane(src, gravity, params.overclip, _state, _ground, _step_kept_on_plane)
		else:
			src.velocity = SourcePmoveBridge.to_source(velocity)
			# The floor is the flat one the rules were told about; only walls and ceilings clip.
			var on_floor: bool = is_on_floor()
			if gravity:
				_split.clip_end_velocity_by_the_slide(src.frame, params.overclip, on_floor)
			if on_floor:
				VelocityBookkeeping.clip_into_the_fiction_floor(src, gravity, params.overclip, _step_kept_on_plane)
			SourcePmove.slide_end(src, gravity)
	if plane:
		# Moves the body when it snaps, so it comes before the origin is read.
		_ground.keep_engine_floor_in_step(src, params)
		src.origin = _source_origin()
		SourcePmove.ground_resolve(src, params, _ground.hit, _ground.normal_src)
	else:
		src.origin = _source_origin()
		SourcePmove.ground_resolve(src, params, is_on_floor(), SOURCE_GROUND_NORMAL)
	_last_source_events = SourcePmove.finish(src, params)
	_last_land_delta = src.frame.land_delta
	if _view_smoothing != null:
		_view_smoothing.land_events(Engine.get_physics_frames(), _last_source_events)
	velocity = SourcePmoveBridge.to_port(src.velocity)
	_mirror_source_timers()


## The velocity half of the `pmove_fixed` sub-steps (bg_pmove.c:4063-4084). The mover is handed
## the mean velocity that carries the body by the summed displacement in `delta`.
func _advance_source_rules_split(delta: float, steps: int) -> void:
	var command := _last_command
	var params := _source_params
	var rules_command := _source_command
	var walk_axis: int = params.walk_axis
	SourcePmoveBridge.fill_command(
		rules_command, command.move, command.jump_held, command.crouch_held, command.walk_held, global_rotation.y, walk_axis
	)
	if command.jump_held and command.crouch_held:
		rules_command.upmove = walk_axis if command.walk_held else SourcePmoveBridge.RUN_AXIS
	var src := _source
	var start: Vector3 = _source_origin()
	src.origin = start
	src.velocity = SourcePmoveBridge.to_source(_state.velocity)
	src.water_level = _state.water_level
	src.reloading = command.reload_active
	if _state.crouched:
		src.pm_flags |= SourcePmove.PMF_DUCKED
	else:
		src.pm_flags &= ~SourcePmove.PMF_DUCKED
	if _state.jump_latched:
		src.pm_flags |= SourcePmove.PMF_JUMP_HELD
	else:
		src.pm_flags &= ~SourcePmove.PMF_JUMP_HELD
	_split.steps = steps
	_split.ticks += 1
	_split.start_origin = start
	# PM_CrashLand reads the tick's start at the tick's end when no landing was found inside it.
	_split.prev_origin = start
	_split.prev_velocity = src.velocity
	_split.events.clear()
	_split.land_delta = 0.0
	# PM_CheckDuck's headroom is asked once, because the body does not move between the sub-steps.
	_split.blocked = not _has_standing_headroom()
	if _split.sub_after_origin.size() < steps:
		_split.sub_before_origin.resize(steps)
		_split.sub_before_velocity.resize(steps)
		_split.sub_after_origin.resize(steps)
		_split.sub_after_velocity.resize(steps)
		_split.sub_after_ground.resize(steps)
		_split.sub_after_flags.resize(steps)
		_split.sub_after_time.resize(steps)
		_split.sub_after_knock.resize(steps)
	var origin: Vector3 = start
	for index: int in steps:
		_split.sub_before_origin[index] = origin
		_split.sub_before_velocity[index] = src.velocity
		origin = _split_sub_step(origin, index == 0)
		_split.sub_after_origin[index] = origin
		_split.sub_after_velocity[index] = src.velocity
		_split.sub_after_ground[index] = 1 if src.on_ground else 0
		_split.sub_after_flags[index] = src.pm_flags
		_split.sub_after_time[index] = src.pm_time
		_split.sub_after_knock[index] = _state.knock_time_ms
	_split.disp = origin - start
	_state.velocity = _split.handed_velocity(_split.disp, delta, _ground_plane_on(), _source)
	_state.crouched = src.is_ducked()
	_state.jump_latched = (src.pm_flags & SourcePmove.PMF_JUMP_HELD) != 0
	_source_dry = true


## Without `ground_from_world` it keeps the tick's ground verdict, less a jump or a kick-off since.
func _split_sub_step(origin: Vector3, ground_from_world: bool) -> Vector3:
	var src := _source
	var params := _source_params
	var step_msec: int = _split.step_msec
	# ClientThink_real counts STAT_KNOCKTIME down before each Pmove (g_active.c:1511).
	MovementRules.count_knock_time(_state, step_msec, _alive)
	src.knock_time = _state.knock_time_ms
	src.origin = origin
	SourcePmove.begin(src, _source_command, step_msec, params)
	var frame: SourcePmove.Frame = src.frame
	var jump_axis: int = frame.upmove
	if _last_command.crouch_held:
		frame.upmove = -1
	SourcePmove.check_duck(src, params, _split.blocked)
	frame.upmove = jump_axis
	if ground_from_world:
		if _ground_plane_on():
			_refresh_source_ground()
			SourcePmove.ground_resolve(src, params, _ground.hit, _ground.normal_src)
		else:
			SourcePmove.ground_resolve(src, params, is_on_floor(), SOURCE_GROUND_NORMAL)
		_split.walking = frame.walking
		_split.on_plane = frame.ground_plane
		if frame.landed:
			_split.land_delta = frame.land_delta
	else:
		frame.walking = _split.walking and src.on_ground
		frame.ground_plane = frame.walking if _split.walking else _split.on_plane
	SourcePmove.drop_timers(src)
	var kind: int = SourcePmove.velocity_move(src, params)
	var moved: Vector3 = origin
	if kind != SourcePmove.SLIDE_NONE:
		var gravity: bool = kind == SourcePmove.SLIDE_AIR
		SourcePmove.slide_begin(src, params, gravity)
		moved = origin + src.velocity * frame.frametime  # bg_slidemove.c:96 with no plane met
		SourcePmove.slide_end(src, gravity)
	_source_slide = kind
	# PM_GroundTrace's kick-off, on the velocity alone (bg_pmove.c:1487-1516).
	if src.on_ground and src.velocity.z > 0.0 and src.velocity.dot(frame.ground_normal) > 10.0:
		src.on_ground = false
	var events: Array = SourcePmove.finish(src, params)
	if not events.is_empty():
		_split.events.append_array(events)
	return moved


func _move_split(delta: float) -> void:
	_split.contacts.clear()
	if not _split.walking and _split.disp.z < 0.0:
		var contact: int = _split.contact_step(_source_params)
		if contact >= 0:
			_land_inside_the_tick(contact, delta)
			return
	_slide_with_step(delta)


## The air sub-steps after the landing are discarded and run again as walking.
func _land_inside_the_tick(contact: int, delta: float) -> void:
	var src := _source
	var params := _source_params
	_split.landings += 1
	src.velocity = _split.sub_after_velocity[contact]
	src.on_ground = _split.sub_after_ground[contact] != 0
	src.pm_flags = _split.sub_after_flags[contact]
	src.pm_time = _split.sub_after_time[contact]
	_state.knock_time_ms = _split.sub_after_knock[contact]
	src.knock_time = _state.knock_time_ms
	src.frame.end_velocity = src.velocity
	_source_slide = SourcePmove.SLIDE_AIR
	_split.prev_origin = _split.sub_before_origin[contact]
	_split.prev_velocity = _split.sub_before_velocity[contact]
	velocity = SourcePmoveBridge.to_port(_split.sub_after_origin[contact] - _split.start_origin) / delta
	_slide_with_step(delta)
	if contact + 1 >= _split.steps:
		return
	_split.landings_rest += 1
	var plane: bool = _ground_plane_on()
	_split.close_slide(_source, _source_slide, _state, _source_params, _ground_plane_on(), _ground, _step_kept_on_plane)
	if plane:
		_ground.keep_engine_floor_in_step(src, params)
	src.origin = _source_origin()
	src.frame.previous_origin = _split.prev_origin
	src.frame.previous_velocity = _split.prev_velocity
	if plane:
		SourcePmove.ground_resolve(src, params, _ground.hit, _ground.normal_src)
	else:
		SourcePmove.ground_resolve(src, params, is_on_floor(), SOURCE_GROUND_NORMAL)
	if src.frame.landed:
		_split.land_delta = src.frame.land_delta
	var events: Array = SourcePmove.finish(src, params)
	if not events.is_empty():
		_split.events.append_array(events)
	_split.walking = src.frame.walking
	_split.on_plane = src.frame.ground_plane
	var from: Vector3 = src.origin
	var origin: Vector3 = from
	for index: int in range(contact + 1, _split.steps):
		origin = _split_sub_step(origin, false)
	_state.crouched = src.is_ducked()
	_state.jump_latched = (src.pm_flags & SourcePmove.PMF_JUMP_HELD) != 0
	velocity = _split.handed_velocity(origin - from, delta, _ground_plane_on(), _source)
	_slide_with_step(delta)


func _finish_split_command() -> void:
	_source_dry = false
	var src := _source
	var params := _source_params
	var plane: bool = _ground_plane_on()
	_split.close_slide(_source, _source_slide, _state, _source_params, _ground_plane_on(), _ground, _step_kept_on_plane)
	if plane:
		_ground.keep_engine_floor_in_step(src, params)
	src.origin = _source_origin()
	src.frame.previous_origin = _split.prev_origin
	src.frame.previous_velocity = _split.prev_velocity
	if plane:
		SourcePmove.ground_resolve(src, params, _ground.hit, _ground.normal_src)
	else:
		SourcePmove.ground_resolve(src, params, is_on_floor(), SOURCE_GROUND_NORMAL)
	if src.frame.landed:
		_split.land_delta = src.frame.land_delta
	var events: Array = SourcePmove.finish(src, params)
	if not events.is_empty():
		_split.events.append_array(events)
	_last_source_events = SourcePmove.NO_EVENTS if _split.events.is_empty() else _split.events.duplicate()
	_last_land_delta = _split.land_delta
	if _view_smoothing != null:
		_view_smoothing.land_events(Engine.get_physics_frames(), _last_source_events)
	velocity = SourcePmoveBridge.to_port(src.velocity)
	_mirror_source_timers()
	_split.steps = 0


func _rules_would_walk(velocity_src: Vector3, hit: bool, normal_src: Vector3) -> bool: return GroundProbe.rules_would_walk(velocity_src, hit, normal_src, _source_params)


## Unchanged when the body has not moved since it was last read.
func _refresh_source_ground() -> void: _ground.refresh()


func probe_ground(at: Transform3D) -> Dictionary: return _ground.probe(at)
