# SPDX-License-Identifier: GPL-2.0-or-later
# Translated from the Smokin' Guns 1.1 game module, tag v1.1 (GPL-2.0-or-later):
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# Files: code/game/bg_pmove.c, code/game/bg_slidemove.c, code/game/bg_local.h,
# code/game/bg_public.h, code/qcommon/q_math.c. Line numbers below are those of that tree.
## PmoveSingle for a living player on foot, in the original's units, through a caller's
## `world.trace(start, end, mins, maxs) -> Trace`. Every float the C code stores is rounded to 32 bits.
extends RefCounted

const SLIDE_NONE: int = 0
const SLIDE_GROUND: int = 1
const SLIDE_AIR: int = 2

# bg_public.h:317-334. Only the flags this code reads or writes.
const PMF_DUCKED: int = 1
const PMF_JUMP_HELD: int = 2
const PMF_TIME_LAND: int = 32
const PMF_TIME_KNOCKBACK: int = 64  # air-accelerate-only pm_time after a hit, bg_public.h:322
const PMF_TIME_WATERJUMP: int = 256  # not ported; here so PMF_ALL_TIMES is the original's
const PMF_RESPAWNED: int = 512  # no jump until attack and use are released (bg_pmove.c:543)
const PMF_ALL_TIMES: int = PMF_TIME_WATERJUMP | PMF_TIME_LAND | PMF_TIME_KNOCKBACK  # bg_public.h:334, cleared by PM_DropTimers

const EV_STEP_4 := "EV_STEP_4"
const EV_STEP_8 := "EV_STEP_8"
const EV_STEP_12 := "EV_STEP_12"
const EV_STEP_16 := "EV_STEP_16"
const EV_FALL_VERY_SHORT := "EV_FALL_VERY_SHORT"
const EV_FALL_SHORT := "EV_FALL_SHORT"
const EV_FALL_MEDIUM := "EV_FALL_MEDIUM"
const EV_FALL_FAR := "EV_FALL_FAR"
const EV_FALL_VERY_FAR := "EV_FALL_VERY_FAR"

const NO_EVENTS: Array = []

const MAX_CLIP_PLANES: int = 5  # bg_slidemove.c:46
const MAX_BUMPS: int = 4  # bg_slidemove.c:63
const ANGLE_K: float = 0.01745329238474369  # M_PI * 2 / 360 as a 32-bit float (q_math.c:1008)
const MS_TO_SECONDS: float = 0.0010000000474974513  # 0.001 as a 32-bit float (bg_pmove.c:3904)
const SHORT_TO_DEGREES: float = 0.0054931640625  # SHORT2ANGLE: 360 / 65536 (q_shared.h:1076)


class Params:
	var speed: float = 200.0  # g_speed, g_main.c:295, copied into ps.speed (g_active.c:1437)
	var gravity: float = 900.0  # g_gravity, g_main.c:296 (g_active.c:1434)
	var jump_velocity: float = 270.0  # JUMP_VELOCITY, bg_local.h:35
	var jump_scale: float = 0.75  # horizontal velocity kept at take-off, bg_pmove.c:568-569
	## bg_pmove.c:51-63 (SMOKINGUNS declarations).
	var pm_accelerate: float = 8.4
	var pm_airaccelerate: float = 1.0
	var pm_friction: float = 6.0
	var pm_stopspeed: float = 20.0
	var pm_duck_scale: float = 0.50
	var pm_reload_scale: float = 0.75  # pm_reloadScale, bg_pmove.c:55: wishspeed ceiling, :964-971
	## pm_swimScale and pm_waterfriction, bg_pmove.c:53 and :64: PM_WalkMove :973-982, PM_Friction :329-332.
	var pm_swim_scale: float = 0.60
	var pm_water_friction: float = 1.2
	## A held walk key's axis (cl_input.c:336-341). Read only by `source_pmove_bridge.gd`.
	var walk_axis: int = 64
	var knock_factor: float = 0.25  # while STAT_KNOCKTIME is non-zero, bg_pmove.c:402-404
	## The two gains of the Smokin' Guns PM_Accelerate, bg_pmove.c:419 and :437.
	var accel_gain_1: float = 1.5
	var accel_gain_2: float = 1.6
	## OVERCLIP (bg_local.h:45), STEPSIZE (SMOKINGUNS value, :29-33), MIN_WALK_NORMAL (:27).
	var overclip: float = 1.001
	var step_size: float = 22.0
	var min_walk_normal: float = 0.7
	var step_up_min_normal: float = 0.7  # bg_slidemove.c:259: no step up from a floor this steep
	var ground_probe: float = 0.25  # `point[2] = origin[2] - 0.25f`, bg_pmove.c:1467
	## PM_CrashLand, bg_pmove.c:1203-1219 (SMOKINGUNS): fall scale and ducked factor.
	var fall_scale: float = 0.00013
	var fall_duck_factor: float = 0.9
	## Landing hold, bg_pmove.c:1549-1554: pm_time after a fall faster than the threshold.
	var land_time_ms: int = 250
	var land_speed_threshold: float = -200.0
	var msec_max: int = 200  # a command is 1..200 ms, bg_pmove.c:3889-3896
	var snap: bool = true  # trap_SnapVector after every command, bg_pmove.c:4035
	## playerMins / playerMaxs (bg_misc.c:31-32, bg_public.h:142-146); ducked top MAXS_Z - 16 (bg_pmove.c:1682).
	var box_mins: Vector3 = Vector3(-14.0, -14.0, -24.0)
	var box_maxs_standing: Vector3 = Vector3(14.0, 14.0, 28.0)
	var box_maxs_ducked: Vector3 = Vector3(14.0, 14.0, 12.0)


