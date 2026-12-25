# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Separates public and owner-only state. Call [method bind_match_state] immediately after
## configure. [method fill_owner] reuses the snapshot from [method fill_public]. Keep
## admin_model_of and authoritative_aim_state shared with other readers.
extends RefCounted

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")

var _participants: Dictionary
var _actors: Dictionary
var _last_commands: Dictionary
var _life_generations: Dictionary
var _vacant: Dictionary
var _initial_waiting: Dictionary
var _brains: Dictionary
var _death_records: Dictionary
var _gatling_placements: Dictionary
var _match_state: RefCounted = null
var _weapon_traits: WeaponTraits = null
var _admin_model_of: Callable
var _authoritative_aim_state: Callable

## Set by a `fill_public` that answered true, spent by the next `fill_owner`.
var _owner_pending: bool = false
var _owner_id: String = ""
var _owner_body: Dictionary = {}
var _owner_state: RefCounted = null
var _owner_live_state: Variant = null


## `admin_model_of(id: String) -> String` and `authoritative_aim_state(id: String) ->
## Dictionary` are the session's methods of those names.
func _init(participants: Dictionary, actors: Dictionary, last_commands: Dictionary, life_generations: Dictionary,
		vacant: Dictionary, initial_waiting: Dictionary, brains: Dictionary, death_records: Dictionary,
		gatling_placements: Dictionary, match_state: RefCounted, admin_model_of: Callable,
		authoritative_aim_state: Callable, weapon_traits: WeaponTraits) -> void:
	_weapon_traits = weapon_traits
	_participants = participants
	_actors = actors
	_last_commands = last_commands
	_life_generations = life_generations
	_vacant = vacant
	_initial_waiting = initial_waiting
	_brains = brains
	_death_records = death_records
	_gatling_placements = gatling_placements
	_match_state = match_state
	_admin_model_of = admin_model_of
	_authoritative_aim_state = authoritative_aim_state


func bind_match_state(match_state: RefCounted) -> void:
	_match_state = match_state


## Rebuilt from the recipes a new match hands its loadouts.
func bind_weapon_traits(weapon_traits: WeaponTraits) -> void:
	_weapon_traits = weapon_traits


