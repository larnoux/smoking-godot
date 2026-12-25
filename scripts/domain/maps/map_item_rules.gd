# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item spawn, placement and respawn rules: SG 1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_spawn.c
# (G_SpawnGEntityFromSpawnVars, G_CallSpawn), g_items.c (G_SpawnItem,
# FinishSpawningItem, Touch_Item, RespawnItem, Pickup_Weapon, Pickup_Ammo,
# Pickup_Armor, Pickup_Powerup), g_sg_utils.c G_SetItemBox, g_mover.c
# (SP_func_static, SP_func_door, SP_func_door_rotating, InitMover),
# server/sv_game.c SV_SetBrushModel, bg_misc.c bg_itemlist, cgame/cg_public.h
# COINS/BILLS, g_main.c g_weaponRespawn. Copyright 1999-2005 Id Software;
# 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version 2 or later;
# without warranty.
extends RefCounted
## What the original decides about a map-placed pickup: whether it exists in this game
## type, how big it is, where it comes to rest, what quantity it carries, and how long it
## stays gone once taken. `scripts/presentation/maps/map_items.gd` draws it.

## bg_itemlist entries for every item class a shipped map places: world model, giType,
## giTag. item_botroam has no entry, so G_CallSpawn skips it.
const ITEMS := {
	"pickup_money": ["models/items/moneybag.md3", "IT_POWERUP", "PW_GOLD"],
	"item_money": ["models/items/moneybag.md3", "IT_POWERUP", "PW_GOLD"],
	"ammo_dynamite": ["models/powerups/ammo/dynammo.md3", "IT_AMMO", "WP_DYNAMITE"],
	"ammo_cartridges": ["models/powerups/ammo/rifleammo.md3", "IT_AMMO", "WP_CART_CLIP"],
	"ammo_shells": ["models/powerups/ammo/shotgammo.md3", "IT_AMMO", "WP_SHELLS_CLIP"],
	"ammo_bullets": ["models/powerups/ammo/pistolammo.md3", "IT_AMMO", "WP_BULLETS_CLIP"],
	"weapon_knife": ["models/weapons2/knife/e_knife.md3", "IT_WEAPON", "WP_KNIFE"],
	"weapon_shotgun": ["models/weapons2/remgauge/e_remington.md3", "IT_WEAPON", "WP_REMINGTON_GAUGE"],
	"weapon_winch66": ["models/weapons2/winch66/e_winchester66.md3", "IT_WEAPON", "WP_WINCHESTER66"],
	"weapon_molotov": ["models/weapons2/molotov/e_molotov.md3", "IT_WEAPON", "WP_MOLOTOV"],
	"item_boiler_plate": ["models/powerups/holdable/boiler.md3", "IT_ARMOR", ""],
	"item_belt": ["models/powerups/holdable/belt.md3", "IT_POWERUP", "PW_BELT"],
	"item_scope": ["models/weapons2/scope/scope.md3", "IT_POWERUP", "PW_SCOPE"],
}

## G_SetItemBox, before its roll swap: [mins, maxs, roll 90].
const WEAPON_BOXES := {
	"WP_WINCH97": [Vector3(-15.36, -2.00, -4.97), Vector3(30.48, -0.73, 1.89)],
	"WP_KNIFE": [Vector3(-9.25, -1.31, -0.31), Vector3(5.52, 1.70, 0.28)],
	"WP_REMINGTON_GAUGE": [Vector3(-13.77, -0.73, -7.58), Vector3(24.31, 0.98, -1.34)],
	"WP_WINCHESTER66": [Vector3(-14.80, -0.36, -7.59), Vector3(23.55, 0.75, -0.30)],
	"WP_MOLOTOV": [Vector3(-3.02, -2.36, -6.33), Vector3(1.13, 1.89, 7.03)],
}
const AMMO_BOXES := {
	"WP_DYNAMITE": [Vector3(-12.88, -8.91, -15.61), Vector3(13.00, 8.72, -4.79)],
	"WP_BULLETS_CLIP": [Vector3(-4.83, -6.32, -13.97), Vector3(5.04, 6.04, -8.54)],
	"WP_CART_CLIP": [Vector3(-4.83, -6.32, -13.97), Vector3(5.04, 6.04, -8.54)],
	"WP_SHELLS_CLIP": [Vector3(-7.38, -6.34, -14.89), Vector3(7.62, 5.24, -3.08)],
}
const POWERUP_BOXES := {
	"PW_BELT": [Vector3(-17.04, -18.77, -15.18), Vector3(15.20, 7.60, -10.96)],
	"PW_SCOPE": [Vector3(-13.75, -1.91, -0.34), Vector3(49.72, 1.09, 2.88)],
	"PW_GOLD": [Vector3(-20, -20, -4), Vector3(20, 20, 21.63)],
}
const BOILER_PLATE_BOX := [Vector3(-23.66, -16.03, -14.53), Vector3(13.42, 16.06, -13.20)]
const DEFAULT_BOX := [Vector3(10, 10, 10), Vector3(10, 10, 10)]
## FinishSpawningItem's second try for money that starts in solid.
const GOLD_RETRY_BOX := [Vector3(-8, -8, -4), Vector3(8, 8, 21.63)]

