# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived orchestration: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_active.c ClientThink_real
# (1510-1523 STAT_KNOCKTIME countdown, 1627-1677 pmove then G_PlayerAngles and
# G_RunLerpFrame), code/game/g_weapon.c (G_HitModelCheck callers 684/740/1006/1064),
# code/game/g_combat.c (1373-1414 lasthurt_anim), code/game/bg_pmove.c PM_CrashLand
# (the landing delta).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The authoritative side's picture of every participant's body: animation clock, hit pose, death clip.

const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const AnimState = preload("res://scripts/domain/characters/character_anim_state.gd")
const AnimationConfigLoader = preload("res://scripts/adapters/characters/animation_config_loader.gd")
const HitPose = preload("res://scripts/domain/combat/hit_pose.gd")
const HitModelQuery = preload("res://scripts/domain/combat/hit_model_query.gd")
const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")
const HitModelLoader = preload("res://scripts/adapters/combat/hit_model_loader.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")
const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const MovementRules = preload("res://scripts/domain/movement/movement_rules.gd")

const PLAYERS_ROOT: String = "res://assets/_restricted_upstream/sg_pak0/models/wq3_players/"
## bg_public.h:337 KNOCKTIME; counted on the victim's movement state (g_active.c:1512), not here.
const KNOCKTIME_MS: int = MovementRules.KNOCKTIME_MS
## PM_CrashLand's BOTH_LAND at `delta = v*v*0.0001 > 12`, v from the turn before landing.
const HARD_LAND_SPEED: float = 346.41016
## The death clip's last frame plus one lerp; then the clock stops, as a corpse is never shot at.
const DEATH_TAIL_MS: int = 200
## Default sv_fps 20 (cg_main.c:495; bg_misc.c:3016): lerp frames and body angles move this often.
const SERVER_FRAME_MS: int = 50
const FRAME_PHASES: int = 3


class Body:
	extends RefCounted
	var character_id: String = ""
	var clock: AnimState = null
	var inputs: AnimState.Inputs = AnimState.Inputs.new()
	var pose: HitPose = HitPose.new()
	var query: HitModelQuery = null
	var pose_serial: int = 0
	var prepared_serial: int = -1
	var prepared_origin: Vector3 = Vector3.INF
	## client->lasthurt_anim; ClientSpawn's memset puts it back to BOTH_DEATH_DEFAULT.
	var last_hurt_anim: int = AnimConfig.BOTH_DEATH_DEFAULT
	## client->lasthurt_part: what the knock of a stab, which has no location, reads.
	var last_hurt_part: int = HitLocations.PART_NONE
	var grounded: bool = true
	## Godot metres per second, Y up, from the previous turn.
	var vertical_speed: float = 0.0
	var death_ms_left: int = 0
	var frame_ms: int = 0
	## Godot radians (yaw, pitch) when the head was last read.
	var view: Vector2 = Vector2.INF
	var lean: float = 0.0
	var lean_crouched: bool = false
	var actor_leans: bool = false
	var actor_knocks: bool = false
	var actor: CharacterBody3D = null
	var rewound: HitPose = null
	var recorded: HitPose = null
	var recorded_serial: int = -1


static var _configs: Dictionary = {}

var _bodies: Dictionary = {}
## Actor instance id -> Body: the shot box asks `shot_lean` by node.
var _by_actor: Dictionary = {}
var _lean_profile: RefCounted = MovementSettingsLoader.profile()
var _dying: Array[Body] = []
var _model: RefCounted = null
var _fallback_logged: bool = false
## Turns are not timed: two clock reads would cost a good part of one.
var counters: Dictionary:
	get:
		return {"clock_ticks": _turns, "frames": _frames, "clock_us": _frame_us, "prepares": _prepares, "checks": _checks, "check_us": _check_us, "dead_ticks": _dead_frames}
var _turns: int = 0
var _frames: int = 0
var _frame_us: int = 0
var _dead_frames: int = 0
var _prepares: int = 0
var _checks: int = 0
var _check_us: int = 0


func _init(hit_model: RefCounted = null) -> void:
	_model = hit_model if hit_model != null else HitModelLoader.shared()


