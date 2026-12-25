# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, 633725a6276cf2ab1be878d37fde0c953e79668a;
# Cmd_BuyItem_f, pickup handlers, ClientSpawn and player_die.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
class_name DeathmatchEconomy
extends RefCounted

## Plan Cmd_BuyItem_f, pickups, ClientSpawn and kill rewards from caller-supplied facts.
## Apply after only for accepted operations.

const PROFILE_ECONOMY := "source_dm_economy"
const PROFILE_SANDBOX := "sandbox_all_weapons"
## The sandbox (all thirteen guns) is single-player and fixtures only; every multiplayer
## route sends this profile and refuses the sandbox by name.
const NETWORK_PROFILE := PROFILE_ECONOMY

## Only `quarter()`, the source's truncating `/ 4`, is read from it.
const RoundSettlement = preload("res://scripts/domain/modes/round_settlement.gd")

const EconomySnapshot = preload("res://scripts/domain/loadouts/economy_snapshot.gd")
const PISTOL_TYPES: Array[String] = EconomySnapshot.PISTOL_TYPES
const SPECIAL_TYPES: Array[String] = EconomySnapshot.SPECIAL_TYPES
const CONSUMABLE_TYPES: Array[String] = EconomySnapshot.CONSUMABLE_TYPES
const AMMO_KEYS: Array[String] = EconomySnapshot.AMMO_KEYS
const NORMAL_AMMO_CAPS := EconomySnapshot.NORMAL_AMMO_CAPS
const CONSUMABLE_CAP := EconomySnapshot.CONSUMABLE_CAP
const BOILER_PLATE := EconomySnapshot.BOILER_PLATE
const SPECIAL_DATA := EconomySnapshot.SPECIAL_DATA

