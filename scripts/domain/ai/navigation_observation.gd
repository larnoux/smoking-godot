extends "res://scripts/domain/ai/bot_observation.gd"
## The observation a bot policy decides on, contract version 14. Every field is something the bot could see, hear or
## feel, or map, mode or delayed team knowledge; none is the position of an enemy the bot has not perceived. A contact
## carries no identity and is not enough to aim at: only a target the bot has fully noticed arrives as `visible_enemy`.
## Each later field has an inert default, so a host that does not fill it gets the bot it had without it. A field of
## something absent (no enemy in view, no contact, no offer, no assignment) must hold its default or the observation
## is refused.

const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

var host_time_ms: int = 0
var delta_ms: int = 17
var self_position: Vector3 = Vector3.ZERO
var visible_enemy_position: Vector3 = Vector3.ZERO
var navigation_goal: Vector3 = Vector3.ZERO
var navigation_observed_tick: int = -1
var navigation_status: String = "none" # none, route, arrived, unreachable
var navigation_status_tick: int = -1 # Current steering/status evaluation; result_tick is cached path query time.
var contact: bool = false
var contact_position: Vector3 = Vector3.ZERO
## Perceived loudness for a noise, accrued awareness for a glimpse.
var contact_strength: float = 0.0
var contact_kind: String = ""
var contact_observed_tick: int = -1
var roam_available: bool = false
var roam_point: Vector3 = Vector3.ZERO
## Where the host got an offered goal from. Each is knowledge a player could have
## without having seen an enemy; none is a sighting.
const OFFERED_GOAL_KINDS: Array[String] = [
	"explore", # A place the bot's own exploration memory chose to visit next.
	"contact", # A place near where the bot itself last heard or half-saw something (the hunt plan).
	"map_fact", # A place the map itself makes worth a visit: a post, a door, a pickup.
	"mode_fact", # A place the game mode announces to everyone: an objective, an exit.
	"mode_fact_exact", # A mode fact stood on, not stopped short of (`GoBehaviour.EXACT_GOAL_KIND`).
	"mode_fact_post", # A mode fact a guard holds as its post, on a leash (`GoBehaviour.POST_GOAL_KIND`).
	"team_report", # A place a teammate reported, after the team channel's delay.
]
var offered_goal: Vector3 = Vector3.ZERO
## One of `OFFERED_GOAL_KINDS`, or empty when no goal is offered.
var offered_goal_kind: String = ""
## Stay at the goal and keep watch until the offer is withdrawn, instead of looking
## round once on arrival and finishing.
var offered_goal_hold: bool = false
## The yaw a held goal faces (a guard's watch point), or NAN for the way the bot arrived. Needs a held goal.
var offered_goal_yaw: float = NAN
## The bag focus (`BagFocus`), set by the Bank Robbery director on the robbers' bag work. Needs an offered goal. Added
## without a version bump, as it is inert unless a host sets it.
var offered_goal_focus: bool = false
## Evade. True only for a hazard the bot perceives: seen now or within the last 1.5 s.
var hazard_active: bool = false
var hazard_point: Vector3 = Vector3.ZERO
var evade_available: bool = false
var evade_point: Vector3 = Vector3.ZERO
## A straight walk to the flee point is clear, so the bot need not wait for a route.
var evade_direct: bool = false
## Retreat. The defaults never trigger: a healthy bot with ammunition and no bag.
var self_health: float = 100.0
var any_gun_has_ammo: bool = true
var aggression: float = 0.5
var carrying_bag: bool = false
## The one cover point the host computed when the trigger first held; without one there is no retreat.
var retreat_point_available: bool = false
var retreat_point: Vector3 = Vector3.ZERO
## The bot stands at an approach stub, and the point beyond the blocked link is what it turns to: a door opens only
## for a level eye trace that meets it. A climb sets it too, for the point the climb faces.
var navigation_face: bool = false
var navigation_face_point: Vector3 = Vector3.ZERO
## The route is taking the bot through a ladder link, which fixes its view as MOVERESULT_MOVEMENTVIEW does.
const NAVIGATION_CLIMB_STAGES: Array[String] = ["to_column", "climb", "exit"]
var navigation_climb: bool = false
var navigation_climb_stage: String = ""