## The fields of `trace_t` this code reads. Every float must already be a 32-bit value.
class Trace:
	var fraction: float = 1.0
	var endpos: Vector3 = Vector3.ZERO
	var normal: Vector3 = Vector3.ZERO
	var allsolid: bool = false
	var startsolid: bool = false
	var slick: bool = false  # surfaceFlags & SURF_SLICK (qcommon/surfaceflags.h:71)


## `usercmd_t` after PM_UpdateViewAngles: angles as 16-bit shorts; `walk` (BUTTON_WALKING) picks footsteps.
class Command:
	var forwardmove: int = 0
	var rightmove: int = 0
	var upmove: int = 0
	var yaw: int = 0
	var pitch: int = 0
	var walk: bool = false


class Event:
	var name: String = ""
	var delta: float = 0.0
	var damage: int = 0  # PM_AddEvent2's param (:1278), (delta - 37) * 2, for medium, far and very far falls


## `pml`, cleared every command (bg_pmove.c:3875), reused so a command allocates nothing.
class Frame:
	var msec: int = 0
	var frametime: float = 0.0
	var previous_origin: Vector3 = Vector3.ZERO
	var previous_velocity: Vector3 = Vector3.ZERO
	var ground_plane: bool = false  # pml.groundPlane: a surface below, walkable or not
	var walking: bool = false  # pml.walking: standing on a walkable one
	var ground_normal: Vector3 = Vector3(0.0, 0.0, 1.0)  # pml.groundTrace.plane.normal
	var slick: bool = false  # SURF_SLICK of the last ground_resolve
	var forward: Vector3 = Vector3.ZERO
	var right: Vector3 = Vector3.ZERO
	var forwardmove: int = 0
	var rightmove: int = 0
	var upmove: int = 0  # PM_CheckJump zeroes it for a held jump
	var walk_button: bool = false
	var view_cached: bool = false
	var view_yaw: int = 0
	var view_pitch: int = 0
	var mins: Vector3 = Vector3.ZERO  # pm->mins / pm->maxs, set by check_duck
	var maxs: Vector3 = Vector3.ZERO
	var end_velocity: Vector3 = Vector3.ZERO  # PM_SlideMove's endVelocity (bg_slidemove.c:56-77)
	var primal_velocity: Vector3 = Vector3.ZERO
	var planes: PackedVector3Array = PackedVector3Array()
	var events: Array = []
	var jumped: bool = false
	var landed: bool = false
	var land_delta: float = 0.0  # set even below the 1.0 that raises an event

	func _init() -> void:
		planes.resize(MAX_CLIP_PLANES)


## The playerState_t fields kept between commands; defaults are standing still on the ground.
class State:
	var origin: Vector3 = Vector3.ZERO
	var velocity: Vector3 = Vector3.ZERO
	var on_ground: bool = true  # groundEntityNum != ENTITYNUM_NONE
	var pm_flags: int = 0
	## Milliseconds of the landing hold or the knock-back, whichever started last: one counter, as in the original.
	var pm_time: int = 0
	var knock_time: int = 0  # ps->stats[STAT_KNOCKTIME]; non-zero slows ground acceleration
	var water_level: int = 0  # pm->waterlevel, 0..3, set by the caller before every command
	## WEAPON_RELOADING (bg_pmove.c:965-966), on the state: a replayed command must not change the weapon.
	var reloading: bool = false
	var frame: Frame = Frame.new()

	func is_ducked() -> bool:
		return (pm_flags & PMF_DUCKED) != 0


