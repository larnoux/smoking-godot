extends RefCounted
## Never light or throw dynamite with a teammate in range. Evade always wins, but
## committing to a throw blocks Fight and Retreat until the stick is released.
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
const ThrowArc = preload("res://scripts/domain/ai/throw_arc.gd")

const MAX_TRIES: int = 2
## A dynamite stick's blast: `splashRadius` 200 plus a random 0-49 units (throwable_weapon_state.gd), over 32.
const BLAST_RADIUS_M: float = 250.0 / 32.0
## How far past the blast a teammate must stand: the stick bounces and rolls before it goes off.
const TEAMMATE_MARGIN_M: float = 1.0
const ARRIVAL_M: float = 1.0
## Radians. Tighter than the 0.015 within which the session lets a button through.
const AIM_TOLERANCE: float = 0.01
const GO_LIMIT_MS: int = 45000
const SELECT_LIMIT_MS: int = 4000
const AIM_LIMIT_MS: int = 6000
const READY_LIMIT_MS: int = 4000
## The ignite did not take: still unlit this long after the alternate press.
const IGNITE_RETRY_MS: int = 600
## The throw did not start: still burning this long after the primary press.
const THROW_RETRY_MS: int = 600
const RELEASE_LIMIT_MS: int = 3000
## The stick should have gone off by now: a 6.3 s fuse, a few seconds in the air.
const WAIT_LIMIT_MS: int = 15000
## A stick never seen live: it was lost (it flew out of the world), so the wait ends.
const NO_STICK_MS: int = 2000
const TOTAL_LIMIT_MS: int = 120000
## Flat distance moved since the last solve that forces a new one.
const RESOLVE_MOVE_M: float = 0.25

const PHASE_GO: String = "go"
const PHASE_SELECT: String = "select"
const PHASE_AIM: String = "aim"
const PHASE_LIGHT: String = "light"
const PHASE_READY: String = "ready"
const PHASE_THROW: String = "throw"
const PHASE_RELEASE: String = "release"
const PHASE_WAIT: String = "wait"
const PHASE_RETURN: String = "return"
const PHASE_CHECK: String = "check"
const COMMITTED_PHASES: Array[String] = ["select", "aim", "light", "ready", "throw", "release"]


## Whether the host has a Destroy assignment for this bot that has not finished. Brings the bot's own
## state in line with the observation first: a new assignment (a new serial) starts from `go`, and an
## assignment that has gone (serial 0) ends a running one as "cancelled". A finished one stays finished.
static func running(observation: RefCounted, state: RefCounted) -> bool:
	if observation.destroy_serial == 0:
		if not str(state.destroy_phase).is_empty():
			stop(state, "cancelled")
		return false
	if observation.destroy_serial != state.destroy_serial:
		begin(state, observation)
	return str(state.destroy_outcome).is_empty()


## True from `select` until the stick has left the hand, and after it for as long as the dynamite is still
## in the hands (the host puts it away within a second): Fight must not throw a dud with it.
static func committed(observation: RefCounted, state: RefCounted) -> bool:
	var phase: String = str(state.destroy_phase)
	if phase in COMMITTED_PHASES:
		return true
	return phase in [PHASE_WAIT, PHASE_RETURN, PHASE_CHECK] and not str(observation.destroy_weapon).is_empty()


static func begin(state: RefCounted, observation: RefCounted) -> void:
	state.destroy_serial = observation.destroy_serial
	state.destroy_target_id = observation.destroy_target_id
	state.destroy_phase = PHASE_GO
	state.destroy_tries = 0
	state.destroy_outcome = ""
	state.destroy_started_ms = observation.host_time_ms
	state.destroy_phase_ms = observation.host_time_ms
	state.destroy_saw_stick = false
	state.destroy_has_solution = false
	state.destroy_solves = 0
	state.destroy_target = observation.destroy_target_point


## Ends the assignment in `state` with `outcome`, one of "broken", "tries_used", "no_spot", "unreachable",
## "no_dynamite", "no_arc", "timeout", "cancelled" or "dead". The tries and the serial stay readable.
static func stop(state: RefCounted, outcome: String) -> void:
	state.destroy_phase = ""
	state.destroy_outcome = outcome
	state.destroy_has_solution = false