## Destroy. Serial 0 is "no assignment": every field below must then hold its default. No enemy is in any of them.
const DESTROY_WEAPON_STATES: Array[String] = ["", "unlit", "burning", "throwing"]
var destroy_serial: int = 0
var destroy_target_id: String = ""
var destroy_target_point: Vector3 = Vector3.ZERO
var destroy_target_broken: bool = false
var destroy_stand_available: bool = false
var destroy_stand_point: Vector3 = Vector3.ZERO
## Which of the two arcs the host found clear (`ThrowArc`): false the flat one, true the lob.
var destroy_high_arc: bool = false
## Metres from the bot's feet to its eye, what a throw is aimed from.
var destroy_eye_height: float = 0.0
var destroy_has_dynamite: bool = false
## The dynamite in the bot's hands: "" (not held, or still being drawn), "unlit", "burning" (lit, in the hand)
## or "throwing" (the throw has started and the stick has not left the hand).
var destroy_weapon: String = ""
## Milliseconds before the weapon accepts its next press.
var destroy_cooldown_ms: int = 0
## A stick this bot threw is still in the world and has not gone off.
var destroy_stick_live: bool = false
## Read only to withhold a throw.
var destroy_teammates: PackedVector3Array = PackedVector3Array()
## Units per second squared: `[world] trajectory_gravity` of `config/movement.cfg`, which `ThrowArc` solves against.
var destroy_gravity: float = MovementSettings.TRAJECTORY_GRAVITY

## Of the target's CURRENT body height above its feet: the chest standing, and not over the head of a crouched player,
## as a fixed height would be. The host that builds the aim angles and the one that reads them share it.
const AIM_HEIGHT_FRACTION: float = 0.8
## cos 45 degrees, between the enemy's aim and the direction to the bot.
const ENEMY_FACING_COS: float = 0.70710678
## `FightStance.WEAPON_CLASSES`, and "" for unknown.
const WEAPON_CLASSES: Array[String] = ["", "pistol", "rifle", "sniper", "shotgun", "gatling", "melee"]
## -1 is never, and also no enemy in view.
var hurt_by_visible_enemy_ms: int = -1
## Metres per second.
var visible_enemy_velocity: Vector3 = Vector3.ZERO
## Metres, lower when the enemy is crouched. 0 is unknown.
var visible_enemy_height: float = 0.0
## The world point the aim angles point at (`AIM_HEIGHT_FRACTION`).
var visible_enemy_aim_point: Vector3 = Vector3.ZERO
## The origin the aim angles are measured from: the bot's eye as the host's sight query corrects it.
var self_eye_position: Vector3 = Vector3.ZERO
var visible_enemy_facing: bool = true
var weapon_class: String = ""
## Radians: the widest one shot of the selected weapon can stray while the bot stands still. 0 is unknown.
var weapon_spread: float = 0.0
var patience: float = 0.5
## Metres of clear floor to the bot's left, right and straight back from the enemy in view, up to the stance table's
## `strafe_probe_m`. Filled only by a host that can probe, while an enemy is in view. 0 is "none, or unknown".
var strafe_clear_left: float = 0.0
var strafe_clear_right: float = 0.0
var strafe_clear_back: float = 0.0

func _init() -> void:
	contract_version = 14