## PmoveSingle, bg_pmove.c:3788-4036. Returns `Event`s, or the shared read-only NO_EVENTS.
static func pmove(state: State, command: Command, msec: int, params: Params, world: Object) -> Array:
	begin(state, command, msec, params)
	var fr: Frame = state.frame
	# PM_CheckDuck's headroom trace happens only when a ducked body tries to stand (:1665-1672).
	var blocked := false
	if fr.upmove >= 0 and (state.pm_flags & PMF_DUCKED) != 0:
		var head: Trace = world.trace(state.origin, state.origin, params.box_mins, params.box_maxs_standing)
		blocked = head.allsolid
	check_duck(state, params, blocked)  # :3969
	ground_trace(state, params, world)  # :3972
	drop_timers(state)  # :3978
	var kind := velocity_move(state, params)  # :4008-4014
	if kind != SLIDE_NONE:  # PM_DeadMove, PM_WaterMove, PM_LadderMove not ported (:3974, :3999-4006)
		step_slide_move(state, params, world, kind == SLIDE_AIR)
	ground_trace(state, params, world)  # :4019
	return finish(state, params)  # :4035


## The head of PmoveSingle (:3810-3914).
static func begin(state: State, command: Command, msec: int, params: Params) -> void:
	var fr: Frame = state.frame
	fr.events.clear()
	fr.ground_plane = false  # memset(&pml, 0), :3875
	fr.walking = false
	fr.jumped = false
	fr.landed = false
	fr.land_delta = 0.0
	var ms := clampi(msec, 1, params.msec_max)  # :3889-3896
	fr.msec = ms
	fr.frametime = Vector2(ms * MS_TO_SECONDS, 0.0).x  # :3904
	fr.previous_origin = state.origin  # :3899
	fr.previous_velocity = state.velocity  # :3902
	fr.forwardmove = clampi(command.forwardmove, -128, 127)
	fr.rightmove = clampi(command.rightmove, -128, 127)
	fr.upmove = clampi(command.upmove, -128, 127)
	# :3807-3810 the walk button is cleared by anything faster than a walk
	fr.walk_button = command.walk and absi(fr.forwardmove) <= 64 and absi(fr.rightmove) <= 64
	if not fr.view_cached or fr.view_yaw != command.yaw or fr.view_pitch != command.pitch:  # :3907-3909
		_view_vectors(fr, command)
		fr.view_yaw = command.yaw
		fr.view_pitch = command.pitch
		fr.view_cached = true
	if fr.upmove < 10:
		state.pm_flags &= ~PMF_JUMP_HELD  # :3911-3914


## AngleVectors (q_math.c:1004-1037), roll 0; at pitch 0 the short form loses no rounding.
static func _view_vectors(fr: Frame, command: Command) -> void:
	# SHORT2ANGLE is exact for any short (45 * short fits 24 bits), then x (M_PI*2/360).
	var yaw := _wrap_short(command.yaw) * SHORT_TO_DEGREES
	var angle: float = Vector2(yaw * ANGLE_K, 0.0).x
	var sy: float = Vector2(sin(angle), 0.0).x
	var cy: float = Vector2(cos(angle), 0.0).x
	if command.pitch == 0:
		fr.forward = Vector3(cy, sy, 0.0)
	else:
		var pitch := _wrap_short(command.pitch) * SHORT_TO_DEGREES
		var pangle: float = Vector2(pitch * ANGLE_K, 0.0).x
		var sp: float = Vector2(sin(pangle), 0.0).x
		var cp: float = Vector2(cos(pangle), 0.0).x
		fr.forward = Vector3(cp * cy, cp * sy, -sp)
	fr.right = Vector3(sy, -cy, 0.0)


## PM_CheckDuck (bg_pmove.c:1618-1698) after its headroom trace, which `standing_blocked` answers.
static func check_duck(state: State, params: Params, standing_blocked: bool) -> void:
	var fr: Frame = state.frame
	if fr.upmove < 0:
		state.pm_flags |= PMF_DUCKED  # :1655-1658
	elif (state.pm_flags & PMF_DUCKED) != 0 and not standing_blocked:
		state.pm_flags &= ~PMF_DUCKED  # :1659-1673
	fr.mins = params.box_mins
	fr.maxs = params.box_maxs_ducked if (state.pm_flags & PMF_DUCKED) != 0 else params.box_maxs_standing


## PM_DropTimers' pm_time part, bg_pmove.c:3430-3439.
static func drop_timers(state: State) -> void:
	if state.pm_time != 0:
		if state.frame.msec >= state.pm_time:
			state.pm_flags &= ~PMF_ALL_TIMES
			state.pm_time = 0
		else:
			state.pm_time -= state.frame.msec


## G_Damage's pm_time part (g_combat.c:1873-1886). `knockback` is damage / 1.5, times 6 for
## shotguns, at most 200 (:1642-1652); the velocity and STAT_KNOCKTIME parts are the caller's.
static func start_knockback(state: State, knockback: int) -> bool:
	if knockback == 0 or state.pm_time != 0:
		return false
	state.pm_time = clampi(knockback * 2, 50, 200)
	state.pm_flags |= PMF_TIME_KNOCKBACK
	return true


## Replaces any pm_time: a respawn 100 ms (g_client.c:2340-2341), a teleporter 160 (g_misc.c:107-108).
static func hold_air_control(state: State, ms: int) -> void:
	state.pm_time = ms
	state.pm_flags |= PMF_TIME_KNOCKBACK


