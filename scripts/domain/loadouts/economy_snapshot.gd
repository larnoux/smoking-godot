# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, 633725a6276cf2ab1be878d37fde0c953e79668a;
# the inventory that Cmd_BuyItem_f, the pickup handlers and ClientSpawn read and write.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive.
# Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The economy snapshot's weapon types, caps and loads, and the first reason a dictionary is
## not a snapshot, from its arguments alone.

const PISTOL_TYPES: Array[String] = ["remington", "schofield", "peacemaker"]
const SPECIAL_TYPES: Array[String] = [
	"winchester", "lightning", "sharps", "remington_gauge", "sawedoff", "winch97", "gatling",
]
const CONSUMABLE_TYPES: Array[String] = ["knife", "dynamite", "molotov"]
const AMMO_KEYS: Array[String] = ["bullets", "shells", "cartridges", "gatling", "sharps"]

const NORMAL_AMMO_CAPS := {
	"bullets": 24,
	"shells": 12,
	"cartridges": 12,
	"gatling": 2,
	"sharps": 12,
}
const CONSUMABLE_CAP := 10
const BOILER_PLATE := 60

const SPECIAL_DATA := {
	"winchester": {"loaded": 12, "ammo": "cartridges"},
	"lightning": {"loaded": 12, "ammo": "cartridges"},
	"sharps": {"loaded": 1, "ammo": "sharps"},
	"remington_gauge": {"loaded": 2, "ammo": "shells"},
	"sawedoff": {"loaded": 2, "ammo": "shells"},
	"winch97": {"loaded": 5, "ammo": "shells"},
	"gatling": {"loaded": 25, "ammo": "gatling"},
}


