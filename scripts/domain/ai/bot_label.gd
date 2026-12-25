extends RefCounted
## Displays the last decision and destination without affecting bot behaviour.
## Show ? for unknown Steering.result reasons so unregistered behaviours stand out.

const Temperament = preload("res://scripts/domain/ai/bot_temperament.gd")

const FIGHT: String = "Fight"
const GO: String = "Go"
const ROAM: String = "Roam"
const EXPLORE: String = "Explore"
const GUARD: String = "Guard"
const EVADE: String = "Evade"
const RETREAT: String = "Retreat"
const DESTROY: String = "Destroy"
const UNKNOWN: String = "?"

## The selector's reload counts as Fight. "hold" is a Set shot watching where its target broke line of sight.
const FIGHT_REASONS: Array[String] = ["acquire", "aim", "weapon_wait", "release", "shot_wait", "fire", "reload", "hold"]
## "focus_ignore" is a focused bot walking its offer past an enemy it ignores (`BagFocus.IGNORE_REASON`).
const GO_REASONS: Array[String] = [
	"investigate", "search", "await_route", "unreachable",
	"goal", "goal_look_around", "goal_hold", "goal_done", "goal_unreachable", "goal_abandoned", "await_goal_route",
	"focus_ignore",
]
const EVADE_REASONS: Array[String] = ["evade", "evade_await_route"]
const RETREAT_REASONS: Array[String] = ["retreat", "retreat_await_route", "retreat_reload", "retreat_fire", "retreat_done"]
## The Retreat reason that carries a stance, like a Fight decision does.
const RETREAT_FIRE_REASON: String = "retreat_fire"
const ROAM_REASONS: Array[String] = ["roam", "roam_direct", "look_around", "roam_abandoned", "roam_unreachable", "await_roam_route", "idle"]
## The selector's early returns: the bot did not decide anything about the world.
const GUARD_REASONS: Array[String] = ["dead", "invalid_observation", "stale_time", "invalid_time_delta", "invalid_navigation_goal"]
## Every Explore reason starts with this, and every Destroy reason with `DESTROY_PREFIX`.
const EXPLORE_PREFIX: String = "explore"
const DESTROY_PREFIX: String = "destroy"

const KIND_INVESTIGATE: String = "investigate"
const KIND_ROAM: String = "roam"
const KIND_RETREAT: String = "retreat"
const KIND_DESTROY: String = "destroy"
## The goal kinds the reason already implies, so the label does not repeat them: only an offered goal's kind is drawn.
const IMPLIED_KINDS: Array[String] = [KIND_INVESTIGATE, KIND_ROAM, KIND_RETREAT, KIND_DESTROY]


static func behaviour_of(reason: String) -> String:
	if reason in FIGHT_REASONS:
		return FIGHT
	if reason in GO_REASONS:
		return GO
	if reason in ROAM_REASONS:
		return ROAM
	if reason in GUARD_REASONS:
		return GUARD
	if reason in EVADE_REASONS:
		return EVADE
	if reason in RETREAT_REASONS:
		return RETREAT
	if reason.begins_with(EXPLORE_PREFIX):
		return EXPLORE
	if reason.begins_with(DESTROY_PREFIX):
		return DESTROY
	return UNKNOWN


## `{behaviour, reason, goal_kind, goal_distance_m}` for one bot, plus `stance` for a Fight or "retreat_fire"
## decision of a bot that holds a combat stance.
## The goal is the one the selector would follow, in its order: a remembered sighting or contact (`investigate`,
## which a fight also has), an offered goal under its own kind, a roam point. None, and always for a dead bot, is
## `goal_kind` "" and distance -1; the distance is flat metres. Evade names no goal; Retreat names its cover point
## while active, and Destroy its target while the assignment runs.
static func describe(reason: String, memory: RefCounted, self_position: Vector3) -> Dictionary:
	var result: Dictionary = {"behaviour": behaviour_of(reason), "reason": reason, "goal_kind": "", "goal_distance_m": -1.0}
	if memory == null or reason == "dead":
		return result
	if result.behaviour == FIGHT or reason == RETREAT_FIRE_REASON:
		var stance: String = str(memory.get("stance")) if memory.get("stance") != null else ""
		if not stance.is_empty():
			result["stance"] = stance
	var point: Vector3 = Vector3.ZERO
	if reason in EVADE_REASONS:
		return result
	if reason in RETREAT_REASONS:
		if not bool(memory.get("retreat_active")):
			return result
		result.goal_kind = KIND_RETREAT
		point = memory.get("retreat_point") as Vector3
	elif reason.begins_with(DESTROY_PREFIX):
		if str(memory.get("destroy_phase")).is_empty():
			return result
		result.goal_kind = KIND_DESTROY
		point = memory.get("destroy_target") as Vector3
	elif bool(memory.get("has_location")):
		result.goal_kind = KIND_INVESTIGATE
		point = memory.get("last_seen_position") as Vector3
	elif bool(memory.get("goal_active")):
		result.goal_kind = str(memory.get("goal_kind"))
		point = memory.get("goal_point") as Vector3
	elif bool(memory.get("roaming")):
		result.goal_kind = KIND_ROAM
		point = memory.get("roam_goal") as Vector3
	else:
		return result
	result.goal_distance_m = Vector2(point.x - self_position.x, point.z - self_position.z).length()
	return result


## `d` with the bot's plan and its temperament text added. An empty plan adds nothing, so a bot
## with no plan (Classic roam) shows no plan line.
static func with_plan(d: Dictionary, plan: String, temperament: Dictionary) -> Dictionary:
	var result: Dictionary = d.duplicate()
	if plan.is_empty():
		return result
	result["plan"] = plan
	result["temperament"] = Temperament.text(temperament)
	return result


## One short line: `[<plan>: ]<reason>[ <stance>][ <kind>][ <N>m]`. The behaviour is the label's colour, so only an
## unknown one is spelled, as `? <reason>`. The stance is left out when the reason says it ("hold"), the kind unless
## it is an offered goal's, and the distance when unknown. The temperament stays in the description and is not drawn.
static func text(d: Dictionary) -> String:
	var reason: String = str(d.get("reason", ""))
	var parts: Array[String] = []
	if str(d.get("behaviour", UNKNOWN)) == UNKNOWN:
		parts.append(UNKNOWN)
	if not reason.is_empty():
		parts.append(reason)
	var stance: String = str(d.get("stance", ""))
	if not stance.is_empty() and stance != reason:
		parts.append(stance)
	var kind: String = str(d.get("goal_kind", ""))
	if not kind.is_empty():
		if not kind in IMPLIED_KINDS:
			parts.append(kind)
		var distance: float = float(d.get("goal_distance_m", -1.0))
		if distance >= 0.0:
			parts.append("%.0fm" % distance)
	var line: String = " ".join(parts)
	var plan: String = str(d.get("plan", ""))
	if not plan.is_empty():
		line = "%s: %s" % [plan, line]
	return line
