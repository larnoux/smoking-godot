# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived domain logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_hit.c:1107-1400 (G_SetLerpFrameAnimation,
# G_ClearLerpFrame, G_RunLerpFrame, G_SwingAngles, G_PlayerAngles);
# code/game/g_active.c:1655-1677 (the per-command server animation step);
# code/game/bg_pmove.c:203-258, 495-532, 574-590, 1156-1238, 1710-1840,
# 2181-2235, 2336-2340, 2717-2748, 2840-2868, 3374-3388, 3430-3458, 3915-3920
# (legs/torso animation selection and timers);
# code/game/g_client.c:2349-2353, 2410-2411 (spawn); code/game/g_combat.c:994-997
# (death); code/qcommon/q_math.c (AngleMod, AngleSubtract, AngleVectors,
# vectoangles).
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends RefCounted
## The server's animation clock for one participant, which shots are tested against. `advance`
## allocates nothing: keep one `Inputs` per participant. Events are rising counters.

const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const BodyAngles = preload("res://scripts/domain/characters/body_angles.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")

const TOGGLE := AnimConfig.ANIM_TOGGLEBIT

## Picks the torso clips (PM_TorsoAnimation, PM_WeaponAction, PM_BeginWeaponChange,
## PM_FinishWeaponChange, PM_ReloadStart).
const STANCE_HOLSTERED := 0
const STANCE_KNIFE := 1
## Dynamite, molotov, or the knife in throw mode.
const STANCE_THROWN := 2
const STANCE_PISTOL := 3
const STANCE_PISTOLS := 4
const STANCE_RIFLE := 5
## The gatling carried, not built: a shot builds it and starts no torso clip.
const STANCE_GATLING := 6
const STANCE_GATLING_BUILT := 7

const _STANCE_STAND: PackedInt32Array = [
	AnimConfig.TORSO_HOLSTERED, AnimConfig.TORSO_KNIFE_STAND, AnimConfig.TORSO_KNIFE_STAND,
	AnimConfig.TORSO_PISTOL_STAND, AnimConfig.TORSO_PISTOLS_STAND, AnimConfig.TORSO_RIFLE_STAND,
	AnimConfig.TORSO_RIFLE_STAND, AnimConfig.TORSO_GATLING_STAND,
]
const _STANCE_ATTACK: PackedInt32Array = [
	AnimConfig.TORSO_RIFLE_ATTACK, AnimConfig.TORSO_KNIFE_ATTACK, AnimConfig.TORSO_THROW,
	AnimConfig.TORSO_PISTOL_ATTACK, AnimConfig.TORSO_PISTOLS_ATTACK, AnimConfig.TORSO_RIFLE_ATTACK,
	-1, AnimConfig.TORSO_GATLING_STAND,
]
const _STANCE_RELOAD: PackedInt32Array = [
	AnimConfig.TORSO_RIFLE_RELOAD, AnimConfig.TORSO_RIFLE_RELOAD, AnimConfig.TORSO_RIFLE_RELOAD,
	AnimConfig.TORSO_PISTOL_RELOAD, AnimConfig.TORSO_PISTOL_RELOAD, AnimConfig.TORSO_RIFLE_RELOAD,
	AnimConfig.TORSO_GATLING_RELOAD, AnimConfig.TORSO_GATLING_RELOAD,
]
# Drop's pistol clip is for pistols only and raise's rifle clip for WPS_GUN only, so the knife
# drops like a rifle and raises like a pistol.
const _STANCE_DROP: PackedInt32Array = [
	AnimConfig.TORSO_RIFLE_DROP, AnimConfig.TORSO_RIFLE_DROP, AnimConfig.TORSO_RIFLE_DROP,
	AnimConfig.TORSO_PISTOL_DROP, AnimConfig.TORSO_PISTOL_DROP, AnimConfig.TORSO_RIFLE_DROP,
	AnimConfig.TORSO_RIFLE_DROP, AnimConfig.TORSO_RIFLE_DROP,
]
const _STANCE_RAISE: PackedInt32Array = [
	AnimConfig.TORSO_PISTOL_RAISE, AnimConfig.TORSO_PISTOL_RAISE, AnimConfig.TORSO_PISTOL_RAISE,
	AnimConfig.TORSO_PISTOL_RAISE, AnimConfig.TORSO_PISTOL_RAISE, AnimConfig.TORSO_RIFLE_RAISE,
	AnimConfig.TORSO_RIFLE_RAISE, AnimConfig.TORSO_RIFLE_RAISE,
]