## PmoveSingle's PMF_RESPAWNED clear (bg_pmove.c:3868-3872).
static func release_respawn_lock(state: State, attack_or_use_held: bool) -> void:
	if not attack_or_use_held:
		state.pm_flags &= ~PMF_RESPAWNED


## PM_GroundTrace's probe, bg_pmove.c:1461-1472; without PM_CorrectAllSolid a stuck body gets no ground.
static func ground_trace(state: State, params: Params, world: Object) -> void:
	var o: Vector3 = state.origin
	var point := Vector3(o.x, o.y, o.z - Vector2(params.ground_probe, 0.0).x)  # :1465-1467
	var fr: Frame = state.frame
	var trace: Trace = world.trace(o, point, fr.mins, fr.maxs)  # :1469
	if trace.allsolid:
		state.on_ground = false
		fr.ground_plane = false
		fr.walking = false
		return
	ground_resolve(state, params, trace.fraction != 1.0, trace.normal, trace.slick)


## PM_GroundTrace after its trace (bg_pmove.c:1479-1557); `slick` is read at :320, :986 and :997.
static func ground_resolve(state: State, params: Params, hit: bool, normal: Vector3, slick: bool = false) -> void:
	var fr: Frame = state.frame
	fr.slick = slick
	if not hit:  # :1479-1484 PM_GroundTraceMissed
		state.on_ground = false
		fr.ground_plane = false
		fr.walking = false
		return
	fr.ground_normal = normal
	var v: Vector3 = state.velocity
	if v.z > 0.0 and v.dot(normal) > 10.0:  # :1487-1516 getting thrown off the ground
		state.on_ground = false
		fr.ground_plane = false
		fr.walking = false
		return
	if normal.z < Vector2(params.min_walk_normal, 0.0).x:  # :1519-1529 too steep to stand on
		state.on_ground = false
		fr.ground_plane = true
		fr.walking = false
		return
	fr.ground_plane = true  # :1531-1532
	fr.walking = true
	if not state.on_ground:  # :1541-1547 just hit the ground
		_crash_land(state, params)
		if fr.previous_velocity.z < params.land_speed_threshold:  # :1550-1554
			state.pm_flags |= PMF_TIME_LAND
			state.pm_time = params.land_time_ms
	state.on_ground = true  # :1557


## PM_CrashLand, bg_pmove.c:1156-1317; the footstep of a delta of 6 or less is not produced.
static func _crash_land(state: State, params: Params) -> void:
	var fr: Frame = state.frame
	var dist: float = Vector2(state.origin.z - fr.previous_origin.z, 0.0).x  # :1183
	var vel: float = fr.previous_velocity.z  # :1184
	var acc: float = Vector2(-params.gravity, 0.0).x  # :1185
	var a: float = Vector2(acc / 2.0, 0.0).x
	var c := -dist
	if a == 0.0:
		return  # :1192
	var den: float = Vector2(Vector2(vel * vel, 0.0).x - Vector2(Vector2(4.0 * a, 0.0).x * c, 0.0).x, 0.0).x
	if den < 0.0:
		return
	var numerator: float = Vector2(-vel - _sqrt32(den), 0.0).x
	var t: float = Vector2(numerator / Vector2(2.0 * a, 0.0).x, 0.0).x
	var delta: float = Vector2(vel + Vector2(t * acc, 0.0).x, 0.0).x
	delta = Vector2(Vector2(delta * delta, 0.0).x * Vector2(params.fall_scale, 0.0).x, 0.0).x  # :1205
	if (state.pm_flags & PMF_DUCKED) != 0:
		delta = Vector2(delta * Vector2(params.fall_duck_factor, 0.0).x, 0.0).x  # :1215-1219
	fr.landed = true
	fr.land_delta = delta  # before the water reduction below
	var water := state.water_level
	if water != 0:
		if water == 3:
			return  # :1241-1245 no damage when completely underwater
		delta *= 0.25 if water == 2 else 0.5  # :1247-1252, both exact in binary
	if delta < 1.0:
		return  # :1254
	# :1262-1311, health above 0 and a floor without SURF_NODAMAGE
	var damage := int(Vector2(delta - 37.0, 0.0).x * 2.0)  # :1278; the doubling is exact
	if delta > 60.0:
		_add_event(fr, EV_FALL_VERY_FAR, delta, damage)
	elif delta > 50.0:
		_add_event(fr, EV_FALL_FAR, delta, damage)
	elif delta > 39.0:
		_add_event(fr, EV_FALL_MEDIUM, delta, damage)
	elif delta > 12.0:
		_add_event(fr, EV_FALL_SHORT, delta)
	elif delta > 6.0:
		_add_event(fr, EV_FALL_VERY_SHORT, delta)