## Expects `into.id` and `into.slot` written. False, having written only `character_id`,
## when the seat has no participant record or no body yet; a player with no loadout is true.
func fill_public(id: String, into: ParticipantReplica) -> bool:
	_owner_pending = false
	# The model the server sends, so a player wears one face locally and remotely.
	if into.slot >= 0:
		into.character_id = _admin_model_of.call(id)
	if not _participants.has(id) or not _actors.has(id):
		return false
	var actor: CharacterBody3D = _actors[id]
	var state: RefCounted = _participants[id]
	var body: Dictionary = actor.get_snapshot()
	var aim: Vector2 = actor.get_aim()
	var command: Variant = _last_commands.get(id)
	into.life = int(_life_generations.get(id, 0))
	into.alive = bool(_match_state.alive.get(id, false))
	into.vacant = _vacant.has(id)
	# Exactly the two conditions under which the session hides an actor's node; a body
	# that has only died is neither, so the corpse stays drawn.
	into.spawned = not into.vacant and not _initial_waiting.has(id)
	into.is_bot = _brains.has(id)
	into.position = actor.global_position
	into.velocity = actor.velocity
	into.yaw = aim.x
	into.pitch = aim.y
	into.crouched = bool(body.get("crouched", false))
	into.grounded = bool(body.get("grounded", false))
	# A tick that accepted no command keeps the last accepted intent.
	into.walking = command != null and bool(command.walk_held)
	into.lean = float(body.get("lean", 0.0))
	into.water_level = int(body.get("water_level", 0))
	into.swimming = bool(body.get("swimming", false))
	into.ladder = bool(body.get("ladder_active", false))
	into.score = int(_match_state.scores.get(id, 0))
	into.deaths = int(_match_state.deaths.get(id, 0))
	var death: RefCounted = _death_records.get(id)
	if death != null and not bool(_match_state.alive.get(id, false)):
		into.death_anim = int(death.death_anim)
		into.death_time_ms = int(death.time_ms)
	var weapon: Variant = state.weapon
	var loadout: Variant = state.loadout
	# The state the legacy weapon facade fronts, read directly: the same values without the
	# facade's walk of the whole property list, which dominated a replica's cost.
	var live_state: Variant = loadout.selected_state() if loadout != null else weapon
	if live_state != null:
		into.reloading = _state_flag(live_state, "reloading")
		if live_state.has_method("get_reload_progress"):
			into.reload_progress = float(live_state.get_reload_progress())
	# From here on the answer is true, so the owner half may follow.
	_owner_pending = true
	_owner_id = id
	_owner_body = body
	_owner_state = state
	_owner_live_state = live_state
	if loadout == null:
		return true
	var selected: String = str(loadout.selected_weapon)
	into.weapon_id = _weapon_traits.source_id(selected)
	into.instance_id = str(loadout.selected_instance_id)
	# The loadout hands out its dual pair as the selected state; the inventory snapshot
	# would make every observer pay for the whole saddlebag.
	into.dual_wield = live_state is DualPistolState
	if weapon != null and weapon.has_method("get_reload_phase"):
		into.reload_phase = str(weapon.get_reload_phase())
	elif live_state != null and live_state.has_method("get_reload_phase"):
		into.reload_phase = str(live_state.get_reload_phase())
	if selected != "gatling" or live_state == null:
		return true
	into.gatling_deployed = bool(live_state.deployed)
	# Nothing in the state says a mounted gun is turning over; the accepted trigger is.
	into.gatling_firing = into.gatling_deployed and command != null and bool(command.primary_held)
	var placement: Variant = _gatling_placements.get(id)
	if placement is Dictionary:
		var origin: Variant = (placement as Dictionary).get("origin", Vector3.INF)
		if origin is Vector3 and (origin as Vector3).is_finite():
			# Without this flag a gatling that cannot be put down reads as mounted at the
			# world origin, and the view would raise the assembly there.
			into.gatling_placed = true
			into.gatling_origin = origin as Vector3
		into.gatling_yaw = float((placement as Dictionary).get("yaw", 0.0))
	return true


## Costs a loadout snapshot, so it is asked only for the owner. A player with no loadout
## is told everything but the saddlebag.
func fill_owner(id: String, into: ParticipantReplica) -> bool:
	var follows: bool = _owner_pending and id == _owner_id
	_owner_pending = false
	var state: RefCounted = _owner_state
	var live_state: Variant = _owner_live_state
	_owner_state = null
	_owner_live_state = null
	if not follows:
		return false
	into.aim_poses = _authoritative_aim_state.call(id).poses
	into.air_remaining_ms = int(_owner_body.get("air_remaining_ms", 0))
	into.health = int(state.target.health)
	if live_state != null:
		into.ammo = _state_number(live_state, "loaded")
		into.reserve = _state_number(live_state, "reserve")
	var loadout: Variant = state.loadout
	if loadout == null:
		return true
	var inventory: Variant = loadout.snapshot()
	into.inventory = inventory as Dictionary if inventory is Dictionary else {}
	var dual: Variant = into.inventory.get("dual", {})
	into.dual = dual as Dictionary if dual is Dictionary else {}
	return true


## The legacy facade's answer without its property-list walk. The session keeps its own copy
## of this and `_state_flag` for its animation turn.
static func _state_number(live_state: Variant, name: String) -> int:
	var value: Variant = live_state.get(name)
	return int(value) if value != null else 0


static func _state_flag(live_state: Variant, name: String) -> bool:
	var value: Variant = live_state.get(name)
	return value != null and bool(value)