## cg_public.h: fewer than COINS dollars draw the coins, fewer than BILLS the bills.
const COINS := 7
const BILLS := 15
const COINS_MODEL := "models/items/coins.md3"
const BILLS_MODEL := "models/items/bills.md3"
## FinishSpawningItem: money with no count carries 10 dollars.
const DEFAULT_MONEY := 10

## A pickup_money's yaw is `rand() % 360` seeded from the server's start time (G_InitGame),
## so nothing can predict it.
const UNPREDICTABLE_MONEY_YAW := 0.0

## bg_public.h gametype_t under SMOKINGUNS.
const GT_FFA := 0
const GT_SINGLE_PLAYER := 2
const GT_TEAM := 3
const GT_RTP := 4
const GT_BR := 5
## g_spawn.c G_SpawnGEntityFromSpawnVars' gametypeNames, indexed by g_gametype.
const GAMETYPE_NAMES: Array[String] = ["ffa", "duel", "single", "team", "rtp", "br"]

## g_items.c:41-49 under SMOKINGUNS, in seconds. `RESPAWN_POWERUP` is 45, not Quake's
## 120: the `#else` arm halves it.
const RESPAWN_ARMOR := 25
const RESPAWN_AMMO := 40
const RESPAWN_POWERUP := 45
## `Pickup_Powerup` returns `RESPAWN_POWERUP + rand()%10`.
const POWERUP_JITTER := 10
## g_main.c:302, `g_weaponrespawn`'s default; a map's own `wait` overrides it.
const WEAPON_RESPAWN := 5
## Taken for good: the original hides the item rather than freeing it (g_items.c:700-713).
const NEVER := -1

## Everything a pickup's behaviour reads; a baked placement row carries only these.
const RULE_FIELDS: Array[String] = [
	"classname", "count", "wait", "random",
	"notfree", "notteam", "notsingle", "gametype", "targetname",
]


## The g_gametype the reference captures ran at: 0 on the dm_ maps, 5 on the br_ ones.
static func capture_gametype(map_id: String) -> int:
	return GT_BR if map_id.begins_with("br_") else GT_FFA


static func spawns_in_free_for_all(fields: Dictionary) -> bool:
	return spawns_in_gametype(fields, GT_FFA)


## G_SpawnGEntityFromSpawnVars and G_CallSpawn: whether the entity becomes an item at all.
static func spawns_in_gametype(fields: Dictionary, gametype: int) -> bool:
	var classname := str(fields.get("classname", ""))
	if not ITEMS.has(classname):
		return false
	if gametype == GT_SINGLE_PLAYER and str(fields.get("notsingle", "0")).to_int() != 0:
		return false
	# notteam is read from team modes on, notfree below them.
	var excluded_key := "notteam" if gametype >= GT_TEAM else "notfree"
	if str(fields.get(excluded_key, "0")).to_int() != 0:
		return false
	# A `gametype` key keeps the entity only if it contains this mode's name (strstr).
	if fields.has("gametype") and gametype >= 0 and gametype < GAMETYPE_NAMES.size():
		if not str(fields.get("gametype")).contains(GAMETYPE_NAMES[gametype]):
			return false
	# G_CallSpawn: the robbery bag exists only in Bank Robbery, and the money pickups
	# not from round teamplay on.
	if classname == "item_money" and gametype != GT_BR:
		return false
	if classname == "pickup_money" and gametype >= GT_RTP:
		return false
	# A targeted item stays EF_NODRAW until its target fires (FinishSpawningItem, Use_Item).
	# Nothing in the port fires an item's target, so it is refused rather than spawned hidden.
	if not str(fields.get("targetname", "")).is_empty():
		return false
	return true