## bg_local.h (Smokin' Guns values).
const TIMER_LAND_MS := 200
const TIMER_GESTURE_MS := 1600
## `pm->xyspeed < 5` gates the idle clip when no move key is held.
const IDLE_SPEED_LIMIT := 5.0

# G_PlayerAngles movementOffsets, indexed by ps.movementDir.
const _MOVEMENT_OFFSETS: PackedInt32Array = [0, 22, 45, -22, 0, 22, -45, -22]


class Inputs:
	extends RefCounted
	## Signs of the accepted command: +1 forward or right, -1 back or left, 0 none.
	var forward_move: int = 0
	var right_move: int = 0
	var up_move: int = 0
	## BUTTON_WALKING, PMF_DUCKED, and groundEntityNum != ENTITYNUM_NONE.
	var walking: bool = false
	var crouched: bool = false
	var grounded: bool = true
	var ladder: bool = false
	## 0 dry, 1 feet, 2 waist, 3 under. Above 1 is swimming.
	var water_level: int = 0
	var velocity: Vector3 = Vector3.ZERO
	var view_pitch: float = 0.0
	var view_yaw: float = 0.0
	var stance: int = STANCE_PISTOL
	## Both weapon states READY: not firing, reloading, raising or dropping.
	var weapon_ready: bool = true
	## STAT_KNOCKTIME set: the legs clip runs at half speed.
	var knocked: bool = false
	var fire_count: int = 0
	var reload_count: int = 0
	var drop_count: int = 0
	var raise_count: int = 0
	## A jump, or pmove forcing the jump clip because the ground is > 64 u away.
	var jump_count: int = 0
	## Every landing (PM_CrashLand); `hard_land_count` too when delta > 12.
	var land_count: int = 0
	var hard_land_count: int = 0
	var taunt_count: int = 0
	var death_anim: int = -1


class LerpFrame:
	extends RefCounted
	## Includes ANIM_TOGGLEBIT, as lerpFrame_t.animationNumber.
	var animation_number: int = -1
	var anim: int = -1
	var frame: int = 0
	var old_frame: int = 0
	var frame_time: int = 0
	var old_frame_time: int = 0
	var animation_time: int = 0
	var backlerp: float = 0.0
	var yaw_angle: float = 0.0
	var yawing: bool = false
	var pitch_angle: float = 0.0
	var pitching: bool = false


var config: RefCounted
var legs: LerpFrame = LerpFrame.new()
var torso: LerpFrame = LerpFrame.new()

## Roll is always 0 (vectoangles of each forward axis); the torso is relative to the legs.
var legs_angles: Vector3 = Vector3.ZERO
var torso_angles: Vector3 = Vector3.ZERO
var head_angles: Vector3 = Vector3.ZERO

var _time_ms: int = 0
var _previous_time_ms: int = 0
var _legs_anim: int = AnimConfig.LEGS_IDLE
var _torso_anim: int = AnimConfig.TORSO_PISTOL_STAND
var _legs_timer: int = 0
var _torso_timer: int = 0
var _movement_dir: int = 0
var _backwards_run: bool = false
## weaponstate == WEAPON_JUMPING.
var _weapon_jumping: bool = false
var _dead: bool = false
var _primed: bool = false
var _seen_fire: int = 0
var _seen_reload: int = 0
var _seen_drop: int = 0
var _seen_raise: int = 0
var _seen_jump: int = 0
var _seen_land: int = 0
var _seen_hard_land: int = 0
var _seen_taunt: int = 0
var _swing_flag: bool = false
# Copies of the config's animation_t columns (packed arrays are copy-on-write).
var _first_frame: PackedInt32Array
var _num_frames: PackedInt32Array
var _loop_frames: PackedInt32Array
var _frame_lerp: PackedInt32Array
var _initial_lerp: PackedInt32Array
var _reversed: PackedByteArray