static func act(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	state.destroy_target = observation.destroy_target_point
	if now - int(state.destroy_started_ms) > TOTAL_LIMIT_MS and not _weapon_in_hand_lit(observation):
		stop(state, "timeout")
		return Steering.result(state, command, "destroy_done")
	# Someone else broke it: nothing to throw at, unless a stick is already lit in the hand, which goes
	# the way it is going. The wait is exempt: it is how the bot's OWN blast is seen, and it goes on to
	# `check`, which is where the sequence ends.
	if observation.destroy_target_broken and str(state.destroy_phase) != PHASE_WAIT and not _weapon_in_hand_lit(observation) and not observation.destroy_stick_live:
		stop(state, "broken")
		return Steering.result(state, command, "destroy_done")
	match str(state.destroy_phase):
		PHASE_GO, PHASE_RETURN:
			return _walk(profile, observation, state, command)
		PHASE_SELECT:
			return _select(observation, state, command)
		PHASE_AIM:
			return _aim(profile, observation, state, command)
		PHASE_LIGHT:
			return _light(profile, observation, state, command)
		PHASE_READY:
			return _ready(profile, observation, state, command)
		PHASE_THROW:
			return _throw(profile, observation, state, command)
		PHASE_RELEASE:
			return _release(profile, observation, state, command)
		PHASE_WAIT:
			return _wait(observation, state, command)
		PHASE_CHECK:
			return _check(observation, state, command)
	stop(state, "cancelled")
	return Steering.result(state, command, "destroy_done")


static func _walk(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not observation.destroy_stand_available:
		stop(state, "no_spot")
		return Steering.result(state, command, "destroy_done")
	var stand: Vector3 = observation.destroy_stand_point
	var to_stand := Vector2(stand.x - observation.self_position.x, stand.z - observation.self_position.z)
	var on_route: bool = observation.navigation_status != "none" and observation.navigation_goal == stand
	var arrived: bool = to_stand.length() <= ARRIVAL_M or (on_route and observation.navigation_status == "arrived")
	if arrived:
		if str(state.destroy_phase) == PHASE_GO:
			_enter(state, PHASE_SELECT, now)
		else:
			_enter(state, PHASE_CHECK, now)
		return Steering.result(state, command, "destroy_select" if str(state.destroy_phase) == PHASE_SELECT else "destroy_check")
	if now - int(state.destroy_phase_ms) > GO_LIMIT_MS:
		stop(state, "timeout")
		return Steering.result(state, command, "destroy_done")
	if on_route and observation.navigation_status == "unreachable":
		stop(state, "unreachable")
		return Steering.result(state, command, "destroy_done")
	if on_route and observation.navigation_status == "route":
		Steering.walk_facing_travel(profile, command, observation, state.step_ms, false)
		return Steering.result(state, command, "destroy")
	return Steering.result(state, command, "destroy_await_route")


static func _select(observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not observation.destroy_has_dynamite:
		stop(state, "no_dynamite")
		return Steering.result(state, command, "destroy_done")
	if observation.destroy_weapon == "unlit":
		_enter(state, PHASE_AIM, now)
		state.destroy_has_solution = false
		return Steering.result(state, command, "destroy_aim")
	if now - int(state.destroy_phase_ms) > SELECT_LIMIT_MS:
		stop(state, "no_dynamite")
		return Steering.result(state, command, "destroy_done")
	return Steering.result(state, command, "destroy_select")


static func _aim(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not _solve(observation, state):
		stop(state, "no_arc")
		return Steering.result(state, command, "destroy_done")
	Steering.track(profile, command, state.step_ms, state.destroy_yaw, state.destroy_pitch, false)
	if _aimed(command, state):
		_enter(state, PHASE_LIGHT, now)
		return Steering.result(state, command, "destroy_aim")
	if now - int(state.destroy_phase_ms) > AIM_LIMIT_MS:
		stop(state, "no_arc")
		return Steering.result(state, command, "destroy_done")
	return Steering.result(state, command, "destroy_aim")


static func _light(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not _solve(observation, state):
		stop(state, "no_arc")
		return Steering.result(state, command, "destroy_done")
	Steering.track(profile, command, state.step_ms, state.destroy_yaw, state.destroy_pitch, false)
	if observation.destroy_weapon == "burning":
		_enter(state, PHASE_READY, now)
		return Steering.result(state, command, "destroy_ready")
	if teammate_in_blast(observation) or not _aimed(command, state):
		return Steering.result(state, command, "destroy_hold")
	# One decision of `alternate`: the stick ignites on it.
	command.alternate_held = true
	state.destroy_press_ms = now
	_enter(state, PHASE_READY, now)
	return Steering.result(state, command, "destroy_light")


static func _ready(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not _solve(observation, state):
		stop(state, "no_arc")
		return Steering.result(state, command, "destroy_done")
	Steering.track(profile, command, state.step_ms, state.destroy_yaw, state.destroy_pitch, false)
	if observation.destroy_weapon == "unlit":
		# The ignite did not take (or a stick was thrown away); light it again after a moment.
		if now - int(state.destroy_press_ms) >= IGNITE_RETRY_MS:
			_enter(state, PHASE_LIGHT, now)
		return Steering.result(state, command, "destroy_ready")
	if observation.destroy_weapon == "throwing":
		_enter(state, PHASE_RELEASE, now)
		return Steering.result(state, command, "destroy_release")
	if observation.destroy_weapon == "burning" and observation.destroy_cooldown_ms <= 0:
		_enter(state, PHASE_THROW, now)
		return Steering.result(state, command, "destroy_ready")
	if now - int(state.destroy_phase_ms) > READY_LIMIT_MS + IGNITE_RETRY_MS:
		_enter(state, PHASE_THROW, now)
	return Steering.result(state, command, "destroy_ready")


static func _throw(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if not _solve(observation, state):
		stop(state, "no_arc")
		return Steering.result(state, command, "destroy_done")
	Steering.track(profile, command, state.step_ms, state.destroy_yaw, state.destroy_pitch, false)
	if observation.destroy_weapon == "throwing":
		_enter(state, PHASE_RELEASE, now)
		return Steering.result(state, command, "destroy_release")
	if teammate_in_blast(observation) or not _aimed(command, state):
		return Steering.result(state, command, "destroy_hold")
	# One decision of `primary`: the stick leaves the hand 460 ms later, along the aim held until then.
	command.primary_held = true
	state.destroy_tries += 1
	state.destroy_press_ms = now
	_enter(state, PHASE_RELEASE, now)
	return Steering.result(state, command, "destroy_throw")


static func _release(profile: RefCounted, observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	# The aim is held exactly as it was: the stick takes the aim of the tick it leaves the hand.
	Steering.track(profile, command, state.step_ms, state.destroy_yaw, state.destroy_pitch, false)
	if observation.destroy_stick_live or observation.destroy_weapon == "unlit":
		state.destroy_saw_stick = observation.destroy_stick_live
		_enter(state, PHASE_WAIT, now)
		return Steering.result(state, command, "destroy_wait")
	if observation.destroy_weapon == "burning" and observation.destroy_cooldown_ms <= 0 and now - int(state.destroy_press_ms) >= THROW_RETRY_MS:
		# The press did not start a throw (the weapon was not ready): it was not a try.
		state.destroy_tries = maxi(0, int(state.destroy_tries) - 1)
		_enter(state, PHASE_THROW, now)
		return Steering.result(state, command, "destroy_release")
	if now - int(state.destroy_phase_ms) > RELEASE_LIMIT_MS:
		_enter(state, PHASE_WAIT, now)
	return Steering.result(state, command, "destroy_release")


static func _wait(observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if observation.destroy_stick_live:
		state.destroy_saw_stick = true
	var gone: bool = state.destroy_saw_stick and not observation.destroy_stick_live
	var lost: bool = not state.destroy_saw_stick and now - int(state.destroy_phase_ms) > NO_STICK_MS
	if gone or lost or now - int(state.destroy_phase_ms) > WAIT_LIMIT_MS:
		# A broken target needs no walk back; a whole one is gone back to and checked.
		if observation.destroy_target_broken:
			_enter(state, PHASE_CHECK, now)
			return Steering.result(state, command, "destroy_check")
		_enter(state, PHASE_RETURN, now)
		return Steering.result(state, command, "destroy")
	return Steering.result(state, command, "destroy_wait")


static func _check(observation: RefCounted, state: RefCounted, command: RefCounted) -> RefCounted:
	var now: int = observation.host_time_ms
	if observation.destroy_target_broken:
		stop(state, "broken")
		return Steering.result(state, command, "destroy_done")
	if int(state.destroy_tries) >= MAX_TRIES:
		stop(state, "tries_used")
		return Steering.result(state, command, "destroy_done")
	if not observation.destroy_has_dynamite:
		stop(state, "no_dynamite")
		return Steering.result(state, command, "destroy_done")
	_enter(state, PHASE_SELECT, now)
	return Steering.result(state, command, "destroy_select")


## The only reader of the teammate list.
static func teammate_in_blast(observation: RefCounted) -> bool:
	var limit: float = BLAST_RADIUS_M + TEAMMATE_MARGIN_M
	for teammate: Vector3 in observation.destroy_teammates:
		if teammate.distance_to(observation.destroy_target_point) <= limit:
			return true
	return false


static func _enter(state: RefCounted, phase: String, now: int) -> void:
	state.destroy_phase = phase
	state.destroy_phase_ms = now


static func _weapon_in_hand_lit(observation: RefCounted) -> bool:
	return observation.destroy_weapon in ["burning", "throwing"]


static func _aimed(command: RefCounted, state: RefCounted) -> bool:
	return absf(wrapf(state.destroy_yaw - command.aim_yaw, -PI, PI)) <= AIM_TOLERANCE and absf(state.destroy_pitch - command.aim_pitch) <= AIM_TOLERANCE


## The pitch and yaw for the throw, solved once for an aim and again only if the bot has moved. False when
## the target has no arc from here.
static func _solve(observation: RefCounted, state: RefCounted) -> bool:
	var here: Vector3 = observation.self_position
	if state.destroy_has_solution:
		var moved: float = Vector2(here.x - state.destroy_solved_at.x, here.z - state.destroy_solved_at.z).length()
		if moved <= RESOLVE_MOVE_M and state.destroy_solved_target == observation.destroy_target_point:
			return true
	var eye: Vector3 = here + Vector3.UP * observation.destroy_eye_height
	var answer: Dictionary = ThrowArc.solve(eye, observation.destroy_target_point, observation.destroy_high_arc, observation.destroy_gravity)
	state.destroy_solves += 1
	if not bool(answer.ok):
		state.destroy_has_solution = false
		return false
	state.destroy_has_solution = true
	state.destroy_pitch = float(answer.pitch)
	state.destroy_yaw = float(answer.yaw)
	state.destroy_solved_at = here
	state.destroy_solved_target = observation.destroy_target_point
	return true
