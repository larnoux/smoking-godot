# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item table: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/game/bg_misc.c gitem_t
# bg_itemlist (1574-2130) and BG_CanItemBeGrabbed (2294-2560), g_items.c:326-337
# (count 0 means the item's default quantity), bg_public.h WPS_* weapon slots.
# Weapon rows are taken from scripts/domain/weapons/data/arsenal.json, which
# carries the same source table's world models and enums.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive.
# Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The one list of world-item classes, in legacy source terms. An item in the world is
## `(class, count)` only, so a weapon carries just its loaded rounds; the reserve stays
## with the player. `kind` is the source `giType`, with money split out of `IT_POWERUP`.
## `slot` places a weapon in the economy snapshot, so rules never dispatch per weapon.

## g_items.c:326-337: `count = quantity + 1`, and 0 means the row's default quantity.
const COUNT_MEANS_DEFAULT: int = 0

## bg_misc.c bg_itemlist's classes; a row's index is the u8 the network sends for the class.
const CLASSES: Array[String] = [
	"weapon_knife",
	"weapon_remington58",
	"weapon_schofield",
	"weapon_peacemaker",
	"weapon_winch66",
	"weapon_lightning",
	"weapon_sharps",
	"weapon_shotgun",
	"weapon_sawedoff",
	"weapon_winch97",
	"weapon_gatling",
	"weapon_dynamite",
	"weapon_molotov",
	"ammo_bullets",
	"ammo_shells",
	"ammo_cartridges",
	"ammo_sharps",
	"ammo_gatling",
	"ammo_dynamite",
	"ammo_molotov",
	"ammo_knives",
	"item_boiler_plate",
	"item_scope",
	"item_belt",
	"pickup_money",
	"item_money",
]