func _init(animation_config: RefCounted, now_ms: int = 0) -> void:
	config = animation_config
	_first_frame = animation_config.first_frame
	_num_frames = animation_config.num_frames
	_loop_frames = animation_config.loop_frames
	_frame_lerp = animation_config.frame_lerp
	_initial_lerp = animation_config.initial_lerp
	_reversed = animation_config.reversed
	_time_ms = now_ms
	_previous_time_ms = now_ms
	spawn()


## ClientSpawn: G_RestorePlayerStats clears the client (g_client.c:1902/1918, g_local.h:411),
## both lerp frames too (g_client.c:2349-2353).
func spawn() -> void:
	_dead = false
	_legs_anim = AnimConfig.LEGS_IDLE
	_torso_anim = AnimConfig.TORSO_PISTOL_STAND
	_legs_timer = 0
	_torso_timer = 0
	_weapon_jumping = false
	_movement_dir = 0
	_backwards_run = false
	for lf: LerpFrame in [torso, legs]:
		lf.yaw_angle = 0.0
		lf.yawing = false
		lf.pitch_angle = 0.0
		lf.pitching = false
		lf.backlerp = 0.0
		lf.animation_number = -1
		lf.anim = -1
	legs_angles = Vector3.ZERO
	torso_angles = Vector3.ZERO
	_clear_lerp_frame(torso, AnimConfig.TORSO_PISTOL_STAND)
	_clear_lerp_frame(legs, AnimConfig.LEGS_IDLE)


func is_dead() -> bool:
	return _dead


func time_ms() -> int:
	return _time_ms


func legs_anim() -> int:
	return _legs_anim & ~TOGGLE


func torso_anim() -> int:
	return _torso_anim & ~TOGGLE


## The clip the legs lerp frame actually runs (LEGS_TURN while turning in place).
func legs_lerp_anim() -> int:
	return legs.anim


## A weapon the traits do not class stands as a rifle; no weapon at all is holstered.
static func stance_for_weapon(weapon_id: String, traits: WeaponTraits, dual: bool = false, gatling_built: bool = false, knife_throw_mode: bool = false) -> int:
	if dual:
		return STANCE_PISTOLS
	if weapon_id.is_empty():
		return STANCE_HOLSTERED
	match traits.stance_of(weapon_id):
		"knife":
			return STANCE_THROWN if knife_throw_mode else STANCE_KNIFE
		"thrown":
			return STANCE_THROWN
		"pistol":
			return STANCE_PISTOL
		"gatling":
			return STANCE_GATLING_BUILT if gatling_built else STANCE_GATLING
	return STANCE_RIFLE


func advance(elapsed_ms: int, inputs: Inputs) -> void:
	if elapsed_ms <= 0:
		return
	_previous_time_ms = _time_ms
	_time_ms += elapsed_ms
	if not _primed:
		_adopt_counters(inputs)
		_primed = true
	if inputs.death_anim >= 0:
		if not _dead:
			_die(inputs.death_anim)
	elif _dead:
		spawn()
	_pmove_animation(elapsed_ms, inputs)
	_player_angles(inputs)
	var doubled := legs.anim if inputs.knocked else -1
	if legs.yawing and (_legs_anim & ~TOGGLE) == AnimConfig.LEGS_IDLE:
		_run_lerp_frame(legs, AnimConfig.LEGS_TURN, doubled)
	else:
		_run_lerp_frame(legs, _legs_anim, doubled)
	_run_lerp_frame(torso, _torso_anim, -1)


func write_hit_pose(pose: RefCounted, origin_source_space: Vector3) -> void:
	pose.origin = origin_source_space
	pose.legs_angles = legs_angles
	pose.torso_angles = torso_angles
	pose.head_angles = head_angles
	pose.legs_frame = legs.frame
	pose.legs_old_frame = legs.old_frame
	pose.legs_backlerp = legs.backlerp
	pose.torso_frame = torso.frame
	pose.torso_old_frame = torso.old_frame
	pose.torso_backlerp = torso.backlerp


