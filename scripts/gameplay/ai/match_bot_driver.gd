# SPDX-License-Identifier: GPL-2.0-or-later
# Moved out of scripts/gameplay/match/match_session.gd,
# whose notice travels with it:
# Reuses source-derived local-match/BOT orchestration: pinned SG v1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a g_combat.c, g_active.c,
# g_main.c, g_weapon.c and bg_misc.c; existing domain/adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version2 or later, WITHOUT ANY WARRANTY.
## What the bots of a match perceive, when each of them thinks, and the command each hands in on a tick. It holds no
## reference to the match and keeps no clock; the only stream made here is a bot's roam stream.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const Policy = preload("res://scripts/domain/ai/search_bot_policy.gd")
const PolicyState = preload("res://scripts/domain/ai/search_bot_state.gd")
const FightBehaviour = preload("res://scripts/domain/ai/behaviours/fight_behaviour.gd")
const Focus = preload("res://scripts/domain/ai/bag_focus.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const Observation = preload("res://scripts/domain/ai/navigation_observation.gd")
const BotWeaponClass = preload("res://scripts/domain/ai/bot_weapon_class.gd")
const Follower = preload("res://scripts/adapters/navigation/bot_path_follower.gd")
const BotLoadout = preload("res://scripts/gameplay/ai/bot_loadout_driver.gd")
const Selector = preload("res://scripts/domain/match/multi_target_selector.gd")
const Hearing = preload("res://scripts/domain/ai/sound_perception.gd")
const VisibilityProvider = preload("res://scripts/domain/ai/visibility_provider.gd")
const Awareness = preload("res://scripts/domain/ai/awareness_meter.gd")
const ViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const ThinkDeal = preload("res://scripts/domain/ai/think_deal.gd")
const ThinkRate = preload("res://scripts/domain/ai/think_rate.gd")
const ThinkSpace = preload("res://scripts/gameplay/ai/think_space.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const GoalOffer = preload("res://scripts/gameplay/ai/goal_offer.gd")
const RouteStep = preload("res://scripts/gameplay/ai/bot_route_step.gd")
const SightGeometry = preload("res://scripts/domain/ai/sight_geometry.gd")

var sight_cos_half_angle: float = ViewCone.cosine(ViewCone.DEFAULT_DEGREES)
## Nothing else in the policy reacts to damage, so the view cone would leave a bot exploitable from behind.
const PAIN_AWARENESS_MS: int = 2000

const LOS_NEAR_METRES: float = SightGeometry.NEAR_METRES
const LOS_MID_METRES: float = SightGeometry.MID_METRES
const LOS_MID_INTERVAL: int = SightGeometry.MID_INTERVAL
const LOS_FAR_INTERVAL: int = SightGeometry.FAR_INTERVAL
const LOS_VISIBLE: int = 0
const LOS_NEXT_TICK: int = 1
const LOS_LIFE: int = 2

var _strafe_step_m: float = MovementSettingsLoader.profile().step_height
## Past a step height, so a floor exactly a step away still reads as a hit.
const STRAFE_FLOOR_MARGIN_M: float = 0.25
var strafe_probes: int = 0
var _strafe_collision: KinematicCollision3D = KinematicCollision3D.new()
var _body_height_standing: float = MovementSettingsLoader.profile().standing_height
var _body_height_crouched: float = MovementSettingsLoader.profile().crouching_height
## Asked only when it `judges_points`, because the sweep casts its own ray and needs no place filter.
var visibility: VisibilityProvider = VisibilityProvider.new()
var _best_glimpse: Dictionary = {}
var awareness_enabled: bool = true
const THINK_MS_MIN: int = ThinkRate.MIN_MS
const THINK_MS_MAX: int = ThinkRate.MAX_MS
const THINK_MS_STEP: int = ThinkRate.STEP_MS
var _deal: ThinkDeal = ThinkDeal.new()
var _stretch: ThinkRate.Adaptive = ThinkRate.Adaptive.new()
var _rate: ThinkRate.Rate = ThinkRate.select(false, 100, _stretch)
var _think_ms_peak: int = 0
var _restart_counters: Dictionary = {}

## Between thinks a bot replays its last command, turning its aim a step a tick, as BotUpdateInput does.
var bot_think_ms: int:
	get:
		return _rate.interval_ms
	set(value):
		_rate.interval_ms = value
## Off by default, so a suite or a benchmark keeps one think rate whatever the machine does.
var adaptive_thinking: bool:
	get:
		return _rate == _stretch
	set(value):
		_rate = ThinkRate.select(value, _rate.interval_ms, _stretch)
var tick_budget_us: int:
	get:
		return _stretch.budget_us
	set(value):
		_stretch.budget_us = value
var think_settle_ticks: int:
	get:
		return _stretch.settle_ticks
	set(value):
		_stretch.settle_ticks = value
var think_step_ticks: int:
	get:
		return _stretch.step_ticks
	set(value):
		_stretch.step_ticks = value
var _deal_credit: int:
	get:
		return _deal.credit
var _deal_cursor: int:
	get:
		return _deal.cursor
var _deal_due: Dictionary:
	get:
		return _deal.due
var _deal_arriving: Dictionary:
	get:
		return _deal.arriving

var participants: Dictionary
var actors: Dictionary
var brains: Dictionary
var last_commands: Dictionary
var life_generations: Dictionary
var timing: Dictionary
## observer id -> target id -> [visible, next_tick, life_generation].
var _los_cache: Dictionary = {}
var _awareness: Dictionary = {}
var _sight_eye: Dictionary = {}
## victim id -> shooter id -> match elapsed_ms of the most recent hit.
var _recent_attackers: Dictionary
var _recent_noises: Dictionary
var counters: Dictionary = {}
var match_state: RefCounted = null
var _ids: Array[String] = []
var arena: Arena = null

var _eye_origin: Callable
var _team_state_now: Callable
var _match_seed: Callable
var _reflex_goal: Callable
var _destroy_goal: Callable
var _plan_update: Callable
var _clip_size: Callable
var _standing_spread_of: Callable

## Each sweep asks for it afresh, because a mode is installed after the brains are made and may replace it.
var _team_state: TeamState:
	get:
		return _team_state_now.call() as TeamState
var seed: int:
	get:
		return int(_match_seed.call())


func _init(
		participant_table: Dictionary, actor_table: Dictionary, brain_table: Dictionary,
		last_command_table: Dictionary, life_generation_table: Dictionary, timing_table: Dictionary,
		recent_attackers: Dictionary, recent_noises: Dictionary,
		eye_origin: Callable, team_state_now: Callable, match_seed: Callable,
		reflex_goal: Callable, destroy_goal: Callable, plan_update: Callable,
		clip_size: Callable, standing_spread_of: Callable) -> void:
	participants = participant_table
	actors = actor_table
	brains = brain_table
	last_commands = last_command_table
	life_generations = life_generation_table
	timing = timing_table
	_recent_attackers = recent_attackers
	_recent_noises = recent_noises
	_eye_origin = eye_origin
	_team_state_now = team_state_now
	_match_seed = match_seed
	_reflex_goal = reflex_goal
	_destroy_goal = destroy_goal
	_plan_update = plan_update
	_clip_size = clip_size
	_standing_spread_of = standing_spread_of


func bind_match(match: RefCounted, roster_ids: Array[String], arena_definition: Arena) -> void:
	match_state = match
	_ids = roster_ids
	arena = arena_definition


func create_brain(id: String, rng_seed: int, profile: RefCounted, stance_table: RefCounted, loadout_enabled: bool) -> void:
	var policy := Policy.new()
	policy.profile = profile
	var memory := PolicyState.new()
	memory.reset(id, rng_seed)
	# `memory.reset` leaves this table alone. This is the only place a policy state is made, and `reset_brain` reuses it.
	memory.stances = stance_table
	var follower := Follower.new()
	follower.navigation = arena.navigation
	follower.configured = true
	var loadout_driver := BotLoadout.new(id, rng_seed)
	loadout_driver.enabled = loadout_enabled
	var brain := BotBrain.new()
	brain.policy = policy
	brain.memory = memory
	brain.follower = follower
	brain.selector = Selector.new(id)
	brain.loadout = loadout_driver
	brains[id] = brain


## A stretched think still replays per tick: a bot keeps turning, steering and shooting, and decides less often.
func adapt_think_rate(spent_us: int) -> void:
	if not adaptive_thinking or bot_think_ms <= 0:
		return
	_note_restart()
	_rate.adapt(spent_us)
	timing["bot_think_ms"] = bot_think_ms
	timing["tick_cost_us"] = int(_stretch.cost_us)
	FrameProfiler.gauge(&"bot think ms", float(bot_think_ms))
	_think_ms_peak = maxi(_think_ms_peak, bot_think_ms)
	FrameProfiler.gauge(&"bot think ms peak", float(_think_ms_peak))


## A new `counters` dictionary means a restart. The deal starts again, so two runs of one seed deal alike.
func _note_restart() -> void:
	if is_same(counters, _restart_counters):
		return
	_restart_counters = counters
	_deal.restart()
	_stretch.restart()


func _in_ring(id: String) -> bool:
	return brains.has(id) and bool(match_state.alive.get(id, false))


func begin_tick(elapsed: int) -> void:
	_note_restart()
	dealt_thinks = 0
	_deal.begin_tick(elapsed, bot_think_ms if match_state != null else 0, _ids, _in_ring)


func bot_thinks_now(id: String) -> bool:
	var brain: BotBrain = brains[id]
	return bot_think_ms <= 0 or brain.held == null or _deal.is_due(id)


## Decisions whose movement follows the route; a bot that can see an enemy shoots rather than steering at them.
const ROUTE_REASONS: Array[String] = ["investigate", "roam", "goal", "evade", "retreat", "retreat_fire", "destroy", "focus_ignore", "ladder"]
const REPLAY_GATE_RAD: float = BotBrain.REPLAY_GATE_RAD


## Outside THINK_IN_TICK a bot that holds a decision replays it this tick, and its think is made before the next.
func bot_command(id: String, elapsed: int, thinks: bool = true) -> RefCounted:
	if not thinks:
		return replay_command(id, elapsed)
	var brain: BotBrain = brains[id]
	brain.since_think_ms += elapsed
	dealt_thinks += 1
	if think_mode != THINK_IN_TICK and brain.held != null:
		_owed.append([id, elapsed, int(life_generations.get(id, 0)), counters])
		think_stats.owed += 1
		return _held_bot_command(id, brain, elapsed)
	_think(id, brain, elapsed)
	return _held_bot_command(id, brain, elapsed)


func _think(id: String, brain: BotBrain, elapsed: int) -> void:
	var observation: RefCounted = _observation(id, brain.since_think_ms)
	brain.last_observation = observation
	# Read before deciding: `_act_stance` clears it on the very decision that fires the shot.
	var first_shot_pending: bool = bool(brain.memory.first_shot_pending)
	FrameProfiler.begin(&"bots/policy")
	var decision: RefCounted = brain.policy.decide(observation, brain.memory)
	FrameProfiler.end(&"bots/policy")
	brain.reason = decision.reason
	brain.gate_rad = _trigger_gate_rad(brain, observation, str(decision.reason), first_shot_pending)
	brain.since_think_ms = 0
	var now: int = match_state.elapsed_ms
	var interval: int = maxi(bot_think_ms, elapsed)
	brain.next_think_ms = now + _deal.wait_ms(id, elapsed, interval, _ids, _in_ring)
	brain.held = decision.command
	brain.replay = decision.command.duplicate_command()
	# Steer every tick, because an old heading carried past a corner of the 1 m waypoint grid drifts into the wall.
	brain.steers = (decision.reason in ROUTE_REASONS or bool(brain.memory.fight_route)) and observation.navigation_status == "route"
	brain.thought = true


func replay_command(id: String, elapsed: int) -> RefCounted:
	var brain: BotBrain = brains[id]
	brain.since_think_ms += elapsed
	return _held_bot_command(id, brain, elapsed)


## Outside THINK_IN_TICK a decision reaches its bot one tick after its deal.
const THINK_IN_TICK: int = 0
const THINK_NEXT_TICK_INLINE: int = 1
const THINK_NEXT_TICK_WORKER: int = 2
var think_mode: int = THINK_IN_TICK
var dealt_thinks: int = 0
var think_stats: Dictionary = {"owed": 0, "thinks": 0, "dropped": 0, "control_dropped": 0}
## A test's negative control, never set in the game.
var drop_every: int = 0
var _owed: Array = []
var _worker_thinks: int = 0
## Never read from the node during a batch: the main thread may turn a body meanwhile, and a global transform is
## a cache a worker read would rebuild while the main thread writes it.
var _poses: Dictionary = {}
var _aims: Dictionary = {}
var _reading_snapshot: bool = false


func snapshot_poses() -> void:
	for id: String in _ids:
		var actor: CharacterBody3D = actors.get(id) as CharacterBody3D
		if actor != null:
			_poses[id] = actor.global_transform
			_aims[id] = actor.get_aim()


## Falls back to the node only for an actor the snapshot has not met, which only the main thread can meet.
func position_of(id: String) -> Vector3:
	if _reading_snapshot and think_mode != THINK_IN_TICK and _poses.has(id):
		return (_poses[id] as Transform3D).origin
	var actor: Node3D = actors.get(id) as Node3D
	return actor.global_position if actor != null else Vector3.ZERO


func aim_of(id: String) -> Vector2:
	if _reading_snapshot and think_mode != THINK_IN_TICK and _aims.has(id):
		return _aims[id] as Vector2
	var actor: CharacterBody3D = actors.get(id) as CharacterBody3D
	return actor.get_aim() if actor != null else Vector2.ZERO


func has_owed() -> bool:
	return not _owed.is_empty()


func take_owed() -> Array:
	var owed: Array = _owed
	_owed = []
	return owed


func forget_owed() -> void:
	_owed = []
	_poses.clear()
	_aims.clear()
	for id: String in brains:
		(brains[id] as BotBrain).fresh = false


## True once after an owed think lands, so the next turn is numbered as a think's, not taken by the replay path.
func take_fresh(id: String) -> bool:
	var brain: BotBrain = brains.get(id) as BotBrain
	if brain == null or not brain.fresh:
		return false
	brain.fresh = false
	return true


## A think whose bot died, came back, was reset or whose match restarted since its deal is dropped.
func run_owed(owed: Array, on_worker: bool) -> int:
	var made: int = 0
	_reading_snapshot = true
	for entry: Array in owed:
		var id: String = entry[0]
		var brain: BotBrain = brains.get(id) as BotBrain
		if not is_same(entry[3], counters) or brain == null or brain.held == null \
				or not bool(match_state.alive.get(id, false)) or int(life_generations.get(id, 0)) != int(entry[2]):
			think_stats.dropped += 1
			continue
		if on_worker and drop_every > 0:
			_worker_thinks += 1
			if _worker_thinks % drop_every == 0:
				think_stats.control_dropped += 1
				continue
		_think(id, brain, int(entry[1]))
		brain.fresh = true
		think_stats.thinks += 1
		made += 1
	_reading_snapshot = false
	return made


## A stance fire is held to the tolerance the policy fired under. A first shot aims at a deliberate
## miss ring drawn only as wide as its gate. A looser replay gate would let the bullet clip the body.
func _trigger_gate_rad(brain: BotBrain, observation: RefCounted, reason: String, first_shot_pending: bool) -> float:
	var memory: RefCounted = brain.memory
	if (reason != "fire" and reason != "retreat_fire") or not FightBehaviour.stance_mode(memory):
		return REPLAY_GATE_RAD
	if first_shot_pending or (brain.policy.profile.first_shot_miss and memory.acquisition_ms == observation.host_time_ms):
		return FightBehaviour.FIRST_SHOT_GATE_RAD
	var record: Variant = memory.stances.stances.get(memory.stance)
	if record is Dictionary:
		return float((record as Dictionary).get("fire_tolerance", REPLAY_GATE_RAD))
	return REPLAY_GATE_RAD


## Buttons are held until the next think; the aim is reached a step at a time, arriving as that think comes due.
func _held_bot_command(id: String, brain: BotBrain, elapsed: int) -> RefCounted:
	var held: RefCounted = brain.held
	var command: RefCounted = brain.replay
	command.primary_held = held.primary_held
	command.alternate_held = held.alternate_held
	var actor: CharacterBody3D = actors[id]
	var aim: Vector2 = actor.get_aim()
	var now_ms: int = match_state.elapsed_ms
	var steps: float = maxf(1.0, ceilf(float(brain.next_think_ms - now_ms) / float(maxi(1, elapsed))))
	if _deal.is_arriving(id):
		steps = 1.0
	if bot_think_ms > 0 and aim.is_finite():
		# Copied to locals because a float property keeps a double as it was assigned, and the command carries these.
		var held_yaw: float = held.aim_yaw
		var held_pitch: float = held.aim_pitch
		var yaw: float = aim.x + wrapf(held_yaw - aim.x, -PI, PI) / steps
		var pitch: float = clampf(aim.y + (held_pitch - aim.y) / steps, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH)
		command.aim_yaw = yaw
		command.aim_pitch = pitch
		if brain.steers:
			var placed: Transform3D = actor.global_transform
			var steering: Vector3 = brain.follower.steer(placed.origin, now_ms)
			command.move = Vector2(steering.dot(placed.basis.x), steering.dot(placed.basis.z)).rotated(yaw - aim.x).limit_length(1.0)
			if brain.reason == "ladder" and brain.follower.ladder_turning(placed.origin, yaw):
				command.move = Vector2.ZERO
		else:
			command.move = held.move.rotated(yaw - held_yaw).clampf(-1.0, 1.0)
		# BotCheckAttack fires on the current view angles, not the ideal ones.
		var gate: float = brain.gate_rad
		if absf(wrapf(held_yaw - yaw, -PI, PI)) > gate or absf(held_pitch - pitch) > gate:
			command.primary_held = false
			command.alternate_held = false
	return command


func _observation(id: String, elapsed: int) -> RefCounted:
	var actor: CharacterBody3D = actors[id]
	var state: RefCounted = participants[id]
	var observation := Observation.new()
	var aim: Vector2 = actor.get_aim()
	observation.actor_id = id
	observation.host_tick = counters.ticks
	observation.host_time_ms = match_state.elapsed_ms
	observation.delta_ms = elapsed
	observation.self_position = actor.global_position
	FrameProfiler.begin(&"bots/hearing")
	var noise: Dictionary = loudest_audible_noise(id)
	FrameProfiler.end(&"bots/hearing")
	observation.self_alive = match_state.alive[id]
	observation.self_aim_yaw = aim.x
	observation.self_aim_pitch = aim.y
	observation.ammo_loaded = state.weapon.loaded
	observation.ammo_reserve = state.weapon.reserve
	observation.reloading = state.weapon.reloading
	var pair: RefCounted = state.loadout.selected_state() if state.loadout != null else null
	observation.dual_wield = pair is DualPistolState
	if observation.dual_wield:
		# What the source bot reads as ammo[weapon2] and weaponTime.
		observation.alternate_loaded = int(pair.right_state.loaded)
		observation.primary_ready = pair.fire_block_reason(DualPistolState.HAND_LEFT).is_empty()
		observation.ammo_capacity = _clip_size.call(pair.left_id)
	elif state.loadout != null:
		observation.ammo_capacity = _clip_size.call(str(state.loadout.selected_weapon))
	if state.loadout != null:
		var selected_weapon: String = str(state.loadout.selected_weapon)
		observation.weapon_class = BotWeaponClass.of(selected_weapon)
		observation.weapon_spread = _standing_spread_of.call(id, selected_weapon)
	var brain: BotBrain = brains[id]
	FrameProfiler.begin(&"bots/sight")
	var perceivable: Array[Dictionary] = visible_opponents(id)
	FrameProfiler.end(&"bots/sight")
	FrameProfiler.begin(&"bots/awareness")
	var noticed: Array[Dictionary] = _advance_awareness(id, actor, aim, perceivable, elapsed)
	FrameProfiler.end(&"bots/awareness")
	if not _best_glimpse.is_empty():
		observation.contact = true
		observation.contact_kind = "glimpse"
		observation.contact_position = _best_glimpse.position
		observation.contact_strength = float(_best_glimpse.strength)
		observation.contact_observed_tick = observation.host_tick
		counters.glimpse_contacts += 1
	elif not noise.is_empty():
		observation.contact = true
		observation.contact_kind = "noise"
		observation.contact_position = noise.position
		observation.contact_strength = float(noise.loudness)
		observation.contact_observed_tick = observation.host_tick
	FrameProfiler.begin(&"bots/navigation")
	FrameProfiler.begin(&"nav/select")
	var choice: Dictionary = brain.selector.select(noticed, brain.memory)
	FrameProfiler.end(&"nav/select")
	if choice.changed:
		brain.follower.reset()
		counters.target_switches += 1
	if choice.visible:
		FrameProfiler.begin(&"nav/enemy_inputs")
		var packet: Dictionary = choice.packet
		observation.visible_enemy = true
		observation.visible_enemy_id = packet.id
		observation.visible_enemy_position = packet.position
		observation.visible_enemy_distance = packet.distance
		observation.visible_enemy_aim_yaw = packet.aim_yaw
		observation.visible_enemy_aim_pitch = packet.aim_pitch
		observation.visible_enemy_observed_tick = counters.ticks
		_fill_enemy_inputs(observation, id, actor, str(packet.id))
		counters.engagements[id + ">" + packet.id] = true
		FrameProfiler.end(&"nav/enemy_inputs")
	var roaming: bool = not choice.visible and not brain.memory.has_location and brain.memory.roaming
	# The bag focus is a port invention. A focused bot's route leads to its goal, not to a remembered enemy.
	var focused: bool = Focus.focused(brain.memory)
	var following_goal: bool = not choice.visible and (not brain.memory.has_location or focused) and brain.memory.goal_active
	var route_fire: bool = choice.visible and (FightBehaviour.route_firing(observation, brain.memory) or focused)
	FrameProfiler.begin(&"nav/goal_calls")
	var reflex: Dictionary = _reflex_goal.call(id, actor, observation, brain)
	var destroy_goal: Dictionary = _destroy_goal.call(id, actor, observation, brain, reflex.is_empty())
	if reflex.is_empty():
		reflex = destroy_goal
	FrameProfiler.end(&"nav/goal_calls")
	if not reflex.is_empty() or (choice.valid and (choice.visible or brain.memory.has_location)) or roaming or following_goal:
		FrameProfiler.count(&"nav route thinks")
		var goal: Vector3 = reflex.goal if not reflex.is_empty() else (brain.memory.goal_point if route_fire or (focused and following_goal) else (observation.visible_enemy_position if choice.visible else (brain.memory.last_seen_position if brain.memory.has_location else (brain.memory.goal_point if following_goal else brain.memory.roam_goal))))
		var seen_tick: int = counters.ticks if choice.visible or roaming or following_goal or not reflex.is_empty() else brain.memory.last_seen_tick
		# A door that closed and reopened gives no enemy knowledge and must not leave a route stuck.
		var doors: bool = arena.navigation.has_method("segment_clear")
		var from_body: bool = arena.navigation.has_method(&"segment_clear_from_body")
		if doors and brain.follower.active and match_state.elapsed_ms >= brain.follower.next_query_ms:
			var stale: bool = RouteStep.status_stale(brain.follower)
			if brain.follower.waypoint < brain.follower.path.size():
				var stale_asked: bool = not stale
				FrameProfiler.begin(&"nav/stale_check")
				stale = stale or not RouteStep.leg_clear(arena.navigation, actor.global_position, brain.follower.path[brain.follower.waypoint], from_body)
				FrameProfiler.end(&"nav/stale_check")
				if FrameProfiler.enabled and stale_asked:
					brain.follower.note_stale_check(stale, goal)
			if stale:
				brain.follower.needs_query = true
		FrameProfiler.begin(&"nav/unreachable")
		var previous_request: int = brain.follower.request_id
		# Reset only on the failed-to-usable transition, because a reset per blocked poll would disable the watchdog.
		if doors and RouteStep.requery_unreachable(brain.follower, goal, actor.global_position, match_state.elapsed_ms, seen_tick, counters.ticks):
			var recovery: Vector3 = RouteStep.recovery_motion(brain.follower, arena.navigation, actor.global_position, previous_request, from_body)
			if recovery.is_finite() and not ThinkSpace.blocked(actor, recovery, &"driver/recovery"):
				brain.follower.last_progress_ms = match_state.elapsed_ms
				brain.follower.status = "route"
		FrameProfiler.end(&"nav/unreachable")
		if FrameProfiler.enabled and brain.follower.bodies_wanted(match_state.elapsed_ms):
			FrameProfiler.count(&"nav bodies wanted")
		FrameProfiler.begin(&"nav/bodies")
		var bodies: Array[Vector3] = []
		for other_id: String in _ids:
			var other_actor: CharacterBody3D = actors.get(other_id) as CharacterBody3D
			if other_id != id and other_actor != null and bool(match_state.alive.get(other_id, false)):
				var other_position: Vector3 = position_of(other_id)
				if Vector2(other_position.x - actor.global_position.x, other_position.z - actor.global_position.z).length() <= Follower.BODY_SENSE_M:
					bodies.append(other_position)
		brain.follower.set_nearby_bodies(bodies)
		FrameProfiler.end(&"nav/bodies")
		FrameProfiler.count(&"nav bodies near", bodies.size())
		FrameProfiler.begin(&"nav/follow")
		var route: Dictionary = brain.follower.follow(actor.global_position, goal, match_state.elapsed_ms, seen_tick, counters.ticks)
		FrameProfiler.end(&"nav/follow")
		# A safe prefix ends at an obstacle rather than at the goal, so never start the policy's search timer here.
		if route.get("status", "none") == "arrived" and brain.follower.query_reason == "approach_dynamic_obstacle":
			route.status = "route"
			# A bot parked at the stub of a closed door faces the blocked link, so its eye trace can open the door.
			var face_point: Vector3 = brain.follower.approach_face_point()
			if face_point.is_finite():
				observation.navigation_face = true
				observation.navigation_face_point = face_point
		if brain.follower.request_id != previous_request:
			counters.navigation_queries += 1
		if route.status == "route":
			counters.navigation_route_ticks += 1
			if not choice.visible:
				counters.memory_route_ticks += 1
		if route.status != "none":
			RouteStep.fill_route(observation, route, actor.global_basis, brain.follower)
	else:
		brain.follower.reset()
		FrameProfiler.count(&"nav idle thinks")
	FrameProfiler.begin(&"nav/plans")
	_plan_update.call(id, observation, brain, choice.visible)
	FrameProfiler.end(&"nav/plans")
	FrameProfiler.begin(&"nav/roam")
	_offer_goal(observation, brain)
	_offer_roam_point(observation, brain, choice.visible)
	FrameProfiler.end(&"nav/roam")
	FrameProfiler.end(&"bots/navigation")
	return observation


## Makes no physics query, because this tick's sweep built the aim angles from the same point and eye.
func _fill_enemy_inputs(observation: RefCounted, id: String, actor: CharacterBody3D, enemy_id: String) -> void:
	var enemy: CharacterBody3D = actors.get(enemy_id) as CharacterBody3D
	if enemy == null:
		return
	observation.visible_enemy_velocity = enemy.velocity
	observation.visible_enemy_height = _body_height_of(enemy)
	observation.visible_enemy_aim_point = _aim_point_of(enemy_id, enemy)
	observation.self_eye_position = _sight_eye.get(id, Vector3.ZERO)
	var yaw: float = aim_of(enemy_id).x
	var enemy_position: Vector3 = position_of(enemy_id)
	observation.visible_enemy_facing = SightGeometry.enemy_faces(yaw, enemy_position, actor.global_position)
	var attackers: Variant = _recent_attackers.get(id)
	if attackers != null:
		var since: Variant = (attackers as Dictionary).get(enemy_id)
		if since != null:
			observation.hurt_by_visible_enemy_ms = maxi(0, match_state.elapsed_ms - int(since))
	_fill_strafe_clearance(observation, id, actor, enemy_position)


## Metres each side of the line to the enemy, as `move.x` -1 and +1; back only inside `melee_back_m`.
func _fill_strafe_clearance(observation: RefCounted, id: String, actor: CharacterBody3D, enemy_position: Vector3) -> void:
	var memory: RefCounted = brains[id].memory
	var table: RefCounted = memory.stances
	if table == null or not FightBehaviour.wants_strafe_clearance(observation, memory):
		return
	var line := Vector3(enemy_position.x - actor.global_position.x, 0.0, enemy_position.z - actor.global_position.z)
	if line.length_squared() < 0.0001:
		return
	FrameProfiler.begin(&"bots/strafe_probe")
	strafe_probes += 1
	line = line.normalized()
	var right := Vector3(-line.z, 0.0, line.x)
	var probe_m: float = table.strafe_probe_m()
	observation.strafe_clear_left = _clear_floor_toward(actor, -right, probe_m)
	observation.strafe_clear_right = _clear_floor_toward(actor, right, probe_m)
	if table.melee_back_m() > 0.0 and observation.visible_enemy_distance < table.melee_back_m():
		observation.strafe_clear_back = _clear_floor_toward(actor, -line, probe_m)
	FrameProfiler.end(&"bots/strafe_probe")


## How far its own body sweeps, or 0 with no floor within a step height at the end; blind to slope and gaps.
func _clear_floor_toward(actor: CharacterBody3D, direction: Vector3, probe_m: float) -> float:
	var reach: float = probe_m
	var met: float = ThinkSpace.travel(actor, direction * probe_m, _strafe_collision, &"driver/strafe_move")
	if met >= 0.0:
		reach = met
	var feet: Vector3 = actor.global_position + direction * reach
	var span: float = _strafe_step_m + STRAFE_FLOOR_MARGIN_M
	var ray := PhysicsRayQueryParameters3D.create(feet + Vector3.UP * span, feet + Vector3.DOWN * span, actor.collision_mask, ThinkSpace.excluded([actor.get_rid()]))
	var floor_hit: Dictionary = ThinkSpace.of(actor, &"driver/strafe_floor").intersect_ray(ray)
	if floor_hit.is_empty():
		return 0.0
	if absf((floor_hit.position as Vector3).y - actor.global_position.y) > _strafe_step_m:
		return 0.0
	return reach


## A goal is map, mode or delayed team knowledge, never read from another actor.
func _offer_goal(observation: RefCounted, brain: BotBrain) -> void:
	if not observation.self_alive or brain.goal_offer == null:
		return
	var offer: GoalOffer = brain.goal_offer
	if offer.finished_by(brain.memory):
		brain.goal_offer = null
		return
	observation.offered_goal = offer.point
	observation.offered_goal_kind = offer.kind
	observation.offered_goal_hold = offer.hold
	observation.offered_goal_yaw = offer.yaw if offer.hold else NAN
	observation.offered_goal_focus = offer.focus


## With `hold` the bot stays there watching until withdrawn; otherwise it looks round once and finishes.
func offer_bot_goal(id: String, point: Vector3, kind: String, hold: bool = false, focus: bool = false) -> bool:
	if not brains.has(id) or kind not in Observation.OFFERED_GOAL_KINDS or not point.is_finite():
		return false
	(brains[id] as BotBrain).goal_offer = GoalOffer.new(point, kind, hold, focus)
	return true


## In the yaw of `self_aim_yaw`; NAN takes the facing back. A new or withdrawn offer clears it.
func set_bot_goal_yaw(id: String, yaw: float) -> bool:
	if not brains.has(id):
		return false
	var offer: GoalOffer = (brains[id] as BotBrain).goal_offer
	if offer == null or not offer.hold:
		return false
	if not is_nan(yaw) and not is_finite(yaw):
		return false
	offer.yaw = yaw
	return true


func withdraw_bot_goal(id: String) -> void:
	if brains.has(id):
		(brains[id] as BotBrain).goal_offer = null


func holds_goal(id: String, kind: String, point: Vector3) -> bool:
	var standing: GoalOffer = (brains[id] as BotBrain).goal_offer if brains.has(id) else null
	return standing != null and standing.is_offer(kind, point)


func holds_goal_of_kind(id: String, kind: String) -> bool:
	var brain: BotBrain = brains.get(id) as BotBrain
	return brain != null and brain.goal_offer != null and brain.goal_offer.kind == kind


## Only when it is the caller's own, so a replaced plan never takes back its successor's offer.
func withdraw_bot_goal_if(id: String, kind: String, point: Vector3) -> bool:
	if not holds_goal(id, kind, point):
		return false
	withdraw_bot_goal(id)
	return true


func withdraw_bot_goal_of_kind(id: String, kind: String) -> bool:
	if not holds_goal_of_kind(id, kind):
		return false
	withdraw_bot_goal(id)
	return true


func bot_goal_status(id: String) -> Dictionary:
	if not brains.has(id):
		return {}
	var memory: RefCounted = brains[id].memory
	return {"active": memory.goal_active, "point": memory.goal_point, "kind": memory.goal_kind, "hold": memory.goal_hold, "outcome": memory.goal_outcome, "done_ms": memory.goal_done_ms, "arrived_ms": memory.goal_arrived_ms}


## Its own generator keeps the policy's seeded aim error untouched.
func _offer_roam_point(observation: RefCounted, brain: BotBrain, visible: bool) -> void:
	if visible or not observation.self_alive or not observation.offered_goal_kind.is_empty() or brain.explore_pending or not brain.memory.wants_roam_point(observation.host_time_ms) or arena.navigation == null or not arena.navigation.has_method("roam_point"):
		return
	if brain.roam_random == null:
		var generator := RandomNumberGenerator.new()
		generator.seed = hash(str(observation.actor_id) + ":roam") + seed
		brain.roam_random = generator
	FrameProfiler.begin(&"nav/roam_point")
	var point: Vector3 = arena.navigation.roam_point(observation.self_position, brain.roam_random)
	FrameProfiler.end(&"nav/roam_point")
	if point.is_finite():
		observation.roam_available = true
		observation.roam_point = point

## Sight range is unlimited; a distant pair is re-tested less often, inside the profiles' reaction delay.
func visible_opponents(id: String) -> Array[Dictionary]:
	var visible: Array[Dictionary] = []
	var actor: CharacterBody3D = actors[id]
	var origin: Vector3 = _eye_origin.call(actor, actor.get_aim())
	_sight_eye[id] = origin
	var tick: int = int(counters.ticks)
	var cache: Dictionary = _los_cache.get(id, {})
	var aim: Vector2 = actor.get_aim()
	var facing: Vector3 = SightGeometry.facing(aim.x)
	# The null test is `BotSameTeam`'s `if (gametype >= GT_TEAM)` (`ai_dmq3.c:3003`), answered once per sweep.
	var teams: TeamState = _team_state
	var own_index: int = _ids.find(id) if teams != null else -1
	for other_index: int in _ids.size():
		var other: String = _ids[other_index]
		if other == id or not match_state.alive[other]:
			continue
		# `BotFindEnemy` skips a teammate (`ai_dmq3.c:3386`) before its visibility test (`:3393`).
		if teams != null and teams.same_session_team(own_index, other_index):
			continue
		var target: CharacterBody3D = actors[other]
		var target_position: Vector3 = position_of(other)
		var point: Vector3 = SightGeometry.sight_point(target_position)
		var direction: Vector3 = point - origin
		# Someone who just shot this actor stays tracked, so a shot in the back is answered.
		if not SightGeometry.within_cone(facing, direction, sight_cos_half_angle) and not _recently_hurt_by(id, other):
			continue
		# This only rules a pair out, because the original's bots use no visibility set for sight (`ai_dmq3.c:3158`).
		if visibility.judges_points and not visibility.may_see(origin, point):
			counters.los_rejected_by_geometry += 1
			continue
		var entry: Variant = cache.get(other)
		var seen: bool
		if entry == null or tick >= int((entry as Array)[LOS_NEXT_TICK]) or int((entry as Array)[LOS_LIFE]) != int(life_generations[other]):
			var ray := PhysicsRayQueryParameters3D.create(origin, point, 7, ThinkSpace.excluded([actor.get_rid()]))
			counters.los_queries += 1
			seen = ThinkSpace.of(actor, &"driver/sight").intersect_ray(ray).get("collider") == target
			var interval: int = _los_interval(direction.length())
			cache[other] = [seen, SightGeometry.next_los_tick(tick, interval, id + other, entry == null), int(life_generations[other])]
		else:
			seen = bool((entry as Array)[LOS_VISIBLE])
			counters.los_reused += 1
		if not seen:
			continue
		counters.visible_observations += 1
		# The target is seen at the 0.88 m point but aimed at a fraction of their current height.
		var aim_direction: Vector3 = _aim_point_of(other, target) - origin
		visible.append({"id": other, "life": life_generations[other], "position": target_position, "distance": direction.length(), "aim_yaw": atan2(-aim_direction.x, -aim_direction.z), "aim_pitch": clampf(atan2(aim_direction.y, Vector2(aim_direction.x, aim_direction.z).length()), -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH)})
	_los_cache[id] = cache
	return visible


func _body_height_of(target: CharacterBody3D) -> float:
	return _body_height_crouched if bool(target.call("is_crouched")) else _body_height_standing


## The sight ray still goes to the 0.88 m point, so which targets are seen does not change.
func _aim_point_of(target_id: String, target: CharacterBody3D) -> Vector3:
	return position_of(target_id) + Vector3.UP * (Observation.AIM_HEIGHT_FRACTION * _body_height_of(target))


func _within_sight_cone(facing: Vector3, direction: Vector3) -> bool:
	return SightGeometry.within_cone(facing, direction, sight_cos_half_angle)


func _recently_hurt_by(victim_id: String, shooter_id: String) -> bool:
	var attackers: Variant = _recent_attackers.get(victim_id)
	if attackers == null:
		return false
	var since: Variant = (attackers as Dictionary).get(shooter_id)
	if since == null:
		return false
	return match_state.elapsed_ms - int(since) <= PAIN_AWARENESS_MS


## A bot does not hear its teammates, because the original has no bot hearing (`ai_dmq3.c:5876-5896`), and its
## one sound cue (`:3388`) comes after the teammate skip (`:3386`).
func loudest_audible_noise(listener_id: String) -> Dictionary:
	if not actors.has(listener_id):
		return {}
	var origin: Vector3 = (actors[listener_id] as Node3D).global_position
	var best: Dictionary = {}
	var best_perceived: float = 0.0
	var teams: TeamState = _team_state
	var own_index: int = _ids.find(listener_id) if teams != null else -1
	for source_id: String in _recent_noises:
		if source_id == listener_id:
			continue
		# An explosion is keyed "explosion:%d": index -1 is TEAM_NONE, audible to everybody.
		if teams != null and teams.same_session_team(own_index, _ids.find(source_id)):
			continue
		var noise: Dictionary = _recent_noises[source_id]
		if not Hearing.is_current(int(noise.time_ms), match_state.elapsed_ms):
			continue
		var perceived: float = Hearing.perceived_loudness(float(noise.loudness), origin.distance_to(noise.position as Vector3))
		if perceived < Hearing.HEARING_THRESHOLD or perceived <= best_perceived:
			continue
		best_perceived = perceived
		best = {"position": noise.position, "loudness": perceived, "source_id": source_id, "time_ms": noise.time_ms}
	if not best.is_empty():
		counters.noises_heard += 1
	return best


## The strongest suspicious pair is kept as a glimpse contact, so the bot looks at it and notices it sooner.
func _advance_awareness(id: String, actor: CharacterBody3D, aim: Vector2, perceivable: Array[Dictionary], elapsed: int) -> Array[Dictionary]:
	var noticed: Array[Dictionary] = []
	if elapsed <= 0 or not awareness_enabled:
		_best_glimpse = {}
		return perceivable
	var rows: Dictionary = _awareness.get(id, {})
	var delta_seconds: float = float(elapsed) / 1000.0
	var facing: Vector3 = SightGeometry.facing(aim.x)
	var origin: Vector3 = SightGeometry.sight_point(actor.global_position)
	# Only pairs that can gain or still have something to lose are walked, not the whole roster.
	_best_glimpse = {}
	var best_strength: float = 0.0
	var touched: Dictionary = {}
	for entry: Dictionary in perceivable:
		var other: String = str(entry.id)
		if not match_state.alive.get(other, false):
			continue
		touched[other] = true
		var current: float = float(rows.get(other, 0.0))
		if _recently_hurt_by(id, other):
			# A shot is noticed at once, not gradually.
			current = Awareness.ALERTED
		else:
			var cosine: float = SightGeometry.off_axis_cosine(facing, SightGeometry.sight_point(entry.position as Vector3) - origin)
			current = Awareness.advance(current, Awareness.gain_per_second(
				float(entry.distance), cosine, sight_cos_half_angle,
				_target_is_moving(other), _target_is_walking(other), _target_is_crouched(other)), true, delta_seconds)
		rows[other] = current
		if current >= Awareness.ALERTED:
			noticed.append(entry)
		elif current >= Awareness.SUSPICIOUS and current > best_strength:
			best_strength = current
			_best_glimpse = {"position": entry.position, "strength": current}
	for other: String in rows.keys():
		if touched.has(other):
			continue
		if not match_state.alive.get(other, false):
			rows.erase(other)
			continue
		var decayed: float = Awareness.advance(float(rows[other]), 0.0, false, delta_seconds)
		if decayed <= 0.0:
			rows.erase(other)
		else:
			rows[other] = decayed
	_awareness[id] = rows
	return noticed


func _target_is_moving(id: String) -> bool:
	var actor: CharacterBody3D = actors[id]
	return Vector2(actor.velocity.x, actor.velocity.z).length() > 0.2


func _target_is_walking(id: String) -> bool:
	var command: Variant = last_commands.get(id)
	return command != null and bool(command.walk_held)


func _target_is_crouched(id: String) -> bool:
	var command: Variant = last_commands.get(id)
	return command != null and bool(command.crouch_held)


func _los_interval(distance: float) -> int:
	return SightGeometry.los_interval(distance)


func forget_sightings() -> void:
	_los_cache.clear()
	_awareness.clear()


func reset_brain(id: String) -> void:
	if brains.has(id):
		var brain: BotBrain = brains[id]
		brain.memory.reset(id, participants[id].rng_seed)
		brain.follower.reset()
		brain.selector.reset(brain.memory)
		brain.loadout.reset()
		brain.last_observation = null
		brain.held = null
		brain.replay = null
		brain.since_think_ms = 0
		brain.was_reset = true