static func config_for(character_id: String) -> RefCounted:
	if _configs.has(character_id):
		return _configs[character_id]
	var config: RefCounted = null
	if not character_id.is_empty():
		var parsed: RefCounted = AnimationConfigLoader.load_file(PLAYERS_ROOT + character_id + "/animation.cfg")
		if parsed.ok:
			config = parsed
		else:
			push_warning("Server animation clock unavailable for %s: %s" % [character_id, parsed.error])
	_configs[character_id] = config
	return config


func hit_model_available() -> bool:
	return _model != null and bool(_model.ok)


func add(id: String, character_id: String) -> void:
	var body := Body.new()
	body.character_id = character_id
	var config: RefCounted = config_for(character_id)
	if config != null:
		body.clock = AnimState.new(config, 0)
	@warning_ignore("integer_division")
	body.frame_ms = (_bodies.size() % FRAME_PHASES) * (SERVER_FRAME_MS / FRAME_PHASES)
	_bodies[id] = body


func has(id: String) -> bool:
	return _bodies.has(id)


func clear() -> void:
	_bodies.clear()
	_by_actor.clear()
	_dying.clear()


## ClientSpawn: G_RestorePlayerStats memsets the client in both branches
## (g_client.c:1902/1918), so lasthurt_anim, STAT_KNOCKTIME and the clock's swing state reset.
func spawn(id: String, actor: CharacterBody3D) -> void:
	var body: Body = _bodies.get(id)
	if body == null:
		return
	# Bound first so the clear below reaches the body this life is spawning into.
	_bind_actor(body, actor)
	_reset_body(body)
	_read_view(body, actor)
	_write_pose(body, actor)


## After the command's movement and weapon step; true when `frame` is due in this same turn.
func turn(id: String, elapsed_ms: int, command: RefCounted, actor: CharacterBody3D, fired: int, reloaded: int, changed_weapon: bool) -> bool:
	var body: Body = _bodies.get(id)
	if body == null or elapsed_ms <= 0:
		return false
	var grounded: bool = actor.is_on_floor()
	if body.clock != null:
		var inputs: AnimState.Inputs = body.inputs
		inputs.fire_count += fired
		inputs.reload_count += reloaded
		if changed_weapon:
			# The port's selection is instant: PM_BeginWeaponChange and PM_FinishWeaponChange share a turn.
			inputs.drop_count += 1
			inputs.raise_count += 1
		# PM_CheckJump / PM_CrashLand, from the ground contact the step left.
		if body.grounded != grounded:
			if grounded:
				inputs.land_count += 1
				if -body.vertical_speed * SourceSpace.UNITS_PER_METRE > HARD_LAND_SPEED:
					inputs.hard_land_count += 1
			elif bool(command.jump_held):
				inputs.jump_count += 1
		# Only a landing reads it, and only from an airborne turn.
		if not grounded:
			body.vertical_speed = actor.velocity.y
	body.grounded = grounded
	body.frame_ms += elapsed_ms
	_turns += 1
	return body.frame_ms >= SERVER_FRAME_MS


func frame(id: String, command: RefCounted, actor: CharacterBody3D, stance: int, weapon_ready: bool) -> void:
	var body: Body = _bodies.get(id)
	if body == null:
		return
	var began: int = Time.get_ticks_usec()
	var owed: int = _owed_frames_ms(body)
	if owed <= 0:
		return
	_bind_actor(body, actor)
	_read_view(body, actor)
	if body.clock != null:
		var inputs: AnimState.Inputs = body.inputs
		var move: Vector2 = command.move
		# Movement's `move.y` is negative forward; the source's forwardmove is positive.
		inputs.forward_move = int(signf(-move.y))
		inputs.right_move = int(signf(move.x))
		inputs.up_move = 1 if bool(command.jump_held) else (-1 if bool(command.crouch_held) else 0)
		inputs.walking = bool(command.walk_held)
		inputs.crouched = actor.is_crouched()
		inputs.ladder = actor.is_on_ladder()
		inputs.water_level = actor.get_water_level()
		inputs.grounded = body.grounded
		inputs.velocity = SourceSpace.vector(actor.velocity)
		inputs.stance = stance
		inputs.weapon_ready = weapon_ready
		inputs.knocked = _knock_time(body) != 0
		inputs.death_anim = -1
		body.clock.advance(owed, inputs)
	_write_pose(body, actor)
	_frames += 1
	_frame_us += Time.get_ticks_usec() - began


