extends RefCounted
## Aim and fire only on a current sighting. Contacts and remembered positions cannot
## authorize a shot. Use stance combat only with a loaded table and share the reload
## rules across both modes.
const Pair = preload("res://scripts/domain/ai/bot_pistol_pair.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
const Original = preload("res://scripts/domain/ai/behaviours/fight_original.gd")
const Stances = preload("res://scripts/domain/ai/behaviours/fight_stances.gd")

const AIM_REDRAW_MS: int = Original.AIM_REDRAW_MS
const FIRST_SHOT_GATE_RAD: float = Stances.FIRST_SHOT_GATE_RAD
const TRACK_HISTORY_MS: int = Stances.TRACK_HISTORY_MS
const TRACK_HISTORY_MAX: int = Stances.TRACK_HISTORY_MAX
const MOVING_SPREAD_FACTOR: float = Stances.MOVING_SPREAD_FACTOR
const FIRST_SHOT_RUN_MPS: float = Stances.FIRST_SHOT_RUN_MPS
const OWN_MOTION_GAP_MS: int = Stances.OWN_MOTION_GAP_MS


static func stance_mode(state: RefCounted) -> bool:
	return state.stances != null and state.stances.is_loaded()


static func mode(state: RefCounted) -> GDScript:
	return Stances if stance_mode(state) else Original


## Only ever called with `observation.visible_enemy` set, and before the selector records the sighting.
static func note_sighting(profile: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	mode(state).note_sighting(profile, observation, state)


static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	return mode(state).act(profile, observation, state, command)


static func note_lost(observation: RefCounted, state: RefCounted) -> void:
	mode(state).note_lost(observation, state)


static func holding(observation: RefCounted, state: RefCounted) -> bool:
	return mode(state).holding(observation, state)


static func reload_move(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> void:
	mode(state).reload_move(profile, observation, state, command)


static func wants_strafe_clearance(observation: RefCounted, state: RefCounted) -> bool:
	return mode(state).wants_strafe_clearance(observation, state)


static func route_firing(observation: RefCounted, state: RefCounted) -> bool:
	return mode(state).route_firing(observation, state)


static func note_retreat(observation: RefCounted, state: RefCounted) -> void:
	mode(state).note_retreat(observation, state)


## The caller checks the enemy is in view and a round is loaded. Anything but "acquire" means the bot faces the enemy.
static func fire_back(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> String:
	return mode(state).fire_back(profile, observation, state, command)


static func after_retreat(state: RefCounted) -> void:
	mode(state).after_retreat(state)


static func _desired_aim(profile: RefCounted, observation: RefCounted, state: RefCounted) -> Vector2:
	return Stances._desired_aim(profile, observation, state)


## Hold the angle: stay aimed where the enemy was last seen, crouched if the Set shot was; no move, no fire.
static func hold(profile: RefCounted, _observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	Steering.track(profile, command, state.step_ms, state.last_seen_aim_yaw, state.last_seen_aim_pitch)
	command.crouch_held = state.stance_crouched
	return Steering.result(state, command, "hold")


static func sync_pair(observation: RefCounted, state: RefCounted) -> void:
	if not observation.dual_wield:
		state.pair_refilling = false


## BotCheckReload's out-of-ammo clause; true when the reload takes the decision over. A pair reloads once both pistols
## are empty and holds reload until both are full, where the source abandoned a mixed pair's second. Call only while
## the gun is not reloading. Not named `reload`: every script already has a method of that name.
static func try_reload(observation: RefCounted, state: RefCounted, command: RefCounted) -> bool:
	if observation.dual_wield:
		state.pair_refilling = Pair.wants_reload(observation) or (state.pair_refilling and Pair.wants_refill(observation))
		if state.pair_refilling:
			Pair.press_reload(observation, command)
			return true
	elif observation.ammo_loaded == 0 and observation.ammo_reserve > 0:
		command.reload_held = true
		return true
	return false


## BotCheckReload's calm clause: tops up without taking the decision over, as the source's AI node keeps walking while
## the reload runs. The selector decides that the bot is calm.
static func top_up(observation: RefCounted, command: RefCounted) -> void:
	if observation.dual_wield:
		Pair.press_top_up(observation, command)
	elif observation.ammo_capacity > 0 and observation.ammo_loaded < observation.ammo_capacity and observation.ammo_reserve > 0:
		command.reload_held = true


static func has_rounds(observation: RefCounted) -> bool:
	return not (Pair.empty(observation) if observation.dual_wield else observation.ammo_loaded == 0)