## Boxes are `G_SetItemBox`'s in source units, after its roll swap. `ammo_key` is the pool an
## ammo row fills, or a weapon's clip pool. A weapon's `default_quantity` is its magazine,
## which a dropped gun's count is clamped to.
const ITEMS: Dictionary = {
	"weapon_knife": {
		"box_mins": Vector3(-9.25, -1.31, -0.31), "box_maxs": Vector3(5.52, 1.7, 0.28),
		"display_name": "Bowie Knife", "icon": "hud/weapons/knife.tga",
		"kind": "weapon", "slot": "consumable", "type_id": "knife", "ammo_key": "",
		"equipment": "", "default_quantity": 1, "source_enum": "WP_KNIFE",
		"world_model": "models/weapons2/knife/e_knife.md3",
	},
	"weapon_remington58": {
		"box_mins": Vector3(-1.97, -1.02, -1.97), "box_maxs": Vector3(8.2, 2.81, -0.77),
		"display_name": "Remington58", "icon": "hud/weapons/rem58.tga",
		"kind": "weapon", "slot": "pistol", "type_id": "remington", "ammo_key": "bullets",
		"equipment": "", "default_quantity": 6, "source_enum": "WP_REM58",
		"world_model": "models/weapons2/remington58/e_remington58.md3",
	},
	"weapon_schofield": {
		"box_mins": Vector3(-2.52, -1.11, -2.09), "box_maxs": Vector3(8.53, 3.19, -0.75),
		"display_name": "S&W Schofield", "icon": "hud/weapons/schofield.tga",
		"kind": "weapon", "slot": "pistol", "type_id": "schofield", "ammo_key": "bullets",
		"equipment": "", "default_quantity": 6, "source_enum": "WP_SCHOFIELD",
		"world_model": "models/weapons2/schofield/e_schofield.md3",
	},
	"weapon_peacemaker": {
		"box_mins": Vector3(-2.22, -1.17, -2.05), "box_maxs": Vector3(7.06, 3.27, -0.67),
		"display_name": "Colt Peacemaker", "icon": "hud/weapons/peacemaker.tga",
		"kind": "weapon", "slot": "pistol", "type_id": "peacemaker", "ammo_key": "bullets",
		"equipment": "", "default_quantity": 6, "source_enum": "WP_PEACEMAKER",
		"world_model": "models/weapons2/peacemaker/e_peacemaker.md3",
	},
	"weapon_winch66": {
		"box_mins": Vector3(-14.8, 0.3, -0.36), "box_maxs": Vector3(23.55, 7.59, 0.75),
		"display_name": "Winchester 1866", "icon": "hud/weapons/winch66.tga",
		"kind": "weapon", "slot": "special", "type_id": "winchester", "ammo_key": "cartridges",
		"equipment": "", "default_quantity": 12, "source_enum": "WP_WINCHESTER66",
		"world_model": "models/weapons2/winch66/e_winchester66.md3",
	},
	"weapon_lightning": {
		"box_mins": Vector3(-13.14, 0.39, -0.19), "box_maxs": Vector3(24.72, 7.73, 0.73),
		"display_name": "Colt Lightning", "icon": "hud/weapons/lightning.tga",
		"kind": "weapon", "slot": "special", "type_id": "lightning", "ammo_key": "cartridges",
		"equipment": "", "default_quantity": 12, "source_enum": "WP_LIGHTNING",
		"world_model": "models/weapons2/colt_light/e_lightning.md3",
	},
	"weapon_sharps": {
		"box_mins": Vector3(-11.88, 0.45, -0.27), "box_maxs": Vector3(22.17, 6.72, 0.73),
		"display_name": "Sharps Rifle", "icon": "hud/weapons/sharps.tga",
		"kind": "weapon", "slot": "special", "type_id": "sharps", "ammo_key": "sharps",
		"equipment": "", "default_quantity": 1, "source_enum": "WP_SHARPS",
		"world_model": "models/weapons2/sharps/e_sharps.md3",
	},
	"weapon_shotgun": {
		"box_mins": Vector3(-13.77, 1.34, -0.73), "box_maxs": Vector3(24.31, 7.58, 0.98),
		"display_name": "Remington 12 Gauge", "icon": "hud/weapons/remington.tga",
		"kind": "weapon", "slot": "special", "type_id": "remington_gauge", "ammo_key": "shells",
		"equipment": "", "default_quantity": 2, "source_enum": "WP_REMINGTON_GAUGE",
		"world_model": "models/weapons2/remgauge/e_remington.md3",
	},
	"weapon_sawedoff": {
		"box_mins": Vector3(-5.13, 1.5, -0.61), "box_maxs": Vector3(8.55, 5.25, 1),
		"display_name": "Sawed Off Shotgun", "icon": "hud/weapons/sawedoff.tga",
		"kind": "weapon", "slot": "special", "type_id": "sawedoff", "ammo_key": "shells",
		"equipment": "", "default_quantity": 2, "source_enum": "WP_SAWEDOFF",
		"world_model": "models/weapons2/sawedoff/e_sawedoff.md3",
	},
	"weapon_winch97": {
		"box_mins": Vector3(-15.36, -1.89, -2), "box_maxs": Vector3(30.48, 4.97, -0.73),
		"display_name": "Winchester 1897", "icon": "hud/weapons/winch97.tga",
		"kind": "weapon", "slot": "special", "type_id": "winch97", "ammo_key": "shells",
		"equipment": "", "default_quantity": 5, "source_enum": "WP_WINCH97",
		"world_model": "models/weapons2/winch97/e_winch97.md3",
	},
	"weapon_gatling": {
		"box_mins": Vector3(-2.7, -1.69, -1.89), "box_maxs": Vector3(18.73, 8.41, 3.72),
		"display_name": "Gatling Gun", "icon": "hud/weapons/gatling.tga",
		"kind": "weapon", "slot": "special", "type_id": "gatling", "ammo_key": "gatling",
		"equipment": "", "default_quantity": 25, "source_enum": "WP_GATLING",
		"world_model": "models/weapons2/gatling/e_gatling.md3",
	},
	"weapon_dynamite": {
		"box_mins": Vector3(10, -10, 10), "box_maxs": Vector3(10, -10, 10),
		"display_name": "Dynamite", "icon": "hud/weapons/dynamite.tga",
		"kind": "weapon", "slot": "consumable", "type_id": "dynamite", "ammo_key": "",
		"equipment": "", "default_quantity": 1, "source_enum": "WP_DYNAMITE",
		"world_model": "models/weapons2/dyn/e_dynamite.md3",
	},
	"weapon_molotov": {
		"box_mins": Vector3(-3.02, -7.03, -2.36), "box_maxs": Vector3(1.13, 6.33, 1.89),
		"display_name": "Molotov Cocktail", "icon": "hud/weapons/molotov.tga",
		"kind": "weapon", "slot": "consumable", "type_id": "molotov", "ammo_key": "",
		"equipment": "", "default_quantity": 1, "source_enum": "WP_MOLOTOV",
		"world_model": "models/weapons2/molotov/e_molotov.md3",
	},
	"ammo_bullets": {
		"box_mins": Vector3(-4.83, -6.32, -13.97), "box_maxs": Vector3(5.04, 6.04, -8.54),
		"display_name": "Bullets", "icon": "hud/ammo_bullet.tga",
		"kind": "ammo", "slot": "", "type_id": "", "ammo_key": "bullets",
		"equipment": "", "default_quantity": 12, "source_enum": "WP_BULLETS_CLIP",
		"world_model": "models/powerups/ammo/pistolammo.md3",
	},
	"ammo_shells": {
		"box_mins": Vector3(-7.38, -6.34, -14.89), "box_maxs": Vector3(7.62, 5.24, -3.08),
		"display_name": "Shells", "icon": "hud/ammo_shell.tga",
		"kind": "ammo", "slot": "", "type_id": "", "ammo_key": "shells",
		"equipment": "", "default_quantity": 12, "source_enum": "WP_SHELLS_CLIP",
		"world_model": "models/powerups/ammo/shotgammo.md3",
	},
	"ammo_cartridges": {
		"box_mins": Vector3(-4.83, -6.32, -13.97), "box_maxs": Vector3(5.04, 6.04, -8.54),
		"display_name": "Cartridges", "icon": "hud/ammo_cart.tga",
		"kind": "ammo", "slot": "", "type_id": "", "ammo_key": "cartridges",
		"equipment": "", "default_quantity": 12, "source_enum": "WP_CART_CLIP",
		"world_model": "models/powerups/ammo/rifleammo.md3",
	},
	# No shipped map places these two, so no world model is verified for them.
	"ammo_sharps": {
		"box_mins": Vector3(10, -10, 10), "box_maxs": Vector3(10, -10, 10),
		"display_name": "Sharps Ammo", "icon": "hud/ammo_sharps.tga",
		"kind": "ammo", "slot": "", "type_id": "", "ammo_key": "sharps",
		"equipment": "", "default_quantity": 12, "source_enum": "WP_SHARPS_CLIP",
		"world_model": "",
	},
	"ammo_gatling": {
		"box_mins": Vector3(10, -10, 10), "box_maxs": Vector3(10, -10, 10),
		"display_name": "Gatling Gun Ammo", "icon": "hud/ammo_sharps.tga",
		"kind": "ammo", "slot": "", "type_id": "", "ammo_key": "gatling",
		"equipment": "", "default_quantity": 1, "source_enum": "WP_GATLING_CLIP",
		"world_model": "",
	},
	# Refills the consumable stack, so `ammo_key` is the stack's type id.
	"ammo_dynamite": {
		"box_mins": Vector3(-12.88, -8.91, -15.61), "box_maxs": Vector3(13, 8.72, -4.79),
		"display_name": "Dynamite", "icon": "hud/weapons/dynamite.tga",
		"kind": "ammo", "slot": "consumable", "type_id": "dynamite", "ammo_key": "dynamite",
		"equipment": "", "default_quantity": 5, "source_enum": "WP_DYNAMITE",
		"world_model": "models/powerups/ammo/dynammo.md3",
	},
	"ammo_molotov": {
		"box_mins": Vector3(10, -10, 10), "box_maxs": Vector3(10, -10, 10),
		"display_name": "Mol. Cocktails", "icon": "hud/weapons/molotov.tga",
		"kind": "ammo", "slot": "consumable", "type_id": "molotov", "ammo_key": "molotov",
		"equipment": "", "default_quantity": 5, "source_enum": "WP_MOLOTOV",
		"world_model": "",
	},
	"ammo_knives": {
		"box_mins": Vector3(10, -10, 10), "box_maxs": Vector3(10, -10, 10),
		"display_name": "Knives", "icon": "hud/weapons/knife.tga",
		"kind": "ammo", "slot": "consumable", "type_id": "knife", "ammo_key": "knife",
		"equipment": "", "default_quantity": 5, "source_enum": "WP_KNIFE",
		"world_model": "",
	},
	"item_boiler_plate": {
		"box_mins": Vector3(-23.66, -16.03, -14.53), "box_maxs": Vector3(13.42, 16.06, -13.2),
		"display_name": "Boiler Plate", "icon": "hud/weapons/boiler.tga",
		"kind": "armor", "slot": "", "type_id": "", "ammo_key": "",
		"equipment": "armor", "default_quantity": 60, "source_enum": "",
		"world_model": "models/powerups/holdable/boiler.md3",
	},
	"item_scope": {
		"box_mins": Vector3(-13.75, -1.91, -0.34), "box_maxs": Vector3(49.72, 1.09, 2.88),
		"display_name": "Scope", "icon": "hud/weapons/scope.tga",
		"kind": "powerup", "slot": "", "type_id": "", "ammo_key": "",
		"equipment": "scope", "default_quantity": 1, "source_enum": "PW_SCOPE",
		"world_model": "models/weapons2/scope/scope.md3",
	},
	"item_belt": {
		"box_mins": Vector3(-17.04, -18.77, -15.18), "box_maxs": Vector3(15.2, 7.6, -10.96),
		"display_name": "Ammunition Belt", "icon": "hud/weapons/belt.tga",
		"kind": "powerup", "slot": "", "type_id": "", "ammo_key": "",
		"equipment": "belt", "default_quantity": 1, "source_enum": "PW_BELT",
		"world_model": "models/powerups/holdable/belt.md3",
	},
	"pickup_money": {
		"box_mins": Vector3(-20, -20, -4), "box_maxs": Vector3(20, 20, 21.63),
		"display_name": "Money", "icon": "hud/weapons/moneybag.tga",
		"kind": "money", "slot": "", "type_id": "", "ammo_key": "",
		"equipment": "", "default_quantity": 10, "source_enum": "PW_GOLD",
		"world_model": "models/items/moneybag.md3",
	},
	# The Bank Robbery bag: its quantity is the pickup handler's flat +10, not the row's count.
	"item_money": {
		"box_mins": Vector3(-20, -20, -4), "box_maxs": Vector3(20, 20, 21.63),
		"display_name": "Moneybag", "icon": "hud/weapons/moneybag.tga",
		"kind": "money", "slot": "", "type_id": "", "ammo_key": "",
		"equipment": "", "default_quantity": 10, "source_enum": "PW_GOLD",
		"world_model": "models/items/moneybag.md3",
	},
}

