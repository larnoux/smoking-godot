# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The buy menu's rows from an economy snapshot: which are shown, in what order, and why one cannot be bought.

const Economy = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const CATEGORY_ORDER: Array[String] = ["equipment", "pistol", "rifle", "shotgun", "automatic", "melee", "throwable", "ammo"]

static func rows(economy: Economy, snapshot: Dictionary, buying_enabled: bool, blocked_reason: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if snapshot.is_empty(): return result
	var visible_items: Array[Dictionary] = []
	for item: Dictionary in economy.catalogue():
		if bool(item.get("menu_visible", false)): visible_items.append(item)
	for category: String in CATEGORY_ORDER:
		for item: Dictionary in visible_items:
			if str(item.get("category", "")) != category: continue
			var row := item.duplicate(true)
			var item_id := str(row.get("item_id", ""))
			var eligibility: Dictionary = economy.plan_purchase(snapshot, item_id)
			var preview := _preview_transaction(economy, snapshot, item_id)
			row["requested_item_id"] = item_id
			row["effective_item_id"] = str(preview.get("effects", {}).get("effective_item_id", item_id))
			row["price"] = int(row.get("price", 0))
			row["money"] = int(snapshot.get("money", 0))
			row["eligible"] = bool(eligibility.get("accepted", false))
			var host_reason := str(snapshot.get("unavailable_items", {}).get(item_id, ""))
			var source_reason := _source_menu_reason(row, snapshot)
			row["reason"] = host_reason if not host_reason.is_empty() else (blocked_reason if not buying_enabled else (source_reason if not source_reason.is_empty() else str(eligibility.get("reason", ""))))
			row["actionable"] = buying_enabled and host_reason.is_empty() and source_reason.is_empty() and bool(eligibility.get("accepted", false))
			row["reason_text"] = reason_text(str(row.reason))
			row["grant_quantity"] = int(preview.get("effects", {}).get("grant_quantity", row.get("grant_quantity", row.get("quantity", 0))))
			row["grant_delta"] = _grant_delta(preview)
			row["firearm_loaded"] = _purchased_loaded(preview) if str(row.get("kind", "")) in ["pistol", "special"] else 0
			row["loaded_refill"] = _loaded_refill(preview)
			row["reserve_refill"] = _reserve_refill(preview)
			row["actual_ammo_type"] = _actual_ammo_type(row, snapshot)
			if str(row.get("source_menu_route", "")) == "ammo_special" and not str(row.actual_ammo_type).is_empty(): row["display_name"] = "Special Ammo: %s" % ("Gatling clips" if row.actual_ammo_type == "gatling" else str(row.actual_ammo_type).capitalize())
			row["equipment_grants"] = _equipment_grants(preview)
			row["detail"] = _detail_text(row)
			result.append(row)
	return result

static func reason_text(reason: String) -> String:
	match reason:
		"": return "Available"
		"insufficient_money": return "Insufficient money"
		"dead": return "You are dead"
		"spectator": return "Spectators cannot buy"
		"economy_profile_disabled": return "Economy disabled in this profile"
		"ammo_full": return "Ammo is full"
		"already_owned": return "Already owned"
		"pistol_pair_full": return "Matching pistol pair already carried"
		"scope_optics_unavailable": return "Scope optics unavailable"
		"no_applicable_special": return "No applicable special weapon"
		"deployed_gatling": return "Cannot buy while Gatling is deployed"
		_: return reason.replace("_", " ").capitalize()

static func _source_menu_reason(row: Dictionary, snapshot: Dictionary) -> String:
	var kind := str(row.get("kind", ""))
	if kind == "special" and str(snapshot.get("special", {}).get("type", "")) == str(row.get("type_id", "")): return "already_owned"
	if kind == "pistol":
		var matching := 0
		for pistol: Dictionary in snapshot.get("pistols", []):
			if str(pistol.get("type", "")) == str(row.get("type_id", "")): matching += 1
		if matching >= 2: return "pistol_pair_full"
	return ""

static func _actual_ammo_type(row: Dictionary, snapshot: Dictionary) -> String:
	if str(row.get("source_menu_route", "")) == "ammo_special":
		var special_type := "gatling" if bool(snapshot.get("deployed_gatling", false)) else str(snapshot.get("special", {}).get("type", ""))
		if Economy.SPECIAL_DATA.has(special_type): return str(Economy.SPECIAL_DATA[special_type].get("ammo", ""))
	var reserve: Dictionary = row.get("reserve_refill", {})
	for key: String in ["bullets", "shells", "cartridges", "gatling", "sharps"]:
		if int(reserve.get(key, 0)) > 0: return key
	return ""

static func _preview_transaction(economy: Economy, snapshot: Dictionary, item_id: String) -> Dictionary:
	var preview := snapshot.duplicate(true)
	preview["money"] = maxi(int(preview.get("money", 0)), economy.maximum_money)
	return economy.plan_purchase(preview, item_id)

static func _grant_delta(transaction: Dictionary) -> Dictionary:
	if not bool(transaction.get("accepted", false)): return {}
	var before: Dictionary = transaction.get("before", {})
	var after: Dictionary = transaction.get("after", {})
	var delta := {"bullets": 0, "shells": 0, "cartridges": 0, "gatling": 0, "sharps": 0, "knife": 0, "dynamite": 0, "molotov": 0, "armor": 0}
	for key: String in ["bullets", "shells", "cartridges", "gatling", "sharps"]: delta[key] = int(after.get("ammo", {}).get(key, 0)) - int(before.get("ammo", {}).get(key, 0))
	for key: String in ["knife", "dynamite", "molotov"]: delta[key] = int(after.get("consumables", {}).get(key, 0)) - int(before.get("consumables", {}).get(key, 0))
	delta["armor"] = int(after.get("equipment", {}).get("armor", 0)) - int(before.get("equipment", {}).get("armor", 0))
	return delta

static func _loaded_refill(transaction: Dictionary) -> int:
	if not bool(transaction.get("accepted", false)): return 0
	var before: Dictionary = transaction.get("before", {})
	var after: Dictionary = transaction.get("after", {})
	return maxi(0, _selected_loaded(after) - _selected_loaded(before))

static func _purchased_loaded(transaction: Dictionary) -> int:
	if not bool(transaction.get("accepted", false)): return 0
	var before: Dictionary = transaction.get("before", {})
	var after: Dictionary = transaction.get("after", {})
	var before_ids := {}
	for pistol: Dictionary in before.get("pistols", []): before_ids[str(pistol.get("instance_id", ""))] = true
	var before_special: Dictionary = before.get("special", {})
	if not before_special.is_empty(): before_ids[str(before_special.get("instance_id", ""))] = true
	for pistol: Dictionary in after.get("pistols", []):
		if not before_ids.has(str(pistol.get("instance_id", ""))): return int(pistol.get("loaded", 0))
	var after_special: Dictionary = after.get("special", {})
	if not after_special.is_empty() and not before_ids.has(str(after_special.get("instance_id", ""))): return int(after_special.get("loaded", 0))
	return 0

static func _selected_loaded(snapshot: Dictionary) -> int:
	var selected := str(snapshot.get("selected_instance_id", ""))
	for pistol: Dictionary in snapshot.get("pistols", []):
		if str(pistol.get("instance_id", "")) == selected: return int(pistol.get("loaded", 0))
	var special: Dictionary = snapshot.get("special", {})
	return int(special.get("loaded", 0)) if str(special.get("instance_id", "")) == selected else 0

static func _reserve_refill(transaction: Dictionary) -> Dictionary:
	var delta: Dictionary = _grant_delta(transaction)
	var result := {}
	for key: String in ["bullets", "shells", "cartridges", "gatling", "sharps"]:
		if int(delta.get(key, 0)) > 0: result[key] = int(delta[key])
	return result

static func _equipment_grants(transaction: Dictionary) -> Array[String]:
	if not bool(transaction.get("accepted", false)): return []
	var before: Dictionary = transaction.get("before", {}).get("equipment", {})
	var after: Dictionary = transaction.get("after", {}).get("equipment", {})
	var result: Array[String] = []
	for key: String in ["belt", "scope"]:
		if bool(after.get(key, false)) and not bool(before.get(key, false)): result.append(key)
	return result

static func _detail_text(row: Dictionary) -> String:
	var parts: Array[String] = []
	var reserve: Dictionary = row.get("reserve_refill", {})
	for key: String in ["bullets", "shells", "cartridges", "gatling", "sharps"]:
		if int(reserve.get(key, 0)) > 0: parts.append("%s +%d" % ["GATLING CLIPS" if key == "gatling" else key.to_upper(), int(reserve[key])])
	if int(row.get("firearm_loaded", 0)) > 0: parts.append("LOADED %d" % int(row.firearm_loaded))
	var delta: Dictionary = row.get("grant_delta", {})
	for key: String in ["knife", "dynamite", "molotov"]:
		if int(delta.get(key, 0)) > 0: parts.append("%s +%d" % [key.to_upper(), int(delta[key])])
	if int(delta.get("armor", 0)) > 0: parts.append("ARMOR +%d" % int(delta.get("armor", 0)))
	var equipment: Array = row.get("equipment_grants", [])
	if not equipment.is_empty(): parts.append(" ".join(equipment).to_upper())
	if parts.is_empty(): parts.append("NO GRANT")
	return "  |  ".join(parts)