func validation_error() -> String:
	if contract_version != 14:
		return "unsupported_contract_version"
	if host_tick < 0 or actor_id.is_empty() or host_time_ms < 0 or delta_ms < 0 or delta_ms > 1000:
		return "invalid_host_identity"
	if not self_position.is_finite() or not visible_enemy_position.is_finite() or not navigation_goal.is_finite():
		return "invalid_position"
	if not is_finite(self_aim_yaw) or not Vector2(self_aim_yaw, 0).is_finite() or not is_finite(self_aim_pitch) or Command.pitch_out_of_range(self_aim_pitch):
		return "invalid_self_aim"
	if ammo_loaded < 0 or ammo_reserve < 0 or alternate_loaded < 0 or ammo_capacity < 0:
		return "invalid_ammo"
	if visible_enemy:
		if visible_enemy_id.is_empty() or visible_enemy_observed_tick != host_tick or not is_finite(visible_enemy_distance) or visible_enemy_distance < 0 or not is_finite(visible_enemy_aim_yaw) or not Vector2(visible_enemy_aim_yaw, 0).is_finite() or not is_finite(visible_enemy_aim_pitch) or Command.pitch_out_of_range(visible_enemy_aim_pitch):
			return "invalid_visible_enemy"
	elif not visible_enemy_id.is_empty() or visible_enemy_observed_tick != -1 or visible_enemy_aim_yaw != 0 or visible_enemy_aim_pitch != 0 or visible_enemy_distance != 0 or visible_enemy_position != Vector3.ZERO:
		return "hidden_enemy_data"
	if contact:
		if not contact_position.is_finite() or contact_strength <= 0.0 or not is_finite(contact_strength) or contact_observed_tick != host_tick:
			return "invalid_contact"
		if contact_kind not in ["noise", "glimpse"]:
			return "invalid_contact_kind"
	elif contact_position != Vector3.ZERO or contact_strength != 0.0 or contact_observed_tick != -1 or not contact_kind.is_empty():
		return "hidden_contact_data"
	if roam_available:
		if not roam_point.is_finite():
			return "invalid_roam_point"
	elif roam_point != Vector3.ZERO:
		return "hidden_roam_point"
	if not offered_goal_kind.is_empty():
		if offered_goal_kind not in OFFERED_GOAL_KINDS:
			return "invalid_offered_goal_kind"
		if not offered_goal.is_finite():
			return "invalid_offered_goal"
		if roam_available:
			return "ambiguous_goal_offer"
	elif offered_goal != Vector3.ZERO or offered_goal_hold or offered_goal_focus:
		return "hidden_offered_goal"
	if not is_nan(offered_goal_yaw):
		if not is_finite(offered_goal_yaw):
			return "invalid_offered_goal_yaw"
		if not offered_goal_hold:
			return "hidden_offered_goal_yaw"
	if hazard_active:
		if not hazard_point.is_finite():
			return "invalid_hazard_point"
		if evade_available:
			if not evade_point.is_finite():
				return "invalid_evade_point"
		elif evade_point != Vector3.ZERO or evade_direct:
			return "hidden_evade_data"
	elif hazard_point != Vector3.ZERO or evade_available or evade_point != Vector3.ZERO or evade_direct:
		return "hidden_evade_data"
	if not is_finite(self_health) or self_health < 0.0:
		return "invalid_health"
	if not is_finite(aggression) or aggression < 0.0 or aggression > 1.0:
		return "invalid_aggression"
	if retreat_point_available:
		if not retreat_point.is_finite():
			return "invalid_retreat_point"
	elif retreat_point != Vector3.ZERO:
		return "hidden_retreat_point"
	if navigation_face:
		if not navigation_face_point.is_finite():
			return "invalid_navigation_face"
	elif navigation_face_point != Vector3.ZERO:
		return "hidden_navigation_face"
	if navigation_climb:
		if not navigation_face or navigation_status != "route" or navigation_climb_stage not in NAVIGATION_CLIMB_STAGES:
			return "invalid_navigation_climb"
	elif not navigation_climb_stage.is_empty():
		return "hidden_navigation_climb"
	var destroy_error: String = _destroy_error()
	if not destroy_error.is_empty():
		return destroy_error
	var stance_error: String = _stance_error()
	if not stance_error.is_empty():
		return stance_error
	if not navigation_move.is_finite() or absf(navigation_move.x) > 1 or absf(navigation_move.y) > 1:
		return "invalid_navigation_result"
	if navigation_status == "none":
		if navigation_reachable or navigation_move != Vector2.ZERO or navigation_goal != Vector3.ZERO or navigation_observed_tick != -1 or navigation_request_id != 0 or navigation_result_tick != -1 or navigation_status_tick != -1:
			return "unlabelled_navigation"
	elif navigation_status in ["route", "arrived", "unreachable"]:
		if navigation_request_id <= 0 or navigation_result_tick > host_tick or navigation_result_tick < navigation_observed_tick or navigation_observed_tick < 0 or navigation_status_tick != host_tick:
			return "stale_navigation_result"
		if navigation_reachable != (navigation_status != "unreachable") or (navigation_status != "route" and navigation_move != Vector2.ZERO):
			return "invalid_navigation_result"
	else:
		return "invalid_navigation_status"
	return ""


