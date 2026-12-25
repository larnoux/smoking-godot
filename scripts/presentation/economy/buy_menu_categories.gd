# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The buy menu's category rail, cards and feedback lines from plain rows. It reads only its arguments.

const BuyMenuRows = preload("res://scripts/domain/loadouts/buy_menu_rows.gd")
const SOURCE_CATEGORIES: Array[Dictionary] = [
	{"id": "pistols", "label": "Pistols"}, {"id": "rifles", "label": "Rifles"},
	{"id": "shotguns", "label": "Shotguns"}, {"id": "machineguns", "label": "Machineguns"},
	{"id": "misc", "label": "Misc"}, {"id": "primary_ammo", "label": "Prim.Ammo($5)"},
	{"id": "secondary_ammo", "label": "Sec.Ammo($5)"},
]

static func category_rows(rows: Array[Dictionary], category_id: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for row: Dictionary in rows:
		var row_category := str(row.get("category", "")); var item_id := str(row.get("item_id", ""))
		var matches := (category_id == "pistols" and row_category == "pistol") or (category_id == "rifles" and row_category == "rifle") or (category_id == "shotguns" and row_category == "shotgun") or (category_id == "machineguns" and row_category == "automatic") or (category_id == "misc" and row_category in ["equipment", "melee", "throwable"]) or (category_id == "primary_ammo" and item_id == "ammo_bullets") or (category_id == "secondary_ammo" and item_id == "ammo_cartridges")
		if matches: result.append(row)
	return result

static func row_by_id(rows: Array[Dictionary], item_id: String) -> Dictionary:
	for row: Dictionary in rows:
		if str(row.get("item_id", "")) == item_id: return row
	return {}

static func category_index(category_id: String) -> int:
	for index in SOURCE_CATEGORIES.size():
		if str(SOURCE_CATEGORIES[index].id) == category_id: return index
	return 0

static func has_category(category_id: String) -> bool:
	for category: Dictionary in SOURCE_CATEGORIES:
		if str(category.id) == category_id: return true
	return false

static func category_color(rows: Array[Dictionary], category_id: String) -> Color:
	if category_id == "primary_ammo" or category_id == "secondary_ammo":
		var item_id := "ammo_bullets" if category_id == "primary_ammo" else "ammo_cartridges"
		var row := row_by_id(rows, item_id)
		# The original draws a full ammo route gold; its secondary route derives fullness
		# from the carried special weapon, which this normalized row does not carry.
		if not bool(row.get("actionable", false)) and str(row.get("reason", "")) != "insufficient_money": return Color("ffcc00")
		return row_color(row)
	return Color.WHITE

static func row_color(row: Dictionary) -> Color:
	var reason := str(row.get("reason", ""))
	if reason == "insufficient_money": return Color("ff4a3c")
	if reason in ["ammo_full", "already_owned", "pistol_pair_full"]: return Color("ffcc00")
	return Color.WHITE

static func card_status(row: Dictionary) -> String:
	return "Press MOUSE1 to buy" if bool(row.get("actionable", false)) else ("You own this item" if str(row.get("reason", "")) == "already_owned" else str(row.get("reason_text", "")))

static func purchase_feedback(transaction: Dictionary) -> String:
	if bool(transaction.get("accepted", false)):
		var effects: Dictionary = transaction.get("effects", {})
		return "PURCHASED %s FOR $%d" % [str(effects.get("effective_item_id", effects.get("requested_item_id", "ITEM"))).replace("_", " ").to_upper(), int(effects.get("price", 0))]
	return BuyMenuRows.reason_text(str(transaction.get("reason", "purchase_rejected"))).to_upper()
