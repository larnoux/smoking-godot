class_name BagFocus
extends RefCounted
## Port-specific bag focus keeps robbers moving. Fight only threats along the route,
## ignore contacts and retreat only when out of ammunition.

const Go = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")

## Metres, eye to aim point (`visible_enemy_distance`): a visible enemy this close is a threat whatever they do.
const FOCUS_ENGAGE_M: float = 15.0
const FOCUS_HURT_MS: int = 3000
## Replaces the walk's "goal" reason while an enemy in view is ignored, and is steered along the route exactly as "goal"
## is (`MatchBotDriver.ROUTE_REASONS`).
const IGNORE_REASON: String = "focus_ignore"
const KEPT_RETREAT: String = "out_of_ammo"


static func focused(state: RefCounted) -> bool:
	return bool(state.goal_active) and bool(state.goal_focus)


static func threat(observation: RefCounted) -> bool:
	if not observation.visible_enemy:
		return false
	if observation.visible_enemy_distance <= FOCUS_ENGAGE_M or observation.visible_enemy_facing:
		return true
	return observation.hurt_by_visible_enemy_ms >= 0 and observation.hurt_by_visible_enemy_ms <= FOCUS_HURT_MS


static func ignores(observation: RefCounted, state: RefCounted) -> bool:
	return focused(state) and observation.visible_enemy and not threat(observation)


static func keeps_retreat(reason: String) -> bool:
	return reason == KEPT_RETREAT


## A fighting focused bot walks straight onto an exact goal's last metres, as `GoBehaviour.follow_offer` does, but leaves
## the aim on the enemy: the move is in the frame of the `command.aim_yaw` the fight has just set. Returns whether it set
## the move.
static func onto_exact(observation: RefCounted, state: RefCounted, command: RefCounted) -> bool:
	if not focused(state) or str(state.goal_kind) != Go.EXACT_GOAL_KIND:
		return false
	var to_goal := Vector2(state.goal_point.x - observation.self_position.x, state.goal_point.z - observation.self_position.z)
	var distance: float = to_goal.length()
	if distance <= Go.EXACT_ARRIVAL_METRES or distance > Go.EXACT_DIRECT_METRES:
		return false
	var share: float = clampf(distance / Go.EXACT_SLOW_METRES, Go.EXACT_MIN_MOVE, 1.0)
	command.move = (to_goal.normalized() * share).rotated(command.aim_yaw).limit_length(1.0)
	command.walk_held = true
	return true
