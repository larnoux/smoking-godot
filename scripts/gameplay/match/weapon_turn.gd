# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## Step V2 aim after movement and before the participant's weapon turn.

const WeaponSwitch = preload("res://scripts/domain/weapons/weapon_switch_animation.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const ArsenalCombat = preload("res://scripts/gameplay/loadouts/arsenal_combat.gd")
const WeaponSwitchRuntime = preload("res://scripts/gameplay/match/weapon_switch_runtime.gd")
const GatlingRuntime = preload("res://scripts/gameplay/loadouts/gatling_runtime.gd")
const MatchCombat = preload("res://scripts/gameplay/combat/match_combat.gd")

var aim_binding_cache_enabled: bool = true
var aim_tick: int = 0
## Null when the aim definitions were rejected.
var _aim_runtime: RefCounted = null

var participants: Dictionary
var _combats: Dictionary
var _aim_bound_keys: Dictionary
var _aim_modes: Dictionary
var _aim_poses: Dictionary
var _aim_instanced: Dictionary
var _respawn_locked: Dictionary

var _weapon_switch: WeaponSwitchRuntime
var _gatling: GatlingRuntime
var _combat: MatchCombat

var _match_state_now: Callable
var _life_generations_now: Callable
var _weapon_traits_now: Callable
var _is_ghosted: Callable
var _telefrag_expired: Callable
var _weapon_elapsed: Callable
var _attack_stripped: Callable
var _emit_weapon_event: Callable
var _emit_weapon_noise: Callable

var match_state: RefCounted:
	get:
		return _match_state_now.call() as RefCounted
var life_generations: Dictionary:
	get:
		return _life_generations_now.call() as Dictionary
var _weapon_traits: WeaponTraits:
	get:
		return _weapon_traits_now.call() as WeaponTraits


## `is_ghosted(id)`, `telefrag_expired(id)`, `weapon_elapsed(id, elapsed_ms, delta)`, `attack_stripped(id)`,
## `emit_weapon_event(id, event, position, command_sequence)`, `emit_weapon_noise(id, position, kind)`.
func _init(
		participant_table_ref: Dictionary, combat_table_ref: Dictionary, aim_bound_key_table_ref: Dictionary,
		aim_mode_table_ref: Dictionary, aim_pose_table_ref: Dictionary, aim_instanced_table_ref: Dictionary,
		respawn_lock_table_ref: Dictionary,
		weapon_switch: WeaponSwitchRuntime, gatling: GatlingRuntime, combat: MatchCombat,
		match_state_now: Callable, life_generations_now: Callable, weapon_traits_now: Callable,
		is_ghosted: Callable, telefrag_expired: Callable, weapon_elapsed: Callable, attack_stripped: Callable,
		emit_weapon_event: Callable, emit_weapon_noise: Callable) -> void:
	participants = participant_table_ref
	_combats = combat_table_ref
	_aim_bound_keys = aim_bound_key_table_ref
	_aim_modes = aim_mode_table_ref
	_aim_poses = aim_pose_table_ref
	_aim_instanced = aim_instanced_table_ref
	_respawn_locked = respawn_lock_table_ref
	_weapon_switch = weapon_switch
	_gatling = gatling
	_combat = combat
	_match_state_now = match_state_now
	_life_generations_now = life_generations_now
	_weapon_traits_now = weapon_traits_now
	_is_ghosted = is_ghosted
	_telefrag_expired = telefrag_expired
	_weapon_elapsed = weapon_elapsed
	_attack_stripped = attack_stripped
	_emit_weapon_event = emit_weapon_event
	_emit_weapon_noise = emit_weapon_noise


func bind_aim_runtime(value: RefCounted) -> void:
	_aim_runtime = value


## Leaves the binding keys and the instanced seats to the next life and `start_life`.
func forget(id: String) -> void:
	_aim_modes.erase(id)
	_aim_poses.erase(id)


## Call at a spawn only, after the life number has advanced.
func start_life(id: String, generation: int) -> void:
	_aim_instanced.erase(id)
	if _aim_runtime != null:
		_aim_runtime.reset_life(id, generation)


## `frozen` is the Duel intro or a round's freeze. Answers shots or swings (x), reloads (y).
func step(id: String, state: RefCounted, actor: CharacterBody3D, command: RefCounted, elapsed: int, delta: float, frozen: bool, aim_ready: bool, wire_sequence: int) -> Vector2i:
	if state.loadout != null and state.loadout.selected_weapon == "gatling":
		_gatling.update_gatling_placement(id, actor, state.loadout.selected_state())
	var fired: int = 0
	var reloaded: int = 0
	# A ghost is disarmed but not frozen, because walking clear is how it ends (g_active.c:1736-1741).
	var ghosted: bool = _is_ghosted.call(id)
	var armed: bool = not frozen and not ghosted
	# `PMF_RESPAWNED`: `PM_Weapon` returns before anything, `weaponTime` included (`bg_pmove.c:2971-2974`).
	var respawn_locked: bool = _advance_respawn_lock(id, command, frozen, ghosted)
	if state.loadout != null:
		# `BUTTON_USE_HOLDABLE` goes to the gun in the player's hands; only the Sharps uses it.
		state.loadout.set_holdable_held(bool(command.holdable_held) and armed and not respawn_locked)
	# The weapon clock advances before the buttons are read (`bg_pmove.c:3041`). The tick a switch
	# runs out on may fire, because WEAPON_RAISING falls through to the fire check (`bg_pmove.c:2711-2745`).
	var weapon_ms: int = _weapon_elapsed.call(id, elapsed, delta)
	var switching: bool = _weapon_switch.is_switching(id) if respawn_locked else _weapon_switch.advance(id, weapon_ms)
	# `SF_DU_WON` strips only `BUTTON_ATTACK` from what Pmove sees (`g_active.c:1615-1617`,
	# `cg_predict.c:1307-1309`); the press that ends the winner's session reads the unstripped one (`:1836-1845`).
	var primary_held: bool = bool(command.primary_held) and aim_ready and armed and not switching and not _attack_stripped.call(id)
	var alternate_held: bool = bool(command.alternate_held) and aim_ready and armed and not switching
	var reload_held: bool = bool(command.reload_held) and armed and not switching
	FrameProfiler.begin(&"combat/weapon_step")
	var weapon_events: Array = []
	if not respawn_locked:
		weapon_events = state.weapon.step(weapon_ms, primary_held, alternate_held, reload_held)
	FrameProfiler.end(&"combat/weapon_step")
	FrameProfiler.count(&"weapon events", weapon_events.size())
	for event: Dictionary in weapon_events:
		var combat: RefCounted = _combats.get(id) as RefCounted
		if combat != null:
			var resolved_event: Dictionary = event
			if str(event.get("kind", "")) == "shot":
				var fired_state: RefCounted = state.loadout.state_for_instance(str(event.get("instance_id", "")))
				# Resolve a private copy, because the public event must not reveal the owner's remaining ammunition.
				resolved_event = event.duplicate(true)
				resolved_event["post_loaded"] = int(fired_state.loaded) if fired_state != null else 0
				if bool(_aim_modes.get(id, false)) and not _bind_authoritative_aim(id, ArsenalCombat.bindings_for_snapshot(_aim_inventory(state.loadout), _weapon_traits), true):
					# The round is spent, so the event is reported even though an invalid binding forbids collision.
					_aim_modes.erase(id)
					_aim_poses.erase(id)
					actor.set_authoritative_aim_enabled(false)
					_emit_weapon_event.call(id, event, actor.global_position, wire_sequence)
					_emit_weapon_noise.call(id, actor.global_position, "shot")
					continue
			var firearm_shot: bool = str(event.get("kind", "")) == "shot"
			var results: Array[Dictionary] = _combat.resolve_weapon_event(id, combat, event, resolved_event, command, firearm_shot)
			var authoritative_result := false
			for result: Dictionary in results:
				# A Sharps scope shot (a `request`) also spent a V2 discharge and kicked the rifle.
				if bool((result.get("query", {}) as Dictionary).get("authoritative", false)) or result.get("request") is Dictionary:
					authoritative_result = true
			if authoritative_result:
				if not publish_authoritative_aim(id, actor, ArsenalCombat.bindings_for_snapshot(_aim_inventory(state.loadout), _weapon_traits)):
					_aim_modes.erase(id)
					actor.set_authoritative_aim_enabled(false)
			_combat.record_weapon_results(id, event, results, firearm_shot, wire_sequence)
		_gatling.on_gatling_event(id, state, event)
		FrameProfiler.begin(&"combat/present")
		# `wire_sequence`: the original's predictable-event slot (`cg_playerstate.c:265-296`).
		_emit_weapon_event.call(id, event, actor.global_position, wire_sequence)
		FrameProfiler.end(&"combat/present")
		var event_kind: String = str(event.get("kind", ""))
		_emit_weapon_noise.call(id, actor.global_position, event_kind)
		if event_kind == "shot" or event_kind == "melee":
			fired += 1
		elif event_kind == "reload_started":
			reloaded += 1
	if switching or respawn_locked:
		# The source writes `oldbuttons` whatever `PM_WeaponAction` or `PM_Weapon` returned early
		# for, so a button held across either is not a fresh press on the gun that comes up.
		WeaponSwitch.hold_input_latches(state.loadout.selected_state() if state.loadout != null else null, bool(command.primary_held), bool(command.alternate_held))
	_gatling.sync_gatling_gun(id, state, command, aim_ready)
	return Vector2i(fired, reloaded)


## PmoveSingle's clear (`bg_pmove.c:3868-3872`) frees a living player with neither attack nor use-holdable
## down. A ghost re-raises the lock (`g_active.c:1717-1723`).
func _advance_respawn_lock(id: String, command: RefCounted, frozen: bool, ghosted: bool) -> bool:
	if not _respawn_locked.has(id):
		return false
	var attack: bool = bool(command.primary_held) and not frozen and not _attack_stripped.call(id)
	var use: bool = bool(command.holdable_held) and not frozen
	var locked: bool = not bool(match_state.alive.get(id, false)) or attack or use
	var renewed: bool = ghosted and not _telefrag_expired.call(id)
	if not locked and not renewed:
		_respawn_locked.erase(id)
	return locked


## The command supplies intent, the server's loadout the physical identity. Runs after movement,
## before weapon permission spends a round.
func advance_authoritative_aim(id: String, actor: CharacterBody3D, loadout: RefCounted, command: RefCounted, elapsed: int) -> bool:
	var requested_mode: int = int(command.get("aim_mode"))
	var requested_v2: bool = requested_mode == 1 or requested_mode == 2
	if not requested_v2 and not _aim_instanced.has(id):
		actor.set_iron_sight_allowed(false)
		actor.set_boxed_aim_enabled(false)
		actor.set_authoritative_aim_enabled(false)
		_aim_modes[id] = false
		_aim_poses.erase(id)
		return true
	var bindings: Array[Dictionary] = []
	var dual := false
	if requested_v2:
		var inventory: Dictionary = _aim_inventory(loadout)
		bindings = ArsenalCombat.bindings_for_snapshot(inventory, _weapon_traits)
		dual = bool(inventory.get("dual_wield", false))
	# Sights exist only in free aim, and never with two pistols.
	actor.set_iron_sight_allowed(requested_v2 and not dual)
	var firearm_v2: bool = requested_v2 and not bindings.is_empty()
	# The F7 choice holds through knife, thrown and mounted selections.
	actor.set_boxed_aim_enabled(requested_v2)
	if not firearm_v2:
		actor.set_authoritative_aim_enabled(false)
	_aim_modes[id] = false
	_aim_poses.erase(id)
	if _aim_runtime == null:
		actor.set_authoritative_aim_enabled(false)
		return not firearm_v2
	var equipped: Array[Dictionary] = []
	if firearm_v2:
		equipped = bindings
	if not _bind_authoritative_aim(id, equipped, bool(command.get("primary_held")) or bool(command.get("alternate_held"))):
		actor.set_authoritative_aim_enabled(false)
		return false
	if firearm_v2:
		_aim_instanced[id] = true
	aim_tick += 1
	var sight_hand := "right" if dual else "single"
	var lead: Variant = command.get("gun_lead")
	var intent := {"mode": 1 if firearm_v2 else 0, "lead": lead if firearm_v2 and lead is Vector2 else Vector2.ZERO,
		"ads_held": (bool(command.get("ads_held")) and not dual) if firearm_v2 else false, "sight_hand": sight_hand}
	if firearm_v2 and requested_mode == 2:
		intent["mode"] = 2
		intent["stock"] = command.get("stock")
	if firearm_v2 and not dual and actor.has_method(&"iron_sight_motion"):
		var selected: RefCounted = loadout.selected_state()
		if selected != null and not (selected.has_method(&"is_scope_fitted") and selected.is_scope_fitted()):
			intent["sight_motion"] = actor.call(&"iron_sight_motion")
	_aim_runtime.advance_actor(id, intent, elapsed, aim_tick)
	if not str(_aim_runtime.last_error).is_empty():
		push_warning("V2 intent rejected for %s: %s" % [id, str(_aim_runtime.last_error)])
		actor.set_authoritative_aim_enabled(false)
		return false
	if not firearm_v2:
		return true
	actor.set_authoritative_aim_enabled(true)
	if not publish_authoritative_aim(id, actor, bindings):
		actor.set_authoritative_aim_enabled(false)
		return false
	_aim_modes[id] = true
	return true


func _aim_inventory(loadout: RefCounted) -> Dictionary:
	return loadout.bindings_view() if aim_binding_cache_enabled else loadout.snapshot()


## Skips a bind whose key is unchanged. A refused bind is never remembered; `rebind` always binds.
func _bind_authoritative_aim(id: String, bindings: Array[Dictionary], rebind: bool = false) -> bool:
	if _aim_runtime == null:
		return false
	var life: int = int(life_generations.get(id, 0))
	var key: String = ""
	if aim_binding_cache_enabled:
		key = _aim_binding_key(life, bindings)
		if not rebind and _aim_bound_keys.get(id, "") == key:
			_aim_runtime.last_error = ""
			return true
	_aim_runtime.bind_actor(id, life, bindings)
	if not str(_aim_runtime.last_error).is_empty():
		_aim_bound_keys.erase(id)
		push_warning("V2 binding rejected for %s: %s" % [id, str(_aim_runtime.last_error)])
		return false
	if aim_binding_cache_enabled:
		_aim_bound_keys[id] = key
	return true


## Keeps the order given (left hand first). With no bindings the key is the life alone, never "".
static func _aim_binding_key(life: int, bindings: Array[Dictionary]) -> String:
	var key: String = str(life)
	for binding: Dictionary in bindings:
		key += "|%s/%s/%s/%s" % [str(binding.get("hand", "")), str(binding.get("instance_id", "")), str(binding.get("definition_id", "")), str(binding.get("action", ""))]
	return key


## For presentation only. Combat uses its own frozen discharge request.
func publish_authoritative_aim(id: String, actor: CharacterBody3D, bindings: Array[Dictionary]) -> bool:
	if _aim_runtime == null:
		return false
	var poses: Array[Dictionary] = []
	for binding: Dictionary in bindings:
		var pose: Dictionary = _aim_runtime.pose(id, str(binding.hand))
		if not bool(pose.get("ok", false)) or str(pose.get("instance_id", "")) != str(binding.instance_id):
			push_warning("V2 pose rejected for %s/%s" % [id, str(binding.hand)])
			_aim_poses.erase(id)
			return false
		poses.append(pose.duplicate(true))
		if str(binding.hand) == ("right" if bindings.size() == 2 else "single") and not actor.set_authoritative_aim_pose(pose):
			_aim_poses.erase(id)
			return false
	_aim_poses[id] = poses
	return true


func authoritative_aim_state(id: String) -> Dictionary:
	if not participants.has(id) or not match_state.alive.get(id, false):
		return {"ok": false, "actor_id": id, "life": int(life_generations.get(id, 0)), "tick": aim_tick, "mode": 0, "poses": []}
	var poses: Array = (_aim_poses.get(id, []) as Array).duplicate(true)
	var mode: int = 1 if bool(_aim_modes.get(id, false)) and not poses.is_empty() else 0
	if mode == 1:
		var current: Array[Dictionary] = ArsenalCombat.bindings_for_snapshot(_aim_inventory(participants[id].loadout), _weapon_traits)
		if current.size() != poses.size():
			mode = 0
		else:
			for binding: Dictionary in current:
				var found := false
				for pose: Dictionary in poses:
					if str(pose.get("hand", "")) == str(binding.hand) and str(pose.get("instance_id", "")) == str(binding.instance_id):
						found = true
						break
				if not found:
					mode = 0
					break
	var tick: int = int((poses[0] as Dictionary).get("tick", aim_tick)) if mode == 1 else aim_tick
	return {"ok": true, "actor_id": id, "life": int(life_generations.get(id, 0)), "tick": tick, "mode": mode, "poses": poses if mode == 1 else []}