func _adopt_counters(inputs: Inputs) -> void:
	_seen_fire = inputs.fire_count
	_seen_reload = inputs.reload_count
	_seen_drop = inputs.drop_count
	_seen_raise = inputs.raise_count
	_seen_jump = inputs.jump_count
	_seen_land = inputs.land_count
	_seen_hard_land = inputs.hard_land_count
	_seen_taunt = inputs.taunt_count


func _die(death_anim: int) -> void:
	# player_die sets both anims directly, toggling the bit.
	_legs_anim = ((_legs_anim & TOGGLE) ^ TOGGLE) | death_anim
	_torso_anim = ((_torso_anim & TOGGLE) ^ TOGGLE) | death_anim
	_dead = true


func _pmove_animation(elapsed_ms: int, inputs: Inputs) -> void:
	var fired := inputs.fire_count != _seen_fire
	var reloaded := inputs.reload_count != _seen_reload
	var dropped := inputs.drop_count != _seen_drop
	var raised := inputs.raise_count != _seen_raise
	var jumped := inputs.jump_count != _seen_jump
	var landed := inputs.land_count != _seen_land
	var landed_hard := inputs.hard_land_count != _seen_hard_land
	var taunted := inputs.taunt_count != _seen_taunt
	if fired or reloaded or dropped or raised or jumped or landed or landed_hard or taunted:
		_adopt_counters(inputs)

	# PmoveSingle: PMF_BACKWARDS_RUN from the command.
	if inputs.forward_move < 0:
		_backwards_run = true
	elif inputs.forward_move > 0 or inputs.right_move != 0:
		_backwards_run = false

	var stance := clampi(inputs.stance, STANCE_HOLSTERED, STANCE_GATLING_BUILT)

	# A drop, raise, reload or shot leaves READY for the rest of the step, as weaponstate does.
	var ready := inputs.weapon_ready

	# PM_GroundTrace -> PM_CrashLand.
	if landed or landed_hard:
		var was_jumping := _weapon_jumping
		_weapon_jumping = false
		if landed_hard:
			_force_legs_anim(AnimConfig.BOTH_LAND)
			if ready or was_jumping:
				_weapon_jumping = true
				_start_torso_anim(AnimConfig.BOTH_LAND)
			_legs_timer = TIMER_LAND_MS

	# PM_DropTimers.
	if _legs_timer > 0:
		_legs_timer = maxi(_legs_timer - elapsed_ms, 0)
	if _torso_timer > 0:
		_torso_timer = maxi(_torso_timer - elapsed_ms, 0)

	# PM_WalkMove / PM_AirMove set the movement direction; the water and ladder moves do not.
	if inputs.water_level <= 1 and not inputs.ladder and not _dead:
		_set_movement_dir(inputs)

	# PM_CheckJump, or PM_GroundTraceMissed forcing the jump clip.
	if jumped:
		_force_legs_anim(AnimConfig.BOTH_JUMP)
		if ready or _weapon_jumping:
			_weapon_jumping = true
			_start_torso_anim(AnimConfig.BOTH_JUMP)

	# PM_Animate.
	if taunted and _torso_timer == 0 and not _dead:
		var pistol := stance == STANCE_PISTOL or stance == STANCE_PISTOLS
		_start_torso_anim(AnimConfig.TORSO_TAUNT_PISTOL if pistol else AnimConfig.TORSO_TAUNT)
		_torso_timer = TIMER_GESTURE_MS

	# PM_Weapon.
	if dropped:
		_weapon_jumping = false
		ready = false
		_start_torso_anim(_STANCE_DROP[stance])
	if raised:
		_weapon_jumping = false
		ready = false
		_start_torso_anim(_STANCE_RAISE[stance])
	if reloaded:
		_weapon_jumping = false
		ready = false
		_start_torso_anim(_STANCE_RELOAD[stance])
	if ready and not _weapon_jumping and _torso_timer == 0:
		_start_torso_anim(_STANCE_STAND[stance])
	if fired:
		var attack := _STANCE_ATTACK[stance]
		if attack >= 0:
			_weapon_jumping = false
			ready = false
			_start_torso_anim(attack)

	# PM_TorsoAnimation.
	var legs_base := _legs_anim & ~TOGGLE
	if legs_base != AnimConfig.BOTH_JUMP and legs_base != AnimConfig.BOTH_LAND and _weapon_jumping and _legs_timer <= 0:
		_weapon_jumping = false
	if ready and not _weapon_jumping:
		_continue_torso_anim(_STANCE_STAND[stance])

	_footsteps(inputs)