static func _add_event(fr: Frame, name: String, delta: float, damage: int = 0) -> void:
	var event := Event.new()
	event.name = name
	event.delta = delta
	event.damage = damage
	fr.events.append(event)


## PM_WalkMove (bg_pmove.c:896-1023) or PM_AirMove (:801-858), chosen as at :4008-4014.
static func velocity_move(state: State, params: Params) -> int:
	# A swimmer (:4001-4003) or a body on a ladder (:4005) must not reach here.
	if state.frame.walking:
		return _walk_move(state, params)
	return _air_move(state, params)


static func _walk_move(state: State, params: Params) -> int:
	var fr: Frame = state.frame
	# The swim branches of :907-911 and :914-922 are unreachable: this never runs above water level 1.
	if _check_jump(state, params):  # :914-922
		return _air_move(state, params)
	_friction(state, params)  # :924
	var fmove := float(fr.forwardmove)  # :926-927
	var smove := float(fr.rightmove)
	var scale := _cmd_scale(fr, params)  # :929-930
	var normal: Vector3 = fr.ground_normal
	var fwd: Vector3 = fr.forward
	var rgt: Vector3 = fr.right
	fwd.z = 0.0  # :936-937
	rgt.z = 0.0
	fwd = clip_velocity(fwd, normal, params.overclip)  # :940-941
	rgt = clip_velocity(rgt, normal, params.overclip)
	fwd *= _norm(fwd).y  # :943-944
	rgt *= _norm(rgt).y
	var wishdir: Vector3 = fwd * fmove + rgt * smove  # :946-948
	var n := _norm(wishdir)  # :952-953
	var wishspeed: float = n.x
	wishdir *= n.y
	wishspeed = Vector2(wishspeed * scale, 0.0).x  # :954
	if (state.pm_flags & PMF_DUCKED) != 0:  # :957-961
		var limit: float = Vector2(params.speed * Vector2(params.pm_duck_scale, 0.0).x, 0.0).x
		if wishspeed > limit:
			wishspeed = limit
	if state.reloading:  # :963-971
		var reload_limit: float = Vector2(params.speed * Vector2(params.pm_reload_scale, 0.0).x, 0.0).x
		if wishspeed > reload_limit:
			wishspeed = reload_limit
	var water := state.water_level
	if water != 0:  # :973-982 wading, or walking on the bottom
		# C does this in double: `waterlevel / 3.0`, `1.0 - (1.0 - pm_swimScale) * that`, then
		# `speed * waterScale`. Only the assignment to wishspeed is a float.
		var water_scale: float = 1.0 - (1.0 - Vector2(params.pm_swim_scale, 0.0).x) * (water / 3.0)
		var water_limit: float = params.speed * water_scale
		if wishspeed > water_limit:
			wishspeed = Vector2(water_limit, 0.0).x
	# :984-991 a slick floor or a running knock-back time: air acceleration, and gravity applies.
	var cut := fr.slick or (state.pm_flags & PMF_TIME_KNOCKBACK) != 0
	_accelerate(state, params, wishdir, wishspeed, params.pm_airaccelerate if cut else params.pm_accelerate)
	var v: Vector3 = state.velocity
	if cut:
		v.z -= Vector2(params.gravity * fr.frametime, 0.0).x  # :996-998
	var vel := _sqrt32(v.dot(v))  # :1004
	v = clip_velocity(v, normal, params.overclip)  # :1007-1008
	v *= _norm(v).y  # :1011
	v *= vel  # :1012
	state.velocity = v
	if v.x == 0.0 and v.y == 0.0:  # :1015-1017
		return SLIDE_NONE
	return SLIDE_GROUND  # :1019


## PM_AirMove (:801-858) has no duck, reload or water clamp; only PM_Friction's water term.
static func _air_move(state: State, params: Params) -> int:
	var fr: Frame = state.frame
	_friction(state, params)  # :810
	var fmove := float(fr.forwardmove)  # :812-813
	var smove := float(fr.rightmove)
	var scale := _cmd_scale(fr, params)  # :815-816
	var fwd: Vector3 = fr.forward
	var rgt: Vector3 = fr.right
	fwd.z = 0.0  # :822-825
	rgt.z = 0.0
	fwd *= _norm(fwd).y
	rgt *= _norm(rgt).y
	var wishdir: Vector3 = fwd * fmove + rgt * smove  # :827-830
	wishdir.z = 0.0
	var n := _norm(wishdir)  # :832-834
	var wishspeed: float = Vector2(n.x * scale, 0.0).x
	wishdir *= n.y
	_accelerate(state, params, wishdir, wishspeed, params.pm_airaccelerate)  # :837
	if fr.ground_plane:  # :842-845 a steep plane without ground
		state.velocity = clip_velocity(state.velocity, fr.ground_normal, params.overclip)
	return SLIDE_AIR  # :857


