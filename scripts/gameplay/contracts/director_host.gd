# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Gives mode directors access to match facts. Only counter_table may be changed.
## Never keep a borrowed table across calls because a restart replaces it.
## Pass sibling directors directly when attaching them.

const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")


## Array[String] in slot order; a seat's index is what the sides count by.
func roster_ids() -> Array:
	return []


## Array[String].
func human_roster() -> Array:
	return []


## id -> the bot's brain (`bot_brain.gd`). Bots only.
func brain_table() -> Dictionary:
	return {}


## id -> CharacterBody3D.
func actor_table() -> Dictionary:
	return {}


## id -> `participant_state.gd`.
func participant_table() -> Dictionary:
	return {}


## Unoccupied human slots, id -> true.
func vacant_seats() -> Dictionary:
	return {}


func life_generation_table() -> Dictionary:
	return {}


func life_generation(id: String) -> int:
	return int(life_generation_table().get(id, 0))


## `match_state.gd`, or null.
func bookkeeping() -> RefCounted:
	return null


func alive_table() -> Dictionary:
	var state: RefCounted = bookkeeping()
	return state.get("alive") as Dictionary if state != null else {}


func elapsed_ms() -> int:
	var state: RefCounted = bookkeeping()
	return int(state.get("elapsed_ms")) if state != null else 0


## Every director's stream is drawn from it.
func match_seed() -> int:
	return 0


## Null when the mode has no sides; the null is the gametype gate.
func team_state() -> TeamState:
	return null


## Null in a mode with no rounds.
func round_rules() -> RefCounted:
	return null


func in_freeze_time() -> bool:
	return false


## name -> number; the one table a director may add its own figures to.
func counter_table() -> Dictionary:
	return {}


func arena_definition() -> Arena:
	return null


func navigation() -> Object:
	var arena: Arena = arena_definition()
	return arena.navigation if arena != null else null


## The directors' rays are cast in its world (`ThinkSpace.of`).
func world_node() -> Node3D:
	return null


func projectile_world() -> Node3D:
	return null


## Null without the economy profile.
func economy_service() -> Object:
	return null


func item_service() -> Object:
	return null


## Horizontal, in degrees.
func view_cone_degrees() -> float:
	return 0.0


func visibility_provider() -> RefCounted:
	return null


## Horizontal cone only.
func within_sight_cone(_facing: Vector3, _direction: Vector3) -> bool:
	return false


## As the bots' thinks see it (the driver's `position_of`).
func think_position(_id: String) -> Vector3:
	return Vector3.ZERO


func weapon_switching(_id: String) -> bool:
	return false


## As the weapon choice reads it; `{}` for none.
func inventory_snapshot(_id: String) -> Dictionary:
	return {}


func select_instance(_id: String, _instance_id: String) -> bool:
	return false


func equip_pistols(_id: String, _left_instance_id: String, _right_instance_id: String) -> bool:
	return false


## `MatchBotDriver.offer_bot_goal`; false when refused.
func offer_goal(_id: String, _point: Vector3, _kind: String, _hold: bool = false, _focus: bool = false) -> bool:
	return false


## The yaw held with the goal; NAN takes it back.
func set_goal_yaw(_id: String, _yaw: float) -> bool:
	return false


func withdraw_goal(_id: String) -> void:
	pass


## Only when the standing offer is of `kind` at `point`; whether it did.
func withdraw_goal_if(_id: String, _kind: String, _point: Vector3) -> bool:
	return false


## Only when the standing offer is of `kind`, wherever it is; whether it did.
func withdraw_goal_of_kind(_id: String, _kind: String) -> bool:
	return false
