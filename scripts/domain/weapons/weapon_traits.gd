extends RefCounted
## ArsenalCatalogue.recipes() attaches registry rows under ROW_KEY. Raw arsenal.json
## recipes lack them. Keep short IDs such as remington distinct from source IDs such
## as wp_rem58. Unknown IDs yield an empty string or false.

const ROW_KEY := "registry"

## short id -> registry row.
var _by_short_id: Dictionary = {}
## source id -> short id.
var _short_by_source: Dictionary = {}
## In `loadout_index` order.
var _loadout_ids: Array[String] = []
## Once per weapon, so a release build says so without repeating it on every shot.
static var _reported_rowless: Dictionary = {}


## A recipe without a registry row is skipped.
static func from_recipes(recipes: Array[Dictionary]) -> RefCounted:
	var rows: Array[Dictionary] = []
	for recipe: Dictionary in recipes:
		var row: Variant = recipe.get(ROW_KEY, null)
		if not (row is Dictionary) or (row as Dictionary).is_empty():
			continue
		var copy: Dictionary = (row as Dictionary).duplicate()
		copy["id"] = str(recipe.get("id", ""))
		rows.append(copy)
	return from_rows(rows)


## {} for a recipe without its row. A rule reading a trait asks `rules_row` instead.
static func row_of_recipe(recipe: Dictionary) -> Dictionary:
	var row: Variant = recipe.get(ROW_KEY, null)
	if row is Dictionary:
		return row as Dictionary
	return {}


## Where a behaviour rule reads its weapon's traits. A missing row leaves every trait at its
## default, wrong for a weapon with a rule of its own; release builds drop asserts, so it is
## reported here, once per weapon id.
static func rules_row(recipe: Dictionary) -> Dictionary:
	var row := row_of_recipe(recipe)
	if row.is_empty():
		var id := str(recipe.get("id", ""))
		if not _reported_rowless.has(id):
			_reported_rowless[id] = true
			push_error("Weapon traits: %s carries no registry row, so its behaviour traits fall back to their defaults; build recipes with ArsenalCatalogue.recipes()" % (id if not id.is_empty() else "a recipe without an id"))
	return row


## The recipe carries its own weapon's row (same `id`) naming `state_kind`. Any id passes, a
## weapon the original never had included.
static func declares(recipe: Dictionary, state_kind: String) -> bool:
	var row := row_of_recipe(recipe)
	var id := str(recipe.get("id", ""))
	return not id.is_empty() and str(row.get("id", "")) == id and str(row.get("state_kind", "")) == state_kind


## A row repeating an id or a short id is refused.
static func from_rows(rows: Array[Dictionary]) -> RefCounted:
	var traits := new()
	var ordered: Array[Dictionary] = []
	for row: Dictionary in rows:
		var short_id := str(row.get("short_id", ""))
		var source_id := str(row.get("id", ""))
		if short_id.is_empty() or source_id.is_empty():
			push_error("Weapon traits: a row without an id or a short id: %s" % [row])
			continue
		if traits._by_short_id.has(short_id) or traits._short_by_source.has(source_id):
			push_error("Weapon traits: %s / %s is declared twice" % [source_id, short_id])
			continue
		traits._by_short_id[short_id] = row
		traits._short_by_source[source_id] = short_id
		ordered.append(row)
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.get("loadout_index", 0)) < int(b.get("loadout_index", 0)))
	for row: Dictionary in ordered:
		traits._loadout_ids.append(str(row.short_id))
	return traits


func is_empty() -> bool:
	return _loadout_ids.is_empty()


## In the registry's `loadout_index` order.
func loadout_ids() -> Array[String]:
	return _loadout_ids.duplicate()


func source_id(short_id: String) -> String:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("id", ""))


func short_id_of(source_id: String) -> String:
	return str(_short_by_source.get(source_id, ""))


## Fills the economy's pistol slot.
func is_pistol(short_id: String) -> bool:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("kind", "")) == "pistol"


func is_akimbo(short_id: String) -> bool:
	return bool((_by_short_id.get(short_id, {}) as Dictionary).get("akimbo", false))


## Where the reserve is drawn from; "" for none.
func ammo_family(short_id: String) -> String:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("ammo_family", ""))


func has_ammo_family(short_id: String) -> bool:
	return not ammo_family(short_id).is_empty()


func state_kind(short_id: String) -> String:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("state_kind", ""))


## "bullet", "pellets", "mounted" or "thrown".
func ballistics(short_id: String) -> String:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("ballistics", ""))


func family(short_id: String) -> String:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("family", ""))


## Fills the economy's consumable slot: the knife, dynamite and the Molotov.
func is_consumable(short_id: String) -> bool:
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("kind", "")) == "consumable"


## In loadout order.
func consumable_ids() -> Array[String]:
	var ids: Array[String] = []
	for short_id: String in _loadout_ids:
		if is_consumable(short_id):
			ids.append(short_id)
	return ids


## The original's `weapon_t`, WP_KNIFE 1 to WP_MOLOTOV 13; 0 (WP_NONE) for an unknown id.
func source_index(short_id: String) -> int:
	return int((_by_short_id.get(short_id, {}) as Dictionary).get("source_index", 0))


## Source ids only: a short id answers "".
func stance_of(source_id: String) -> String:
	var short_id: String = str(_short_by_source.get(source_id, ""))
	return str((_by_short_id.get(short_id, {}) as Dictionary).get("stance", ""))