## PM_CheckJump, bg_pmove.c:542-575 (SMOKINGUNS branch).
static func _check_jump(state: State, params: Params) -> bool:
	var fr: Frame = state.frame
	if (state.pm_flags & PMF_RESPAWNED) != 0:
		return false  # :543-545 no jump until all buttons are up after a respawn
	if fr.upmove < 10:
		return false  # :547-550
	if (state.pm_flags & PMF_JUMP_HELD) != 0:
		fr.upmove = 0  # :553-557 so cmdscale does not lower running speed
		return false
	fr.ground_plane = false  # :559-560
	fr.walking = false
	state.pm_flags |= PMF_JUMP_HELD  # :561
	state.on_ground = false  # :563
	fr.jumped = true
	var js: float = Vector2(params.jump_scale, 0.0).x
	var v: Vector3 = state.velocity
	state.velocity = Vector3(v.x * js, v.y * js, params.jump_velocity)  # :564, :568-569
	return true


## PM_CmdScale, bg_pmove.c:463-484.
static func _cmd_scale(fr: Frame, params: Params) -> float:
	var biggest := maxi(maxi(absi(fr.forwardmove), absi(fr.rightmove)), absi(fr.upmove))
	if biggest == 0:
		return 0.0
	var total := _sqrt32(float(fr.forwardmove * fr.forwardmove + fr.rightmove * fr.rightmove + fr.upmove * fr.upmove))
	var top: float = Vector2(Vector2(params.speed, 0.0).x * biggest, 0.0).x
	return Vector2(top / Vector2(127.0 * total, 0.0).x, 0.0).x


## PM_Friction, bg_pmove.c:295-360, for a body on dry land off ladders.
static func _friction(state: State, params: Params) -> void:
	var fr: Frame = state.frame
	var vel: Vector3 = state.velocity
	var vec: Vector3 = vel
	if fr.walking:
		vec.z = 0.0  # :304-306 ignore slope movement
	var speed := _sqrt32(vec.dot(vec))
	if speed < 1.0:
		state.velocity = Vector3(0.0, 0.0, vel.z)  # :309-314
		return
	var drop := 0.0
	var water := state.water_level
	# :319-326 no ground friction in deep water, on a slick floor, or while knock-back time runs.
	if fr.walking and water <= 1 and not fr.slick and (state.pm_flags & PMF_TIME_KNOCKBACK) == 0:
		var control: float = Vector2(params.pm_stopspeed, 0.0).x if speed < params.pm_stopspeed else speed
		drop = Vector2(Vector2(control * Vector2(params.pm_friction, 0.0).x, 0.0).x * fr.frametime, 0.0).x
	if water != 0:  # :329-332 water friction even when just wading: ((speed * k) * level) * frametime
		var wet: float = Vector2(speed * Vector2(params.pm_water_friction, 0.0).x, 0.0).x
		wet = Vector2(wet * water, 0.0).x
		drop = Vector2(drop + Vector2(wet * fr.frametime, 0.0).x, 0.0).x
	var newspeed: float = Vector2(speed - drop, 0.0).x
	if newspeed < 0.0:
		newspeed = 0.0
	newspeed = Vector2(newspeed / speed, 0.0).x
	state.velocity = vel * newspeed


## The Smokin' Guns PM_Accelerate, bg_pmove.c:389-449.
static func _accelerate(state: State, params: Params, wishdir: Vector3, wishspeed: float, accel_in: float) -> void:
	var fr: Frame = state.frame
	var ft := fr.frametime
	var accel: float = Vector2(accel_in, 0.0).x
	var oldaccel := accel  # :398
	var vel: Vector3 = state.velocity
	var vel_z_save := vel.z  # :399
	if state.knock_time != 0:  # :402-404
		accel = Vector2(accel * Vector2(params.knock_factor, 0.0).x, 0.0).x
	var push_dir: Vector3 = wishdir * wishspeed - vel  # :407-408
	var n := _norm(push_dir)  # :409
	var push_len: float = n.x
	push_dir *= n.y
	var can_push: float = Vector2(Vector2(accel * ft, 0.0).x * wishspeed, 0.0).x  # :411
	if can_push > push_len:
		can_push = push_len  # :412-414
	if push_len != 0.0 and can_push != 0.0:  # :417
		var root: float = Vector2(sqrt(Vector2(can_push / push_len, 0.0).x), 0.0).x
		accel = Vector2(accel * Vector2(root * Vector2(params.accel_gain_1, 0.0).x, 0.0).x, 0.0).x  # :419
		if oldaccel < accel:
			accel = oldaccel  # :421
		can_push = Vector2(Vector2(accel * ft, 0.0).x * wishspeed, 0.0).x  # :423
		if can_push > push_len:
			can_push = push_len  # :425-427
	vel = vel + push_dir * can_push  # :431 VectorMA
	if push_len != 0.0 and can_push != 0.0:  # :435
		var root2: float = Vector2(sqrt(Vector2(can_push / push_len, 0.0).x), 0.0).x
		accel = Vector2(Vector2(oldaccel * root2, 0.0).x * Vector2(params.accel_gain_2, 0.0).x, 0.0).x  # :437
		if oldaccel < accel:
			accel = oldaccel  # :438
		can_push = Vector2(Vector2(accel * ft, 0.0).x * wishspeed, 0.0).x  # :440
		if can_push > push_len:
			can_push = push_len  # :442-444
		vel.z = vel_z_save + Vector2(can_push * push_dir.z, 0.0).x  # :446
	state.velocity = vel


