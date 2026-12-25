# SPDX-License-Identifier: GPL-2.0-or-later
# Participant-local composition of the existing source-derived weapon states.
# This state provides a full thirteen-type sandbox loadout on
# respawn/reset. This is a private range/demo rule, not a source inventory or
# economy claim. Recipes are injected by an adapter; this domain state performs
# no file I/O.
extends RefCounted

const WeaponStateFactory = preload("res://scripts/domain/weapons/weapon_state_factory.gd")
const DualState = preload("res://scripts/domain/loadouts/dual_pistol_state.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const EconomyInventoryCheck = preload("res://scripts/domain/loadouts/economy_inventory_check.gd")
const AMMO_CAPS := {"bullets": 24, "cartridges": 12, "sharps": 12, "shells": 12, "gatling": 2}

## A gun worked in the world is held as `mount_id() + MOUNT_SUFFIX`, not an inventory
## instance: the source's deployed Gatling is a world entity, unseen by the special slot.
const MOUNT_SUFFIX: String = ":mounted"

var selected_weapon: String = "remington"
var alive: bool = true
var selected_instance_id: String = "remington:1"
var _instances: Dictionary = {}
var _dual: RefCounted = null
var _bullet_reserve: int = 24
var _economy_inventory: bool = false
var _next_instance_serial: int = 1
var _ammo: Dictionary = {"bullets": 24, "cartridges": 12, "sharps": 12, "shells": 12, "gatling": 2}

var _states: Dictionary = {}
var _recipes: Dictionary = {}
var _owned_counts: Dictionary = {}
var _firing_locks: Dictionary = {}
var _mount: RefCounted = null
var _mount_return: String = ""
var _mount_source_id: String = ""
## PW_SCOPE. Every weapon state is told and decides for itself; only the Sharps takes one.
## The economy account re-states it after every commit and respawn.
var _scope_carried: bool = false
## Built from the registry rows the injected recipes carry; read-only once built.
var traits: WeaponTraits = null
var _loadout_ids: Array[String] = []
var _mount_id: String = ""
var _mount_instance_id: String = ""
var _consumable_ids: Array[String] = []
var _leave_order: Array[String] = []


func _init(source_recipes: Array[Dictionary]) -> void:
	for recipe: Dictionary in source_recipes:
		_recipes[str(recipe.get("id", ""))] = recipe.duplicate(true)
	traits = WeaponTraits.from_recipes(source_recipes) as WeaponTraits
	_loadout_ids = traits.loadout_ids()
	if traits.is_empty():
		push_error("LoadoutState: the recipes carry no weapon registry rows; build them with ArsenalCatalogue.recipes()")
		assert(false, "LoadoutState needs recipes that carry weapon registry rows")
		return
	_mount_id = _find_mount_id()
	_mount_instance_id = _mount_id + MOUNT_SUFFIX if not _mount_id.is_empty() else ""
	_consumable_ids = traits.consumable_ids()
	_leave_order = _derive_leave_order()
	for id: String in _loadout_ids:
		_states[id] = _create_state(id)
		_owned_counts[id] = 1
		_firing_locks[id] = false
		_instances[id + ":1"] = {"type": id, "state": _states[id]}
	_sync_pistol_reserve(int(_states.remington.reserve))


func supported_ids() -> Array[String]:
	return _loadout_ids.duplicate()


## The loadout id whose registry `state_kind` is the Gatling's; "" when none, and nothing mounts.
func mount_id() -> String:
	return _mount_id


## leave_mount()'s fallback when the gunner held nothing they still own: LetGoOfGatling's scan down
## from WP_GATLING (g_sg_utils.c:269), so no mount, dynamite or Molotov, and the knife last.
func leave_order() -> Array[String]:
	return _leave_order.duplicate()


func weapon_state(id: String) -> RefCounted:
	var canonical: String = _canonical_id(id)
	if canonical.is_empty():
		return null
	if _economy_inventory:
		var ids := instance_ids(canonical)
		return state_for_instance(ids[0]) if not ids.is_empty() else null
	return _states.get(canonical) as RefCounted


func owns(id: String) -> bool:
	return count(id) > 0


func count(id: String) -> int:
	var canonical: String = _canonical_id(id)
	# PM_Weapon derives a throwable's ownership from its ammo. An exhausted state is kept
	# for its pending release but not advertised or reselected.
	if _economy_inventory and traits.family(canonical) == "throwable":
		var state := state_for_instance("consumable:" + canonical)
		return 1 if state != null and int(state.loaded) > 0 else 0
	return int(_owned_counts.get(canonical, 0))


func selected_state() -> RefCounted:
	if _mount != null:
		return _mount
	return _dual if _dual != null else state_for_instance(selected_instance_id)


## Updates the authoritative pool at once: a snapshot or selection may come before the next step.
func set_selected_reserve(value: int) -> void:
	var state := selected_state()
	if state == null:
		return
	if traits.is_pistol(selected_weapon):
		_sync_pistol_reserve(maxi(0, value))
	elif _economy_inventory and traits.has_ammo_family(selected_weapon):
		_ammo[traits.ammo_family(selected_weapon)] = maxi(0, value)
		_sync_economy_reserves()
	else:
		state.reserve = maxi(0, value)


func state_for_instance(instance_id: String) -> RefCounted:
	if not _mount_instance_id.is_empty() and instance_id == _mount_instance_id:
		return _mount
	return _instances.get(instance_id, {}).get("state") as RefCounted


func is_mounted() -> bool:
	return _mount != null


## The player's own gun, building, leaves the inventory and becomes the gun they work, as LaunchGatling
## moves the rounds into the entity and G_GatlingBuildUp has the builder use it.
func begin_own_mount() -> bool:
	if _mount != null or _mount_id.is_empty() or selected_weapon != _mount_id or _dual != null:
		return false
	var state: RefCounted = state_for_instance(selected_instance_id)
	if state == null or not bool(state.deploying):
		return false
	_mount = state
	_mount_source_id = selected_instance_id
	_mount_return = ""
	_instances.erase(selected_instance_id)
	_owned_counts[_mount_id] = maxi(0, int(_owned_counts.get(_mount_id, 0)) - 1)
	selected_instance_id = _mount_instance_id
	return true


## The player's own clips feed it; a Gatling they carry stays in their inventory.
func take_over_mount(rounds: int, primary_down: bool, alternate_down: bool) -> bool:
	if not alive or _mount != null or _mount_id.is_empty() or not switch_block_reason().is_empty():
		return false
	_leave_selection()
	_mount_return = selected_instance_id
	_mount_source_id = ""
	var clips: int = 0
	if _economy_inventory:
		clips = int(_ammo.get(traits.ammo_family(_mount_id), 0))
	elif owns(_mount_id):
		clips = int(weapon_state(_mount_id).reserve)
	_mount = _create_state(_mount_id)
	_mount.mount(rounds, clips, primary_down, alternate_down)
	selected_weapon = _mount_id
	selected_instance_id = _mount_instance_id
	return true


## Returns the rounds left in it, which stay with the gun.
func leave_mount() -> int:
	if _mount == null:
		return 0
	var rounds: int = int(_mount.loaded)
	if not _economy_inventory and owns(_mount_id):
		weapon_state(_mount_id).reserve = int(_mount.reserve)
	_mount = null
	_mount_source_id = ""
	var back: String = _mount_return
	_mount_return = ""
	if not back.is_empty() and _instances.has(back) and owns(str(_instances[back].type)):
		selected_instance_id = back
		selected_weapon = str(_instances[back].type)
		return rounds
	for id: String in _leave_order:
		var ids := instance_ids(id)
		if owns(id) and not ids.is_empty():
			selected_instance_id = ids[0]
			selected_weapon = id
			return rounds
	var any: Array[String] = instance_ids()
	selected_instance_id = any[0] if not any.is_empty() else ""
	selected_weapon = str(_instances[any[0]].type) if not any.is_empty() else "knife"
	return rounds


## g_sg_utils.c:410 refuses a carrier of a special weapon; a sandbox player carries
## everything, so there only another Gatling counts.
func can_pack_mount() -> bool:
	if _mount == null:
		return false
	if _economy_inventory:
		return (export_economy_inventory().special as Dictionary).is_empty()
	return not owns(_mount_id)


func finish_pack() -> bool:
	if _mount == null or bool(_mount.deployed) or bool(_mount.undeploying):
		return false
	var id: String = _mount_source_id
	if id.is_empty():
		if _economy_inventory:
			id = "weapon-%d" % _next_instance_serial
			_next_instance_serial += 1
		else:
			id = _mount_id + ":1"
	if not _economy_inventory:
		_states[_mount_id] = _mount
	_instances[id] = {"type": _mount_id, "state": _mount}
	_owned_counts[_mount_id] = int(_owned_counts.get(_mount_id, 0)) + 1
	_mount = null
	_mount_source_id = ""
	_mount_return = ""
	selected_weapon = _mount_id
	selected_instance_id = id
	return true


func instance_ids(id: String = "") -> Array[String]:
	var result: Array[String] = []
	var type: String = _canonical_id(id) if not id.is_empty() else ""
	for instance_id: String in _instances:
		if id.is_empty() or str(_instances[instance_id].type) == type:
			result.append(instance_id)
	return result


## Trusted: checks no eligibility or payment, which belong to the economy transaction.
func grant_pistol_instance(id: String, instance_id: String, ammunition: int) -> bool:
	var type := _canonical_id(id)
	if _economy_inventory or not traits.is_pistol(type) or instance_id.is_empty() or _instances.has(instance_id):
		return false
	var state := _create_state(type)
	if ammunition < 0 or ammunition > int(state.loaded):
		return false
	state.loaded = ammunition
	state.reserve = _bullet_reserve
	_instances[instance_id] = {"type": type, "state": state}
	_owned_counts[type] = count(type) + 1
	return true


func equip_pistols(left_instance: String, right_instance: String) -> bool:
	if not alive or left_instance == right_instance or not _instances.has(left_instance) or not _instances.has(right_instance):
		return false
	var left_id: String = _instances[left_instance].type
	var right_id: String = _instances[right_instance].type
	if not traits.is_pistol(left_id) or not traits.is_pistol(right_id) or not switch_block_reason().is_empty():
		return false
	_leave_selection()
	var pair := DualState.new(state_for_instance(left_instance), state_for_instance(right_instance), left_id, right_id, _recipe_for(left_id), _recipe_for(right_id), _bullet_reserve)
	if not pair.is_valid():
		return false
	pair.left_instance_id = left_instance
	pair.right_instance_id = right_instance
	_dual = pair
	selected_weapon = left_id
	selected_instance_id = left_instance
	return true


func select_instance(instance_id: String) -> bool:
	if not alive or not _instances.has(instance_id):
		return false
	if not owns(str(_instances[instance_id].type)):
		return false
	if _dual == null and instance_id == selected_instance_id:
		return true
	if not switch_block_reason().is_empty():
		return false
	_leave_selection()
	selected_instance_id = instance_id
	selected_weapon = str(_instances[instance_id].type)
	return true


## `ps->weapon = WP_NONE; ps->weapon2 = WP_NONE` (g_client.c:2318-2323): overwritten flatly,
## ignoring reloads and firing locks, and idempotent. A mounted Gatling is left alone.
func holster() -> void:
	if _mount != null:
		return
	if selected_weapon.is_empty() and selected_instance_id.is_empty():
		return
	_leave_selection()
	selected_weapon = ""
	selected_instance_id = ""


func select_weapon(id: String) -> bool:
	var next_id: String = _canonical_id(id)
	if next_id.is_empty() or not alive or not owns(next_id):
		return false
	var ids := instance_ids(next_id)
	return not ids.is_empty() and select_instance(ids[0])


func set_scope_carried(value: bool) -> void:
	_scope_carried = value
	for state: RefCounted in _all_states():
		if state.has_method("set_scope_available"):
			state.set_scope_available(value)


## BUTTON_USE_HOLDABLE; the state takes its own edge, so the same value may come every tick.
func set_holdable_held(value: bool) -> void:
	var state: RefCounted = selected_state()
	if state != null and state.has_method("set_holdable_held"):
		state.set_holdable_held(value)


func _all_states() -> Array[RefCounted]:
	var states: Array[RefCounted] = []
	for state: RefCounted in _states.values():
		states.append(state)
	for instance: Dictionary in _instances.values():
		var state: RefCounted = instance.state
		if state != null and not states.has(state):
			states.append(state)
	return states


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if elapsed_ms < 0 or not alive:
		return events
	var state: RefCounted = selected_state()
	if state == null:
		return events
	if _dual != null:
		var dual_events: Array[Dictionary] = _dual.step(elapsed_ms, primary, alternate, reload_held)
		_sync_pistol_reserve(int(_dual.reserve))
		return dual_events
	var raw_events: Array[Dictionary] = state.step(elapsed_ms, primary, alternate, reload_held)
	if traits.is_pistol(selected_weapon):
		_sync_pistol_reserve(int(state.reserve))
	elif _economy_inventory and traits.has_ammo_family(selected_weapon):
		_ammo[traits.ammo_family(selected_weapon)] = int(state.reserve)
		_sync_economy_reserves()
	if bool(_firing_locks.get(selected_weapon, false)) and int(state.cooldown_ms) <= 0:
		_firing_locks[selected_weapon] = false
	for raw_event: Dictionary in raw_events:
		var event: Dictionary = raw_event.duplicate(true)
		var kind: String = str(event.get("kind", ""))
		if kind in ["shot", "melee", "dry_fire"]:
			_firing_locks[selected_weapon] = true
		elif kind in ["reload_started", "mode_changed", "deploy_started", "undeploy_started", "ignite"]:
			# It may start on the tick that expires a firing timer, and replaces that lock
			# even with its own timer running, as the source's WEAPON_FIRING check does.
			_firing_locks[selected_weapon] = false
		if not event.has("weapon_id"):
			event["weapon_id"] = traits.source_id(selected_weapon)
		event["selected_weapon"] = selected_weapon
		event["instance_id"] = selected_instance_id
		events.append(event)
	return events


## snapshot()'s `dual_wield` without building the snapshot, which is too dear to ask every tick.
func is_dual_wield() -> bool:
	return _dual != null


func snapshot() -> Dictionary:
	var weapons: Array[Dictionary] = []
	for id: String in _loadout_ids:
		var state: RefCounted = state_for_instance(selected_instance_id) if selected_weapon == id else weapon_state(id)
		if state == null:
			state = _states[id]
		var source_id: String = traits.source_id(id)
		var recipe: Dictionary = _recipes.get(source_id, {})
		var held: bool = owns(id) or (id == _mount_id and _mount != null)
		weapons.append({
			"id": id,
			"weapon_id": source_id,
			"display_name": str(recipe.get("display_name", id)),
			"owned": held,
			"copies": count(id),
			"loaded": int(state.loaded) if held else 0,
			"reserve": int(state.reserve) if held else 0,
			"reloading": bool(state.reloading),
			"cooldown_ms": int(state.cooldown_ms),
			"action_state": _action_state(id, state),
			"instances": _instance_snapshots(id),
		})
	var selected: RefCounted = selected_state()
	return {
		"selected_weapon": selected_weapon,
		"selected_id": selected_weapon,
		"scope_carried": _scope_carried,
		"scope_fitted": selected != null and selected.has_method("is_scope_fitted") and bool(selected.is_scope_fitted()),
		"scoped": selected != null and selected.has_method("is_scoped") and bool(selected.is_scoped()),
		"scope_transition": str(selected.scope_transition()) if selected != null and selected.has_method("scope_transition") else "",
		"selected_instance_id": selected_instance_id,
		"dual_wield": _dual != null,
		"mounted": _mount != null,
		"dual": _dual.snapshot() if _dual != null else {},
		"bullet_reserve": _bullet_reserve,
		"alive": alive,
		"switch_block_reason": switch_block_reason(),
		"weapons": weapons,
	}


## The part of snapshot() a bot's weapon choice reads, by snapshot()'s own expressions,
## with only the owned rows: `choose` treats a missing row as an unowned one.
func choice_view() -> Dictionary:
	var weapons: Array[Dictionary] = []
	for id: String in _loadout_ids:
		var held: bool = owns(id) or (id == _mount_id and _mount != null)
		if not held:
			continue
		var state: RefCounted = state_for_instance(selected_instance_id) if selected_weapon == id else weapon_state(id)
		if state == null:
			state = _states[id]
		var instances: Array[Dictionary] = []
		for instance_id: String in instance_ids(id):
			instances.append({"instance_id": instance_id})
		weapons.append({
			"id": id,
			"owned": true,
			"loaded": int(state.loaded),
			"reserve": int(state.reserve),
			"instances": instances,
		})
	return {
		"selected_weapon": selected_weapon,
		"selected_instance_id": selected_instance_id,
		"dual_wield": _dual != null,
		"switch_block_reason": switch_block_reason(),
		"weapons": weapons,
	}


## Contract: `ArsenalCombat.bindings_for_snapshot(bindings_view())` equals it on snapshot()
## for every state, so the aim step need not build the full report each tick.
func bindings_view() -> Dictionary:
	var weapons: Array[Dictionary] = []
	var selected_weapon_id: String = ""
	var dual: Dictionary = {}
	if _dual != null:
		for hand: String in [DualState.HAND_LEFT, DualState.HAND_RIGHT]:
			var hand_state: RefCounted = _dual.state_for_hand(hand)
			if hand_state == null:
				dual[hand] = {}
				continue
			var action_reason: String = _dual.fire_block_reason(hand)
			dual[hand] = {
				"instance_id": _dual.instance_id_for_hand(hand),
				"weapon_id": _dual.source_id_for_hand(hand),
				"action_state": action_reason if not action_reason.is_empty() else "ready",
			}
	elif not traits.source_id(selected_weapon).is_empty():
		selected_weapon_id = traits.source_id(selected_weapon)
		var state: RefCounted = state_for_instance(selected_instance_id)
		if state == null:
			state = _states[selected_weapon]
		weapons.append({"id": selected_weapon, "weapon_id": selected_weapon_id, "action_state": _action_state(selected_weapon, state)})
	return {
		"selected_weapon": selected_weapon,
		"selected_weapon_id": selected_weapon_id,
		"selected_instance_id": selected_instance_id,
		"dual_wield": _dual != null,
		"dual": dual,
		"weapons": weapons,
	}


func switch_block_reason() -> String:
	if not alive:
		return "dead"
	if _dual != null:
		return str(_dual.switch_block_reason())
	var state: RefCounted = selected_state()
	if state == null:
		return ""
	# A reload that can be cancelled (Remington, Winchester) is cleared on departure instead.
	if bool(state.reloading) and not state.can_cancel_reload():
		return "reloading"
	var busy: String = str(state.busy_reason())
	if not busy.is_empty():
		return busy
	if _firing_lock_active(selected_weapon, state):
		return "firing"
	return ""


func on_death() -> void:
	if not alive:
		return
	leave_mount()
	alive = false
	if _dual != null:
		_dual.cancel_actions()
		_sync_pistol_reserve(int(_dual.reserve))
	# Death cancels actions but does not refill: reset, then restore the ammunition.
	for instance: Dictionary in _instances.values():
		var state: RefCounted = instance.state
		var loaded: int = int(state.loaded)
		var reserve: int = int(state.reserve)
		var shots_fired: int = int(state.shots_fired)
		state.reset()
		state.loaded = loaded
		state.reserve = reserve
		state.shots_fired = shots_fired
	_firing_locks.clear()
	for id: String in _loadout_ids:
		_firing_locks[id] = false


func on_respawn() -> void:
	alive = true
	reset()


func reset() -> void:
	# Sandbox rule, a deliberate deviation: one full instance of each type. The source
	# economy must be chosen explicitly.
	_dual = null
	_mount = null
	_mount_return = ""
	_mount_source_id = ""
	_economy_inventory = false
	_ammo = {"bullets": 24, "cartridges": 12, "sharps": 12, "shells": 12, "gatling": 2}
	_instances.clear()
	for state: RefCounted in _states.values():
		state.reset()
	for id: String in _loadout_ids:
		_firing_locks[id] = false
		_owned_counts[id] = 1
		_instances[id + ":1"] = {"type": id, "state": _states[id]}
	alive = true
	selected_weapon = "remington"
	selected_instance_id = "remington:1"
	# The reset forgot the scope; keep the states agreeing with what was last told.
	set_scope_carried(_scope_carried)
	_sync_pistol_reserve(int(_states.remington.reserve))


func _leave_selection() -> void:
	if traits.is_pistol(selected_weapon):
		_sync_pistol_reserve(int(selected_state().reserve))
	if _dual != null:
		_dual.cancel_actions()
		_dual = null
	else:
		_cancel_departing_reload()


func _sync_pistol_reserve(value: int) -> void:
	_bullet_reserve = maxi(0, value)
	_ammo.bullets = _bullet_reserve
	if _dual != null:
		_dual.reserve = _bullet_reserve
	for instance: Dictionary in _instances.values():
		if traits.is_pistol(str(instance.type)):
			instance.state.reserve = _bullet_reserve


func _instance_snapshots(id: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for instance_id: String in instance_ids(id):
		var state := state_for_instance(instance_id)
		result.append({"instance_id": instance_id, "type": id, "loaded": int(state.loaded), "reserve": int(state.reserve), "equipped": instance_id == selected_instance_id or (_dual != null and instance_id == _dual.right_instance_id)})
	return result


## Survives reset(), so the host opening the next match can avoid rewinding it.
func next_instance_serial() -> int:
	return _next_instance_serial


## A value projection, empty in the sandbox; the host overlays wallet, equipment and profile.
func export_economy_inventory() -> Dictionary:
	if not _economy_inventory:
		return {}
	var pistols: Array[Dictionary] = []
	var special: Dictionary = {}
	var consumables := {}
	for type: String in _consumable_ids:
		consumables[type] = 0
	for instance_id: String in _instances:
		var instance: Dictionary = _instances[instance_id]
		var type: String = instance.type
		var row := {"instance_id": instance_id, "type": type, "loaded": int(instance.state.loaded)}
		if traits.is_pistol(type):
			pistols.append(row)
		elif traits.is_consumable(type):
			consumables[type] = int(instance.state.loaded)
		else:
			special = row
	var deployed := not special.is_empty() and str(special.type) == _mount_id and bool(state_for_instance(str(special.instance_id)).deployed)
	return {"pistols": pistols, "special": special, "consumables": consumables,
		"ammo": _ammo.duplicate(true), "selected_weapon": selected_weapon,
		"selected_instance_id": "" if traits.is_consumable(selected_weapon) else selected_instance_id,
		"deployed_gatling": deployed, "next_instance_serial": _next_instance_serial,
		"equipped_left_instance_id": str(_dual.left_instance_id) if _dual != null else "",
		"equipped_right_instance_id": str(_dual.right_instance_id) if _dual != null else ""}


## For a new match or respawn only, never a buy: it cancels actions and replaces the gear.
func initialize_economy_inventory(after: Dictionary) -> Dictionary:
	return _apply_economy_inventory(after, true)


## The host commits the wallet only if this succeeds. Every field of `before` must still
## hold, so a shot, reload or buy in between cannot restore spent rounds.
func apply_economy_inventory(before: Dictionary, after: Dictionary) -> Dictionary:
	if not _economy_inventory:
		return _inventory_result("economy_inventory_uninitialized")
	var current := export_economy_inventory()
	var stale: String = EconomyInventoryCheck.stale_field(before, current)
	if not stale.is_empty():
		return _inventory_result("stale_inventory_%s" % stale)
	if before.get("alive") != alive or after.get("alive") != alive:
		return _inventory_result("stale_life_state")
	return _apply_economy_inventory(after, false)


func _apply_economy_inventory(after: Dictionary, initialize: bool) -> Dictionary:
	var error := _validate_economy_inventory(after, initialize)
	if not error.is_empty():
		return _inventory_result(error)
	if int(after.next_instance_serial) < _next_instance_serial:
		return _inventory_result("instance_serial_rewind")
	var desired: Dictionary = {}
	for row: Dictionary in after.pistols:
		desired[str(row.instance_id)] = row
	if not after.special.is_empty():
		desired[str(after.special.instance_id)] = after.special
	for type: String in _consumable_ids:
		# An empty selected throwable keeps its state so its release can finish.
		if int(after.consumables[type]) > 0 or (not initialize and str(after.selected_weapon) == type and _instances.has("consumable:" + type)):
			desired["consumable:" + type] = {"instance_id": "consumable:" + type, "type": type, "loaded": int(after.consumables[type])}
	var next_selected: String = str(after.selected_instance_id)
	if traits.is_consumable(str(after.selected_weapon)):
		next_selected = "consumable:" + str(after.selected_weapon)
	var left: String = str(after.get("equipped_left_instance_id", ""))
	var right: String = str(after.get("equipped_right_instance_id", ""))
	var current_left: String = str(_dual.left_instance_id) if _dual != null else ""
	var current_right: String = str(_dual.right_instance_id) if _dual != null else ""
	var change_selection := next_selected != selected_instance_id or left != current_left or right != current_right
	if not initialize:
		if not alive:
			return _inventory_result("dead")
		if change_selection and not switch_block_reason().is_empty():
			return _inventory_result("switch_%s" % switch_block_reason())
		for instance_id: String in desired:
			if not _instances.has(instance_id):
				if instance_id.begins_with("weapon-") and int(instance_id.trim_prefix("weapon-")) < _next_instance_serial:
					return _inventory_result("reused_instance_id")
				continue
			if str(_instances[instance_id].type) != str(desired[instance_id].type):
				return _inventory_result("instance_type_changed")
			# A buy never rewrites a kept gun's cylinder, which also protects a reload.
			if not traits.is_consumable(str(desired[instance_id].type)) and int(desired[instance_id].loaded) != int(_instances[instance_id].state.loaded):
				return _inventory_result("retained_cylinder_changed")
		if bool(after.deployed_gatling) != bool(export_economy_inventory().deployed_gatling):
			return _inventory_result("deployment_changed")
	# Allocate/validate all prospective state before the first live mutation.
	var prepared: Dictionary = {}
	for instance_id: String in desired:
		var row: Dictionary = desired[instance_id]
		var state: RefCounted = state_for_instance(instance_id) if not initialize else null
		if state == null:
			state = _create_state(str(row.type))
		prepared[instance_id] = {"type": str(row.type), "state": state}
	var pair: RefCounted = null
	if not left.is_empty() and (initialize or change_selection):
		# Its constructor syncs reserves, so it is validated on fresh states.
		pair = DualState.new(_create_state(str(desired[left].type)), _create_state(str(desired[right].type)), str(desired[left].type), str(desired[right].type), _recipe_for(str(desired[left].type)), _recipe_for(str(desired[right].type)), int(after.ammo.bullets))
		if not pair.is_valid():
			return _inventory_result("invalid_dual_recipes")
	if initialize:
		on_death()
		_dual = null
		_mount = null
		_mount_return = ""
		_mount_source_id = ""
		_firing_locks.clear()
	elif change_selection:
		_leave_selection()
	_instances = prepared
	_economy_inventory = true
	_next_instance_serial = int(after.next_instance_serial)
	_ammo = after.ammo.duplicate(true)
	for id: String in _loadout_ids:
		_owned_counts[id] = 0
	for instance_id: String in _instances:
		var instance: Dictionary = _instances[instance_id]
		instance.state.loaded = int(desired[instance_id].loaded)
		_owned_counts[instance.type] = int(_owned_counts[instance.type]) + 1
	selected_weapon = str(after.selected_weapon)
	selected_instance_id = next_selected
	alive = bool(after.alive)
	if pair != null:
		pair.left_state = state_for_instance(left)
		pair.right_state = state_for_instance(right)
		pair.left_instance_id = left
		pair.right_instance_id = right
		_dual = pair
	if initialize and bool(after.deployed_gatling):
		state_for_instance(str(after.special.instance_id)).deployed = true
	_sync_economy_reserves()
	return _inventory_result("")


func _validate_economy_inventory(value: Dictionary, initialize: bool) -> String:
	var kept_throwable: String = selected_weapon if not initialize and _economy_inventory else ""
	var capacity: Callable = func(type: String) -> int: return int(_create_state(type).loaded)
	return EconomyInventoryCheck.refusal(value, traits, _mount_id, AMMO_CAPS, capacity, kept_throwable)


func _sync_economy_reserves() -> void:
	_sync_pistol_reserve(int(_ammo.bullets))
	for instance: Dictionary in _instances.values():
		if traits.has_ammo_family(str(instance.type)):
			instance.state.reserve = int(_ammo[traits.ammo_family(str(instance.type))])


func _inventory_result(reason: String) -> Dictionary:
	return {"accepted": reason.is_empty(), "reason": reason}


func _create_state(id: String) -> RefCounted:
	var state: RefCounted = _build_state(id)
	if state != null and _scope_carried and state.has_method("set_scope_available"):
		state.set_scope_available(true)
	return state


func _build_state(id: String) -> RefCounted:
	var kind: String = traits.state_kind(id)
	if kind.is_empty():
		assert(false, "Unsupported loadout id: %s" % id)
		return null
	return WeaponStateFactory.build(kind, _recipe_for(id))


func _recipe_for(id: String) -> Dictionary:
	var recipe: Dictionary = _recipes.get(traits.source_id(id), {})
	assert(not recipe.is_empty(), "Missing injected recipe: %s" % traits.source_id(id))
	return recipe


## Two Gatlings would be two mounts: the first is kept and the second reported.
func _find_mount_id() -> String:
	var found: String = ""
	for id: String in _loadout_ids:
		if traits.state_kind(id) != WeaponStateFactory.GatlingState.STATE_KIND:
			continue
		if not found.is_empty():
			push_error("LoadoutState: '%s' and '%s' are both Gatlings; only '%s' can be mounted" % [found, id, found])
			return found
		found = id
	return found


## Ids between WP_NONE and the mount by `source_index`, highest first, as g_sg_utils.c:269 walks them.
func _derive_leave_order() -> Array[String]:
	var ceiling: int = traits.source_index(_mount_id) if not _mount_id.is_empty() else 0
	var order: Array[String] = []
	for id: String in _loadout_ids:
		var index: int = traits.source_index(id)
		if index > 0 and index < ceiling:
			order.append(id)
	order.sort_custom(func(a: String, b: String) -> bool: return traits.source_index(a) > traits.source_index(b))
	return order


func _canonical_id(id: String) -> String:
	if not traits.source_id(id).is_empty():
		return id
	return traits.short_id_of(id)


func _cancel_departing_reload() -> void:
	var state: RefCounted = selected_state()
	if state == null or not state.can_cancel_reload() or not bool(state.reloading):
		return
	# The source's weapon change clears the reload stage; states offer only reset(), so
	# the ammunition is kept across it.
	var loaded: int = int(state.loaded)
	var reserve: int = int(state.reserve)
	var shots_fired: int = int(state.shots_fired)
	state.reset()
	state.loaded = loaded
	state.reserve = reserve
	state.shots_fired = shots_fired
	_firing_locks[selected_weapon] = false


func _firing_lock_active(id: String, state: RefCounted) -> bool:
	if not bool(_firing_locks.get(id, false)):
		return false
	if int(state.cooldown_ms) <= 0:
		return false
	return true


func _action_state(id: String, state: RefCounted) -> String:
	if not alive:
		return "dead"
	var busy: String = str(state.busy_reason())
	if not busy.is_empty():
		return busy
	if bool(state.reloading):
		return "reloading"
	if int(state.cooldown_ms) > 0:
		return "cooldown"
	return "ready"