func _footsteps(inputs: Inputs) -> void:
	if not inputs.grounded and not inputs.ladder:
		# Airborne leaves the cycle where it is.
		if inputs.water_level > 1:
			_continue_legs_anim(AnimConfig.LEGS_SWIM)
		return
	var no_move: bool
	if inputs.ladder:
		no_move = inputs.forward_move == 0 and inputs.up_move == 0 and inputs.right_move == 0
	else:
		no_move = inputs.forward_move == 0 and inputs.right_move == 0
	if no_move:
		var velocity := inputs.velocity
		if sqrt(velocity.x * velocity.x + velocity.y * velocity.y) < IDLE_SPEED_LIMIT:
			_continue_legs_anim(AnimConfig.LEGS_CROUCHED_IDLE if inputs.crouched else AnimConfig.LEGS_IDLE)
		if inputs.ladder:
			_start_torso_anim(AnimConfig.BOTH_LADDER_STAND)
			_start_legs_anim(AnimConfig.BOTH_LADDER_STAND)
		return
	if inputs.ladder:
		_continue_torso_anim(AnimConfig.BOTH_LADDER)
		_continue_legs_anim(AnimConfig.BOTH_LADDER)
	elif inputs.crouched:
		_continue_legs_anim(AnimConfig.LEGS_CROUCH_BACK if _backwards_run else AnimConfig.LEGS_CROUCH_WALK)
	elif not inputs.walking:
		if _backwards_run:
			_continue_legs_anim(AnimConfig.LEGS_RUN_BACK)
		elif inputs.forward_move == 0 and inputs.right_move != 0:
			_continue_legs_anim(AnimConfig.LEGS_SLIDE_RIGHT if inputs.right_move > 0 else AnimConfig.LEGS_SLIDE_LEFT)
		elif inputs.right_move != 0:
			_continue_legs_anim(AnimConfig.LEGS_RUN_SLIDE)
		else:
			_continue_legs_anim(AnimConfig.LEGS_RUN)
	else:
		_continue_legs_anim(AnimConfig.LEGS_WALK_BACK if _backwards_run else AnimConfig.LEGS_WALK)


func _set_movement_dir(inputs: Inputs) -> void:
	var f := inputs.forward_move
	var r := inputs.right_move
	if f != 0 or r != 0:
		if r == 0 and f > 0:
			_movement_dir = 0
		elif r < 0 and f > 0:
			_movement_dir = 1
		elif r < 0 and f == 0:
			_movement_dir = 2 if inputs.walking else 0
		elif r < 0 and f < 0:
			_movement_dir = 3
		elif r == 0 and f < 0:
			_movement_dir = 4
		elif r > 0 and f < 0:
			_movement_dir = 5
		elif r > 0 and f == 0:
			_movement_dir = 6 if inputs.walking else 0
		elif r > 0 and f > 0:
			_movement_dir = 7
	elif _movement_dir == 2:
		_movement_dir = 1
	elif _movement_dir == 6:
		_movement_dir = 7


func _start_torso_anim(anim: int) -> void:
	if _dead:
		return
	_torso_anim = ((_torso_anim & TOGGLE) ^ TOGGLE) | anim


func _start_legs_anim(anim: int) -> void:
	if _dead or _legs_timer > 0:
		return
	_legs_anim = ((_legs_anim & TOGGLE) ^ TOGGLE) | anim


func _continue_legs_anim(anim: int) -> void:
	if (_legs_anim & ~TOGGLE) == anim or _legs_timer > 0:
		return
	_start_legs_anim(anim)


func _continue_torso_anim(anim: int) -> void:
	if (_torso_anim & ~TOGGLE) == anim or _torso_timer > 0:
		return
	_start_torso_anim(anim)