# bg_misc.c:1597-2110, positive-price rows only. `grant_quantity` is what is granted when
# the buy path converts a weapon row to another pickup.
const BUY_CATALOGUE: Array[Dictionary] = [
	{"item_id": "item_boiler_plate", "display_name": "Boiler Plate", "category": "equipment", "kind": "armor", "price": 15, "quantity": BOILER_PLATE},
	{"item_id": "item_scope", "display_name": "Scope", "category": "equipment", "kind": "powerup", "equipment": "scope", "price": 15, "quantity": 0, "grant_quantity": 1},
	{"item_id": "item_belt", "display_name": "Ammunition Belt", "category": "equipment", "kind": "powerup", "equipment": "belt", "price": 10, "quantity": 0, "grant_quantity": 1},
	{"item_id": "weapon_winch66", "display_name": "Winchester 1866", "category": "rifle", "kind": "special", "type_id": "winchester", "price": 25, "quantity": 12},
	{"item_id": "weapon_lightning", "display_name": "Colt Lightning", "category": "rifle", "kind": "special", "type_id": "lightning", "price": 30, "quantity": 12},
	{"item_id": "weapon_sharps", "display_name": "Sharps Rifle", "category": "rifle", "kind": "special", "type_id": "sharps", "price": 40, "quantity": 1},
	{"item_id": "weapon_gatling", "display_name": "Gatling Gun", "category": "automatic", "kind": "special", "type_id": "gatling", "price": 53, "quantity": 25},
	{"item_id": "weapon_remington58", "display_name": "Remington58", "category": "pistol", "kind": "pistol", "type_id": "remington", "price": 15, "quantity": 6},
	{"item_id": "weapon_schofield", "display_name": "S&W Schofield", "category": "pistol", "kind": "pistol", "type_id": "schofield", "price": 18, "quantity": 6},
	{"item_id": "weapon_peacemaker", "display_name": "Colt Peacemaker", "category": "pistol", "kind": "pistol", "type_id": "peacemaker", "price": 22, "quantity": 6},
	{"item_id": "weapon_dynamite", "display_name": "Dynamite", "category": "throwable", "kind": "consumable", "type_id": "dynamite", "effective_item_id": "ammo_dynamite", "price": 10, "quantity": 1, "grant_quantity": 5},
	{"item_id": "weapon_molotov", "display_name": "Molotov Cocktail", "category": "throwable", "kind": "consumable", "type_id": "molotov", "effective_item_id": "ammo_molotov", "price": 10, "quantity": 1, "grant_quantity": 5},
	{"item_id": "weapon_knife", "display_name": "Bowie Knife", "category": "melee", "kind": "consumable", "type_id": "knife", "effective_item_id": "ammo_knives", "price": 8, "quantity": 1, "grant_quantity": 5},
	{"item_id": "weapon_shotgun", "display_name": "Remington 12 Gauge", "category": "shotgun", "kind": "special", "type_id": "remington_gauge", "price": 24, "quantity": 2},
	{"item_id": "weapon_sawedoff", "display_name": "Sawed Off Shotgun", "category": "shotgun", "kind": "special", "type_id": "sawedoff", "price": 27, "quantity": 2},
	{"item_id": "weapon_winch97", "display_name": "Winchester 1897", "category": "shotgun", "kind": "special", "type_id": "winch97", "price": 33, "quantity": 5},
	{"item_id": "ammo_shells", "display_name": "Shells", "category": "ammo", "kind": "ammo", "source_ammo": "shells", "price": 5, "quantity": 12},
	{"item_id": "ammo_bullets", "display_name": "Bullets", "category": "ammo", "kind": "ammo", "source_ammo": "bullets", "price": 5, "quantity": 12},
	{"item_id": "ammo_dynamite", "display_name": "Dynamite", "category": "ammo", "kind": "ammo", "source_ammo": "dynamite", "price": 16, "quantity": 5},
	{"item_id": "ammo_molotov", "display_name": "Mol. Cocktails", "category": "ammo", "kind": "ammo", "source_ammo": "molotov", "price": 14, "quantity": 5},
	{"item_id": "ammo_knives", "display_name": "Knives", "category": "ammo", "kind": "ammo", "source_ammo": "knife", "price": 17, "quantity": 5},
	{"item_id": "ammo_cartridges", "display_name": "Cartridges", "category": "ammo", "kind": "ammo", "source_ammo": "cartridges", "price": 5, "quantity": 12},
	{"item_id": "ammo_gatling", "display_name": "Gatling Gun Ammo", "category": "ammo", "kind": "ammo", "source_ammo": "gatling", "price": 5, "quantity": 1},
	{"item_id": "ammo_sharps", "display_name": "Sharps Ammo", "category": "ammo", "kind": "ammo", "source_ammo": "sharps", "price": 5, "quantity": 12},
]

## `ClientSpawn`'s `g_moneyRespawn` formula (`g_client.c:2287-2297`), or one flat number as
## Duel's `DU_MIN_MONEY` (`g_client.c:2283-2285`).
const FLOOR_RESPAWN_FORMULA := "source_respawn_formula"
const FLOOR_FLAT := "flat"

## `clipAmmo` for all three pistols (`bg_misc.c:312,419,526`).
const PISTOL_CLIP_AMMO := 6

var starting_money: int = 20
var maximum_money: int = 200
var maximum_kill_reward: int = 20

## Spawn facts; every default is free-for-all's.
var respawn_money_floor: String = FLOOR_RESPAWN_FORMULA
## Used only with `FLOOR_FLAT`.
var flat_money_floor: int = 0
## Taken off the wallet before the quarter (`m_teamlose`, `g_client.c:2289-2290`); used only
## with `FLOOR_RESPAWN_FORMULA`.
var respawn_money_deduction: int = 0
## Spawns with empty hands and must draw.
var spawn_draws: bool = false
## A spawn no death preceded keeps its kit (`g_client.c:2157`/`:2226`), topped up (`:2228-2249`).
var spawn_keeps_kit: bool = false
## Duel: a kept kit gets a full reserve, not just the half-reserve floor (`:2237-2238`).
var spawn_fills_ammunition: bool = false

