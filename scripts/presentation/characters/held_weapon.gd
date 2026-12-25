# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Which world model a character has in its hand, from the weapon it is holding. It is
## the model the dropped item draws (weapon id -> short id -> item class -> world model),
## so a gun taken from the floor into a hand does not change shape.

const Catalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const Items = preload("res://scripts/domain/items/item_catalogue.gd")

## The package `world_item_view` draws a dropped weapon from.
const SOURCE_PACKAGE := "pkg:smokinguns/sg_pak0.pk3::"

## Not empty hands: a caller that never sets a weapon keeps drawing this revolver.
const DEFAULT_WEAPON := "wp_rem58"

static var _sources: Dictionary = {}


## The world model for a canonical `wp_*` id (a short id is accepted too), as a source
## id the character part loader takes. Empty when the player should be holding nothing:
## an unknown weapon, or one the game draws somewhere other than a hand.
static func source_of(weapon_id: String, gatling_deployed: bool = false) -> String:
	if weapon_id.is_empty():
		return ""
	# A built gatling is a thing standing in the world with a player behind it, drawn by
	# `gatling_assembly_view`. Leaving it in the gunner's hand as well draws it twice.
	if gatling_deployed and item_class_of(weapon_id) == "weapon_gatling":
		return ""
	if _sources.has(weapon_id):
		return str(_sources[weapon_id])
	var model := Items.world_model(item_class_of(weapon_id))
	var source: String = "" if model.is_empty() else SOURCE_PACKAGE + model
	_sources[weapon_id] = source
	return source


## Empty for anything the registry does not know.
static func item_class_of(weapon_id: String) -> String:
	var entry: RefCounted = Catalogue.entry_for(weapon_id)
	if entry == null:
		return ""
	return str(Items.WEAPON_CLASS_BY_TYPE.get(str(entry.get("short_id")), ""))


static func armed_ids() -> Array[String]:
	var ids: Array[String] = []
	for entry: RefCounted in Catalogue.entries():
		var id := str(entry.get("id"))
		if not source_of(id).is_empty():
			ids.append(id)
	return ids
