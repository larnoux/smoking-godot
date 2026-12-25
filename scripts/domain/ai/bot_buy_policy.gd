# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, 633725a6276cf2ab1be878d37fde0c953e79668a;
# ai_dmq3.c:3966-4145 BotCheckBuy over the bg_misc.c:1597-2110 item rows, called
# unconditionally for deathmatch from ai_dmq3.c:6183.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted

## BotCheckBuy attempts a weapon, cartridges, gear and bullets in order. Deduct the
## price even when the economy refuses, so an unaffordable gun can preclude ammunition.

const Economy = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")

## Weapon pass candidates in bg_itemlist order: IT_WEAPON rows with a price whose
## buy sort is not WS_MISC. That filter is what excludes the knife, dynamite and
## Molotov rows. The Gatling is dropped by BotCheckBuy's own "Todo: add gatling
## support" guard at ai_dmq3.c:4019-4021.
const WEAPON_ROWS: Array[String] = [
	"weapon_winch66", "weapon_lightning", "weapon_sharps",
	"weapon_remington58", "weapon_schofield", "weapon_peacemaker",
	"weapon_shotgun", "weapon_sawedoff", "weapon_winch97",
]

## Miscellaneous pass candidates in bg_itemlist order: priced WS_MISC rows that are
## not a weapon tag the pass excludes. `item_scope` is absent. The source
## guard at ai_dmq3.c:4090-4091 compares a powerup tag against weapon tags, and
## PW_SCOPE and WP_KNIFE are both 1, so the original bot never reaches the scope
## row. This port's hosts reject `item_scope` for their own reason as well.
const MISC_ROWS: Array[String] = ["item_boiler_plate", "item_belt"]

## ai_dmq3.c:4066-4071 and :4125-4130 both spend down to this clip price.
const CLIP_PRICE: int = 5


## Returns the ordered item ids this bot would attempt on one think.
func plan(snapshot: Dictionary, random: RandomNumberGenerator) -> Array[String]:
	var attempts: Array[String] = []
	if snapshot.is_empty() or random == null:
		return attempts
	var money: int = int(snapshot.get("money", 0))

	var weapon: String = _choose_weapon_row(snapshot, money, random)
	if not weapon.is_empty():
		attempts.append(weapon)
		money -= _price(weapon)
	if money >= CLIP_PRICE:
		attempts.append("ammo_cartridges")
		money -= _price("ammo_cartridges")
	var misc: String = _choose_misc_row(snapshot, money, random)
	if not misc.is_empty():
		attempts.append(misc)
		money -= _price(misc)
	if money >= CLIP_PRICE:
		attempts.append("ammo_bullets")
	return attempts


func _choose_weapon_row(snapshot: Dictionary, money: int, random: RandomNumberGenerator) -> String:
	var mark: String = ""
	var mark2: String = ""
	for item_id: String in WEAPON_ROWS:
		if not _weapon_eligible(snapshot, item_id):
			continue
		if mark.is_empty():
			# The first eligible row is taken unconditionally, price untested.
			mark = item_id
			continue
		var price: int = _price(item_id)
		if price > money:
			continue
		# `item->prize > (bg_itemlist+mark2)->prize` with mark2 still -1 reads before the
		# array, an Unknown. This takes it as a low price; the high reading leaves a bot on
		# the starting wallet attempting the Winchester forever and buying nothing.
		if price > _price(mark) or mark2.is_empty() or price > _price(mark2):
			mark2 = mark
			mark = item_id
	return _pick(mark, mark2, random)


func _weapon_eligible(snapshot: Dictionary, item_id: String) -> bool:
	var item: Dictionary = _item(item_id)
	var special: Dictionary = snapshot.get("special", {})
	if str(item.get("kind", "")) == "pistol":
		# Pistols stay eligible while a slot is free, which is how a bot reaches two
		# of them; the source's pistol test is what keeps it from buying a third.
		return snapshot.get("pistols", []).size() < 2
	if special.is_empty():
		return true
	var carried: String = str(special.get("type", ""))
	if carried == str(item.get("type_id", "")):
		# "don't buy if he already has that weapon", for anything but a pistol.
		return false
	# "if the bot already has a better weapon": a dearer carried gun blocks the row.
	return _price_for_type(carried) <= int(item.get("price", 0))


func _choose_misc_row(snapshot: Dictionary, money: int, random: RandomNumberGenerator) -> String:
	var equipment: Dictionary = snapshot.get("equipment", {})
	var mark: String = ""
	var mark2: String = ""
	for item_id: String in MISC_ROWS:
		if item_id == "item_boiler_plate" and int(equipment.get("armor", 0)) > 0:
			continue
		if item_id == "item_belt" and bool(equipment.get("belt", false)):
			continue
		if mark.is_empty():
			mark = item_id
			continue
		# The miscellaneous pass tests affordability only; unlike the weapon pass it
		# never compares the two prices.
		if _price(item_id) <= money:
			mark2 = mark
			mark = item_id
	return _pick(mark, mark2, random)


## `if(rand()%2 || mark2 == -1) item = mark; else item = mark2;`
func _pick(mark: String, mark2: String, random: RandomNumberGenerator) -> String:
	if mark2.is_empty():
		return mark
	return mark if random.randi() % 2 == 1 else mark2


func _item(item_id: String) -> Dictionary:
	return _rows_by_id.get(item_id, {})


func _price(item_id: String) -> int:
	return int(_item(item_id).get("price", 0))


func _price_for_type(type_id: String) -> int:
	return int(_price_by_type.get(type_id, 0))


## Built once, as the catalogue is a constant. The first row wins in both, and a row with no
## `type_id` is not indexed.
static var _rows_by_id: Dictionary = _index_rows_by_id()
static var _price_by_type: Dictionary = _index_price_by_type()


static func _index_rows_by_id(catalogue: Array[Dictionary] = Economy.BUY_CATALOGUE) -> Dictionary:
	var rows: Dictionary = {}
	for item: Dictionary in catalogue:
		var item_id: String = str(item.item_id)
		if not rows.has(item_id):
			rows[item_id] = item
	return rows


static func _index_price_by_type(catalogue: Array[Dictionary] = Economy.BUY_CATALOGUE) -> Dictionary:
	var prices: Dictionary = {}
	for item: Dictionary in catalogue:
		var type_id: String = str(item.get("type_id", ""))
		if not type_id.is_empty() and not prices.has(type_id):
			prices[type_id] = int(item.price)
	return prices