## `Cmd_Buy_f`'s two Duel conditions (`g_cmds.c:2593-2598`) as two shop facts.
var weapons_limited_to_pistols: bool = false
## Armour and powerups fail the source's `giType != IT_AMMO && giType != IT_WEAPON`.
var non_weapons_refused: bool = false


func _init(config: Dictionary = {}) -> void:
	starting_money = maxi(0, int(config.get("starting_money", 20)))
	maximum_money = maxi(starting_money, int(config.get("maximum_money", 200)))
	maximum_kill_reward = maxi(0, int(config.get("maximum_kill_reward", 20)))
	configure_spawn(config)
	configure_purchase(config)


## Sets only the keys present, so a caller may state one fact and leave the rest.
func configure_spawn(policy: Dictionary) -> void:
	if policy.has("respawn_money_floor"):
		var mode: String = str(policy["respawn_money_floor"])
		respawn_money_floor = mode if mode in [FLOOR_RESPAWN_FORMULA, FLOOR_FLAT] else FLOOR_RESPAWN_FORMULA
	if policy.has("flat_money_floor"):
		flat_money_floor = clampi(int(policy["flat_money_floor"]), 0, maximum_money)
	if policy.has("respawn_money_deduction"):
		respawn_money_deduction = maxi(0, int(policy["respawn_money_deduction"]))
	if policy.has("spawn_draws"):
		spawn_draws = bool(policy["spawn_draws"])
	if policy.has("spawn_keeps_kit"):
		spawn_keeps_kit = bool(policy["spawn_keeps_kit"])
	if policy.has("spawn_fills_ammunition"):
		spawn_fills_ammunition = bool(policy["spawn_fills_ammunition"])


## Sets only the keys present.
func configure_purchase(policy: Dictionary) -> void:
	if policy.has("weapons_limited_to_pistols"):
		weapons_limited_to_pistols = bool(policy["weapons_limited_to_pistols"])
	if policy.has("non_weapons_refused"):
		non_weapons_refused = bool(policy["non_weapons_refused"])


## `IT_WEAPON` in the source. Consumables are `WPS_MELEE`/`WPS_OTHER`, so none survives a
## pistols-only shop.
static func _is_weapon_kind(kind: String) -> bool:
	return kind in ["pistol", "special", "consumable"]


func catalogue() -> Array[Dictionary]:
	var result: Array[Dictionary] = BUY_CATALOGUE.duplicate(true)
	for item: Dictionary in result:
		if str(item.kind) != "ammo":
			item.menu_visible = true
			item.source_menu_route = "item_category"
		elif str(item.item_id) == "ammo_bullets":
			item.menu_visible = true
			item.source_menu_route = "ammo_bullets"
		elif str(item.item_id) == "ammo_cartridges":
			item.menu_visible = true
			item.source_menu_route = "ammo_special"
		else:
			item.menu_visible = false
			item.source_menu_route = "console_only"
	return result


func empty_snapshot(profile: String = PROFILE_ECONOMY, next_instance_serial: int = 1) -> Dictionary:
	# A schema helper, not the game's profile default.
	return {
		"profile": profile,
		"alive": false,
		"spectator": false,
		"money": 0,
		"selected_weapon": "",
		"selected_instance_id": "",
		"equipped_left_instance_id": "",
		"equipped_right_instance_id": "",
		"pistols": [],
		"special": {},
		"consumables": {"knife": 0, "dynamite": 0, "molotov": 0},
		"ammo": {"bullets": 0, "shells": 0, "cartridges": 0, "gatling": 0, "sharps": 0},
		"equipment": {"armor": 0, "scope": false, "belt": false, "gold": false},
		"deployed_gatling": false,
		"next_instance_serial": maxi(1, next_instance_serial),
	}


func new_match(snapshot: Dictionary) -> Dictionary:
	var rejection := _preflight_snapshot(snapshot)
	if not rejection.is_empty():
		return rejection
	var before: Dictionary = snapshot.duplicate(true)
	if str(before.profile) != PROFILE_ECONOMY:
		return _reject(before, "economy_profile_disabled")
	var after := empty_snapshot(PROFILE_ECONOMY, int(before.next_instance_serial))
	after.alive = true
	after.spectator = bool(before.spectator)
	after.money = starting_money
	_grant_default_inventory(after)
	_apply_draw(after)
	return _accept(before, after, {"lifecycle": "new_match", "money": starting_money})


