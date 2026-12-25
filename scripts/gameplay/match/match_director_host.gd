# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/gameplay/contracts/director_host.gd"
## Re-read replaceable match state through callbacks. Only brains, actors and participants
## stay bound in place. Route goals through the match so pending thinks finish first.

var _brains: Dictionary
var _actors: Dictionary
var _participants: Dictionary

var _roster_ids: Callable
var _human_roster: Callable
var _vacant_seats: Callable
var _life_generations: Callable
var _bookkeeping: Callable
var _match_seed: Callable
var _team_state: Callable
var _round_rules: Callable
var _in_freeze_time: Callable
var _counters: Callable

var _arena: Callable
var _world_node: Callable
var _projectiles: Callable
var _economy: Callable
var _items: Callable

var _view_cone: Callable
var _visibility: Callable
var _within_sight_cone: Callable
var _think_position: Callable

var _weapon_switching: Callable
var _inventory_snapshot: Callable
var _select_instance: Callable
var _equip_pistols: Callable

var _offer_goal: Callable
var _set_goal_yaw: Callable
var _withdraw_goal: Callable
var _withdraw_goal_if: Callable
var _withdraw_goal_of_kind: Callable


## The tables, then four groups of answers in the contract's order: the roster and the mode;
## the world; sight; a bot's hands and its goal.
func _init(
		brain_table_ref: Dictionary, actor_table_ref: Dictionary, participant_table_ref: Dictionary,
		roster_ids_now: Callable, human_roster_now: Callable, vacant_seats_now: Callable,
		life_generations_now: Callable, bookkeeping_now: Callable, match_seed_now: Callable,
		team_state_now: Callable, round_rules_now: Callable, in_freeze_time_now: Callable,
		counters_now: Callable,
		arena_now: Callable, world_node_now: Callable, projectiles_now: Callable, economy_now: Callable,
		items_now: Callable,
		view_cone_now: Callable, visibility_now: Callable, sight_cone_test: Callable,
		think_position_of: Callable,
		weapon_switching_of: Callable, inventory_snapshot_of: Callable, select_instance_for: Callable,
		equip_pistols_for: Callable,
		offer_goal_to: Callable, set_goal_yaw_of: Callable, withdraw_goal_of: Callable,
		withdraw_goal_if_mine: Callable, withdraw_goal_if_kind: Callable) -> void:
	_brains = brain_table_ref
	_actors = actor_table_ref
	_participants = participant_table_ref
	_roster_ids = roster_ids_now
	_human_roster = human_roster_now
	_vacant_seats = vacant_seats_now
	_life_generations = life_generations_now
	_bookkeeping = bookkeeping_now
	_match_seed = match_seed_now
	_team_state = team_state_now
	_round_rules = round_rules_now
	_in_freeze_time = in_freeze_time_now
	_counters = counters_now
	_arena = arena_now
	_world_node = world_node_now
	_projectiles = projectiles_now
	_economy = economy_now
	_items = items_now
	_view_cone = view_cone_now
	_visibility = visibility_now
	_within_sight_cone = sight_cone_test
	_think_position = think_position_of
	_weapon_switching = weapon_switching_of
	_inventory_snapshot = inventory_snapshot_of
	_select_instance = select_instance_for
	_equip_pistols = equip_pistols_for
	_offer_goal = offer_goal_to
	_set_goal_yaw = set_goal_yaw_of
	_withdraw_goal = withdraw_goal_of
	_withdraw_goal_if = withdraw_goal_if_mine
	_withdraw_goal_of_kind = withdraw_goal_if_kind


func roster_ids() -> Array:
	return _roster_ids.call() as Array


func human_roster() -> Array:
	return _human_roster.call() as Array


func brain_table() -> Dictionary:
	return _brains


func actor_table() -> Dictionary:
	return _actors


func participant_table() -> Dictionary:
	return _participants


func vacant_seats() -> Dictionary:
	return _vacant_seats.call() as Dictionary


func life_generation_table() -> Dictionary:
	return _life_generations.call() as Dictionary


func life_generation(id: String) -> int:
	return int((_life_generations.call() as Dictionary).get(id, 0))


func bookkeeping() -> RefCounted:
	return _bookkeeping.call() as RefCounted


func alive_table() -> Dictionary:
	return (_bookkeeping.call() as RefCounted).get("alive") as Dictionary


func elapsed_ms() -> int:
	return int((_bookkeeping.call() as RefCounted).get("elapsed_ms"))


func match_seed() -> int:
	return int(_match_seed.call())


func team_state() -> TeamState:
	return _team_state.call() as TeamState


func round_rules() -> RefCounted:
	return _round_rules.call() as RefCounted


func in_freeze_time() -> bool:
	return bool(_in_freeze_time.call())


func counter_table() -> Dictionary:
	return _counters.call() as Dictionary


func arena_definition() -> Arena:
	return _arena.call() as Arena


func world_node() -> Node3D:
	return _world_node.call() as Node3D


func projectile_world() -> Node3D:
	return _projectiles.call() as Node3D


func economy_service() -> Object:
	return _economy.call() as Object


func item_service() -> Object:
	return _items.call() as Object


func view_cone_degrees() -> float:
	return float(_view_cone.call())


func visibility_provider() -> RefCounted:
	return _visibility.call() as RefCounted


func within_sight_cone(facing: Vector3, direction: Vector3) -> bool:
	return bool(_within_sight_cone.call(facing, direction))


func think_position(id: String) -> Vector3:
	return _think_position.call(id) as Vector3


func weapon_switching(id: String) -> bool:
	return bool(_weapon_switching.call(id))


func inventory_snapshot(id: String) -> Dictionary:
	return _inventory_snapshot.call(id) as Dictionary


func select_instance(id: String, instance_id: String) -> bool:
	return bool(_select_instance.call(id, instance_id))


func equip_pistols(id: String, left_instance_id: String, right_instance_id: String) -> bool:
	return bool(_equip_pistols.call(id, left_instance_id, right_instance_id))


func offer_goal(id: String, point: Vector3, kind: String, hold: bool = false, focus: bool = false) -> bool:
	return bool(_offer_goal.call(id, point, kind, hold, focus))


func set_goal_yaw(id: String, yaw: float) -> bool:
	return bool(_set_goal_yaw.call(id, yaw))


func withdraw_goal(id: String) -> void:
	_withdraw_goal.call(id)


func withdraw_goal_if(id: String, kind: String, point: Vector3) -> bool:
	return bool(_withdraw_goal_if.call(id, kind, point))


func withdraw_goal_of_kind(id: String, kind: String) -> bool:
	return bool(_withdraw_goal_of_kind.call(id, kind))