## G_SetItemBox: {"mins", "maxs", "roll"}. A weapon other than the knife, and an ammo tag
## with no box, lies on its side (roll 90), with its box swapped to match.
static func item_box(classname: String) -> Dictionary:
	var entry: Array = ITEMS[classname]
	var kind := str(entry[1])
	var tag := str(entry[2])
	var box: Array = DEFAULT_BOX
	var roll := false
	if kind == "IT_WEAPON":
		box = WEAPON_BOXES.get(tag, DEFAULT_BOX)
		roll = tag != "WP_KNIFE"
	elif kind == "IT_AMMO":
		box = AMMO_BOXES.get(tag, DEFAULT_BOX)
		roll = not AMMO_BOXES.has(tag)
	elif kind == "IT_POWERUP":
		box = POWERUP_BOXES.get(tag, DEFAULT_BOX)
	elif classname == "item_boiler_plate":
		box = BOILER_PLATE_BOX
	var mins: Vector3 = box[0]
	var maxs: Vector3 = box[1]
	if roll:
		# mins[2] = mins[1]; maxs[1] = -mins[2]; maxs[2] = maxs[1]; mins[1] = -maxs[2]
		var swapped_mins := Vector3(mins.x, -maxs.z, mins.y)
		var swapped_maxs := Vector3(maxs.x, -mins.z, maxs.y)
		mins = swapped_mins
		maxs = swapped_maxs
	return {"mins": mins, "maxs": maxs, "roll": roll}


## CG_Item's model for a pickup_money of `count` dollars.
static func money_model(count: int) -> String:
	if count < COINS:
		return COINS_MODEL
	if count < BILLS:
		return BILLS_MODEL
	return ITEMS["pickup_money"][0]


## FinishSpawningItem writes the default into the entity, so the model, the money given
## and the pickup event all read the same ten.
static func money_count(fields: Dictionary) -> int:
	var count := str(fields.get("count", "0")).to_int()
	return count if count > 0 else DEFAULT_MONEY


## Whether a brush entity stands solid at its authored place when items drop, two frames
## after spawn: a func_static, or an unrotated door not START_OPEN. A func_breakable's
## contents escape MASK_SOLID. The case-by-case source is in the design document.
static func blocks_item_drop(fields: Dictionary) -> bool:
	if not str(fields.get("model", "")).begins_with("*"):
		return false
	var classname := str(fields.get("classname", ""))
	if classname == "func_static":
		return true
	if classname != "func_door" and classname != "func_door_rotating":
		return false
	if str(fields.get("spawnflags", "0")).to_int() & 1:
		return false
	if classname == "func_door_rotating":
		for key: String in ["angle", "angles"]:
			var words := str(fields.get(key, "0")).split(" ", false)
			for word: String in words:
				if not is_zero_approx(word.to_float()):
					return false
	return true


## {"origin", "startsolid"}, source units. `world` answers `drop_to_floor`. A `startsolid`
## item is freed by FinishSpawningItem (after a money bag's one narrower retry), so it must
## not be placed.
static func rest_origin(world: RefCounted, classname: String, origin: Vector3) -> Dictionary:
	var box := item_box(classname)
	var trace: Dictionary = world.call("drop_to_floor", origin, box.mins, box.maxs)
	if bool(trace.startsolid) and ITEMS[classname][2] == "PW_GOLD":
		trace = world.call("drop_to_floor", origin, GOLD_RETRY_BOX[0], GOLD_RETRY_BOX[1])
	return {"origin": trace.endpos, "startsolid": bool(trace.startsolid)}