## `after_death` is `player_died` (`g_client.c:2028-2030`); `round_reset` is `ClearMedals`
## (`g_main.c:2742-2766`), which assigns the floor (`:2751`) and so can take money away. The
## bag is cleared by the caller (`multi_match_economy.prepare_respawn`), not here.
func respawn(snapshot: Dictionary, after_death: bool = true, round_reset: bool = false) -> Dictionary:
	# Call once, after the host's authoritative respawn gate succeeds.
	var rejection := _preflight_snapshot(snapshot)
	if not rejection.is_empty():
		return rejection
	var before: Dictionary = snapshot.duplicate(true)
	if str(before.profile) != PROFILE_ECONOMY:
		return _reject(before, "economy_profile_disabled")
	if bool(before.spectator):
		return _reject(before, "spectator")
	var keeps_kit: bool = spawn_keeps_kit and not after_death and not round_reset
	var after: Dictionary
	if keeps_kit:
		# No `G_RestorePlayerStats` ran, so nothing of the player's was cleared.
		after = before.duplicate(true)
		# A mounted Gatling is a world entity and does not follow the player to another arena.
		after.deployed_gatling = false
	else:
		after = empty_snapshot(PROFILE_ECONOMY, int(before.next_instance_serial))
		_grant_default_inventory(after)
	after.alive = true
	after.spectator = false
	# ClientSpawn treats the formula as a floor. It never reduces a richer wallet.
	var source_floor: int = starting_money + RoundSettlement.quarter(int(before.money) - respawn_money_deduction)
	var floor_value: int = flat_money_floor if respawn_money_floor == FLOOR_FLAT else maxi(starting_money, source_floor)
	if round_reset:
		after.money = clampi(floor_value, 0, maximum_money)
	else:
		after.money = mini(maximum_money, maxi(int(before.money), floor_value))
	if keeps_kit:
		_top_up_owned_ammunition(after, spawn_fills_ammunition)
	_apply_draw(after)
	return _accept(before, after, {
		"lifecycle": "respawn", "money_floor": floor_value,
		"after_death": after_death, "round_reset": round_reset, "kept_kit": keeps_kit,
	})


func plan_purchase(snapshot: Dictionary, item_id: String) -> Dictionary:
	var rejection := _preflight_snapshot(snapshot)
	if not rejection.is_empty():
		return rejection
	var before: Dictionary = snapshot.duplicate(true)
	if str(before.profile) != PROFILE_ECONOMY:
		return _reject(before, "economy_profile_disabled")
	if not bool(before.alive):
		return _reject(before, "dead")
	if bool(before.spectator):
		return _reject(before, "spectator")
	var item := _catalogue_item(item_id)
	if item.is_empty():
		return _reject(before, "unknown_or_unbuyable_item")
	if int(before.money) < int(item.price):
		return _reject(before, "insufficient_money")
	# After the money check, as in the source, which refuses these two silently.
	var kind: String = str(item.kind)
	if weapons_limited_to_pistols and _is_weapon_kind(kind) and kind != "pistol":
		return _reject(before, "weapon_not_a_pistol")
	if non_weapons_refused and not _is_weapon_kind(kind) and kind != "ammo":
		return _reject(before, "not_a_weapon_or_ammunition")

	var after: Dictionary = before.duplicate(true)
	var effects := {
		"requested_item_id": item_id,
		"effective_item_id": item_id,
		"price": int(item.price),
		"requested_quantity": int(item.quantity),
		"grant_quantity": int(item.get("grant_quantity", item.quantity)),
		"replaced_instance_ids": [],
		"selected_instance_id": str(before.selected_instance_id),
	}
	var reason := ""
	match str(item.kind):
		"pistol":
			reason = _buy_pistol(after, item, effects)
		"special":
			reason = _buy_special(after, item, effects)
		"consumable":
			reason = _buy_consumable(after, item, effects)
		"ammo":
			reason = _buy_ammo(after, item, effects)
		"armor":
			reason = _buy_armor(after)
		"powerup":
			reason = _buy_powerup(after, item)
		_:
			reason = "unknown_or_unbuyable_item"
	if not reason.is_empty():
		return _reject(before, reason)
	after.money = int(after.money) - int(item.price)
	if str(item.kind) in ["pistol", "special"]:
		after.equipped_left_instance_id = ""
		after.equipped_right_instance_id = ""
	return _accept(before, after, effects)