func _force_legs_anim(anim: int) -> void:
	_weapon_jumping = false
	_legs_timer = 0
	_start_legs_anim(anim)


func _player_angles(inputs: Inputs) -> void:
	var head_pitch := inputs.view_pitch
	var head_yaw := BodyAngles.angle_mod(inputs.view_yaw)
	head_angles = Vector3(head_pitch, inputs.view_yaw, 0.0)
	var torso_frame := torso
	var legs_frame := legs

	var torso_base := _torso_anim & ~TOGGLE
	if (_legs_anim & ~TOGGLE) != AnimConfig.LEGS_IDLE or (
		torso_base != AnimConfig.TORSO_KNIFE_STAND
		and torso_base != AnimConfig.TORSO_PISTOL_STAND
		and torso_base != AnimConfig.TORSO_PISTOLS_STAND
		and torso_base != AnimConfig.TORSO_RIFLE_STAND
		and torso_base != AnimConfig.TORSO_GATLING_STAND
		and torso_base != AnimConfig.TORSO_HOLSTERED
	):
		torso_frame.yawing = true
		torso_frame.pitching = true
		legs_frame.yawing = true

	var direction := 0 if _dead else _movement_dir
	if direction < 0 or direction > 7:
		direction = 0
	var offset := float(_MOVEMENT_OFFSETS[direction])
	var frametime := _time_ms - _previous_time_ms

	_swing_flag = torso_frame.yawing
	var torso_yaw_angle := _swing(head_yaw + 0.25 * offset, 25.0, 90.0, 0.3, torso_frame.yaw_angle, frametime)
	torso_frame.yaw_angle = torso_yaw_angle
	torso_frame.yawing = _swing_flag
	_swing_flag = legs_frame.yawing
	var legs_yaw := _swing(head_yaw + offset, 40.0, 90.0, 0.3, legs_frame.yaw_angle, frametime)
	legs_frame.yaw_angle = legs_yaw
	legs_frame.yawing = _swing_flag

	var pitch_destination := (head_pitch - 360.0) * 0.75 if head_pitch > 180.0 else head_pitch * 0.75
	_swing_flag = torso_frame.pitching
	var torso_pitch_angle := _swing(pitch_destination, 15.0, 30.0, 0.1, torso_frame.pitch_angle, frametime)
	torso_frame.pitch_angle = torso_pitch_angle
	torso_frame.pitching = _swing_flag

	var legs_pitch := 0.0
	# Lean toward travel: the original's roll half never survives vectoangles, so is dropped.
	var velocity := inputs.velocity
	var speed := velocity.length()
	if speed > 0.0:
		var direction_x := velocity.x / speed
		var direction_y := velocity.y / speed
		speed *= 0.05
		var yaw_radians := deg_to_rad(legs_yaw)
		var cy := cos(yaw_radians)
		var sy := sin(yaw_radians)
		legs_pitch += speed * (direction_x * cy + direction_y * sy)

	var torso_pitch := torso_pitch_angle - legs_pitch
	while torso_pitch > 180.0:
		torso_pitch -= 360.0
	while torso_pitch < -180.0:
		torso_pitch += 360.0
	var torso_yaw := torso_yaw_angle - legs_yaw
	while torso_yaw > 180.0:
		torso_yaw -= 360.0
	while torso_yaw < -180.0:
		torso_yaw += 360.0
	legs_angles = BodyAngles.forward_angles(legs_pitch, legs_yaw)
	torso_angles = BodyAngles.forward_angles(torso_pitch, torso_yaw)


