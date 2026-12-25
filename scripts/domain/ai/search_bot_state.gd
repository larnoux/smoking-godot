extends "res://scripts/domain/ai/basic_bot_state.gd"
## Only knowledge acquired through delivered LOS; no host/world references.

var has_location: bool = false
var last_seen_position: Vector3 = Vector3.ZERO
var last_seen_ms: int = -1
var acquisition_ms: int = -1
var last_trigger_ms: int = -1
var search_started_ms: int = -1
var last_decision_ms: int = -1
var last_host_tick: int = -1
var step_ms: int = 0
var reset_generation: int = 0
var was_visible: bool = false
## The angular miss applied to the enemy's true direction. The original mode draws it again every
## `AIM_REDRAW_MS` the enemy stays visible, so the misses scatter as the source's do; stance mode
## eases it towards a drifting target.
var aim_offset: Vector2 = Vector2.ZERO
## -1 when there is no current draw.
var aim_offset_ms: int = -1
var random := RandomNumberGenerator.new()
## A map point the host offered when the bot knew of nobody: never enemy knowledge.
var roaming: bool = false
var roam_goal: Vector3 = Vector3.ZERO
var roam_started_ms: int = -1
var look_around_until_ms: int = -1
## No route left the bot's position; it walks straight at the roam goal until then.
var roam_direct_until_ms: int = -1
## An adopted offered goal: map, mode or delayed team knowledge, never an enemy the bot has not
## perceived. A sighting or a contact pauses it (`goal_active` stays set) until that memory expires.
var goal_active: bool = false
var goal_point: Vector3 = Vector3.ZERO
var goal_kind: String = ""
var goal_hold: bool = false
var goal_focus: bool = false
var goal_started_ms: int = -1
var goal_arrived_ms: int = -1
## When a non-held goal's one turn round ends.
var goal_look_until_ms: int = -1
## The way the bot faced on arrival.
var goal_hold_yaw: float = 0.0
## "" (still going, or withdrawn), "arrived", "unreachable" or "abandoned". `goal_point` and
## `goal_kind` outlive `goal_active`, so the same offer coming round again can be told from a new one.
var goal_outcome: String = ""
var goal_done_ms: int = -1
## `RetreatBehaviour`. `retreat_point` is the policy's own copy of the observation's, taken on entry;
## `retreat_unseen_since_ms` is -1 while the threat is in sight.
var retreat_active: bool = false
var retreat_reason: String = ""
var retreat_point: Vector3 = Vector3.ZERO
var retreat_started_ms: int = -1
var retreat_unseen_since_ms: int = -1
var retreat_last_reason: String = ""
var retreat_cooldown_until_ms: int = -1
## `DestroyBehaviour`. Serial 0 is none and phase "" not running. The serial, target id, tries and
## outcome (`DestroyBehaviour.stop`) outlive the assignment so a host can read how it ended.
var destroy_serial: int = 0
var destroy_target_id: String = ""
var destroy_phase: String = ""
var destroy_tries: int = 0
var destroy_outcome: String = ""
var destroy_started_ms: int = -1
var destroy_phase_ms: int = -1
var destroy_press_ms: int = -1
var destroy_saw_stick: bool = false
## The arc last solved: pitch positive up, yaw as `rotation.y`.
var destroy_target: Vector3 = Vector3.ZERO
var destroy_has_solution: bool = false
var destroy_pitch: float = 0.0
var destroy_yaw: float = 0.0
var destroy_solved_at: Vector3 = Vector3.ZERO
var destroy_solved_target: Vector3 = Vector3.ZERO
var destroy_solves: int = 0
## The loaded `FightStance` table the host attached; null means Fight's original mode, and none of the
## stance fields below leaves its default. It is the host's, so `reset` leaves it alone.
var stances: RefCounted = null
## Its own stream, so stance draws never shift the aim stream `random`. Null until `stance_rng()` first
## seeds it, so a bot with no table never owns a second generator; `reset` drops it.
var stance_random: RandomNumberGenerator = null
## "snap", "skirmish", "set", "hold", or "" for none.
var stance: String = ""
var stance_since_ms: int = -1
## Kept so Hold the angle stays crouched as the Set shot was.
var stance_crouched: bool = false
## How long the bot has been settled on a roughly still target.
var settle_ms: float = 0.0
## A unit-square draw, scaled by the error half-width each think.
var drift_unit: Vector2 = Vector2.ZERO
var drift_unit_ms: int = -1
## Radians (yaw, pitch) off the target, drawn when the stance is picked; cleared by the first "fire".
var first_shot_pending: bool = false
var first_shot_offset: Vector2 = Vector2.ZERO
var hold_until_ms: int = -1
## `{ms, point, velocity}` entries, oldest first, bounded by `FightStances.TRACK_HISTORY_MS` and `TRACK_HISTORY_MAX`.
var track_history: Array = []
## The eye at the last think that saw an enemy, and the horizontal velocity from the two newest. Not cleared with the
## stance: it is a fact about the body, not the engagement.
var own_eye: Vector3 = Vector3.ZERO
var own_eye_ms: int = -1
var own_velocity: Vector3 = Vector3.ZERO
## -1 left, +1 right, 0 none yet. `stop_since_ms` is when the bot began to stand still for a shot, -1 while it is not.
var strafe_dir: int = 0
var strafe_until_ms: int = -1
var stop_since_ms: int = -1
## This think's Fight put the goal route on the command, so the session keeps steering along it between thinks.
var fight_route: bool = false
## The first-shot ring has been widened for a shot on the move, so it is widened once.
var first_shot_moving: bool = false
## Meeting `reacquire_id` again before `reacquire_until_ms` counts as the same fight; `reacquire_stance` "" re-picks.
var reacquire_id: String = ""
var reacquire_until_ms: int = -1
var reacquire_stance: String = ""
## The Set shot's relocation. `set_relocate_after` is drawn once per Set episode, -1 before.
var set_shots: int = 0
var set_relocate_after: int = -1
var set_up_ms: int = -1
var relocate_until_ms: int = -1
var relocate_side: int = 0
## With both sides clear the next relocation goes the other way, so the bot does not drift one way all fight.
var relocate_last_side: int = 0
var retreat_unreachable_since_ms: int = -1