func reset(id: String) -> void:
	var body: Body = _bodies.get(id)
	if body != null:
		_reset_body(body)


func _reset_body(body: Body) -> void:
	body.last_hurt_anim = AnimConfig.BOTH_DEATH_DEFAULT
	body.last_hurt_part = HitLocations.PART_NONE
	body.inputs.death_anim = -1
	if body.actor_knocks and is_instance_valid(body.actor):
		body.actor.call("clear_knock")
		body.actor.call("set_alive", true)
	body.death_ms_left = 0
	_dying.erase(body)
	body.grounded = true
	body.vertical_speed = 0.0
	if body.clock != null:
		body.clock.spawn()


func advance(id: String, elapsed_ms: int, command: RefCounted, actor: CharacterBody3D, stance: int, weapon_ready: bool, fired: int, reloaded: int, changed_weapon: bool) -> void:
	if turn(id, elapsed_ms, command, actor, fired, reloaded, changed_weapon):
		frame(id, command, actor, stance, weapon_ready)


func died(id: String, death_anim: int) -> void:
	var body: Body = _bodies.get(id)
	if body == null:
		return
	body.inputs.death_anim = death_anim
	# g_active.c:1515 ends the knock on the next think, but the corpse keeps the push G_Damage
	# added before player_die (g_combat.c:1869, :1995); PM_DeadMove bleeds it off.
	if body.actor_knocks and is_instance_valid(body.actor):
		body.actor.call("set_alive", false)
		body.actor.call("clear_knock_time")
	if body.clock != null:
		body.death_ms_left = int(body.clock.config.clip_length_ms(death_anim)) + DEATH_TAIL_MS
		if not _dying.has(body):
			_dying.append(body)


func advance_dead(elapsed_ms: int) -> void:
	if elapsed_ms <= 0 or _dying.is_empty():
		return
	for index: int in range(_dying.size() - 1, -1, -1):
		var body: Body = _dying[index]
		body.frame_ms += elapsed_ms
		if body.frame_ms < SERVER_FRAME_MS:
			continue
		var owed: int = _owed_frames_ms(body)
		body.inputs.velocity = Vector3.ZERO
		body.inputs.forward_move = 0
		body.inputs.right_move = 0
		body.clock.advance(owed, body.inputs)
		body.death_ms_left -= owed
		_dead_frames += 1
		if body.death_ms_left <= 0:
			_dying.remove_at(index)


func _owed_frames_ms(body: Body) -> int:
	@warning_ignore("integer_division")
	var owed: int = (body.frame_ms / SERVER_FRAME_MS) * SERVER_FRAME_MS
	body.frame_ms -= owed
	return owed


func _bind_actor(body: Body, actor: CharacterBody3D) -> void:
	if body.actor == actor:
		return
	if is_instance_valid(body.actor):
		_by_actor.erase(body.actor.get_instance_id())
	body.actor = actor
	body.actor_leans = actor != null and actor.has_method("get_lean")
	body.actor_knocks = actor != null and actor.has_method("apply_knock")
	if actor != null:
		_by_actor[actor.get_instance_id()] = body


func _read_view(body: Body, actor: CharacterBody3D) -> void:
	_read_lean(body, actor)
	var aim: Vector2 = actor.get_aim()
	if aim == body.view:
		return
	body.view = aim
	var pitch: float = SourceSpace.pitch(aim.y)
	var yaw: float = SourceSpace.yaw(aim.x)
	body.inputs.view_pitch = pitch
	body.inputs.view_yaw = yaw
	body.pose.head_angles = Vector3(pitch, yaw, 0.0)
	if body.clock != null:
		body.clock.head_angles = body.pose.head_angles
	body.pose_serial += 1


