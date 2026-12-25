# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Whether a dictionary is an economy inventory record a loadout may take, from its arguments
## alone: the loadout keeps the live state and answers capacities and the kept throwable.

const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const FIELDS: Array[String] = ["pistols", "special", "consumables", "ammo", "selected_weapon", "selected_instance_id", "deployed_gatling", "next_instance_serial", "equipped_left_instance_id", "equipped_right_instance_id"]


## The first of FIELDS that `before` no longer holds as `current` does; "" when all hold.
static func stale_field(before: Dictionary, current: Dictionary) -> String:
	for key: String in FIELDS:
		if not before.has(key) or typeof(before[key]) != typeof(current[key]) or before[key] != current[key]:
			return key
	return ""


## The refusal reason, "" when none. `capacity` answers a type's full load; `kept_throwable` is
## the throwable a live record may keep selected with none left, else "".
static func refusal(value: Dictionary, traits: WeaponTraits, mount_id: String, ammo_caps: Dictionary, capacity: Callable, kept_throwable: String) -> String:
	for key: String in ["pistols", "special", "consumables", "ammo", "selected_weapon", "selected_instance_id", "deployed_gatling", "next_instance_serial", "alive", "equipment"]:
		if not value.has(key):
			return "missing_%s" % key
	if not value.pistols is Array or value.pistols.size() > 2 or not value.special is Dictionary or not value.consumables is Dictionary or not value.ammo is Dictionary or not value.equipment is Dictionary:
		return "inventory_container_type"
	if typeof(value.alive) != TYPE_BOOL or typeof(value.deployed_gatling) != TYPE_BOOL or typeof(value.selected_weapon) != TYPE_STRING or typeof(value.selected_instance_id) != TYPE_STRING or typeof(value.next_instance_serial) != TYPE_INT or int(value.next_instance_serial) < 1:
		return "inventory_scalar_type"
	if typeof(value.equipment.get("belt")) != TYPE_BOOL:
		return "belt_type"
	var ids: Dictionary = {}
	var rows: Array = value.pistols.duplicate()
	if not value.special.is_empty():
		rows.append(value.special)
	for index: int in rows.size():
		if not rows[index] is Dictionary:
			return "instance_row_type"
		var row: Dictionary = rows[index]
		if typeof(row.get("instance_id")) != TYPE_STRING or typeof(row.get("type")) != TYPE_STRING or typeof(row.get("loaded")) != TYPE_INT:
			return "instance_fields"
		var id: String = row.instance_id
		var type: String = row.type
		var suffix := id.trim_prefix("weapon-")
		if not id.begins_with("weapon-") or not suffix.is_valid_int() or int(suffix) < 1 or str(int(suffix)) != suffix or int(suffix) >= int(value.next_instance_serial) or ids.has(id):
			return "instance_id"
		if (index < value.pistols.size() and not traits.is_pistol(type)) or (index >= value.pistols.size() and (not traits.has_ammo_family(type) or traits.is_pistol(type))):
			return "instance_type"
		var full: int = int(capacity.call(type))
		if int(row.loaded) < 0 or int(row.loaded) > full:
			return "instance_capacity"
		ids[id] = type
	for type: String in traits.consumable_ids():
		if typeof(value.consumables.get(type)) != TYPE_INT or int(value.consumables[type]) < 0 or int(value.consumables[type]) > 10:
			return "consumable_%s" % type
	for family: String in ammo_caps:
		if typeof(value.ammo.get(family)) != TYPE_INT or int(value.ammo[family]) < 0 or int(value.ammo[family]) > int(ammo_caps[family]) * (2 if bool(value.equipment.belt) else 1):
			return "ammo_%s" % family
	var selected: String = value.selected_instance_id
	var type: String = value.selected_weapon
	if not selected.is_empty():
		if str(ids.get(selected, "")) != type or not ids.has(selected):
			return "selected_instance"
	elif not type.is_empty() and (not traits.is_consumable(type) or int(value.consumables[type]) <= 0):
		if type != kept_throwable or not traits.is_consumable(type):
			return "selected_consumable"
	var left: Variant = value.get("equipped_left_instance_id", "")
	var right: Variant = value.get("equipped_right_instance_id", "")
	if typeof(left) != TYPE_STRING or typeof(right) != TYPE_STRING:
		return "dual_id_type"
	if not str(left).is_empty() or not str(right).is_empty():
		if left == right or not traits.is_pistol(str(ids.get(left, ""))) or not traits.is_pistol(str(ids.get(right, ""))) or selected != left:
			return "dual_instances"
	if bool(value.deployed_gatling) and (value.special.is_empty() or str(value.special.type) != mount_id or type != mount_id or selected != str(value.special.instance_id)):
		return "deployed_gatling"
	return ""