## The inverse of the weapon rows' `type_id`.
const WEAPON_CLASS_BY_TYPE: Dictionary = {
	"knife": "weapon_knife",
	"remington": "weapon_remington58",
	"schofield": "weapon_schofield",
	"peacemaker": "weapon_peacemaker",
	"winchester": "weapon_winch66",
	"lightning": "weapon_lightning",
	"sharps": "weapon_sharps",
	"remington_gauge": "weapon_shotgun",
	"sawedoff": "weapon_sawedoff",
	"winch97": "weapon_winch97",
	"gatling": "weapon_gatling",
	"dynamite": "weapon_dynamite",
	"molotov": "weapon_molotov",
}


static func has_class(item_class: String) -> bool:
	return ITEMS.has(item_class)


## Empty for an unknown class, which can arrive from the wire.
static func row(item_class: String) -> Dictionary:
	if not ITEMS.has(item_class):
		return {}
	var found: Dictionary = ITEMS[item_class]
	return found


static func kind(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("kind", ""))


static func slot(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("slot", ""))


static func type_id(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("type_id", ""))


static func ammo_key(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("ammo_key", ""))


static func equipment(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("equipment", ""))


static func world_model(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("world_model", ""))


## Verbatim from the table's `pickup` field.
static func display_name(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("display_name", ""))