func _destroy_error() -> String:
	if destroy_serial < 0:
		return "invalid_destroy_serial"
	if destroy_serial == 0:
		if not destroy_target_id.is_empty() or destroy_target_point != Vector3.ZERO or destroy_target_broken or destroy_stand_available or destroy_stand_point != Vector3.ZERO or destroy_high_arc or destroy_eye_height != 0.0 or destroy_has_dynamite or not destroy_weapon.is_empty() or destroy_cooldown_ms != 0 or destroy_stick_live or not destroy_teammates.is_empty() or destroy_gravity != MovementSettings.TRAJECTORY_GRAVITY:
			return "hidden_destroy_data"
		return ""
	if destroy_target_id.is_empty() or not destroy_target_point.is_finite():
		return "invalid_destroy_target"
	if destroy_stand_available:
		if not destroy_stand_point.is_finite():
			return "invalid_destroy_stand"
	elif destroy_stand_point != Vector3.ZERO:
		return "hidden_destroy_stand"
	if not is_finite(destroy_eye_height) or destroy_eye_height <= 0.0:
		return "invalid_destroy_eye_height"
	if destroy_weapon not in DESTROY_WEAPON_STATES:
		return "invalid_destroy_weapon"
	if destroy_cooldown_ms < 0:
		return "invalid_destroy_cooldown"
	if not is_finite(destroy_gravity) or destroy_gravity <= 0.0:
		return "invalid_destroy_gravity"
	for teammate: Vector3 in destroy_teammates:
		if not teammate.is_finite():
			return "invalid_destroy_teammate"
	return ""


func _stance_error() -> String:
	if not visible_enemy_velocity.is_finite():
		return "invalid_enemy_velocity"
	if not visible_enemy_aim_point.is_finite():
		return "invalid_enemy_aim_point"
	if not self_eye_position.is_finite():
		return "invalid_self_eye_position"
	if not is_finite(visible_enemy_height) or visible_enemy_height < 0.0:
		return "invalid_enemy_height"
	if hurt_by_visible_enemy_ms < -1:
		return "invalid_hurt_age"
	if weapon_class not in WEAPON_CLASSES:
		return "invalid_weapon_class"
	if not is_finite(weapon_spread) or weapon_spread < 0.0:
		return "invalid_weapon_spread"
	if not is_finite(patience) or patience < 0.0 or patience > 1.0:
		return "invalid_patience"
	if not is_finite(strafe_clear_left) or not is_finite(strafe_clear_right) or not is_finite(strafe_clear_back) or strafe_clear_left < 0.0 or strafe_clear_right < 0.0 or strafe_clear_back < 0.0:
		return "invalid_strafe_clearance"
	if not visible_enemy and (visible_enemy_velocity != Vector3.ZERO or visible_enemy_height != 0.0 or visible_enemy_aim_point != Vector3.ZERO or self_eye_position != Vector3.ZERO or hurt_by_visible_enemy_ms != -1 or not visible_enemy_facing):
		return "hidden_enemy_data"
	return ""