## The tilt and bend height the presenter draws with; a dead body stays upright.
func _read_lean(body: Body, actor: CharacterBody3D) -> void:
	var lean: float = 0.0
	var crouched: bool = false
	if body.inputs.death_anim < 0 and (body.actor_leans if actor == body.actor else actor.has_method("get_lean")):
		lean = float(actor.call("get_lean"))
		if lean != 0.0:
			crouched = bool(actor.call("is_crouched"))
	if lean == body.lean and crouched == body.lean_crouched:
		return
	body.lean = lean
	body.lean_crouched = crouched
	var settings: RefCounted = LeanSettingsLoader.shared()
	body.pose.lean_tilt = LeanRules.pose_tilt(lean, settings, _lean_profile, crouched) if lean != 0.0 else 0.0
	body.pose.lean_pivot = settings.pivot_units(crouched) - SourceSpace.ORIGIN_ABOVE_FEET_UNITS
	body.pose_serial += 1


## (tilt radians, bend height metres above the feet) of the pose `locate` would test, rewound or live.
func shot_lean(actor: Node) -> Vector2:
	if actor == null:
		return Vector2.ZERO
	var body: Body = _by_actor.get(actor.get_instance_id())
	if body == null:
		return Vector2.ZERO
	var pose: HitPose = body.rewound
	if pose == null:
		if not is_instance_valid(body.actor):
			return Vector2.ZERO
		_read_lean(body, body.actor)
		pose = body.pose
	if pose.lean_tilt == 0.0:
		return Vector2.ZERO
	return Vector2(pose.lean_tilt, (pose.lean_pivot + SourceSpace.ORIGIN_ABOVE_FEET_UNITS) / SourceSpace.UNITS_PER_METRE)


## G_HitModelCheck on Godot points; -1 when the line misses every part and the bullet carries on.
func locate(victim_id: String, victim: CharacterBody3D, muzzle: Vector3, entry: Vector3) -> int:
	if not hit_model_available():
		if not _fallback_logged:
			_fallback_logged = true
			push_warning("Hit model unavailable: every body hit counts as a chest hit")
		return HitLocations.CHEST
	var body: Body = _bodies.get(victim_id)
	if body == null:
		return HitLocations.CHEST
	var began: int = Time.get_ticks_usec()
	if body.query == null:
		body.query = HitModelQuery.new()
	# Where the physics server has the body, which the ray saw: after a teleport the node
	# and the server disagree until the next transform flush.
	var feet: Vector3 = (PhysicsServer3D.body_get_state(victim.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM) as Transform3D).origin
	var origin: Vector3 = SourceSpace.actor_origin(feet)
	if body.rewound != null:
		# The live pose's cache is left marked stale for the next shot.
		body.rewound.origin = origin
		body.prepared_serial = -1
		_prepares += 1
		if not body.query.prepare_pose(_model, body.rewound):
			return HitLocations.CHEST
		var rewound_location: int = body.query.check_prepared(SourceSpace.point(muzzle), SourceSpace.point(entry))
		_checks += 1
		_check_us += Time.get_ticks_usec() - began
		return rewound_location
	_read_view(body, victim)
	if body.prepared_serial != body.pose_serial or body.prepared_origin != origin:
		body.pose.origin = origin
		body.prepared_origin = origin
		body.prepared_serial = body.pose_serial
		_prepares += 1
		if not body.query.prepare_pose(_model, body.pose):
			return HitLocations.CHEST
	var location: int = body.query.check_prepared(SourceSpace.point(muzzle), SourceSpace.point(entry))
	_checks += 1
	_check_us += Time.get_ticks_usec() - began
	return location


## G_LocationDamage's clip becomes lasthurt_anim unless the dynamite hand returned first (g_combat.c:1302).
## `direction` is the source's `dir`; a blast's has 24 units added upward (g_combat.c:2214).
func note_hit(id: String, located: bool, knock: int, location: int, direction_flag: int, dynamite_explodes: bool,
		direction: Vector3 = Vector3.ZERO, speed_units: float = 0.0, knockback_time_ms: int = 0) -> void:
	var body: Body = _bodies.get(id)
	if body == null:
		return
	# g_combat.c:1817-1888 in the source's order: STAT_KNOCKTIME and the velocity
	# it clears or fades, then the push, then PMF_TIME_KNOCKBACK.
	if body.actor_knocks and (knock != 0 or speed_units > 0.0):
		body.actor.call("apply_knock", direction, speed_units, knock, knockback_time_ms)
	if located and not dynamite_explodes and HitLocations.is_valid(location):
		body.last_hurt_anim = DeathAnimRule.death_anim_for_hit(location, DeathAnimRule.record_direction(direction_flag))