## PM_ClipVelocity, bg_pmove.c:259-281.
static func clip_velocity(vin: Vector3, normal: Vector3, overbounce: float) -> Vector3:
	var backoff := vin.dot(normal)
	if backoff < 0.0:
		backoff = Vector2(backoff * overbounce, 0.0).x
	else:
		backoff = Vector2(backoff / overbounce, 0.0).x
	return vin - normal * backoff


## PM_SlideMove's opening (bg_slidemove.c:65-77): displacement is `velocity * frametime`.
static func slide_begin(state: State, params: Params, gravity: bool) -> void:
	var fr: Frame = state.frame
	var vel: Vector3 = state.velocity
	fr.primal_velocity = vel  # :65
	if gravity:  # :67-77
		var end := vel
		end.z = vel.z - Vector2(params.gravity * fr.frametime, 0.0).x
		fr.end_velocity = end
		vel.z = (vel.z + end.z) * 0.5
		fr.primal_velocity.z = end.z
		if fr.ground_plane:
			vel = clip_velocity(vel, fr.ground_normal, params.overclip)
		state.velocity = vel
	else:
		fr.end_velocity = Vector3.ZERO


## PM_SlideMove's closing (bg_slidemove.c:217-224): a running pm_time restores the starting velocity.
static func slide_end(state: State, gravity: bool) -> void:
	var fr: Frame = state.frame
	if gravity:
		state.velocity = fr.end_velocity
	if state.pm_time != 0:
		state.velocity = fr.primal_velocity


## PM_SlideMove, bg_slidemove.c:47-227. Returns true if the velocity was clipped.
static func slide_move(state: State, params: Params, world: Object, gravity: bool) -> bool:
	var fr: Frame = state.frame
	slide_begin(state, params, gravity)
	var vel: Vector3 = state.velocity
	var end_velocity: Vector3 = fr.end_velocity
	var time_left: float = fr.frametime  # :79
	var numplanes := 0
	if fr.ground_plane:  # :82-87
		fr.planes[0] = fr.ground_normal
		numplanes = 1
	fr.planes[numplanes] = _normalize2(vel)  # :90-91
	numplanes += 1
	var bumpcount := 0
	while bumpcount < MAX_BUMPS:  # :93
		var end: Vector3 = state.origin + vel * time_left  # :96
		var trace: Trace = world.trace(state.origin, end, fr.mins, fr.maxs)  # :99
		if trace.allsolid:  # :101-105
			vel.z = 0.0
			state.velocity = vel
			return true
		if trace.fraction > 0.0:
			state.origin = trace.endpos  # :107-110
		if trace.fraction == 1.0:
			break  # :112-114
		time_left = Vector2(time_left - Vector2(time_left * trace.fraction, 0.0).x, 0.0).x  # :119
		if numplanes >= MAX_CLIP_PLANES:  # :121-125
			state.velocity = Vector3.ZERO
			return true
		var same := false
		for i in numplanes:  # :132-139 same plane again: nudge the velocity out along it
			if trace.normal.dot(fr.planes[i]) > 0.99:
				vel = trace.normal + vel
				same = true
				break
		if same:
			bumpcount += 1
			continue
		fr.planes[numplanes] = trace.normal  # :141-142
		numplanes += 1
		for i in numplanes:  # :149
			var into := vel.dot(fr.planes[i])
			if into >= 0.1:
				continue  # :150-153
			var clip_v := clip_velocity(vel, fr.planes[i], params.overclip)  # :161
			var end_clip_v := clip_velocity(end_velocity, fr.planes[i], params.overclip)  # :164
			for j in numplanes:  # :167
				if j == i:
					continue
				if clip_v.dot(fr.planes[j]) >= 0.1:
					continue  # :171-173
				clip_v = clip_velocity(clip_v, fr.planes[j], params.overclip)  # :176-177
				end_clip_v = clip_velocity(end_clip_v, fr.planes[j], params.overclip)
				if clip_v.dot(fr.planes[i]) >= 0.0:
					continue  # :180-182
				var dir: Vector3 = fr.planes[i].cross(fr.planes[j])  # :185-188 slide along the crease
				dir *= _norm(dir).y
				clip_v = dir * dir.dot(vel)
				dir = fr.planes[i].cross(fr.planes[j])  # :190-193
				dir *= _norm(dir).y
				end_clip_v = dir * dir.dot(end_velocity)
				for k in numplanes:  # :196
					if k == i or k == j:
						continue
					if clip_v.dot(fr.planes[k]) >= 0.1:
						continue
					state.velocity = Vector3.ZERO  # :205-206 stop dead at a triple plane
					return true
			vel = clip_v  # :211-213
			end_velocity = end_clip_v
			break
		bumpcount += 1
	state.velocity = vel
	fr.end_velocity = end_velocity
	slide_end(state, gravity)  # :217-224
	return bumpcount != 0


