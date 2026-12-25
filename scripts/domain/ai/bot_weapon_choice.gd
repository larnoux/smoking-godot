# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, 633725a6276cf2ab1be878d37fde0c953e79668a;
# ai_dmq3.c:1607-1625 BotChooseBestWeapon and the BotChooseWeapon caller at
# :1633-1658, over the bg_public.h:593-614 weapon order.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted

## The source bot's weapon pick (BotChooseBestWeapon): the first owned weapon with loaded or reserve
## rounds, scanning down the enum without the throwables. A pistol becomes an akimbo pair when the
## bot has two. The caller applies the resulting intent.

## bg_public.h:593-614 in descending enum order, less WP_DYNAMITE/WP_MOLOTOV, which
## the source loop starts below, and WP_NONE, which it stops above.
const PRIORITY: Array[String] = [
	"gatling", "winch97", "sawedoff", "remington_gauge", "sharps",
	"lightning", "winchester", "peacemaker", "schofield", "remington", "knife",
]
const PISTOLS: Array[String] = ["remington", "schofield", "peacemaker"]


## Returns {} to keep the current selection, otherwise an intent of
## {"kind": "instance", "weapon", "instance_id"} or
## {"kind": "akimbo", "weapon", "left_instance_id", "right_instance_id"}.
static func choose(inventory: Dictionary) -> Dictionary:
	var rows: Dictionary = {}
	for row_value: Variant in inventory.get("weapons", []):
		if typeof(row_value) != TYPE_DICTIONARY:
			continue
		var row: Dictionary = row_value
		rows[str(row.get("id", ""))] = row
	# BG_CountTypeWeapons(WPS_PISTOL) counts physical pistols, not pistol types. The
	# scan order decides which one the source would have returned, so the pistol it
	# reaches first becomes the akimbo pair's primary side.
	var pistol_instances: Array[String] = []
	for id: String in PRIORITY:
		if id not in PISTOLS:
			continue
		for instance_id: String in _instance_ids(rows.get(id, {})):
			pistol_instances.append(instance_id)

	for id: String in PRIORITY:
		var row: Dictionary = rows.get(id, {})
		if row.is_empty() or not bool(row.get("owned", false)):
			continue
		# ps->ammo[i] || ps->ammo[bg_weaponlist[i].clip]: loaded rounds or reserve.
		if int(row.get("loaded", 0)) <= 0 and int(row.get("reserve", 0)) <= 0:
			continue
		if id in PISTOLS and pistol_instances.size() >= 2:
			return {
				"kind": "akimbo",
				"weapon": id,
				"left_instance_id": pistol_instances[0],
				"right_instance_id": pistol_instances[1],
			}
		var instance_ids: Array[String] = _instance_ids(row)
		if instance_ids.is_empty():
			continue
		return {"kind": "instance", "weapon": id, "instance_id": instance_ids[0]}
	# The source keeps the old weapon when the scan finds nothing usable.
	return {}


static func _instance_ids(row: Dictionary) -> Array[String]:
	var result: Array[String] = []
	if row.is_empty() or not bool(row.get("owned", false)):
		return result
	for instance_value: Variant in row.get("instances", []):
		if typeof(instance_value) != TYPE_DICTIONARY:
			continue
		var instance_id: String = str((instance_value as Dictionary).get("instance_id", ""))
		if not instance_id.is_empty():
			result.append(instance_id)
	return result