## A located hit sets lasthurt_part before G_Damage (g_weapon.c:749/1070); G_Damage clears it
## when the victim was not alive or took nothing (g_combat.c:1818, the else at :1838).
func note_client_hit(id: String, location: int, health_before: int, take: float) -> void:
	var body: Body = _bodies.get(id)
	if body == null:
		return
	if HitLocations.is_valid(location):
		body.last_hurt_part = HitLocations.part_of(location)
	if health_before <= 0 or take == 0.0:
		body.last_hurt_part = HitLocations.PART_NONE


## STAT_KNOCKTIME: negative after a lower-body hit, positive after any other, 0 when none runs.
func knock_time_ms(id: String) -> int:
	var body: Body = _bodies.get(id)
	return _knock_time(body) if body != null else 0


static func _knock_time(body: Body) -> int:
	if not body.actor_knocks or not is_instance_valid(body.actor):
		return 0
	return int(body.actor.call("knock_time_ms"))


## A stab that met a client sets the stabber's own lasthurt_part, before G_Damage (g_weapon.c:302).
func note_stab_by(id: String) -> void:
	var body: Body = _bodies.get(id)
	if body != null:
		body.last_hurt_part = HitLocations.PART_UPPER


func last_hurt_part(id: String) -> int:
	var body: Body = _bodies.get(id)
	return body.last_hurt_part if body != null else HitLocations.PART_NONE


func last_hurt_anim(id: String) -> int:
	var body: Body = _bodies.get(id)
	return body.last_hurt_anim if body != null else AnimConfig.BOTH_DEATH_DEFAULT


func hit_pose(id: String) -> HitPose:
	var body: Body = _bodies.get(id)
	if body == null:
		return null
	if is_instance_valid(body.actor):
		_read_view(body, body.actor)
	return body.pose


## For G_StoreHistory. The same copy returns while the pose has not moved: treat it as read-only.
func pose_record(id: String) -> HitPose:
	var body: Body = _bodies.get(id)
	if body == null:
		return null
	if is_instance_valid(body.actor):
		_read_view(body, body.actor)
	if body.recorded == null or body.recorded_serial != body.pose_serial:
		body.recorded = body.pose.duplicate_pose() as HitPose
		body.recorded_serial = body.pose_serial
	return body.recorded


## The origin still comes from the physics space, which the rewind moved too.
func set_rewound_pose(id: String, pose: HitPose) -> void:
	var body: Body = _bodies.get(id)
	if body != null:
		body.rewound = pose.duplicate_pose() as HitPose if pose != null else null


func clear_rewound_pose(id: String) -> void:
	var body: Body = _bodies.get(id)
	if body != null:
		body.rewound = null


## ps.legsAnim / ps.torsoAnim without the toggle bit; -1 without a clock.
func legs_anim(id: String) -> int:
	var body: Body = _bodies.get(id)
	if body == null or body.clock == null:
		return -1
	return body.clock.legs_anim()


func torso_anim(id: String) -> int:
	var body: Body = _bodies.get(id)
	if body == null or body.clock == null:
		return -1
	return body.clock.torso_anim()


func has_clock(id: String) -> bool:
	var body: Body = _bodies.get(id)
	return body != null and body.clock != null


func _write_pose(body: Body, actor: CharacterBody3D) -> void:
	var origin: Vector3 = SourceSpace.actor_origin(actor.global_position)
	if body.clock != null:
		body.clock.write_hit_pose(body.pose, origin)
	else:
		var aim: Vector2 = actor.get_aim()
		var view := Vector3(SourceSpace.pitch(aim.y), SourceSpace.yaw(aim.x), 0.0)
		body.pose.origin = origin
		body.pose.legs_angles = Vector3(0.0, view.y, 0.0)
		body.pose.torso_angles = Vector3.ZERO
		body.pose.head_angles = view
	body.pose_serial += 1