## PM_StepSlideMove, SMOKINGUNS branch, bg_slidemove.c:235-342.
static func step_slide_move(state: State, params: Params, world: Object, gravity: bool) -> void:
	var fr: Frame = state.frame
	var start_o: Vector3 = state.origin
	var start_v: Vector3 = state.velocity
	if not slide_move(state, params, world, gravity):
		return  # :249-251
	var down := start_o
	down.z = start_o.z - params.step_size  # :253-255
	var trace: Trace = world.trace(start_o, down, fr.mins, fr.maxs)
	# :257-261 never step up when you still have up velocity
	if state.velocity.z > 0.0 and (trace.fraction == 1.0 or trace.normal.z < params.step_up_min_normal):
		return
	var up := start_o
	up.z = start_o.z + params.step_size  # :266-267
	trace = world.trace(up, up, fr.mins, fr.maxs)  # SMOKINGUNS :273: the player a step higher
	if trace.allsolid:
		return  # :275-280
	state.origin = up  # SMOKINGUNS :289
	state.velocity = start_v  # :291
	slide_move(state, params, world, gravity)  # :293
	down = state.origin  # :296-301
	down.z = state.origin.z - params.step_size
	trace = world.trace(state.origin, down, fr.mins, fr.maxs)  # :302
	if not trace.allsolid:
		state.origin = trace.endpos  # :303-305
	if trace.fraction < 1.0:  # :306-308
		state.velocity = clip_velocity(state.velocity, trace.normal, params.overclip)
	var delta: float = Vector2(state.origin.z - start_o.z, 0.0).x  # :326
	if delta > 2.0:  # :326-337
		if delta < 7.0:
			_add_event(fr, EV_STEP_4, delta)
		elif delta < 11.0:
			_add_event(fr, EV_STEP_8, delta)
		elif delta < 15.0:
			_add_event(fr, EV_STEP_12, delta)
		else:
			_add_event(fr, EV_STEP_16, delta)


## The tail of PmoveSingle: trap_SnapVector (bg_pmove.c:4035) and the events the command raised.
static func finish(state: State, params: Params) -> Array:
	if params.snap:
		# Vector3.round() rounds a tie away from zero, unlike trap_SnapVector; only ties go slow.
		var v: Vector3 = state.velocity
		var rounded: Vector3 = v.round()
		var gap: Vector3 = (rounded - v).abs()
		if gap.x == 0.5 or gap.y == 0.5 or gap.z == 0.5:
			rounded = Vector3(_round_even(v.x), _round_even(v.y), _round_even(v.z))
		state.velocity = rounded + Vector3.ZERO  # an integer is never negative zero: -0.0 + 0.0 = 0.0
	var fr: Frame = state.frame
	if fr.events.is_empty():
		return NO_EVENTS
	var out: Array = fr.events.duplicate()
	fr.events.clear()
	return out


## Ties to even, as the QVM's trap_SnapVector (fistp in the default rounding mode); never -0.0.
static func _round_even(x: float) -> float:
	var r := roundf(x)
	if absf(r - x) == 0.5 and fmod(r, 2.0) != 0.0:
		r -= signf(x)
	return r + 0.0


## sqrt as the game module's system call does it: a float in, double sqrt, a float out.
static func _sqrt32(x: float) -> float:
	return Vector2(sqrt(x), 0.0).x


## VectorNormalize (q_math.c:862-879): x is its returned length, `l2 * (1 / sqrt(l2))`, and y the
## reciprocal (1 for a zero vector), so `v *= _norm(v).y` normalises in place.
static func _norm(v: Vector3) -> Vector2:
	var l2 := v.dot(v)
	if l2 == 0.0:
		return Vector2(0.0, 1.0)
	var il: float = Vector2(1.0 / Vector2(sqrt(l2), 0.0).x, 0.0).x
	return Vector2(l2 * il, il)


## VectorNormalize2 (q_math.c:881-899): the normalised copy, or zero for a zero vector.
static func _normalize2(v: Vector3) -> Vector3:
	var l2 := v.dot(v)
	if l2 == 0.0:
		return Vector3.ZERO
	var il: float = Vector2(1.0 / Vector2(sqrt(l2), 0.0).x, 0.0).x
	return v * il


static func _wrap_short(value: int) -> int:
	value &= 0xFFFF
	return value - 0x10000 if value >= 0x8000 else value