## `f_amount *= 1.75f` under GT_DUEL (`g_combat.c:1077-1078`).
const DUEL_REWARD_FACTOR := 1.75


## The Duel factor applies as a C float after the rank and population terms, before the
## truncation to int (`g_combat.c:1073-1080`).
func award_kill(snapshot: Dictionary, victim_rank: int, counted_players: int, kill_kind: String, duel: bool = false) -> Dictionary:
	var rejection := _preflight_snapshot(snapshot)
	if not rejection.is_empty():
		return rejection
	var before: Dictionary = snapshot.duplicate(true)
	if str(before.profile) != PROFILE_ECONOMY:
		return _reject(before, "economy_profile_disabled")
	if kill_kind != "enemy":
		return _reject(before, "not_enemy_kill")
	if bool(before.spectator):
		return _reject(before, "spectator")
	if victim_rank < 1 or counted_players < 1:
		return _reject(before, "invalid_reward_inputs")

	# g_combat.c:1058-1086 stores each intermediate as a C float, so each is quantized.
	var player_factor: float = _f32(float(counted_players) / 4.0)
	var reward_factor: float = _f32(player_factor - 1.0)
	if reward_factor < 0.0:
		reward_factor = _f32(1.0)
	else:
		reward_factor = _f32(_f32(reward_factor / 5.0) + 1.0)
	var rank_root: float = _f32(sqrt(sqrt(1.0 / float(victim_rank))))
	var rank_cube: float = _f32(_f32(rank_root * rank_root) * rank_root)
	var reward_scale: float = _f32(float(maximum_kill_reward) * reward_factor)
	var reward_amount: float = _f32(rank_cube * reward_scale)
	if duel:
		reward_amount = _f32(reward_amount * DUEL_REWARD_FACTOR)
	var reward: int = int(reward_amount)
	var after: Dictionary = before.duplicate(true)
	after.money = mini(maximum_money, int(after.money) + reward)
	return _accept(before, after, {"lifecycle": "enemy_kill", "reward": reward, "victim_rank": victim_rank, "counted_players": counted_players, "duel": duel})


func _buy_pistol(after: Dictionary, item: Dictionary, effects: Dictionary) -> String:
	var pistols: Array = after.pistols
	var purchased_type: String = str(item.type_id)
	if pistols.size() >= 2:
		var drop_index := _pistol_replacement_index(pistols, purchased_type)
		if drop_index < 0:
			return "invalid_pistol_inventory"
		var removed: Dictionary = pistols[drop_index]
		effects.replaced_instance_ids.append(str(removed.instance_id))
		pistols.remove_at(drop_index)
	# A weapon buy fills the plain reserve maximum first; a belt does not raise it to 48.
	if int(after.ammo.bullets) < NORMAL_AMMO_CAPS.bullets:
		after.ammo.bullets = NORMAL_AMMO_CAPS.bullets
	var instance := _allocate_instance(after, purchased_type, 6)
	pistols.append(instance)
	# The source selects the bought type; of a same-kind pair, the first row, so the new
	# copy is secondary.
	for pistol: Dictionary in pistols:
		if str(pistol.type) == purchased_type:
			after.selected_instance_id = str(pistol.instance_id)
			after.selected_weapon = purchased_type
			break
	effects.selected_instance_id = str(after.selected_instance_id)
	return ""