func stance_rng() -> RandomNumberGenerator:
	if stance_random == null:
		stance_random = RandomNumberGenerator.new()
		stance_random.seed = hash(str(seed) + ":stance")
	return stance_random


## So a host computes a roam point only when it will be used.
func wants_roam_point(now_ms: int) -> bool:
	return not has_location and not roaming and not goal_active and destroy_phase.is_empty() and look_around_until_ms <= now_ms and roam_direct_until_ms <= now_ms


func reset(new_actor_id: String, new_seed: int = 1) -> void:
	super.reset(new_actor_id, new_seed)
	reset_generation += 1
	own_eye = Vector3.ZERO
	own_eye_ms = -1
	own_velocity = Vector3.ZERO
	has_location = false
	last_seen_position = Vector3.ZERO
	last_seen_ms = -1
	acquisition_ms = -1
	last_trigger_ms = -1
	search_started_ms = -1
	last_decision_ms = -1
	last_host_tick = -1
	step_ms = 0
	was_visible = false
	aim_offset = Vector2.ZERO
	aim_offset_ms = -1
	roaming = false
	roam_goal = Vector3.ZERO
	roam_started_ms = -1
	look_around_until_ms = -1
	roam_direct_until_ms = -1
	goal_active = false
	goal_point = Vector3.ZERO
	goal_kind = ""
	goal_hold = false
	goal_focus = false
	goal_started_ms = -1
	goal_arrived_ms = -1
	goal_look_until_ms = -1
	goal_hold_yaw = 0.0
	goal_outcome = ""
	goal_done_ms = -1
	retreat_active = false
	retreat_reason = ""
	retreat_point = Vector3.ZERO
	retreat_started_ms = -1
	retreat_unseen_since_ms = -1
	retreat_unreachable_since_ms = -1
	retreat_last_reason = ""
	retreat_cooldown_until_ms = -1
	destroy_serial = 0
	destroy_target_id = ""
	destroy_phase = ""
	destroy_tries = 0
	destroy_outcome = ""
	destroy_started_ms = -1
	destroy_phase_ms = -1
	destroy_press_ms = -1
	destroy_saw_stick = false
	destroy_target = Vector3.ZERO
	destroy_has_solution = false
	destroy_pitch = 0.0
	destroy_yaw = 0.0
	destroy_solved_at = Vector3.ZERO
	destroy_solved_target = Vector3.ZERO
	destroy_solves = 0
	stance_random = null
	clear_stance()
	random.seed = new_seed


## Clears every stance field but the table and the stream (the bot died, or its memory was reset).
func clear_stance() -> void:
	stance = ""
	stance_since_ms = -1
	stance_crouched = false
	settle_ms = 0.0
	drift_unit = Vector2.ZERO
	drift_unit_ms = -1
	first_shot_pending = false
	first_shot_offset = Vector2.ZERO
	first_shot_moving = false
	hold_until_ms = -1
	track_history = []
	reacquire_id = ""
	reacquire_until_ms = -1
	reacquire_stance = ""
	clear_strafe()


## A new engagement or a new stance starts the strafing over, with a fresh side draw.
func clear_strafe() -> void:
	strafe_dir = 0
	strafe_until_ms = -1
	stop_since_ms = -1
	fight_route = false
	set_shots = 0
	set_relocate_after = -1
	set_up_ms = -1
	relocate_until_ms = -1
	relocate_side = 0
	relocate_last_side = 0