## G_SwingAngles (`_swing_flag` is `swinging`), AngleSubtract and AngleMod inlined for speed.
func _swing(destination: float, swing_tolerance: float, clamp_tolerance: float, speed: float, angle: float, frametime: int) -> float:
	var swing: float
	if not _swing_flag:
		swing = angle - destination
		while swing > 180.0:
			swing -= 360.0
		while swing < -180.0:
			swing += 360.0
		if swing > swing_tolerance or swing < -swing_tolerance:
			_swing_flag = true
		else:
			return angle
	swing = destination - angle
	while swing > 180.0:
		swing -= 360.0
	while swing < -180.0:
		swing += 360.0
	var scale := absf(swing)
	if scale < swing_tolerance * 0.5:
		scale = 0.5
	elif scale < swing_tolerance:
		scale = 1.0
	else:
		scale = 2.0
	var move: float
	if swing >= 0.0:
		move = float(frametime) * scale * speed
		if move >= swing:
			move = swing
			_swing_flag = false
	else:
		move = float(frametime) * scale * -speed
		if move <= swing:
			move = swing
			_swing_flag = false
	# AngleMod(angle + move)
	angle = (360.0 / 65536.0) * float(int((angle + move) * (65536.0 / 360.0)) & 65535)
	swing = destination - angle
	while swing > 180.0:
		swing -= 360.0
	while swing < -180.0:
		swing += 360.0
	if swing > clamp_tolerance:
		angle = BodyAngles.angle_mod(destination - (clamp_tolerance - 1.0))
	elif swing < -clamp_tolerance:
		angle = BodyAngles.angle_mod(destination + (clamp_tolerance - 1.0))
	return angle


static func _angle_mod(a: float) -> float:
	return BodyAngles.angle_mod(a)


static func _angle_subtract(a1: float, a2: float) -> float:
	return BodyAngles.angle_subtract(a1, a2)


static func _forward_angles(pitch: float, yaw: float) -> Vector3:
	return BodyAngles.forward_angles(pitch, yaw)


func _set_lerp_frame_animation(lf: LerpFrame, new_animation: int) -> void:
	lf.animation_number = new_animation
	var base := new_animation & ~TOGGLE
	if base < 0 or base >= AnimConfig.MAX_TOTAL_ANIMATIONS:
		push_error("CharacterAnimState: bad animation number %d" % new_animation)
		base = AnimConfig.LEGS_IDLE
	lf.anim = base
	lf.animation_time = lf.frame_time + _initial_lerp[base]


func _clear_lerp_frame(lf: LerpFrame, anim: int) -> void:
	lf.frame_time = _time_ms
	lf.old_frame_time = _time_ms
	_set_lerp_frame_animation(lf, anim)
	lf.frame = _first_frame[lf.anim]
	lf.old_frame = lf.frame


## G_RunLerpFrame, speedScale 1; STAT_KNOCKTIME doubles `doubled_anim`'s frame lerp (g_active.c).
func _run_lerp_frame(lf: LerpFrame, new_animation: int, doubled_anim: int) -> void:
	if new_animation != lf.animation_number or lf.anim < 0:
		_set_lerp_frame_animation(lf, new_animation)
	var now := _time_ms
	if now >= lf.frame_time:
		lf.old_frame = lf.frame
		lf.old_frame_time = lf.frame_time
		var base := lf.anim
		var frame_lerp := _frame_lerp[base]
		if base == doubled_anim:
			frame_lerp *= 2
		if frame_lerp == 0:
			# "shouldn't happen": the server's LEGS_RUN_SLIDE is all zeros.
			return
		if now < lf.animation_time:
			lf.frame_time = lf.animation_time
		else:
			lf.frame_time = lf.old_frame_time + frame_lerp
		@warning_ignore("integer_division")
		var f := (lf.frame_time - lf.animation_time) / frame_lerp
		var count := _num_frames[base]
		if f >= count:
			f -= count
			var looping := _loop_frames[base]
			if looping != 0:
				f %= looping
				f += count - looping
			else:
				f = count - 1
				lf.frame_time = now
		var first := _first_frame[base]
		if _reversed[base] != 0:
			lf.frame = first + count - 1 - f
		else:
			lf.frame = first + f
		if now > lf.frame_time:
			lf.frame_time = now
	if lf.frame_time > now + 200:
		lf.frame_time = now
	if lf.old_frame_time > now:
		lf.old_frame_time = now
	if lf.frame_time == lf.old_frame_time:
		lf.backlerp = 0.0
	else:
		lf.backlerp = 1.0 - float(now - lf.old_frame_time) / float(lf.frame_time - lf.old_frame_time)
