extends RefCounted
## Fight's original mode, used when the bot's state carries no stance table: the frozen routine, decision for decision.
## It shares the mode interface with `fight_stances.gd`; the stance-only entries answer as the original never acts.
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const Pair = preload("res://scripts/domain/ai/bot_pistol_pair.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")

## The source's `bot_thinktime`: `BotAimAtEnemy` redraws every noise term each decision frame (ai_main.c:1716;
## ai_dmq3.c:3645-3964, :3871-3873, :3943-3946). Wall-clock rather than per call, because hosts decide at different
## rates, and redrawing faster than the bot can turn would keep it outside the firing gate in `act`.
const AIM_REDRAW_MS: int = 100


## Must run before the selector records the sighting: a new acquisition is told from the enemy id it remembered.
static func note_sighting(profile: RefCounted, observation: RefCounted, state: RefCounted) -> void:
	if not state.was_visible or state.last_seen_enemy_id != observation.visible_enemy_id:
		state.acquisition_ms = observation.host_time_ms
		state.aim_offset_ms = -1
	if state.aim_offset_ms < 0 or observation.host_time_ms - state.aim_offset_ms >= AIM_REDRAW_MS:
		state.aim_offset_ms = observation.host_time_ms
		state.aim_offset = Vector2(state.random.randf_range(-profile.aim_error, profile.aim_error), state.random.randf_range(-profile.aim_error, profile.aim_error))


## Track, then the first of acquire, aim, weapon_wait, release, shot_wait and fire that applies.
static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var acquisition_age: int = observation.host_time_ms - state.acquisition_ms
	# A positive aim time opts into react-then-aim; zero keeps tracking during the reaction.
	if profile.aim_time_ms == 0 or acquisition_age >= profile.reaction_ms:
		Steering.track(profile, command, state.step_ms, observation.visible_enemy_aim_yaw + state.aim_offset.x, clampf(observation.visible_enemy_aim_pitch + state.aim_offset.y, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH))
	# No "walk closer first" branch: the source's fight node shoots at whatever range it sees.
	if acquisition_age < profile.reaction_ms:
		return Steering.result(state, command, "acquire")
	if acquisition_age < profile.reaction_ms + profile.aim_time_ms:
		return Steering.result(state, command, "aim")
	var desired_yaw: float = observation.visible_enemy_aim_yaw + state.aim_offset.x
	var desired_pitch: float = clampf(observation.visible_enemy_aim_pitch + state.aim_offset.y, -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH)
	if absf(wrapf(desired_yaw - command.aim_yaw, -PI, PI)) > 0.015 or absf(desired_pitch - command.aim_pitch) > 0.015:
		return Steering.result(state, command, "aim")
	if observation.reloading or (Pair.empty(observation) if observation.dual_wield else observation.ammo_loaded == 0):
		return Steering.result(state, command, "weapon_wait")
	# One press per decision with a release between (BotCheckAttack toggles BFL_ATTACKED); a pair's press may have gone
	# to either hand.
	if state.primary_held or state.alternate_held:
		return Steering.result(state, command, "release")
	if state.last_trigger_ms >= 0 and observation.host_time_ms - state.last_trigger_ms < profile.shot_interval_ms:
		return Steering.result(state, command, "shot_wait")
	if observation.dual_wield:
		Pair.press_fire(observation, command)
	else:
		command.primary_held = true
	state.last_trigger_ms = observation.host_time_ms
	return Steering.result(state, command, "fire")


static func note_lost(_observation: RefCounted, _state: RefCounted) -> void:
	pass


static func holding(_observation: RefCounted, _state: RefCounted) -> bool:
	return false


static func reload_move(_profile: RefCounted, _observation: RefCounted, _state: RefCounted, _command: RefCounted) -> void:
	pass


static func wants_strafe_clearance(_observation: RefCounted, _state: RefCounted) -> bool:
	return false


static func route_firing(_observation: RefCounted, _state: RefCounted) -> bool:
	return false


static func note_retreat(_observation: RefCounted, _state: RefCounted) -> void:
	pass


## The original never fires from a retreat: "acquire" leaves the command to the retreat's walk.
static func fire_back(_profile: RefCounted, _observation: RefCounted, _state: RefCounted, _command: RefCounted) -> String:
	return "acquire"


static func after_retreat(_state: RefCounted) -> void:
	pass