func _buy_special(after: Dictionary, item: Dictionary, effects: Dictionary) -> String:
	if bool(after.deployed_gatling):
		return "deployed_gatling"
	if not after.special.is_empty():
		effects.replaced_instance_ids.append(str(after.special.instance_id))
	var purchased_type: String = str(item.type_id)
	var data: Dictionary = SPECIAL_DATA[purchased_type]
	var ammo_key: String = str(data.ammo)
	if int(after.ammo[ammo_key]) < int(NORMAL_AMMO_CAPS[ammo_key]):
		after.ammo[ammo_key] = int(NORMAL_AMMO_CAPS[ammo_key])
	var instance := _allocate_instance(after, purchased_type, int(data.loaded))
	after.special = instance
	after.selected_instance_id = str(instance.instance_id)
	after.selected_weapon = purchased_type
	effects.selected_instance_id = str(instance.instance_id)
	return ""


func _buy_consumable(after: Dictionary, item: Dictionary, effects: Dictionary) -> String:
	var type_id: String = str(item.type_id)
	if int(after.consumables[type_id]) >= CONSUMABLE_CAP:
		return "ammo_full"
	effects.effective_item_id = str(item.effective_item_id)
	after.consumables[type_id] = mini(CONSUMABLE_CAP, int(after.consumables[type_id]) + int(item.grant_quantity))
	return ""


func _buy_ammo(after: Dictionary, item: Dictionary, effects: Dictionary) -> String:
	var ammo_key := ""
	var effective_item := item
	if str(item.source_ammo) == "bullets":
		ammo_key = "bullets"
	else:
		# Source quirk: any non-bullet ammo buy becomes the carried WPS_GUN's clip, at the
		# requested row's price. Read from the source, not cross-checked at runtime.
		var special_type := "gatling" if bool(after.deployed_gatling) else str(after.special.get("type", ""))
		if special_type.is_empty() or not SPECIAL_DATA.has(special_type):
			return "no_applicable_special"
		ammo_key = str(SPECIAL_DATA[special_type].ammo)
		effective_item = _ammo_item_for_key(ammo_key)
		if effective_item.is_empty():
			return "invalid_special_ammo"
		effects.effective_item_id = str(effective_item.item_id)
	effects.grant_quantity = int(effective_item.quantity)
	var belt_multiplier := 2 if bool(after.equipment.belt) else 1
	var cap: int = int(NORMAL_AMMO_CAPS[ammo_key]) * belt_multiplier
	if int(after.ammo[ammo_key]) >= cap:
		return "ammo_full"
	after.ammo[ammo_key] = mini(cap, int(after.ammo[ammo_key]) + int(effective_item.quantity))
	return ""


func _buy_armor(after: Dictionary) -> String:
	if int(after.equipment.armor) > 0:
		return "already_owned"
	after.equipment.armor = BOILER_PLATE
	return ""


func _buy_powerup(after: Dictionary, item: Dictionary) -> String:
	var equipment_key: String = str(item.equipment)
	if bool(after.equipment[equipment_key]):
		return "already_owned"
	after.equipment[equipment_key] = true
	if equipment_key == "belt":
		for ammo_key: String in AMMO_KEYS:
			after.ammo[ammo_key] = int(NORMAL_AMMO_CAPS[ammo_key]) * 2
	return ""


func _pistol_replacement_index(pistols: Array, purchased_type: String) -> int:
	# Two distinct pistols plus a duplicate purchase drops the other type.
	if str(pistols[0].type) != str(pistols[1].type):
		for index: int in range(2):
			if str(pistols[index].type) == purchased_type:
				return 1 - index
	# CheckPistols otherwise selects the lowest source enum pistol type.
	var lowest_type := str(pistols[0].type)
	for pistol: Dictionary in pistols:
		if PISTOL_TYPES.find(str(pistol.type)) < PISTOL_TYPES.find(lowest_type):
			lowest_type = str(pistol.type)
	var candidates: Array[int] = []
	for index: int in range(pistols.size()):
		if str(pistols[index].type) == lowest_type:
			candidates.append(index)
	if candidates.size() == 1:
		return candidates[0]
	# Same-kind G_ThrowWeapon drops the emptier; a tie drops the secondary, the later row.
	var first: int = candidates[0]
	var second: int = candidates[1]
	if int(pistols[first].loaded) < int(pistols[second].loaded):
		return first
	return second


