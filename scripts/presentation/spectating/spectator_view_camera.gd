# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived spectator view: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a,
#   code/game/g_active.c 532-650 (SpectatorThink: PM_SPECTATOR, ps.speed = 400,
#     tracemask MASK_PLAYERSOLID & ~CONTENTS_BODY, the attack-button press edge),
#   code/game/g_active.c 724-734 (the upmove press edge that leaves a follow, and
#     client->oldupmove, the latch it is measured against),
#   code/game/g_active.c 1887-1950 (SpectatorClientEndFrame: SPECTATOR_FOLLOW
#     takes the followed client's whole playerState and adds PMF_FOLLOW),
#   code/game/bg_pmove.c 3929-3933 (PM_SPECTATOR -> PM_CheckDuck + PM_FlyMove),
#   code/game/bg_pmove.c 760-792 (PM_FlyMove: friction, PM_CmdScale, accelerate,
#     PM_StepSlideMove(qfalse)), 463-484 (PM_CmdScale),
#   code/game/bg_slidemove.c 46-170 and bg_local.h:45 (the four-bump slide, OVERCLIP),
#   code/game/bg_public.h 142-149 (MINS_Z, MAXS_Z, DEFAULT_VIEWHEIGHT),
#   code/game/bg_misc.c 31-32 (playerMins/playerMaxs).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Free flight collides with the world but passes through bodies. Restore the host camera
## on end. Convert external metres and radians to legacy units inside the camera.

const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

## By path, not `preload`, so a build without it still parses (`has_move_rules()`).
const MOVE_RULES_PATH: String = "res://scripts/domain/spectating/spectator_move_rules.gd"

const UNIT: float = MovementProfile.METRES_PER_LEGACY_UNIT

## `MASK_PLAYERSOLID & ~CONTENTS_BODY` (g_active.c:592): layer 1 is the static world, layer 2
## the players and layer 8 the corpses, which a spectator passes through.
const WORLD_MASK: int = CollisionLayers.WORLD_MASK

## The player box (bg_misc.c:31-32, bg_public.h:142-146): PM_CheckDuck runs for
## PM_SPECTATOR too (bg_pmove.c:3930).
const BOX_HALF_WIDTH_UNITS: float = 14.0
const BOX_MINS_Z_UNITS: float = -24.0
const BOX_MAXS_Z_UNITS: float = 28.0
## bg_public.h:148 DEFAULT_VIEWHEIGHT, above the pmove origin.
const DEFAULT_VIEWHEIGHT_UNITS: float = 26.0
const BOX_CENTRE_BELOW_EYE_UNITS: float = DEFAULT_VIEWHEIGHT_UNITS - 0.5 * (BOX_MINS_Z_UNITS + BOX_MAXS_Z_UNITS)

## bg_slidemove.c:63 `numbumps = 4`.
const MAX_BUMPS: int = 4
## bg_local.h:45 OVERCLIP.
const OVERCLIP: float = 1.001

## `cast_motion` misses a collider it already touches, so each sweep starts this far back.
const SWEEP_BACKOFF: float = 0.03
## Past the safe fraction, for `get_rest_info` to find the stopping plane.
const SWEEP_POKE: float = 0.02 / 32.0

## A `usercmd_t` axis range (bg_pmove.c:463-484). Must equal the rules' `SOURCE_AXIAL_RANGE`:
## PM_CmdScale divides by it and the wish vector does not, so it does not cancel.
const AXIAL_RANGE: float = 127.0

var active: bool = false
## Shape casts since `begin`.
var trace_count: int = 0

var _camera: Camera3D = null
var _origin: Vector3 = Vector3.ZERO
var _aim: Vector2 = Vector2.ZERO
var _velocity: Vector3 = Vector3.ZERO
var _mask: int = WORLD_MASK
var _exclude: Array[RID] = []
## Null: the camera looks but never moves.
var _move_rules: Object = null
## g_active.c:637 `client->oldbuttons`.
var _old_attack: bool = false
## g_active.c:734 `client->oldupmove`.
var _old_up: float = 0.0
var _owner: Node = null

var _saved_transform: Transform3D = Transform3D.IDENTITY
var _saved_top_level: bool = false
var _saved_fov: float = 75.0
var _view: Transform3D = Transform3D.IDENTITY

var _box: BoxShape3D = null
var _query: PhysicsShapeQueryParameters3D = null