## Several rows take `G_SetItemBox`'s default case, a degenerate one-point box; that is the
## original's own value and is not corrected.
static func box_mins(item_class: String) -> Vector3:
	var found := row(item_class)
	return found.get("box_mins", Vector3.ZERO)


static func box_maxs(item_class: String) -> Vector3:
	var found := row(item_class)
	return found.get("box_maxs", Vector3.ZERO)


## How high the origin stands when the item rests on the floor; zero for a box entirely
## above its origin.
static func rest_height(item_class: String) -> float:
	return maxf(0.0, -box_mins(item_class).z)


## A path inside the original package; shared icons are the table's own.
static func icon(item_class: String) -> String:
	var found := row(item_class)
	return str(found.get("icon", ""))


## `bg_misc.c`'s table derives every row's pickup sound from its kind alone.
static func pickup_sound(item_class: String) -> String:
	match kind(item_class):
		"weapon":
			return "sound/misc/w_pickup.wav"
		"ammo":
			return "sound/misc/am_pickup.wav"
		"money":
			return "sound/misc/m_pickup.wav"
		"armor", "powerup":
			return "sound/misc/it_pickup.wav"
	return ""


static func default_quantity(item_class: String) -> int:
	var found := row(item_class)
	return int(found.get("default_quantity", 0))


static func clip_size(item_class: String) -> int:
	if kind(item_class) != "weapon":
		return 0
	return default_quantity(item_class)


static func wire_index(item_class: String) -> int:
	return CLASSES.find(item_class)


## Never asserts: the index arrives from the wire, untrusted.
static func class_at(index: int) -> String:
	if index < 0 or index >= CLASSES.size():
		return ""
	return CLASSES[index]


static func class_for_weapon(weapon_type: String) -> String:
	return str(WEAPON_CLASS_BY_TYPE.get(weapon_type, ""))


## `count - 1`, 0 meaning the row's default (`g_items.c:326-337`). Never negative.
static func quantity_of(item_class: String, count: int) -> int:
	if count <= COUNT_MEANS_DEFAULT:
		return default_quantity(item_class)
	return count - 1


static func count_for(quantity: int) -> int:
	return maxi(0, quantity) + 1