static func rule_fields(fields: Dictionary) -> Dictionary:
	var kept := {}
	for key: String in RULE_FIELDS:
		if fields.has(key):
			kept[key] = str(fields[key])
	return kept


## The record's count in `item_catalogue.gd`'s convention (`quantity + 1`, 0 for the
## class default). Each `Pickup_*` reads `count` differently, so each kind converts on
## its own; the table is in the design document.
static func record_count(fields: Dictionary) -> int:
	var classname := str(fields.get("classname", ""))
	if not ITEMS.has(classname):
		return 0
	var entry: Array = ITEMS[classname]
	var kind := str(entry[1])
	var tag := str(entry[2])
	var authored := str(fields.get("count", "0")).to_int()
	if kind == "IT_WEAPON":
		# `if (ent->count < 0) quantity = 0;` — "None for you, sir!"
		return 1 if authored < 0 else authored
	if kind == "IT_AMMO" or kind == "IT_ARMOR":
		return authored + 1 if authored > 0 else 0
	if tag == "PW_GOLD":
		# The robbery bag grants a flat +10 and never reads `count`, so it takes the
		# catalogue's default; a pickup_money carries the dollars the mapper wrote.
		return 0 if classname == "item_money" else money_count(fields) + 1
	return 0


## What `Pickup_*` returns, in seconds, before Touch_Item's overrides. `jitter` is the
## powerup's `rand()%10`, drawn by the caller from the match RNG so a replay agrees.
static func base_respawn_seconds(classname: String, gametype: int, jitter: int) -> int:
	if not ITEMS.has(classname):
		return NEVER
	var entry: Array = ITEMS[classname]
	var kind := str(entry[1])
	match kind:
		"IT_WEAPON":
			return WEAPON_RESPAWN
		"IT_AMMO":
			return RESPAWN_AMMO
		"IT_ARMOR":
			return RESPAWN_ARMOR
	# Pickup_Powerup: the robbery bag in Bank Robbery returns 0.
	if str(entry[2]) == "PW_GOLD" and gametype == GT_BR:
		return 0
	return RESPAWN_POWERUP + clampi(jitter, 0, POWERUP_JITTER - 1)


## Touch_Item's respawn decision, in seconds, or `NEVER`. `crandom` is one draw in [-1, 1]
## from the match RNG. The order is the source's: an authored `wait` is applied after the
## `>= GT_RTP` refusal, so it overrides it and such a pickup returns in Round and Bank Robbery.
static func respawn_seconds(fields: Dictionary, gametype: int, jitter: int, crandom: float) -> int:
	var classname := str(fields.get("classname", ""))
	var respawn := base_respawn_seconds(classname, gametype, jitter)
	if gametype >= GT_RTP:
		respawn = NEVER
	if respawn == 0:
		return NEVER
	var wait := str(fields.get("wait", "0")).to_float()
	if is_equal_approx(wait, -1.0):
		return NEVER
	if not is_zero_approx(wait):
		respawn = int(wait)
	var spread := str(fields.get("random", "0")).to_float()
	if not is_zero_approx(spread):
		respawn = int(float(respawn) + clampf(crandom, -1.0, 1.0) * spread)
		if respawn < 1:
			respawn = 1
	return respawn if respawn > 0 else NEVER


## The items a host spawns for this game type from the map's game-type-free placement
## rows (`map_entity_items.gd`), so one baked set serves every mode. A row this mode does
## not spawn, or whose box started in solid, yields nothing.
static func placements(rows: Array, gametype: int) -> Array[Dictionary]:
	var placed: Array[Dictionary] = []
	for raw: Variant in rows:
		var row := raw as Dictionary
		if row == null or bool(row.get("startsolid", false)):
			continue
		var fields: Dictionary = row.get("fields", {}) as Dictionary
		if fields == null or not spawns_in_gametype(fields, gametype):
			continue
		placed.append({
			"entity_index": int(row.get("entity_index", -1)),
			"item_class": str(fields.get("classname", "")),
			"count": record_count(fields),
			"origin_source": row.get("origin_source", Vector3.ZERO) as Vector3,
			"fields": fields,
		})
	return placed