## `origin` is the eye in world space, so the view does not snap. A second `begin` while
## active is ignored. Options: `collision_mask`, `exclude`, `velocity`, `move_rules` and
## `owner` (told `set_spectating`), described in the design document.
func begin(camera: Camera3D, origin: Vector3, aim: Vector2, options: Dictionary = {}) -> void:
	if active or camera == null or not is_instance_valid(camera):
		return
	_camera = camera
	_origin = origin
	_aim = aim
	var injected: Variant = options.get("move_rules")
	_move_rules = injected as Object if injected is Object else _load_move_rules()
	var carried: Variant = options.get("velocity", Vector3.ZERO)
	_velocity = carried as Vector3 if carried is Vector3 else Vector3.ZERO
	_mask = int(options.get("collision_mask", WORLD_MASK))
	_exclude.clear()
	var excluded: Variant = options.get("exclude", [])
	if excluded is Array:
		for rid: Variant in excluded as Array:
			if rid is RID:
				_exclude.append(rid as RID)
	_old_attack = false
	_old_up = 0.0
	var owner_value: Variant = options.get("owner")
	_owner = owner_value as Node if owner_value is Node and is_instance_valid(owner_value as Node) else null
	trace_count = 0
	_saved_transform = camera.transform
	_saved_top_level = camera.top_level
	_saved_fov = camera.fov
	if _box == null:
		_box = BoxShape3D.new()
		_box.size = Vector3(
			2.0 * BOX_HALF_WIDTH_UNITS * UNIT,
			(BOX_MAXS_Z_UNITS - BOX_MINS_Z_UNITS) * UNIT,
			2.0 * BOX_HALF_WIDTH_UNITS * UNIT)
	active = true
	if _owner != null and _owner.has_method("set_spectating"):
		_owner.call("set_spectating", true)
	_place()


## SPECTATOR_FREE, i.e. PM_FlyMove (bg_pmove.c:3929-3933). `move`: +X right, -Y forward,
## each in [-1, 1]. `up`: `cmd.upmove`, +1 rising, on world Z. `aim`: `get_aim()`'s.
func advance(move: Vector2, up: float, aim: Vector2, delta: float) -> void:
	if not active or not is_instance_valid(_camera):
		active = false
		return
	_aim = aim
	if delta > 0.0 and _move_rules != null:
		# The wish arithmetic is the rules'; this splits it as PM_FlyMove does (bg_pmove.c:787-789).
		var wished: Variant = _move_rules.call("wish_velocity",
			aim.x, aim.y, -move.y * AXIAL_RANGE, move.x * AXIAL_RANGE, up * AXIAL_RANGE)
		var wish_velocity: Vector3 = wished as Vector3 if wished is Vector3 else Vector3.ZERO
		var wish_speed: float = wish_velocity.length()
		var wish: Vector3 = wish_velocity / wish_speed if wish_speed > 0.0 else Vector3.ZERO
		var stepped: Variant = _move_rules.call("step", _velocity, wish, wish_speed, delta)
		# No rest threshold here: the rules' PM_Friction early-out (bg_pmove.c:306-311) owns it.
		_velocity = stepped as Vector3 if stepped is Vector3 else Vector3.ZERO
		_slide(delta)
	_place()


## SPECTATOR_FOLLOW: the followed client's own view, copied whole (g_active.c:1911-1925),
## not a chase camera. Without `followed_velocity` free flight resumes from rest, a deviation.
func follow(origin: Vector3, aim: Vector2, followed_velocity: Vector3 = Vector3.ZERO) -> void:
	if not active or not is_instance_valid(_camera):
		active = false
		return
	_origin = origin
	_aim = aim
	_velocity = followed_velocity
	_place()


## The attack press edge that cycles the follow target (g_active.c:637-640), once per step;
## nowhere else in the port latches it.
func attack_pressed(held: bool) -> bool:
	var edge: bool = held and not _old_attack
	_old_attack = held
	return edge


## The jump press edge that leaves a follow (g_active.c:724-734), once per step with the
## `up` given to `advance`. True while free too: ignoring it then is the caller's branch.
func jump_pressed(up: float) -> bool:
	var edge: bool = up > 0.0 and not (_old_up > 0.0)
	_old_up = up
	return edge


