extends RefCounted
## Only Evade overrides Retreat. Keep the first offered cover point until the bot has
## reloaded there. Without cover, do not retreat.
const Pair = preload("res://scripts/domain/ai/bot_pistol_pair.gd")
const ReflexTriggers = preload("res://scripts/domain/ai/reflex_triggers.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
const Fight = preload("res://scripts/domain/ai/behaviours/fight_behaviour.gd")
const Focus = preload("res://scripts/domain/ai/bag_focus.gd")

## Reloaded and unseen this long ends a reload retreat.
const RETREAT_CLEAR_MS: int = 2000
## The only end of a "hurt" or "out_of_ammo" retreat, as health does not come back and there is nothing to reload.
const RETREAT_LIMIT_MS: int = 8000
## The same reason cannot start another retreat for this long, or a bot still hurt would retreat for life.
const RETREAT_COOLDOWN_MS: int = 10000
const ARRIVAL_METRES: float = 1.5
## Unreachable this long without a break ends the retreat: one think of it is a transient (a door closing a moment).
const RETREAT_UNREACHABLE_MS: int = 1000


## Whether the equipped gun is dry with rounds in reserve: what the source's BotCheckReload reloads
## for, and what "a reload is due" means to the trigger. A pair is dry when both pistols are.
static func reload_due(observation: RefCounted) -> bool:
	if observation.dual_wield:
		return Pair.wants_reload(observation)
	return observation.ammo_loaded == 0 and observation.ammo_reserve > 0


## The inputs of `ReflexTriggers.retreat_reason`, read from the observation alone.
static func inputs(observation: RefCounted) -> Dictionary:
	return {
		"loaded": observation.ammo_loaded + (observation.alternate_loaded if observation.dual_wield else 0),
		"reserve": observation.ammo_reserve,
		"any_gun_has_ammo": observation.any_gun_has_ammo,
		"reload_due": reload_due(observation),
		"enemy_visible": observation.visible_enemy,
		"enemy_distance_m": observation.visible_enemy_distance if observation.visible_enemy else INF,
		"health": observation.self_health,
		"aggression": observation.aggression,
		"carrying_bag": observation.carrying_bag,
	}


## Why a retreat would start now, or "". It needs a threat the bot knows of (a sighting, or the
## place it remembers one) and respects the cooldown, but not the cover point: the HOST calls this to
## decide whether to compute cover, and the selector calls `reason`, which adds the point.
## A focused bot (`BagFocus`) retreats only for "out_of_ammo", and an enemy it ignores is no threat it knows of.
static func trigger_reason(observation: RefCounted, state: RefCounted) -> String:
	if (not observation.visible_enemy or Focus.ignores(observation, state)) and not state.has_location:
		return ""
	var why: String = ReflexTriggers.retreat_reason(inputs(observation))
	if why.is_empty():
		return ""
	if Focus.focused(state) and not Focus.keeps_retreat(why):
		return ""
	if why == state.retreat_last_reason and observation.host_time_ms < state.retreat_cooldown_until_ms:
		return ""
	return why


## Whether the reflex would hold the bot now: a retreat under way, or a trigger with cover to go to.
## Returns the reason it runs for ("" when it does not).
static func reason(observation: RefCounted, state: RefCounted) -> String:
	if state.retreat_active:
		return state.retreat_reason
	if not observation.retreat_point_available:
		return ""
	return trigger_reason(observation, state)


static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not state.retreat_active:
		state.retreat_reason = reason(observation, state)
		state.retreat_active = true
		state.retreat_point = observation.retreat_point
		state.retreat_started_ms = now
		state.retreat_unseen_since_ms = -1
		state.retreat_unreachable_since_ms = -1
		Fight.note_retreat(observation, state)
	Fight.sync_pair(observation, state)
	if observation.visible_enemy:
		state.retreat_unseen_since_ms = -1
	elif state.retreat_unseen_since_ms < 0:
		state.retreat_unseen_since_ms = now
	var reloaded: bool = not observation.reloading and not reload_due(observation)
	var ends: bool = now - state.retreat_started_ms >= RETREAT_LIMIT_MS
	if not ends and state.retreat_reason == "reload_under_fire" and reloaded and state.retreat_unseen_since_ms >= 0 and now - state.retreat_unseen_since_ms >= RETREAT_CLEAR_MS:
		ends = true
	var to_point := Vector2(state.retreat_point.x - observation.self_position.x, state.retreat_point.z - observation.self_position.z)
	var close: bool = to_point.length() <= ARRIVAL_METRES
	var on_route: bool = observation.navigation_status != "none" and observation.navigation_goal == state.retreat_point
	if on_route and observation.navigation_status == "unreachable" and not close:
		if state.retreat_unreachable_since_ms < 0:
			state.retreat_unreachable_since_ms = now
		elif now - state.retreat_unreachable_since_ms >= RETREAT_UNREACHABLE_MS:
			ends = true
	else:
		state.retreat_unreachable_since_ms = -1
	if ends:
		stop(state, now)
		return Steering.result(state, command, "retreat_done")
	# It reloads as it goes: the source's AI node keeps walking while a reload runs.
	var reload_pressed: bool = false
	if not observation.reloading:
		reload_pressed = Fight.try_reload(observation, state, command)
	var walking: bool = on_route and observation.navigation_status == "route" and not close
	if observation.visible_enemy and not observation.reloading and not reload_pressed and Fight.has_rounds(observation):
		# A bot that has not yet reacted keeps the walk below; one that has faces the enemy and keeps the route.
		if Fight.fire_back(profile, observation, state, command) != "acquire":
			if walking:
				command.move = observation.navigation_move.rotated(command.aim_yaw - observation.self_aim_yaw).limit_length(1.0)
				command.walk_held = false
			return Steering.result(state, command, "retreat_fire")
	if walking:
		Steering.walk_facing_travel(profile, command, observation, state.step_ms, false)
		return Steering.result(state, command, "retreat")
	if close or (on_route and observation.navigation_status == "arrived"):
		# At cover: hold, face where the threat was, and wait for the gun and for its sight to clear.
		var watch: Vector2 = Vector2(state.last_seen_position.x - observation.self_position.x, state.last_seen_position.z - observation.self_position.z)
		if state.has_location and watch.length_squared() > 0.25:
			Steering.track(profile, command, state.step_ms, atan2(-watch.x, -watch.y), 0.0, true)
		return Steering.result(state, command, "retreat_reload")
	return Steering.result(state, command, "retreat_await_route")


## Ends the retreat in `state`: the cooldown starts, the cover point is let go, and the bot forgets
## the threat it fled, so the plan's goal resumes. Also the dead bot's reset (`now_ms` < 0 clears the
## cooldown too: a new life starts clean).
static func stop(state: RefCounted, now_ms: int) -> void:
	if state.retreat_active and now_ms >= 0:
		state.retreat_last_reason = state.retreat_reason
		state.retreat_cooldown_until_ms = now_ms + RETREAT_COOLDOWN_MS
		state.has_location = false
		state.search_started_ms = -1
		# Fight picks its own stance again instead of keeping the Snap fire the retreat forced.
		Fight.after_retreat(state)
	elif now_ms < 0:
		state.retreat_last_reason = ""
		state.retreat_cooldown_until_ms = -1
	state.retreat_active = false
	state.retreat_reason = ""
	state.retreat_point = Vector3.ZERO
	state.retreat_started_ms = -1
	state.retreat_unseen_since_ms = -1
	state.retreat_unreachable_since_ms = -1