func _grant_default_inventory(after: Dictionary) -> void:
	after.consumables.knife = 1
	after.ammo.bullets = NORMAL_AMMO_CAPS.bullets
	var pistol := _allocate_instance(after, "remington", 6)
	after.pistols.append(pistol)
	after.selected_weapon = "remington"
	after.selected_instance_id = str(pistol.instance_id)


## `ClientSpawn`'s ammunition branch (`g_client.c:2226-2248`): owned firearms only, never the
## knife, dynamite or Molotov. `fill_reserve` is Duel's `=`, not a floor: it pushes a
## belt-doubled reserve back to the plain cap, as written.
func _top_up_owned_ammunition(after: Dictionary, fill_reserve: bool) -> void:
	var pistols: Array = after.pistols
	for pistol: Dictionary in pistols:
		pistol.loaded = PISTOL_CLIP_AMMO
	if not pistols.is_empty():
		_top_up_reserve(after, "bullets", fill_reserve)
	if after.special.is_empty():
		return
	var special: Dictionary = after.special
	var data: Dictionary = SPECIAL_DATA[str(special.type)]
	special.loaded = int(data.loaded)
	_top_up_reserve(after, str(data.ammo), fill_reserve)


## `:2236-2242`. `cap / 2` is C integer division: the Gatling's two gives one.
@warning_ignore("integer_division")
func _top_up_reserve(after: Dictionary, ammo_key: String, fill_reserve: bool) -> void:
	var cap: int = int(NORMAL_AMMO_CAPS[ammo_key])
	if fill_reserve:
		after.ammo[ammo_key] = cap
	if int(after.ammo[ammo_key]) < cap / 2:
		after.ammo[ammo_key] = cap / 2


## `ClientSpawn`'s Duel clause (`g_client.c:2318-2323`): empty hands until the draw, held
## by the intro clause every frame (`g_active.c:1583-1585`).
func _apply_draw(after: Dictionary) -> void:
	if not spawn_draws:
		return
	after.selected_weapon = ""
	after.selected_instance_id = ""
	# `weapon2 = 0`.
	after.equipped_left_instance_id = ""
	after.equipped_right_instance_id = ""


func _allocate_instance(snapshot: Dictionary, type_id: String, loaded: int) -> Dictionary:
	var serial: int = int(snapshot.next_instance_serial)
	snapshot.next_instance_serial = serial + 1
	return {"instance_id": "weapon-%d" % serial, "type": type_id, "loaded": loaded}


func _catalogue_item(item_id: String) -> Dictionary:
	for item: Dictionary in BUY_CATALOGUE:
		if str(item.item_id) == item_id:
			return item
	return {}


func _ammo_item_for_key(ammo_key: String) -> Dictionary:
	for item: Dictionary in BUY_CATALOGUE:
		if str(item.kind) == "ammo" and str(item.get("source_ammo", "")) == ammo_key:
			return item
	return {}


func _preflight_snapshot(snapshot: Dictionary) -> Dictionary:
	var reason := EconomySnapshot.validation_error(snapshot, maximum_money)
	if reason.is_empty():
		return {}
	var before: Dictionary = snapshot.duplicate(true)
	return _reject(before, "invalid_snapshot:%s" % reason)


func _f32(value: float) -> float:
	return PackedFloat32Array([value])[0]


func _accept(before: Dictionary, after: Dictionary, effects: Dictionary) -> Dictionary:
	return {"accepted": true, "reason": "", "before": before, "after": after, "effects": effects.duplicate(true)}


func _reject(before: Dictionary, reason: String) -> Dictionary:
	return {"accepted": false, "reason": reason, "before": before, "after": before.duplicate(true), "effects": {}}
