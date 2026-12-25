extends RefCounted
## After guards and perception, try Evade, Retreat, Fight, Go, an offered goal and Roam
## in order. Only Evade can interrupt a committed Destroy throw.
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Decision = preload("res://scripts/domain/ai/bot_decision.gd")
const Focus = preload("res://scripts/domain/ai/bag_focus.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
const Destroy = preload("res://scripts/domain/ai/behaviours/destroy_behaviour.gd")
const Evade = preload("res://scripts/domain/ai/behaviours/evade_behaviour.gd")
const Fight = preload("res://scripts/domain/ai/behaviours/fight_behaviour.gd")
const Go = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")
const Retreat = preload("res://scripts/domain/ai/behaviours/retreat_behaviour.gd")
const ReflexTriggers = preload("res://scripts/domain/ai/reflex_triggers.gd")
const Roam = preload("res://scripts/domain/ai/behaviours/roam_behaviour.gd")

## A contact this close to the point already being investigated keeps that point. Footsteps arrive one stride apart,
## and re-goaling on each makes the route follower withhold its path until the next query, so the bot barely moves.
const CONTACT_REGOAL_METRES: float = 3.0
## How near an enemy stops the calm top-up: the source's 500 units at 32 units per metre.
const CALM_METRES: float = 500.0 / 32.0


static func decide(profile: RefCounted, observation: RefCounted, state: RefCounted) -> RefCounted:
	var command := Command.new()
	if observation != null and is_finite(observation.self_aim_yaw) and Vector2(observation.self_aim_yaw, 0).is_finite() and is_finite(observation.self_aim_pitch) and not Command.pitch_out_of_range(observation.self_aim_pitch):
		command.aim_yaw = observation.self_aim_yaw
		command.aim_pitch = observation.self_aim_pitch
	if observation == null or state == null or not observation.validation_error().is_empty():
		return Steering.result(state, command, "invalid_observation") if state != null else Decision.new(command, "invalid_observation")
	command.aim_yaw = observation.self_aim_yaw
	command.aim_pitch = observation.self_aim_pitch
	if state.actor_id != observation.actor_id:
		state.reset(observation.actor_id, state.seed)
	if observation.host_time_ms <= state.last_decision_ms or observation.host_tick <= state.last_host_tick:
		return Steering.result(state, command, "stale_time")
	var elapsed: int = observation.host_time_ms - state.last_decision_ms if state.last_decision_ms >= 0 else observation.host_time_ms
	if state.last_decision_ms >= 0 and observation.delta_ms > elapsed:
		return Steering.result(state, command, "invalid_time_delta")
	state.step_ms = mini(elapsed, 100) # Never catch up more than 100ms of aim in one decision.
	state.last_decision_ms = observation.host_time_ms
	state.last_host_tick = observation.host_tick
	# Only a Fight think that puts the goal's route on the command sets it again (`FightStances._act_stance`, route fire).
	state.fight_route = false
	if not observation.self_alive:
		state.has_location = false
		state.was_visible = false
		state.clear_stance()
		Roam.stop(state)
		Retreat.stop(state, -1)
		if not str(state.destroy_phase).is_empty():
			Destroy.stop(state, "dead")
		if state.goal_active:
			Go.drop_offer(state, "", observation.host_time_ms)
		return Steering.result(state, command, "dead")
	if observation.visible_enemy:
		Fight.note_sighting(profile, observation, state)
		state.has_location = true
		state.last_seen_position = observation.visible_enemy_position
		state.last_seen_ms = observation.host_time_ms
		state.last_seen_tick = observation.host_tick
		state.last_seen_enemy_id = observation.visible_enemy_id
		state.last_seen_aim_yaw = observation.visible_enemy_aim_yaw
		state.last_seen_aim_pitch = observation.visible_enemy_aim_pitch
		state.search_started_ms = -1
		Roam.stop(state)
	if state.was_visible and not observation.visible_enemy:
		Fight.note_lost(observation, state)
	state.was_visible = observation.visible_enemy
	# A contact (a noise, a shape not yet noticed) is not a sighting: it gives a place to investigate and never reaches
	# Fight's aiming or firing, which stay gated on visible_enemy. A leashed guard takes none beyond its leash, and a
	# focused bot none at all.
	if not observation.visible_enemy and observation.contact and not Go.beyond_leash(state, observation.contact_position) and not Focus.focused(state):
		var offset: Vector3 = observation.contact_position - observation.self_position
		if not state.has_location or observation.contact_position.distance_to(state.last_seen_position) > CONTACT_REGOAL_METRES:
			state.search_started_ms = -1
			state.last_seen_position = observation.contact_position
			state.last_seen_aim_yaw = atan2(-offset.x, -offset.z)
			state.last_seen_aim_pitch = 0.0
		state.has_location = true
		state.last_seen_ms = observation.host_time_ms
		state.last_seen_tick = observation.host_tick
		Roam.stop(state)
	if state.has_location and observation.host_time_ms - state.last_seen_ms > profile.memory_ms:
		state.has_location = false
	if not observation.visible_enemy and state.search_started_ms >= 0 and observation.host_time_ms - state.search_started_ms >= profile.search_ms:
		state.has_location = false
	adopt_offer(observation, state)
	# From here on an enemy a focused bot ignores is no enemy in view, and with no threat in view it keeps no memory,
	# so it goes straight back to its offer. For an unfocused bot `in_view` is `visible_enemy`.
	var focused: bool = Focus.focused(state)
	var ignored: bool = Focus.ignores(observation, state)
	var in_view: bool = observation.visible_enemy and not ignored
	if focused and not in_view:
		state.has_location = false
	# A reflex pauses the goal and never ends it, so the plan resumes when the reflex lets go.
	var reflex: String = ReflexTriggers.order(observation.hazard_active, in_view, not Retreat.reason(observation, state).is_empty())
	if reflex == "evade":
		return Evade.act(profile, observation, state, command)
	if Destroy.running(observation, state) and (reflex == "" or Destroy.committed(observation, state)):
		Roam.stop(state)
		return Destroy.act(profile, observation, state, command)
	if reflex == "retreat":
		return Retreat.act(profile, observation, state, command)
	var nav_matches: bool = state.has_location and observation.navigation_status != "none" and observation.navigation_goal == state.last_seen_position and observation.navigation_observed_tick <= state.last_seen_tick
	# A route-firing or focused bot is routed to its GOAL, not to the enemy, so that route is not "a different goal".
	var route_fire_goal: bool = in_view and observation.navigation_status != "none" and (Fight.route_firing(observation, state) or focused) and observation.navigation_goal == state.goal_point
	if observation.navigation_status != "none" and not nav_matches and not route_fire_goal:
		# An expired remembered goal is ignored; a different goal never drives intent.
		if state.has_location:
			return Steering.result(state, command, "invalid_navigation_goal")
	Fight.sync_pair(observation, state)
	if not observation.reloading:
		if Fight.try_reload(observation, state, command):
			if in_view:
				# Reloading on the move (stance mode only): the goal's bookkeeping goes on under fire as it does in a fight.
				if Fight.route_firing(observation, state):
					Go.goal_progress(observation, state, observation.navigation_status != "none" and observation.navigation_goal == state.goal_point, true)
				Fight.reload_move(profile, observation, state, command)
			return Steering.result(state, command, "reload")
		# The calm clause only adds buttons: whatever else the bot was going to do, it
		# still does below while the reload runs.
		if calm(observation, state):
			Fight.top_up(observation, command)
	if in_view:
		if Fight.route_firing(observation, state):
			# Under fire, arriving completes the goal at once (no look round); the give-up and an unreachable route end it.
			var goal_nav: bool = observation.navigation_status != "none" and observation.navigation_goal == state.goal_point
			Go.goal_progress(observation, state, goal_nav, true)
		return Fight.act(profile, observation, state, command)
	if not focused and Fight.holding(observation, state):
		return Fight.hold(profile, observation, state, command)
	if state.has_location and Go.beyond_leash(state, state.last_seen_position):
		# Out of sight and beyond the leash, the memory is let go and the guard walks back to its post.
		state.has_location = false
	if not state.has_location:
		if state.goal_active:
			# The goal lock for offers: only a route to the offered point drives the walk.
			var goal_nav: bool = observation.navigation_status != "none" and observation.navigation_goal == state.goal_point
			var followed: RefCounted = Go.follow_offer(profile, observation, state, command, goal_nav)
			if ignored and followed.reason == "goal":
				# Its own name for the walk past an ignored enemy, for the counts.
				followed.reason = Focus.IGNORE_REASON
			return followed
		return Roam.act(profile, observation, state, command)
	return Go.act(profile, observation, state, command, state.last_seen_position, nav_matches)


## Takes the goal the host offers, or lets go of one it has withdrawn. An offer replaces a roam. An offer identical in
## point and kind to the one the bot last finished is not adopted again, even after a withdrawal, until a different
## offer has been; a goal withdrawn while under way was not finished, so it is taken again. The session erases such a
## re-offer too (`MultiMatchSession._offer_goal`), which keeps `goal_outcome` readable as the host-facing status. On a
## goal under way, a change of `hold` or of `offered_goal_focus` alone counts as a new offer.
static func adopt_offer(observation: RefCounted, state: RefCounted) -> void:
	var now: int = observation.host_time_ms
	if observation.offered_goal_kind.is_empty():
		if state.goal_active:
			Go.drop_offer(state, "", now)
		return
	var same: bool = state.goal_point == observation.offered_goal and state.goal_kind == observation.offered_goal_kind
	if state.goal_active:
		if same and state.goal_hold == observation.offered_goal_hold and state.goal_focus == observation.offered_goal_focus:
			return
	elif same and state.goal_outcome != "":
		return
	state.goal_active = true
	state.goal_point = observation.offered_goal
	state.goal_kind = observation.offered_goal_kind
	state.goal_hold = observation.offered_goal_hold
	state.goal_focus = observation.offered_goal_focus
	state.goal_started_ms = now
	state.goal_arrived_ms = -1
	state.goal_look_until_ms = -1
	state.goal_hold_yaw = 0.0
	state.goal_outcome = ""
	state.goal_done_ms = -1
	Roam.stop(state)


## Whether there is no fighting to do, which lets the source bot top a part-empty gun up (ai_dmq3.c BotCheckReload,
## second clause). The source's "no enemy within 500 units" reads every client through walls; the port answers it
## from what the bot perceived: calm when it sees nobody and the last place it knows of is at least that far off.
static func calm(observation: RefCounted, state: RefCounted) -> bool:
	if observation.visible_enemy:
		return false
	return not state.has_location or observation.self_position.distance_to(state.last_seen_position) >= CALM_METRES