## Restores what `death_view_camera.end()` restores: transform, `top_level` and fov.
func end() -> void:
	if not active:
		return
	active = false
	if is_instance_valid(_camera):
		_camera.top_level = _saved_top_level
		_camera.transform = _saved_transform
		_camera.fov = _saved_fov
	if _owner != null and is_instance_valid(_owner) and _owner.has_method("set_spectating"):
		_owner.call("set_spectating", false)
	_owner = null
	_camera = null


## The eye, world space.
func origin() -> Vector3:
	return _origin


## Vector2(yaw, pitch) radians.
func aim() -> Vector2:
	return _aim


## Metres per second, world space.
func velocity() -> Vector3:
	return _velocity


func view_transform() -> Transform3D:
	return _view


## Without them the camera only looks: the rules have one home, with no fallback here.
func has_move_rules() -> bool:
	return _move_rules != null


static func basis_for_aim(aim: Vector2) -> Basis:
	return Basis.from_euler(Vector3(aim.y, aim.x, 0.0))


func _load_move_rules() -> Object:
	if not ResourceLoader.exists(MOVE_RULES_PATH):
		return null
	var script: Resource = load(MOVE_RULES_PATH)
	return script as Object


func _place() -> void:
	_view = Transform3D(basis_for_aim(_aim), _origin)
	if not _camera.top_level:
		_camera.top_level = true
	_camera.global_transform = _view


## PM_SlideMove's four-bump loop (bg_slidemove.c:46-170) without ground or step. Not
## ported: the crease slide between two planes (:118-200), so a corner stalls the spectator.
func _slide(delta: float) -> void:
	var remaining: float = delta
	for bump: int in MAX_BUMPS:
		if remaining <= 0.0 or _velocity.length_squared() <= 0.0:
			return
		var motion: Vector3 = _velocity * remaining
		var swept: Dictionary = _sweep(motion)
		var fraction: float = float(swept.get("fraction", 1.0))
		_origin += motion * fraction
		if fraction >= 1.0:
			return
		remaining *= 1.0 - fraction
		var normal: Vector3 = swept.get("normal", Vector3.ZERO) as Vector3
		if normal.length_squared() <= 0.0:
			# No readable plane: stop rather than guess a slide.
			_velocity = Vector3.ZERO
			return
		_velocity -= normal * (_velocity.dot(normal) * OVERCLIP)


## Started `SWEEP_BACKOFF` back and run as much further, else a box flush against a wall
## sweeps through it. Returns the fraction of `motion` travelled and the stopping plane.
func _sweep(motion: Vector3) -> Dictionary:
	var length: float = motion.length()
	if length <= 0.0 or not _camera.is_inside_tree():
		return {"fraction": 1.0, "normal": Vector3.ZERO}
	var world: World3D = _camera.get_world_3d()
	if world == null:
		return {"fraction": 1.0, "normal": Vector3.ZERO}
	var space: PhysicsDirectSpaceState3D = world.direct_space_state
	if _query == null:
		_query = PhysicsShapeQueryParameters3D.new()
		_query.margin = 0.001
	var query: PhysicsShapeQueryParameters3D = _query
	var back: Vector3 = motion / length * SWEEP_BACKOFF
	var start: Vector3 = _box_centre(_origin) - back
	var extended: Vector3 = motion + back
	query.shape = _box
	query.transform = Transform3D(Basis.IDENTITY, start)
	query.motion = extended
	query.collision_mask = _mask
	query.exclude = _exclude
	trace_count += 1
	var fractions: PackedFloat32Array = space.cast_motion(query)
	if fractions.size() < 2 or fractions[0] >= 1.0:
		return {"fraction": 1.0, "normal": Vector3.ZERO}
	# Measured from the backed-off start, so the back-off comes off again.
	var travelled: float = fractions[0] * extended.length() - SWEEP_BACKOFF
	var fraction: float = clampf(travelled / length, 0.0, 1.0)
	var extended_length: float = extended.length()
	query.transform = Transform3D(Basis.IDENTITY,
		start + extended * minf(1.0, float(fractions[1]) + SWEEP_POKE / extended_length))
	query.motion = Vector3.ZERO
	trace_count += 1
	var rest: Dictionary = space.get_rest_info(query)
	var normal: Vector3 = Vector3.ZERO
	if not rest.is_empty():
		normal = rest.get("normal", Vector3.ZERO) as Vector3
	return {"fraction": fraction, "normal": normal}


func _box_centre(eye: Vector3) -> Vector3:
	return eye + Vector3.DOWN * (BOX_CENTRE_BELOW_EYE_UNITS * UNIT)