## "" when `snapshot` is valid.
static func validation_error(snapshot: Dictionary, maximum_money: int) -> String:
	var required := [
		"profile", "alive", "spectator", "money", "selected_weapon", "selected_instance_id",
		"pistols", "special", "consumables", "ammo", "equipment", "deployed_gatling", "next_instance_serial",
	]
	for key: String in required:
		if not snapshot.has(key):
			return "missing_%s" % key
	if typeof(snapshot.profile) != TYPE_STRING or typeof(snapshot.alive) != TYPE_BOOL or typeof(snapshot.spectator) != TYPE_BOOL:
		return "scalar_type"
	if typeof(snapshot.money) != TYPE_INT or int(snapshot.money) < 0 or int(snapshot.money) > maximum_money:
		return "money"
	if typeof(snapshot.selected_weapon) != TYPE_STRING or typeof(snapshot.selected_instance_id) != TYPE_STRING:
		return "selection_type"
	if typeof(snapshot.pistols) != TYPE_ARRAY or snapshot.pistols.size() > 2:
		return "pistols"
	if typeof(snapshot.special) != TYPE_DICTIONARY or typeof(snapshot.consumables) != TYPE_DICTIONARY or typeof(snapshot.ammo) != TYPE_DICTIONARY or typeof(snapshot.equipment) != TYPE_DICTIONARY:
		return "container_type"
	if typeof(snapshot.deployed_gatling) != TYPE_BOOL or typeof(snapshot.next_instance_serial) != TYPE_INT or int(snapshot.next_instance_serial) < 1:
		return "lifecycle_type"

	var instance_ids: Array[String] = []
	var highest_serial := 0
	for pistol_value: Variant in snapshot.pistols:
		if typeof(pistol_value) != TYPE_DICTIONARY:
			return "pistol_row"
		var pistol: Dictionary = pistol_value
		var row_error := instance_error(pistol, PISTOL_TYPES, 6)
		if not row_error.is_empty():
			return "pistol_%s" % row_error
		if str(pistol.instance_id) in instance_ids:
			return "duplicate_instance_id"
		instance_ids.append(str(pistol.instance_id))
		highest_serial = maxi(highest_serial, instance_serial(str(pistol.instance_id)))
	if not snapshot.special.is_empty():
		var special: Dictionary = snapshot.special
		var special_type: String = str(special.get("type", ""))
		var loaded_cap: int = int(SPECIAL_DATA.get(special_type, {}).get("loaded", -1))
		var special_error := instance_error(special, SPECIAL_TYPES, loaded_cap)
		if not special_error.is_empty():
			return "special_%s" % special_error
		if str(special.instance_id) in instance_ids:
			return "duplicate_instance_id"
		instance_ids.append(str(special.instance_id))
		highest_serial = maxi(highest_serial, instance_serial(str(special.instance_id)))
	if int(snapshot.next_instance_serial) <= highest_serial:
		return "instance_serial"

	for type_id: String in CONSUMABLE_TYPES:
		if not snapshot.consumables.has(type_id) or typeof(snapshot.consumables[type_id]) != TYPE_INT or int(snapshot.consumables[type_id]) < 0 or int(snapshot.consumables[type_id]) > CONSUMABLE_CAP:
			return "consumable_%s" % type_id
	for ammo_key: String in AMMO_KEYS:
		if not snapshot.ammo.has(ammo_key) or typeof(snapshot.ammo[ammo_key]) != TYPE_INT or int(snapshot.ammo[ammo_key]) < 0:
			return "ammo_%s" % ammo_key
	var equipment_required := {"armor": TYPE_INT, "scope": TYPE_BOOL, "belt": TYPE_BOOL}
	for equipment_key: String in equipment_required:
		if not snapshot.equipment.has(equipment_key) or typeof(snapshot.equipment[equipment_key]) != int(equipment_required[equipment_key]):
			return "equipment_%s" % equipment_key
	# `gold` (PW_GOLD, bg_public.h:436) is optional: a snapshot older than the key is a player
	# with no bag. Present, it must be a bool.
	if snapshot.equipment.has("gold") and typeof(snapshot.equipment.gold) != TYPE_BOOL:
		return "equipment_gold"
	if int(snapshot.equipment.armor) < 0 or int(snapshot.equipment.armor) > BOILER_PLATE:
		return "armor"
	var belt_multiplier := 2 if bool(snapshot.equipment.belt) else 1
	for ammo_key: String in AMMO_KEYS:
		if int(snapshot.ammo[ammo_key]) > int(NORMAL_AMMO_CAPS[ammo_key]) * belt_multiplier:
			return "ammo_cap_%s" % ammo_key
	if bool(snapshot.deployed_gatling):
		if snapshot.special.is_empty() or str(snapshot.special.type) != "gatling":
			return "deployed_gatling"
		# A deployed Gatling stays selected; turret ownership transfer is outside this contract.
		if snapshot.selected_weapon != "gatling" or snapshot.selected_instance_id != snapshot.special.instance_id:
			return "deployed_selection"

	var selected_weapon: String = str(snapshot.selected_weapon)
	var selected_id: String = str(snapshot.selected_instance_id)
	if not selected_id.is_empty():
		if selected_id not in instance_ids:
			return "selected_instance"
		var selected_type := ""
		for pistol: Dictionary in snapshot.pistols:
			if str(pistol.instance_id) == selected_id:
				selected_type = str(pistol.type)
		if not snapshot.special.is_empty() and str(snapshot.special.instance_id) == selected_id:
			selected_type = str(snapshot.special.type)
		if selected_type != selected_weapon:
			return "selected_type"
	elif not selected_weapon.is_empty():
		# Last-throw transients stay valid selections (notably dynamite, bg_pmove.c:2471-2477,
		# 3028-3031,3323-3325): they must not block late rewards, replenishment or respawn.
		if selected_weapon not in CONSUMABLE_TYPES:
			return "selected_consumable"
	var left: Variant = snapshot.get("equipped_left_instance_id", "")
	var right: Variant = snapshot.get("equipped_right_instance_id", "")
	if not left is String or not right is String:
		return "dual_selection_type"
	if not str(left).is_empty() or not str(right).is_empty():
		var pistol_ids: Array[String] = []
		for pistol: Dictionary in snapshot.pistols: pistol_ids.append(str(pistol.instance_id))
		if left == right or left not in pistol_ids or right not in pistol_ids or selected_id != left:
			return "dual_selection"
	return ""


static func instance_error(instance: Dictionary, allowed_types: Array[String], loaded_cap: int) -> String:
	if not instance.has("instance_id") or not instance.has("type") or not instance.has("loaded"):
		return "fields"
	if typeof(instance.instance_id) != TYPE_STRING or instance_serial(str(instance.instance_id)) < 1:
		return "id"
	if typeof(instance.type) != TYPE_STRING or str(instance.type) not in allowed_types:
		return "type"
	if typeof(instance.loaded) != TYPE_INT or int(instance.loaded) < 0 or int(instance.loaded) > loaded_cap:
		return "loaded"
	return ""


## The serial of a "weapon-<n>" id, else -1.
static func instance_serial(instance_id: String) -> int:
	if not instance_id.begins_with("weapon-"):
		return -1
	var suffix := instance_id.trim_prefix("weapon-")
	if not suffix.is_valid_int():
		return -1
	return int(suffix)
