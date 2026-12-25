# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived drop, toss and pickup rules: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/game/bg_misc.c
# BG_CanItemBeGrabbed (2294-2560) and BG_PlayerTouchesItem (2267-2283);
# g_items.c Pickup_Weapon/Ammo/Armor/Powerup and Add_Ammo (124-381);
# g_sg_utils.c G_ThrowWeapon (193-238); g_combat.c TossClientItems (108-266);
# g_cmds.c Cmd_DropWeapon_f (2419-2466); bg_pmove.c:3323-3342 (reselection).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Apply after only on acceptance so drops, tosses, pickups and purchases each update
## the loadout atomically. Geometry uses legacy Z-up units.

const Catalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const Economy = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const RobberyState = preload("res://scripts/domain/modes/robbery_state.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## bg_misc.c:2276-2281: a world-axis box, wider than the player's bounds to ease grabbing.
const TOUCH_MAX_X: float = 44.0
const TOUCH_MIN_X: float = -50.0
const TOUCH_HALF_Y: float = 36.0
const TOUCH_HALF_Z: float = 36.0

## bg_pmove.c:3332 scans down from WP_GATLING, so dynamite and molotov (above it in the
## enum) are never auto-selected.
const RESELECTION_ORDER: Array[String] = [
	"gatling", "winch97", "sawedoff", "remington_gauge", "sharps",
	"lightning", "winchester", "peacemaker", "schofield", "remington", "knife",
]

## g_combat.c:150: the weapon enum upward from WP_KNIFE.
const TOSS_ORDER: Array[String] = [
	"knife", "remington", "schofield", "peacemaker", "winchester", "lightning",
	"sharps", "remington_gauge", "sawedoff", "winch97", "gatling", "dynamite", "molotov",
]

## Matches `DeathmatchEconomy.maximum_money`; a configured economy passes its own in the context.
const DEFAULT_MAXIMUM_MONEY: int = 200

## `ps.powerups[PW_GOLD]`, spelled as `original_hud.gd` reads it.
const MONEYBAG_KEY: String = "gold"


## bg_misc.c BG_PlayerTouchesItem: asymmetric in x, and not rotated with the player.
static func player_touches_item(player_origin: Vector3, item_origin: Vector3) -> bool:
	var offset := player_origin - item_origin
	if offset.x > TOUCH_MAX_X or offset.x < TOUCH_MIN_X:
		return false
	if offset.y > TOUCH_HALF_Y or offset.y < -TOUCH_HALF_Y:
		return false
	if offset.z > TOUCH_HALF_Z or offset.z < -TOUCH_HALF_Z:
		return false
	return true


## "" when it may. Reasons are stable identifiers, not messages: the source prints nothing
## for a refused pickup.
static func can_grab(inventory: Dictionary, item_class: String, context: Dictionary = {}) -> String:
	if not Catalogue.has_class(item_class):
		return "unknown_item"
	if str(inventory.get("profile", "")) != Economy.PROFILE_ECONOMY:
		return "sandbox"
	if bool(inventory.get("spectator", false)):
		return "spectator"
	if not bool(inventory.get("alive", false)):
		return "dead"
	var kind := Catalogue.kind(item_class)
	match kind:
		"weapon":
			return _can_grab_weapon(inventory, item_class)
		"ammo":
			return _can_grab_ammo(inventory, item_class)
		"armor":
			var equipment: Dictionary = inventory.get("equipment", {})
			if int(equipment.get("armor", 0)) >= Economy.BOILER_PLATE:
				return "armor_full"
			return ""
		"powerup":
			var equipment_row: Dictionary = inventory.get("equipment", {})
			var key := Catalogue.equipment(item_class)
			if bool(equipment_row.get(key, false)):
				return "already_owned"
			return ""
		"money":
			# bg_misc.c:2464-2478, two rules: outside Bank Robbery refused at the money cap
			# (`:2476`); inside it refused to a non-robber (`:2473`) or a holder (`:2466-2467`).
			return RobberyState.bag_refusal(
				int(context.get("gametype", Gametype.GT_FFA)),
				int(context.get("session_team", RobberyState.SIDE_NONE)),
				int(context.get("robber_side", RobberyState.SIDE_NONE)),
				carries_moneybag(inventory),
				int(inventory.get("money", 0)),
				int(context.get("maximum_money", DEFAULT_MAXIMUM_MONEY)))
	return "unknown_item"


static func _can_grab_weapon(inventory: Dictionary, item_class: String) -> String:
	var slot := Catalogue.slot(item_class)
	if slot == "consumable":
		# bg_misc.c:2334-2343: refused at maxAmmo, which the belt never doubles.
		var consumables: Dictionary = inventory.get("consumables", {})
		var type := Catalogue.type_id(item_class)
		if int(consumables.get(type, 0)) >= Economy.CONSUMABLE_CAP:
			return "stack_full"
		return ""
	if slot == "pistol":
		# bg_misc.c:2346-2361: a same-type second pistol becomes the akimbo second; a third
		# pistol of any type is refused.
		var pistols: Array = inventory.get("pistols", [])
		if pistols.size() >= 2:
			return "pistols_full"
		return ""
	if slot == "special":
		# bg_misc.c:2364-2370: any WPS_GUN refuses any other, the same gun included. A
		# Gatling standing built in the world holds the slot too.
		if bool(inventory.get("deployed_gatling", false)):
			return "special_full"
		var special: Dictionary = inventory.get("special", {})
		if not special.is_empty():
			return "special_full"
		return ""
	return "unknown_item"


static func _can_grab_ammo(inventory: Dictionary, item_class: String) -> String:
	var key := Catalogue.ammo_key(item_class)
	if Catalogue.slot(item_class) == "consumable":
		# Deviation: the grab bound equals Add_Ammo's clamp, not the source's belted 20.
		var consumables: Dictionary = inventory.get("consumables", {})
		if int(consumables.get(key, 0)) >= Economy.CONSUMABLE_CAP:
			return "stack_full"
		return ""
	var ammo: Dictionary = inventory.get("ammo", {})
	if not ammo.has(key):
		return "unknown_item"
	if int(ammo.get(key, 0)) >= _ammo_cap(inventory, key):
		return "ammo_full"
	return ""


## g_items.c:254-302: the belt doubles every reserve pool. Dynamite is a consumable stack
## and never reaches this.
static func _ammo_cap(inventory: Dictionary, ammo_key: String) -> int:
	var equipment: Dictionary = inventory.get("equipment", {})
	var multiplier := 2 if bool(equipment.get("belt", false)) else 1
	return int(Economy.NORMAL_AMMO_CAPS.get(ammo_key, 0)) * multiplier


## `item` is {class, count}. Nothing is auto-selected or auto-swapped: a full inventory
## walks over the item.
static func grab(inventory: Dictionary, item: Dictionary, context: Dictionary = {}) -> Dictionary:
	var item_class := str(item.get("class", ""))
	var reason := can_grab(inventory, item_class, context)
	if not reason.is_empty():
		return _reject(inventory, reason)
	var quantity := Catalogue.quantity_of(item_class, int(item.get("count", 0)))
	var after: Dictionary = inventory.duplicate(true)
	var effects := {
		"item_class": item_class,
		"kind": Catalogue.kind(item_class),
		"requested_quantity": quantity,
		"granted_quantity": 0,
		"instance_id": "",
	}
	match Catalogue.kind(item_class):
		"weapon":
			_grab_weapon(after, item_class, quantity, effects)
		"ammo":
			_grab_ammo(after, item_class, quantity, effects)
		"armor":
			var armor := int(after.equipment.get("armor", 0))
			var granted := mini(Economy.BOILER_PLATE, armor + quantity)
			after.equipment.armor = granted
			effects.granted_quantity = granted - armor
		"powerup":
			_grab_powerup(after, item_class, effects)
		"money":
			var cap := int(context.get("maximum_money", DEFAULT_MAXIMUM_MONEY))
			var money := int(after.get("money", 0))
			# g_items.c:124-128: in Bank Robbery the bag pays a flat ten whatever its count
			# and sets the powerup; elsewhere it pays what it carries and sets nothing.
			if int(context.get("gametype", Gametype.GT_FFA)) == Gametype.GT_BR:
				after.money = mini(cap, money + RobberyState.BAG_PICKUP_MONEY)
				after.equipment[MONEYBAG_KEY] = true
				effects.granted_quantity = int(after.money) - money
				effects["moneybag"] = true
			else:
				after.money = mini(cap, money + quantity)
				effects.granted_quantity = int(after.money) - money
	return _accept(inventory, after, effects)


static func _grab_weapon(after: Dictionary, item_class: String, quantity: int, effects: Dictionary) -> void:
	var slot := Catalogue.slot(item_class)
	if slot == "consumable":
		_merge_stack(after, Catalogue.type_id(item_class), quantity, effects)
		return
	# g_items.c Pickup_Weapon: rounds clamped to the magazine. Reserve, reload phase,
	# cooldown and pairing never travel with a gun.
	var loaded := mini(quantity, Catalogue.clip_size(item_class))
	var instance := _allocate_instance(after, Catalogue.type_id(item_class), loaded)
	if slot == "pistol":
		var pistols: Array = after.pistols
		pistols.append(instance)
	else:
		after.special = instance
	effects.instance_id = str(instance.instance_id)
	effects.granted_quantity = loaded


static func _grab_ammo(after: Dictionary, item_class: String, quantity: int, effects: Dictionary) -> void:
	var key := Catalogue.ammo_key(item_class)
	if Catalogue.slot(item_class) == "consumable":
		_merge_stack(after, key, quantity, effects)
		return
	var ammo: Dictionary = after.ammo
	var before_value := int(ammo.get(key, 0))
	var granted := mini(_ammo_cap(after, key), before_value + quantity)
	ammo[key] = granted
	effects.granted_quantity = granted - before_value


static func _merge_stack(after: Dictionary, type_id: String, quantity: int, effects: Dictionary) -> void:
	var consumables: Dictionary = after.consumables
	var before_value := int(consumables.get(type_id, 0))
	var granted := mini(Economy.CONSUMABLE_CAP, before_value + quantity)
	consumables[type_id] = granted
	effects.granted_quantity = granted - before_value


static func _grab_powerup(after: Dictionary, item_class: String, effects: Dictionary) -> void:
	var key := Catalogue.equipment(item_class)
	after.equipment[key] = true
	effects.granted_quantity = 1
	if key != "belt":
		return
	# g_items.c Pickup_Powerup.
	var ammo: Dictionary = after.ammo
	for ammo_key: String in Economy.AMMO_KEYS:
		ammo[ammo_key] = int(Economy.NORMAL_AMMO_CAPS[ammo_key]) * 2


## Drops the held weapon (Cmd_DropWeapon_f). `context` carries what the snapshot lacks:
## `firing`, `reloading` and `no_drop_mode` (Duel).
static func plan_drop(inventory: Dictionary, context: Dictionary = {}) -> Dictionary:
	if str(inventory.get("profile", "")) != Economy.PROFILE_ECONOMY:
		return _reject(inventory, "sandbox")
	if bool(inventory.get("spectator", false)):
		return _reject(inventory, "spectator")
	if not bool(inventory.get("alive", false)):
		return _reject(inventory, "dead")
	if bool(context.get("no_drop_mode", false)):
		return _reject(inventory, "no_drop_mode")
	if bool(inventory.get("deployed_gatling", false)):
		return _reject(inventory, "mounted")
	if bool(context.get("firing", false)):
		return _reject(inventory, "firing")
	if bool(context.get("reloading", false)):
		return _reject(inventory, "reloading")
	var choice := _drop_choice(inventory)
	if choice.is_empty():
		return _reject(inventory, "not_droppable")

	var after: Dictionary = inventory.duplicate(true)
	var item_class := Catalogue.class_for_weapon(str(choice.type))
	# g_sg_utils.c:230,234: no magazine clamp here; only the death toss clamps (g_combat.c:191).
	var item := {"class": item_class, "count": Catalogue.count_for(int(choice.loaded))}
	if str(choice.slot) == "pistol":
		var pistols: Array = after.pistols
		pistols.remove_at(int(choice.index))
	else:
		after.special = {}
	_clear_equipped(after, str(choice.instance_id))
	_reselect(after)
	var effects := {
		"item": item,
		"dropped_instance_id": str(choice.instance_id),
		"dropped_type": str(choice.type),
		"selected_weapon": str(after.selected_weapon),
		"selected_instance_id": str(after.selected_instance_id),
	}
	return _accept(inventory, after, effects)


## Empty when nothing may be dropped: no weapon, or a knife, dynamite or molotov in hand.
static func _drop_choice(inventory: Dictionary) -> Dictionary:
	var pistols: Array = inventory.get("pistols", [])
	var left := str(inventory.get("equipped_left_instance_id", ""))
	var right := str(inventory.get("equipped_right_instance_id", ""))
	if not left.is_empty() and not right.is_empty() and left != right:
		var akimbo := _akimbo_choice(pistols, left, right)
		if not akimbo.is_empty():
			return akimbo
	var selected := str(inventory.get("selected_instance_id", ""))
	for index: int in range(pistols.size()):
		var pistol: Dictionary = pistols[index]
		if str(pistol.instance_id) == selected:
			return {
				"slot": "pistol", "index": index, "instance_id": selected,
				"type": str(pistol.type), "loaded": int(pistol.loaded),
			}
	var special: Dictionary = inventory.get("special", {})
	if not special.is_empty() and str(special.get("instance_id", "")) == selected:
		return {
			"slot": "special", "index": -1, "instance_id": selected,
			"type": str(special.type), "loaded": int(special.loaded),
		}
	return {}


## Different types drop the lower source enum (g_cmds.c:2440); a same-kind pair drops the
## emptier, as G_ThrowWeapon swaps the fuller into the primary slot (g_sg_utils.c:218-224).
## A tie drops the secondary holster, the later array row.
static func _akimbo_choice(pistols: Array, left: String, right: String) -> Dictionary:
	var rows: Array[int] = []
	for index: int in range(pistols.size()):
		var pistol: Dictionary = pistols[index]
		var instance := str(pistol.instance_id)
		if instance == left or instance == right:
			rows.append(index)
	if rows.size() != 2:
		return {}
	var first: Dictionary = pistols[rows[0]]
	var second: Dictionary = pistols[rows[1]]
	var chosen := rows[0]
	if str(first.type) != str(second.type):
		var first_rank := Economy.PISTOL_TYPES.find(str(first.type))
		var second_rank := Economy.PISTOL_TYPES.find(str(second.type))
		chosen = rows[0] if first_rank <= second_rank else rows[1]
	elif int(second.loaded) <= int(first.loaded):
		chosen = rows[1]
	var picked: Dictionary = pistols[chosen]
	return {
		"slot": "pistol", "index": chosen, "instance_id": str(picked.instance_id),
		"type": str(picked.type), "loaded": int(picked.loaded),
	}


## `items` come in source toss order with a 1-based `fan_step` for `ItemFlight.toss_launch`;
## a lit held throwable leaves in `projectiles` as a missile.
static func plan_death_toss(inventory: Dictionary, context: Dictionary = {}) -> Dictionary:
	if str(inventory.get("profile", "")) != Economy.PROFILE_ECONOMY:
		return _reject(inventory, "sandbox")
	if bool(context.get("no_drop_mode", false)):
		return _reject(inventory, "no_drop_mode")
	if bool(context.get("in_no_drop_volume", false)):
		return _reject(inventory, "no_drop_volume")

	var after: Dictionary = inventory.duplicate(true)
	var items: Array[Dictionary] = []
	var projectiles: Array[Dictionary] = []
	var fan_step := 0
	var held := str(inventory.get("selected_weapon", ""))
	var lit := bool(context.get("lit", false))
	var pistols: Array = inventory.get("pistols", [])
	var special: Dictionary = inventory.get("special", {})
	var consumables: Dictionary = inventory.get("consumables", {})

	for type_id: String in TOSS_ORDER:
		var item_class := Catalogue.class_for_weapon(type_id)
		if Catalogue.slot(item_class) == "consumable":
			var stack := int(consumables.get(type_id, 0))
			if stack <= 0:
				continue
			# Port choice: an unlit one drops as a plain item (see the design document).
			if lit and type_id == held and type_id != "knife":
				projectiles.append({"type_id": type_id, "count": 1})
				if stack <= 1:
					continue
				stack -= 1
			fan_step += 1
			# g_combat.c:188-190: the whole stack, unclamped.
			items.append({"class": item_class, "count": Catalogue.count_for(stack), "fan_step": fan_step})
			continue
		if Catalogue.slot(item_class) == "special":
			if special.is_empty() or str(special.get("type", "")) != type_id:
				continue
			# g_combat.c:154-156: a gun standing built in the world is not tossed.
			if type_id == "gatling" and bool(inventory.get("deployed_gatling", false)):
				continue
			fan_step += 1
			items.append(_weapon_toss(item_class, int(special.loaded), fan_step))
			continue
		for pistol: Dictionary in pistols:
			if str(pistol.type) != type_id:
				continue
			fan_step += 1
			items.append(_weapon_toss(item_class, int(pistol.loaded), fan_step))

	# g_combat.c:212-243: the only powerup dropped is `PW_GOLD`, with `count = 1`.
	# Divergence: the bag continues the weapons' fan instead of the source's reset fan.
	if carries_moneybag(inventory):
		fan_step += 1
		items.append({"class": "item_money", "count": Catalogue.count_for(1), "fan_step": fan_step})
		after.equipment[MONEYBAG_KEY] = false

	# g_combat.c:255-265.
	var equipment: Dictionary = inventory.get("equipment", {})
	var armor := int(equipment.get("armor", 0))
	if armor > 0:
		fan_step += 1
		items.append({"class": "item_boiler_plate", "count": Catalogue.count_for(armor), "fan_step": fan_step})

	# Cash, scope, belt and every reserve pool stay with the player.
	after.pistols = []
	after.special = {}
	after.consumables = {"knife": 0, "dynamite": 0, "molotov": 0}
	after.equipment.armor = 0
	after.equipped_left_instance_id = ""
	after.equipped_right_instance_id = ""
	after.selected_weapon = ""
	after.selected_instance_id = ""
	var effects := {"items": items, "projectiles": projectiles, "fan_steps": fan_step}
	var result := _accept(inventory, after, effects)
	result.items = items
	result.projectiles = projectiles
	return result


## g_combat.c:191-196.
static func _weapon_toss(item_class: String, loaded: int, fan_step: int) -> Dictionary:
	var carried := mini(loaded, Catalogue.clip_size(item_class))
	return {"class": item_class, "count": Catalogue.count_for(carried), "fan_step": fan_step}


## `ps.powerups[PW_GOLD]`, in the equipment dictionary with the other powerups. Read it only
## here: an older snapshot lacks the key, which the economy validator allows.
static func carries_moneybag(inventory: Dictionary) -> bool:
	var equipment: Dictionary = inventory.get("equipment", {})
	return bool(equipment.get(MONEYBAG_KEY, false))


## `g_client.c:2167` clears `PW_GOLD` on every spawn, in every gametype, died or not.
static func cleared_moneybag(inventory: Dictionary) -> Dictionary:
	var after: Dictionary = inventory.duplicate(true)
	var equipment: Dictionary = after.get("equipment", {})
	equipment[MONEYBAG_KEY] = false
	return after


## bg_pmove.c:3330-3340. Empty-handed when nothing is left.
static func _reselect(after: Dictionary) -> void:
	var pistols: Array = after.pistols
	var special: Dictionary = after.special
	var consumables: Dictionary = after.consumables
	for type_id: String in RESELECTION_ORDER:
		if not special.is_empty() and str(special.get("type", "")) == type_id:
			after.selected_weapon = type_id
			after.selected_instance_id = str(special.instance_id)
			return
		for pistol: Dictionary in pistols:
			if str(pistol.type) == type_id:
				after.selected_weapon = type_id
				after.selected_instance_id = str(pistol.instance_id)
				return
		if type_id == "knife" and int(consumables.get("knife", 0)) > 0:
			after.selected_weapon = "knife"
			after.selected_instance_id = ""
			return
	after.selected_weapon = ""
	after.selected_instance_id = ""


static func _clear_equipped(after: Dictionary, instance_id: String) -> void:
	if str(after.get("equipped_left_instance_id", "")) == instance_id:
		after.equipped_left_instance_id = ""
	if str(after.get("equipped_right_instance_id", "")) == instance_id:
		after.equipped_right_instance_id = ""


## A picked-up gun is a fresh instance and never reuses an id.
static func _allocate_instance(after: Dictionary, type_id: String, loaded: int) -> Dictionary:
	var serial := int(after.get("next_instance_serial", 1))
	after.next_instance_serial = serial + 1
	return {"instance_id": "weapon-%d" % serial, "type": type_id, "loaded": loaded}


static func _accept(before: Dictionary, after: Dictionary, effects: Dictionary) -> Dictionary:
	return {"accepted": true, "reason": "", "before": before, "after": after, "effects": effects}


static func _reject(before: Dictionary, reason: String) -> Dictionary:
	return {
		"accepted": false, "reason": reason, "before": before,
		"after": before.duplicate(true), "effects": {}, "items": [], "projectiles": [],
	}
