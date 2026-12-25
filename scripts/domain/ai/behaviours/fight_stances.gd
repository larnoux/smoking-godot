extends RefCounted
## Bots that must keep moving use Snap fire and never hold. Route fire takes precedence
## over melee back-off, then stance movement. Missing parameters use original combat.
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Pair = preload("res://scripts/domain/ai/bot_pistol_pair.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
const FightStance = preload("res://scripts/domain/ai/behaviours/fight_stance.gd")
const Focus = preload("res://scripts/domain/ai/bag_focus.gd")
const Original = preload("res://scripts/domain/ai/behaviours/fight_original.gd")

## While the first shot is a deliberate miss the trigger waits for the aim to be this close to the miss point (rad), so a
## loose stance cannot pull the shot back onto the body. The ring is drawn twice this wider to pay for what is left.
const FIRST_SHOT_GATE_RAD: float = 0.002
## Enough track for the longest perceptual lag (250 ms) plus the velocity window (150 ms).
const TRACK_HISTORY_MS: int = 1000
const TRACK_HISTORY_MAX: int = 64
## The ballistics' own moving-spread factor (`spread *= 1.4` in the Remington, Winchester and registered firearm
## ballistics); a shotgun's spread ignores motion. `observation.weapon_spread` is the standing angle.
const MOVING_SPREAD_FACTOR: float = 1.4
## The run speed in m/s (200 legacy units), for the ground a moving bot covers before its first shot leaves.
const FIRST_SHOT_RUN_MPS: float = 6.25
## Between two sighting thinks further apart than this (ms) the bot's own velocity is not estimated.
const OWN_MOTION_GAP_MS: int = 250


## A new acquisition picks a stance (or resumes a Set shot from Hold, or keeps the stance of the same enemy met again
## within `reacquire_ms`); every think keeps the enemy's track, steps the settle clock and eases the aim error.
static func note_sighting(profile: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	var table: RefCounted = state.stances
	var now: int = observation.host_time_ms
	var acquired: bool = not state.was_visible or state.last_seen_enemy_id != observation.visible_enemy_id
	var resuming: bool = acquired and state.stance == "hold" and not _must_not_stop(observation, state) and state.last_seen_enemy_id == observation.visible_enemy_id and now <= state.hold_until_ms
	var reacquired: bool = acquired and not resuming and not state.reacquire_id.is_empty() and state.reacquire_id == observation.visible_enemy_id and float(now) <= float(state.reacquire_until_ms)
	var kept: String = state.reacquire_stance
	if acquired:
		state.acquisition_ms = now
		state.aim_offset_ms = -1
	if resuming:
		# Already aimed: back to the Set shot with its settle, no first-shot miss, and acquisition moved back by the most
		# the reaction, aim time and set time can ask for, so `act` finds them served.
		var set_params: Dictionary = table.params("set")
		var served_ms: float = float(profile.reaction_ms) * float(set_params.reaction_scale) + float(profile.aim_time_ms) + float(set_params.set_ms) * table.fitts_clamp().y
		state.acquisition_ms = now - int(ceil(served_ms)) - 1
		state.stance = "set"
		state.stance_since_ms = now
		state.clear_strafe()
		state.hold_until_ms = -1
		state.first_shot_pending = false
		state.track_history = []
		state.drift_unit = Vector2.ZERO
		state.drift_unit_ms = -1
	elif reacquired and not kept.is_empty() and not table.params(kept).is_empty() and not (_must_not_stop(observation, state) and kept != "snap"):
		state.stance = kept
		state.stance_since_ms = now
		state.stop_since_ms = -1
		state.hold_until_ms = -1
	elif acquired or state.stance.is_empty():
		state.stance = FightStance.choose(table, _stance_inputs(observation, state), state.stance_rng())
		state.stance_since_ms = now
		state.clear_strafe()
		state.settle_ms = 0.0
		state.track_history = []
		state.drift_unit = Vector2.ZERO
		state.drift_unit_ms = -1
		state.hold_until_ms = -1
		if not reacquired:
			state.first_shot_pending = false
			if profile.first_shot_miss:
				_draw_first_shot(table, observation, state)
	else:
		_maybe_repick(table, observation, state)
	var p: Dictionary = table.params(state.stance)
	if acquired:
		if reacquired:
			var full_ms: float = float(profile.reaction_ms) * float(p.reaction_scale)
			state.acquisition_ms = now - int(ceil(full_ms * (1.0 - table.reacquire_reaction_scale())))
		state.reacquire_id = ""
		state.reacquire_until_ms = -1
		state.reacquire_stance = ""
	_note_own_motion(observation, state)
	state.track_history.append({"ms": now, "point": observation.visible_enemy_aim_point, "velocity": observation.visible_enemy_velocity})
	while state.track_history.size() > TRACK_HISTORY_MAX or (state.track_history.size() > 1 and now - int((state.track_history[0] as Dictionary).ms) > TRACK_HISTORY_MS):
		state.track_history.pop_front()
	var angular: float = 0.0
	if _has_geometry(observation):
		angular = FightStance.angular_speed(observation.self_eye_position, observation.visible_enemy_aim_point, observation.visible_enemy_velocity)
	var step_ms: float = float(state.step_ms)
	if float(p.settle_ms) > 0.0:
		state.settle_ms = FightStance.settle_step(state.settle_ms, step_ms, angular, table.still_angular_rps(), table.settle_decay())
	else:
		state.settle_ms = 0.0
	var drift_ms: float = table.drift_ms()
	if state.drift_unit_ms < 0 or float(now - state.drift_unit_ms) >= drift_ms:
		state.drift_unit_ms = now
		state.drift_unit = FightStance.draw_drift_target(state.random, 1.0)
	var scale: float = FightStance.error_scale(p, state.settle_ms, profile.settle_scale * _fitts(table, observation))
	var half: float = FightStance.error_half_width(profile.aim_error, scale, angular, table.track_gain(), observation.visible_enemy_height, table.fitts_ref_height_m(), table.size_error_gain())
	var target := Vector2(state.drift_unit.x * half, state.drift_unit.y * half * table.vertical_error_ratio())
	state.aim_offset = FightStance.drift_step(state.aim_offset, target, step_ms, drift_ms)


static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	if route_firing(observation, state):
		# The selector's prelude picked before the goal was adopted: a route-firing bot is in Snap fire on this think too,
		# and a first shot still owed is fired on the move.
		if state.stance != "snap" and not state.stance.is_empty():
			_repick(state.stances, observation, state)
		_widen_first_shot(observation, state)
	var stance_params: Dictionary = state.stances.params(state.stance)
	if stance_params.is_empty():
		return Original.act(profile, observation, state, command)
	return _act_stance(profile, observation, state, command, stance_params)


static func _stance_inputs(observation: RefCounted, state: RefCounted) -> Dictionary:
	return {
		"distance_m": observation.visible_enemy_distance,
		"hurt_age_ms": observation.hurt_by_visible_enemy_ms,
		"enemy_facing": observation.visible_enemy_facing,
		"travelling": state.goal_active and state.goal_arrived_ms < 0,
		"goal_kind": state.goal_kind if state.goal_active else "",
		# `choose` answers "retreating" with Snap fire; here it means "must not stop", and it still takes the pick's draw.
		"retreating": _must_not_stop(observation, state),
		"weapon_class": observation.weapon_class,
		"aggression": observation.aggression,
		"patience": observation.patience,
	}


static func _must_not_stop(observation: RefCounted, state: RefCounted) -> bool:
	return observation.carrying_bag or state.retreat_active or route_firing(observation, state)


## A goal under way that is not a hold, of a kind the table lists in `route_fire_goal_kinds`, or offered with the bag
## focus whatever its kind. It does not check for an enemy in view or a route.
static func route_firing(_observation: RefCounted, state: RefCounted) -> bool:
	return state.goal_active and ((not state.goal_hold and state.stances.routes_goal_kind(str(state.goal_kind))) or Focus.focused(state))


static func _fitts(table: RefCounted, observation: RefCounted) -> float:
	return FightStance.fitts(observation.visible_enemy_distance, observation.visible_enemy_height, table.body_width_m(), table.fitts_ref_distance_m(), table.fitts_ref_height_m(), table.fitts_clamp())


## A host that fills no eye or aim point (the network bot client) gets the angles it reports and no lag or tracking error.
static func _has_geometry(observation: RefCounted) -> bool:
	return observation.self_eye_position != Vector3.ZERO or observation.visible_enemy_aim_point != Vector3.ZERO


## The first shot's deliberate near miss, drawn once from the aim stream when the stance is picked. It lies at least the
## body's half width, the margin and the weapon's spread at this range off the target, plus what the gate can leave.
static func _draw_first_shot(table: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	var shot: Dictionary = table.first_shot()
	var margin: Vector2 = shot.lateral_margin_m as Vector2
	var distance: float = observation.visible_enemy_distance
	var spread: float = observation.weapon_spread if observation.weapon_spread > 0.0 else float(shot.unknown_spread)
	var min_lateral: float = float(shot.body_half_width_m) + margin.x + tan(spread) * distance + tan(2.0 * FIRST_SHOT_GATE_RAD) * distance
	var max_lateral: float = min_lateral + (margin.y - margin.x)
	state.first_shot_pending = true
	state.first_shot_moving = false
	state.first_shot_offset = FightStance.first_shot_offset(state.random, distance, min_lateral, max_lateral, float(shot.vertical_m))


## Widens, once and without a draw, a first-shot ring drawn for a standing shot when the bot will fire on the move: by
## the moving spread's extra (not for a shotgun) and by one think's run over the range, since the shot can leave up to
## a think after the ring was drawn. In angle space the lateral part grows by `tan(moving) - tan(standing)`.
static func _widen_first_shot(observation: RefCounted, state: RefCounted) -> void:
	if not state.first_shot_pending or state.first_shot_moving:
		return
	state.first_shot_moving = true
	var travel: float = FIRST_SHOT_RUN_MPS * float(state.step_ms) / 1000.0 / maxf(observation.visible_enemy_distance, 1.0)
	var extra: float = travel
	if observation.weapon_class != "shotgun":
		var standing: float = observation.weapon_spread if observation.weapon_spread > 0.0 else float((state.stances.first_shot() as Dictionary).unknown_spread)
		extra += tan(standing) * (MOVING_SPREAD_FACTOR - 1.0)
	var offset: Vector2 = state.first_shot_offset
	state.first_shot_offset = Vector2(signf(offset.x) * atan(tan(absf(offset.x)) + extra), offset.y)


## Picks again with the enemy still in view, keeping the reaction clock and the first-shot rule: once `min_commit_ms` is
## held and the bot was hurt by this enemy since, or they left the range band; at once for a bot that must not stop.
static func _maybe_repick(table: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	var now: int = observation.host_time_ms
	var current: Dictionary = table.params(state.stance)
	if current.is_empty():
		return
	if _must_not_stop(observation, state) and state.stance != "snap":
		_repick(table, observation, state)
		return
	var held_ms: int = now - state.stance_since_ms
	if float(held_ms) < float(current.min_commit_ms):
		return
	var hurt: int = observation.hurt_by_visible_enemy_ms
	var hurt_since: bool = hurt >= 0 and hurt < held_ms
	var out_of_range: bool = current.has("range_m") and FightStance.range_curve(current.range_m as Array, observation.visible_enemy_distance) <= 0.0
	if hurt_since or out_of_range:
		_repick(table, observation, state)


static func _repick(table: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	var before: String = state.stance
	state.stance = FightStance.choose(table, _stance_inputs(observation, state), state.stance_rng())
	state.stance_since_ms = observation.host_time_ms
	if state.stance != before:
		state.clear_strafe()


## The bot's horizontal velocity from its eye at this and the previous sighting think; ZERO on the first, after a
## reset, or after a gap over `OWN_MOTION_GAP_MS`.
static func _note_own_motion(observation: RefCounted, state: RefCounted) -> void:
	var now: int = observation.host_time_ms
	var eye: Vector3 = observation.self_eye_position
	var velocity := Vector3.ZERO
	var dt: int = now - state.own_eye_ms
	if state.own_eye_ms >= 0 and dt > 0 and dt <= OWN_MOTION_GAP_MS and eye != Vector3.ZERO:
		velocity = Vector3(eye.x - state.own_eye.x, 0.0, eye.z - state.own_eye.z) / (float(dt) / 1000.0)
	state.own_velocity = velocity
	state.own_eye = eye
	state.own_eye_ms = now


## `Vector2(yaw, pitch)`: the lagged, led point plus the drifting error, from where the bot's own motion puts its eye by
## the shot's latency; or, while the first shot is a pending miss, the true angles plus the miss offset.
static func _desired_aim(profile: RefCounted, observation: RefCounted, state: RefCounted) -> Vector2:
	var yaw: float = observation.visible_enemy_aim_yaw
	var pitch: float = observation.visible_enemy_aim_pitch
	if state.first_shot_pending:
		return Vector2(yaw + state.first_shot_offset.x, clampf(pitch + state.first_shot_offset.y, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH))
	if _has_geometry(observation):
		# The session eases the gun onto this aim over the think, so the lead pays the lag and `latency_lead` thinks.
		var latency_ms: float = float(state.step_ms) * state.stances.latency_lead()
		var point: Variant = FightStance.lagged_point(state.track_history, observation.host_time_ms, profile.track_lag_ms, profile.track_lead, state.stances.track_velocity_window_ms(), latency_ms)
		if point != null:
			var line: Vector3 = (point as Vector3) - (observation.self_eye_position + state.own_velocity * (latency_ms / 1000.0))
			yaw = atan2(-line.x, -line.z)
			pitch = atan2(line.y, Vector2(line.x, line.z).length())
	return Vector2(yaw + state.aim_offset.x, clampf(pitch + state.aim_offset.y, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH))


## The original ladder under the stance's reaction, set time, tolerance, interval and crouch. A strafing stance
## sidesteps once reacted; one with `stop_for_shot_ms` stands that long for each shot, and a "fire" decision then has a
## ZERO move, because the session replays it every tick and the spread reads its move. `routed` is false for a
## retreat's fire back, which leaves the move to its caller.
static func _act_stance(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted, p: Dictionary, routed: bool = true) -> RefCounted:
	state.fight_route = false
	var table: RefCounted = state.stances
	var reaction: float = float(profile.reaction_ms) * float(p.reaction_scale)
	# The relocation may move the acquisition clock back, so the age is read after it; melee puts it off.
	var melee: bool = routed and (route_firing(observation, state) or not observation.carrying_bag) and _melee_backing(table, observation)
	var relocating: bool = false
	if routed and not melee and state.stance == "set" and float(observation.host_time_ms - state.acquisition_ms) >= reaction:
		relocating = _relocate_step(profile, table, observation, state, command, p, reaction)
	var acquisition_age: float = float(observation.host_time_ms - state.acquisition_ms)
	var aim_time: float = float(profile.aim_time_ms) + float(p.set_ms) * _fitts(table, observation)
	var route_bound: bool = route_firing(observation, state)
	var crouch: bool = str(p.crouch) == "always" or (str(p.crouch) == "long" and observation.visible_enemy_distance >= table.crouch_long_m())
	crouch = crouch and not ((routed and route_bound) or melee or relocating)
	# The crouch, like the turn, waits for the reaction.
	var reacted: bool = acquisition_age >= reaction
	command.crouch_held = crouch and reacted
	state.stance_crouched = crouch and reacted
	var desired: Vector2 = _desired_aim(profile, observation, state)
	if profile.aim_time_ms == 0 or acquisition_age >= reaction:
		Steering.track(profile, command, state.step_ms, desired.x, desired.y)
	# A focused bot on an exact goal's last metres walks straight onto it: that point is off the graph and has no route.
	var onto: bool = routed and route_bound and Focus.onto_exact(observation, state, command)
	if not onto and routed and route_bound and observation.navigation_status == "route" and observation.navigation_goal == state.goal_point:
		command.move = observation.navigation_move.rotated(command.aim_yaw - observation.self_aim_yaw).limit_length(1.0)
		command.walk_held = false
		state.fight_route = true
	if acquisition_age < reaction:
		return Steering.result(state, command, "acquire")
	if relocating:
		return Steering.result(state, command, "aim")
	var movable: bool = routed and not route_bound and not observation.carrying_bag
	var move_p: Dictionary = p
	if melee:
		var snap: Dictionary = table.params("snap")
		if not snap.is_empty():
			move_p = snap
	var strafes: bool = melee or (movable and str(move_p.move) == "strafe")
	var stop_ms: float = float(move_p.stop_for_shot_ms)
	if strafes:
		var route_move: Vector2 = command.move
		var route_walk: bool = command.walk_held
		if melee:
			state.stop_since_ms = -1
			command.move = Vector2.ZERO
		_strafe_move(table, observation, state, command, move_p)
		if melee:
			_back_off(table, observation, command)
			if route_bound and (state.fight_route or onto):
				if command.move == Vector2.ZERO:
					command.move = route_move
					command.walk_held = route_walk
				else:
					state.fight_route = false
		if stop_ms <= 0.0:
			_widen_first_shot(observation, state)
	if acquisition_age < reaction + aim_time:
		return Steering.result(state, command, "aim")
	var tolerance: float = FIRST_SHOT_GATE_RAD if state.first_shot_pending else float(p.fire_tolerance)
	var off_aim: bool = absf(wrapf(desired.x - command.aim_yaw, -PI, PI)) > tolerance or absf(desired.y - command.aim_pitch) > tolerance
	# A strafing bot checks its aim after its stop, so it does not stand waiting for the gun while it could move.
	if off_aim and not strafes:
		return Steering.result(state, command, "aim")
	var waiting: String = ""
	if observation.reloading or (Pair.empty(observation) if observation.dual_wield else observation.ammo_loaded == 0):
		waiting = "weapon_wait"
	elif state.primary_held or state.alternate_held:
		waiting = "release"
	elif state.last_trigger_ms >= 0 and float(observation.host_time_ms - state.last_trigger_ms) < float(profile.shot_interval_ms) * float(p.interval_scale):
		waiting = "shot_wait"
	if not waiting.is_empty():
		state.stop_since_ms = -1
		return Steering.result(state, command, waiting)
	if strafes:
		if stop_ms > 0.0:
			var now: int = observation.host_time_ms
			if state.stop_since_ms < 0 and command.move != Vector2.ZERO:
				state.stop_since_ms = now
			command.move = Vector2.ZERO
			command.walk_held = false
			if state.stop_since_ms >= 0 and float(now - state.stop_since_ms) < stop_ms:
				return Steering.result(state, command, "aim")
		if off_aim:
			return Steering.result(state, command, "aim")
	if observation.dual_wield:
		Pair.press_fire(observation, command)
	else:
		command.primary_held = true
	state.last_trigger_ms = observation.host_time_ms
	state.first_shot_pending = false
	state.stop_since_ms = -1
	if state.stance == "set":
		state.set_shots += 1
	return Steering.result(state, command, "fire")


static func _melee_backing(table: RefCounted, observation: RefCounted) -> bool:
	var reach: float = table.melee_back_m()
	return reach > 0.0 and observation.visible_enemy and observation.visible_enemy_distance < reach


## Adds straight back to the sidestep when `strafe_clear_back` is clear; +y is back, so the result is the diagonal.
static func _back_off(table: RefCounted, observation: RefCounted, command: RefCounted) -> void:
	if observation.strafe_clear_back < table.strafe_min_clear_m():
		return
	command.move = Vector2(command.move.x, 1.0).normalized()
	command.walk_held = false


## One think of the Set shot's relocation; true while it moves (no shot). After its drawn shot count or a hurt since it
## set up, it sidesteps towards a clear side (both clear: away from its last, the first by the count's parity) for a
## draw from `relocate_ms`, then sets up again keeping `relocate_settle_keep` of its settle and paying the set time again.
## RNG: the stance stream only, one draw of the shot count per episode and one of the duration per relocation.
static func _relocate_step(profile: RefCounted, table: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted, p: Dictionary, reaction: float) -> bool:
	var now: int = observation.host_time_ms
	var min_clear: float = table.strafe_min_clear_m()
	if state.relocate_until_ms >= 0:
		if now < state.relocate_until_ms and _clear_toward(observation, state.relocate_side) >= min_clear:
			command.move = Vector2(float(state.relocate_side), 0.0)
			command.walk_held = bool(p.walk)
			return true
		state.relocate_until_ms = -1
		state.relocate_side = 0
		state.set_shots = 0
		state.set_up_ms = now
		state.settle_ms *= float(p.relocate_settle_keep)
		state.acquisition_ms = now - int(reaction) - profile.aim_time_ms
		return false
	var rng: RandomNumberGenerator = state.stance_rng()
	if state.set_relocate_after < 0:
		var shots: Vector2 = p.relocate_after_shots as Vector2
		state.set_relocate_after = rng.randi_range(int(shots.x), int(shots.y))
		state.set_up_ms = now
	var hurt: int = observation.hurt_by_visible_enemy_ms
	var hurt_since: bool = hurt >= 0 and hurt < now - state.set_up_ms
	if state.set_shots < state.set_relocate_after and not hurt_since:
		return false
	if observation.strafe_clear_left < min_clear and observation.strafe_clear_right < min_clear:
		return false
	var left_clear: bool = observation.strafe_clear_left >= min_clear
	var right_clear: bool = observation.strafe_clear_right >= min_clear
	var side: int = 1
	if left_clear and right_clear:
		side = -state.relocate_last_side if state.relocate_last_side != 0 else (-1 if state.set_relocate_after % 2 == 0 else 1)
	elif left_clear:
		side = -1
	state.relocate_last_side = side
	var span: Vector2 = p.relocate_ms as Vector2
	state.relocate_side = side
	state.relocate_until_ms = now + rng.randi_range(int(span.x), int(span.y))
	command.move = Vector2(float(side), 0.0)
	command.walk_held = bool(p.walk)
	return true


## Whether the host should probe the floor round the bot: it strafes, an enemy is inside the back-off distance, or a Set
## shot is about to relocate. Reads the state the last think left.
static func wants_strafe_clearance(observation: RefCounted, state: RefCounted) -> bool:
	if not observation.visible_enemy:
		return false
	var table: RefCounted = state.stances
	if _melee_backing(table, observation):
		return true
	var p: Dictionary = table.params(state.stance)
	if p.is_empty():
		return false
	if str(p.move) == "strafe":
		return true
	if state.stance != "set":
		return false
	if state.relocate_until_ms >= 0 or (state.set_relocate_after >= 0 and state.set_shots >= state.set_relocate_after - 1):
		return true
	var hurt: int = observation.hurt_by_visible_enemy_ms
	return state.set_up_ms >= 0 and hurt >= 0 and hurt < observation.host_time_ms - state.set_up_ms


## The think `try_reload` took over with an enemy in view: once reacted the bot turns to them and moves as it would
## fighting (route, sidestep, melee back-off), but never fires or stops.
static func reload_move(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> void:
	if not observation.visible_enemy:
		return
	var table: RefCounted = state.stances
	var p: Dictionary = table.params(state.stance)
	if p.is_empty():
		return
	var reaction: float = float(profile.reaction_ms) * float(p.reaction_scale)
	if float(observation.host_time_ms - state.acquisition_ms) < reaction:
		return
	var desired: Vector2 = _desired_aim(profile, observation, state)
	Steering.track(profile, command, state.step_ms, desired.x, desired.y)
	var route_bound: bool = route_firing(observation, state)
	if route_bound and observation.navigation_status == "route" and observation.navigation_goal == state.goal_point:
		command.move = observation.navigation_move.rotated(command.aim_yaw - observation.self_aim_yaw).limit_length(1.0)
		command.walk_held = false
		state.fight_route = true
	if observation.carrying_bag and not route_bound:
		return
	var melee: bool = _melee_backing(table, observation)
	if not melee and (route_bound or str(p.move) != "strafe"):
		return
	var move_p: Dictionary = p
	if melee:
		var snap: Dictionary = table.params("snap")
		if not snap.is_empty():
			move_p = snap
	var route_move: Vector2 = command.move
	var route_walk: bool = command.walk_held
	if melee:
		command.move = Vector2.ZERO
	state.stop_since_ms = -1
	_strafe_move(table, observation, state, command, move_p)
	if melee:
		_back_off(table, observation, command)
		if route_bound and state.fight_route:
			if command.move == Vector2.ZERO:
				command.move = route_move
				command.walk_held = route_walk
			else:
				state.fight_route = false


## One think of the sidestep, `(side, 0)` with +x the bot's right: an arc round the enemy it faces, each side for a draw
## from `strafe_arc_ms`, flipping when the arc ends or at once when the side has no clear floor; neither clear, it stands.
## RNG, the stance stream only: one `randf()` for the first side, one `randi_range` per arc started; a think that stands
## draws nothing.
static func _strafe_move(table: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted, p: Dictionary) -> void:
	if state.stop_since_ms >= 0:
		return
	var now: int = observation.host_time_ms
	var min_clear: float = table.strafe_min_clear_m()
	if observation.strafe_clear_left < min_clear and observation.strafe_clear_right < min_clear:
		return
	var rng: RandomNumberGenerator = state.stance_rng()
	var want: int = state.strafe_dir
	var new_arc: bool = false
	if want == 0:
		want = -1 if rng.randf() < 0.5 else 1
		new_arc = true
	elif now >= state.strafe_until_ms:
		want = -want
		new_arc = true
	var side: int = want
	if _clear_toward(observation, want) < min_clear:
		side = -want
		new_arc = true
	if new_arc:
		var arcs: Vector2 = table.strafe_arc_ms()
		state.strafe_until_ms = now + rng.randi_range(int(arcs.x), int(arcs.y))
	state.strafe_dir = side
	command.move = Vector2(float(side), 0.0)
	command.walk_held = bool(p.walk)


static func _clear_toward(observation: RefCounted, side: int) -> float:
	return observation.strafe_clear_left if side < 0 else observation.strafe_clear_right


static func note_retreat(observation: RefCounted, state: RefCounted) -> void:
	if observation.visible_enemy and state.stance != "snap":
		_repick(state.stances, observation, state)


## Snap fire's `_act_stance` whatever the stance, with the move left to the retreat's route. "acquire" (not yet
## reacted) restores the aim, so a profile with no aim time does not turn during the reaction.
static func fire_back(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> String:
	var snap: Dictionary = state.stances.params("snap")
	if snap.is_empty():
		return "acquire"
	var yaw: float = command.aim_yaw
	var pitch: float = command.aim_pitch
	_widen_first_shot(observation, state)
	var reason: String = (_act_stance(profile, observation, state, command, snap, false) as RefCounted).reason
	if reason == "acquire":
		command.aim_yaw = yaw
		command.aim_pitch = pitch
	return reason


## The enemy in view is met afresh after a retreat: a new pick, but with the short reaction and no new first-shot miss
## when it is the same enemy.
static func after_retreat(state: RefCounted) -> void:
	state.was_visible = false
	state.reacquire_id = state.last_seen_enemy_id
	state.reacquire_until_ms = state.last_seen_ms + int(state.stances.reacquire_ms())
	state.reacquire_stance = ""


## Called before the selector records that nobody is in view. A Set shot holds the angle for a draw from `hold_ms`;
## Snap and Skirmish are remembered for `reacquire_ms`. A bot that must not stop never holds.
static func note_lost(observation: RefCounted, state: RefCounted) -> void:
	var lost_stance: String = state.stance
	state.clear_strafe()
	if state.stance == "set" and not _must_not_stop(observation, state):
		var hold_ms: Vector2 = state.stances.params("hold").hold_ms as Vector2
		state.stance = "hold"
		state.stance_since_ms = observation.host_time_ms
		state.hold_until_ms = observation.host_time_ms + state.stance_rng().randi_range(int(hold_ms.x), int(hold_ms.y))
	else:
		state.stance = ""
	state.reacquire_id = state.last_seen_enemy_id
	state.reacquire_until_ms = state.last_seen_ms + int(state.stances.reacquire_ms())
	state.reacquire_stance = lost_stance if lost_stance == "snap" or lost_stance == "skirmish" else ""


## A hold in force, not lapsed, with a place to watch; one that lapsed ends here and the selector falls through to Go.
static func holding(observation: RefCounted, state: RefCounted) -> bool:
	if state.stance != "hold":
		return false
	if observation.host_time_ms <= state.hold_until_ms and state.has_location and not _must_not_stop(observation, state):
		return true
	state.stance = ""
	state.hold_until_ms = -1
	return false
